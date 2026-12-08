use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::os::windows::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::Command;

const CREATE_NO_WINDOW: u32 = 0x0800_0000;

#[derive(Clone)]
pub struct Edition {
    pub index: u32,
    pub name: String,
    pub edition_id: String,
    pub arch: String,
    pub languages: Vec<String>,
}

impl Edition {
    pub fn label(&self) -> String {
        let mut s = format!("{}. {}", self.index, self.name);
        let extra: Vec<String> = [self.arch.clone(), self.languages.join(", ")]
            .into_iter()
            .filter(|x| !x.is_empty())
            .collect();
        if !extra.is_empty() {
            s.push_str(&format!("  ({})", extra.join(", ")));
        }
        s
    }
}

/// Список редакций прямо из заголовка WIM/ESD — без DISM и без прав администратора.
pub fn read_editions(wim: &Path) -> Result<Vec<Edition>, String> {
    let mut f = File::open(wim).map_err(|e| format!("{}: {e}", wim.display()))?;
    let mut hdr = [0u8; 208];
    f.read_exact(&mut hdr)
        .map_err(|e| format!("Не удалось прочитать заголовок: {e}"))?;
    if &hdr[0..8] != b"MSWIM\0\0\0" {
        return Err(format!("{} — не WIM/ESD-файл", wim.display()));
    }

    // RESHDR XML-данных: по смещению 0x48 — размер (младшие 7 байт), по 0x50 — смещение
    let size = u64::from_le_bytes(hdr[0x48..0x50].try_into().unwrap()) & 0x00FF_FFFF_FFFF_FFFF;
    let offset = u64::from_le_bytes(hdr[0x50..0x58].try_into().unwrap());
    if size == 0 || size > 64 * 1024 * 1024 {
        return Err("В образе не найден блок с описанием редакций".into());
    }

    f.seek(SeekFrom::Start(offset)).map_err(|e| e.to_string())?;
    let mut buf = vec![0u8; size as usize];
    f.read_exact(&mut buf).map_err(|e| e.to_string())?;

    // XML хранится в UTF-16LE
    let wide: Vec<u16> = buf
        .chunks_exact(2)
        .map(|c| u16::from_le_bytes([c[0], c[1]]))
        .collect();
    let xml = String::from_utf16_lossy(&wide);
    parse_xml(xml.trim_start_matches('\u{feff}'))
}

fn child<'a, 'i>(n: roxmltree::Node<'a, 'i>, tag: &str) -> Option<roxmltree::Node<'a, 'i>> {
    n.children().find(|c| c.has_tag_name(tag))
}

fn child_text(n: roxmltree::Node, tag: &str) -> String {
    child(n, tag)
        .and_then(|c| c.text())
        .unwrap_or("")
        .trim()
        .to_string()
}

fn parse_xml(xml: &str) -> Result<Vec<Edition>, String> {
    let doc = roxmltree::Document::parse(xml).map_err(|e| format!("Битый XML в образе: {e}"))?;
    let mut out = Vec::new();

    for img in doc.root_element().children().filter(|n| n.has_tag_name("IMAGE")) {
        let index = img.attribute("INDEX").and_then(|v| v.parse().ok()).unwrap_or(0);
        let display = child_text(img, "DISPLAYNAME");
        let name = if display.is_empty() { child_text(img, "NAME") } else { display };

        let win = child(img, "WINDOWS");
        let edition_id = win.map(|w| child_text(w, "EDITIONID")).unwrap_or_default();
        let arch = win
            .map(|w| match child_text(w, "ARCH").as_str() {
                "0" => "x86",
                "9" => "x64",
                "12" => "arm64",
                _ => "",
            })
            .unwrap_or("")
            .to_string();
        let languages = win
            .and_then(|w| child(w, "LANGUAGES"))
            .map(|l| {
                l.children()
                    .filter(|c| c.has_tag_name("LANGUAGE"))
                    .filter_map(|c| c.text())
                    .map(|s| s.trim().to_string())
                    .collect()
            })
            .unwrap_or_default();

        out.push(Edition { index, name, edition_id, arch, languages });
    }

    if out.is_empty() {
        Err("В образе нет ни одной редакции".into())
    } else {
        Ok(out)
    }
}

fn ps(script: &str) -> Result<String, String> {
    let out = Command::new("powershell")
        .args(["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-Command", script])
        .creation_flags(CREATE_NO_WINDOW)
        .output()
        .map_err(|e| format!("Не удалось запустить PowerShell: {e}"))?;
    if !out.status.success() {
        return Err(String::from_utf8_lossy(&out.stderr).trim().to_string());
    }
    Ok(String::from_utf8_lossy(&out.stdout).trim().to_string())
}

fn ps_quote(p: &Path) -> String {
    format!("'{}'", p.display().to_string().replace('\'', "''"))
}

/// Подключает ISO (если ещё не подключён), читает редакции, отключает обратно.
pub fn editions_from_iso(iso: &Path) -> Result<Vec<Edition>, String> {
    let p = ps_quote(iso);
    let script = format!(
        "$ErrorActionPreference = 'Stop'
$img = Get-DiskImage -ImagePath {p}
$was = $img.Attached
if (-not $was) {{ Mount-DiskImage -ImagePath {p} | Out-Null }}
$letter = $null
for ($i = 0; $i -lt 20 -and -not $letter; $i++) {{
    $letter = (Get-DiskImage -ImagePath {p} | Get-Volume).DriveLetter
    if (-not $letter) {{ Start-Sleep -Milliseconds 300 }}
}}
\"$was;$letter\""
    );

    let out = ps(&script).map_err(|e| format!("Не удалось подключить ISO: {e}"))?;
    let line = out.lines().last().unwrap_or("");
    let (was, letter) = line.split_once(';').unwrap_or(("", ""));
    let was_attached = was.eq_ignore_ascii_case("true");

    let result = (|| {
        let letter = letter.trim();
        if letter.is_empty() {
            return Err("ISO подключился, но не получил букву диска".to_string());
        }
        let sources = PathBuf::from(format!("{letter}:\\sources"));
        let wim = ["install.wim", "install.esd"]
            .iter()
            .map(|n| sources.join(n))
            .find(|p| p.is_file())
            .ok_or("В ISO нет sources\\install.wim или install.esd")?;
        read_editions(&wim)
    })();

    if !was_attached {
        let _ = ps(&format!("Dismount-DiskImage -ImagePath {p} | Out-Null"));
    }
    result
}
