#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod wim;

use std::collections::HashSet;
use std::os::windows::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::mpsc::{self, Receiver};
use std::thread;
use std::time::{Duration, Instant};

use eframe::egui::{self, RichText};
use serde::{Deserialize, Serialize};
use winreg::enums::{HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE};
use winreg::RegKey;

const CREATE_NO_WINDOW: u32 = 0x0800_0000;

/// Каталог вшивается в exe при сборке. Если в проекте лежит
/// config\app-catalog.json — берётся он (можно править без пересборки).
const BUILTIN_CATALOG: &str = include_str!("../../../config/app-catalog.json");

// ---------- Формат apps.json (такой же будет читать installer) ----------

#[derive(Serialize, Deserialize, Clone)]
struct AppList {
    version: u32,
    apps: Vec<AppEntry>,
}

#[derive(Serialize, Deserialize, Clone)]
struct AppEntry {
    id: String,
    name: String,
    source: String,
}

// ---------- Проект ----------

/// Корень проекта: первая папка выше exe, в которой есть scripts\build.ps1.
fn project_root() -> Option<PathBuf> {
    let exe = std::env::current_exe().ok()?;
    exe.ancestors()
        .skip(1)
        .find(|d| d.join(r"scripts\build.ps1").is_file())
        .map(Path::to_path_buf)
}

/// installer.exe: рядом с patcher.exe или в apps\target\{release,debug}.
fn find_installer(root: &Path) -> Option<PathBuf> {
    let exe_dir = std::env::current_exe().ok()?.parent()?.to_path_buf();
    [
        exe_dir.join("installer.exe"),
        root.join(r"apps\target\release\installer.exe"),
        root.join(r"apps\target\debug\installer.exe"),
    ]
    .into_iter()
    .find(|p| p.is_file())
}

// ---------- Каталог ----------

#[derive(Deserialize, Clone)]
struct CatalogEntry {
    id: String,
    name: String,
    #[allow(dead_code)]
    #[serde(default)]
    category: String,
    #[serde(rename = "match")]
    patterns: Vec<String>,
    #[serde(default = "default_source")]
    source: String,
}

fn default_source() -> String {
    "winget".into()
}

fn load_catalog() -> Result<(Vec<CatalogEntry>, String), String> {
    let file = project_root()
        .map(|r| r.join(r"config\app-catalog.json"))
        .filter(|p| p.is_file());
    let (text, from) = match file {
        Some(p) => (
            std::fs::read_to_string(&p).map_err(|e| format!("{}: {e}", p.display()))?,
            p.display().to_string(),
        ),
        None => (BUILTIN_CATALOG.to_string(), "встроенный".to_string()),
    };
    let list = serde_json::from_str(text.trim_start_matches('\u{feff}'))
        .map_err(|e| format!("Ошибка в каталоге ({from}): {e}"))?;
    Ok((list, from))
}

/// Нормализует название так же, как ключи в каталоге:
/// нижний регистр, без (...) и [...], без x64/64-bit, только буквы и цифры.
fn normalize(s: &str) -> String {
    const DROP: [&str; 10] = [
        "x64", "x86", "x86_64", "amd64", "arm64", "64-bit", "32-bit", "64bit", "32bit", "version",
    ];
    let mut plain = String::new();
    let mut depth = 0u32;
    for ch in s.to_lowercase().chars() {
        match ch {
            '(' | '[' => depth += 1,
            ')' | ']' => depth = depth.saturating_sub(1),
            _ if depth == 0 => plain.push(ch),
            _ => {}
        }
    }
    plain
        .split_whitespace()
        .filter(|t| !DROP.contains(t))
        .flat_map(|t| t.chars())
        .filter(|c| c.is_alphanumeric())
        .collect()
}

/// Совпадение — точное, либо ключ + версия ("7zip2606" подходит к "7zip").
/// Из нескольких подходящих берётся самый длинный ключ.
fn find_in_catalog(keys: &[(String, usize)], name: &str) -> Option<usize> {
    let n = normalize(name);
    keys.iter()
        .filter(|(k, _)| {
            n == *k
                || (k.chars().count() >= 4
                    && n.starts_with(k.as_str())
                    && n[k.len()..].chars().next().is_some_and(|c| c.is_ascii_digit()))
        })
        .max_by_key(|(k, _)| k.len())
        .map(|(_, i)| *i)
}

// ---------- Установленные программы из реестра ----------

struct Installed {
    name: String,
    version: String,
}

fn read_uninstall() -> Vec<Installed> {
    let roots = [
        (HKEY_LOCAL_MACHINE, r"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall"),
        (HKEY_LOCAL_MACHINE, r"SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall"),
        (HKEY_CURRENT_USER, r"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall"),
    ];

    let mut out = Vec::new();
    for (hive, path) in roots {
        let Ok(root) = RegKey::predef(hive).open_subkey(path) else {
            continue;
        };
        for key in root.enum_keys().flatten() {
            let Ok(k) = root.open_subkey(&key) else { continue };
            let Ok(name) = k.get_value::<String, _>("DisplayName") else { continue };
            let name = name.trim().to_string();
            if name.is_empty() {
                continue;
            }
            if k.get_value::<u32, _>("SystemComponent").unwrap_or(0) == 1 {
                continue;
            }
            if k.get_value::<String, _>("ParentKeyName").is_ok() {
                continue;
            }
            let version = k.get_value::<String, _>("DisplayVersion").unwrap_or_default();
            out.push(Installed { name, version });
        }
    }
    out
}

struct ScanResult {
    apps: Vec<AppItem>,
    unmatched: Vec<String>,
    catalog_from: String,
}

fn scan() -> Result<ScanResult, String> {
    let (catalog, catalog_from) = load_catalog()?;
    let keys: Vec<(String, usize)> = catalog
        .iter()
        .enumerate()
        .flat_map(|(i, c)| c.patterns.iter().map(move |p| (normalize(p), i)))
        .filter(|(k, _)| !k.is_empty())
        .collect();

    let mut seen = HashSet::new();
    let mut apps = Vec::new();
    let mut unmatched = Vec::new();

    for inst in read_uninstall() {
        match find_in_catalog(&keys, &inst.name).map(|i| &catalog[i]) {
            Some(c) => {
                if seen.insert(c.id.to_lowercase()) {
                    apps.push(AppItem {
                        name: c.name.clone(),
                        id: c.id.clone(),
                        version: inst.version,
                        source: c.source.clone(),
                        selected: true,
                    });
                }
            }
            None => unmatched.push(inst.name),
        }
    }

    apps.sort_by_key(|a| a.name.to_lowercase());
    unmatched.sort_by_key(|n| n.to_lowercase());
    unmatched.dedup();
    Ok(ScanResult { apps, unmatched, catalog_from })
}

fn is_iso(path: &Path) -> bool {
    path.extension().is_some_and(|e| e.eq_ignore_ascii_case("iso"))
}

// ---------- Сборка ----------

struct BuildJob {
    root: PathBuf,
    iso: PathBuf,
    output: PathBuf,
    index: u32,
    payload: PathBuf,
    log: PathBuf,
}

/// Запускает scripts\build.ps1 с правами администратора (UAC) и ждёт завершения.
/// Ok(код выхода build.ps1): 0 — готово, 2 — собрано, но шаги с ошибками, 1 — прервано.
fn run_build(job: &BuildJob) -> Result<i32, String> {
    let script = job.root.join(r"scripts\build.ps1");
    let inner = format!(
        "-NoProfile -ExecutionPolicy Bypass -File \"{}\" -IsoPath \"{}\" -OutputIso \"{}\" -Index {} -Payload \"{}\" -LogFile \"{}\"",
        script.display(),
        job.iso.display(),
        job.output.display(),
        job.index,
        job.payload.display(),
        job.log.display()
    );
    let outer = format!(
        "$ErrorActionPreference = 'Stop'; $p = Start-Process -FilePath 'powershell.exe' -Verb RunAs -WindowStyle Minimized -Wait -PassThru -ArgumentList '{}'; exit $p.ExitCode",
        inner.replace('\'', "''")
    );

    let out = Command::new("powershell")
        .args(["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-Command", &outer])
        .creation_flags(CREATE_NO_WINDOW)
        .output()
        .map_err(|e| format!("Не удалось запустить PowerShell: {e}"))?;

    let code = out.status.code().unwrap_or(-1);
    if code != 0 && !job.log.exists() {
        // build.ps1 даже не стартовал: чаще всего отказ в окне UAC
        let err = String::from_utf8_lossy(&out.stderr).trim().to_string();
        return Err(if err.is_empty() {
            format!("Сборка не запустилась (код {code})")
        } else {
            format!("Сборка не запустилась: {err}")
        });
    }
    Ok(code)
}

/// Лог пишет Start-Transcript — кодировка может быть UTF-8 или UTF-16.
fn read_log(path: &Path) -> Option<String> {
    let bytes = std::fs::read(path).ok()?;
    if let Some(rest) = bytes.strip_prefix(&[0xFF, 0xFE]) {
        let wide: Vec<u16> = rest
            .chunks_exact(2)
            .map(|c| u16::from_le_bytes([c[0], c[1]]))
            .collect();
        return Some(String::from_utf16_lossy(&wide));
    }
    let rest = bytes.strip_prefix(&[0xEF, 0xBB, 0xBF]).unwrap_or(&bytes);
    Some(String::from_utf8_lossy(rest).into_owned())
}

// ---------- Приложение ----------

struct AppItem {
    name: String,
    id: String,
    version: String,
    source: String,
    selected: bool,
}

#[derive(Default)]
struct PatcherApp {
    apps: Vec<AppItem>,
    unmatched: Vec<String>,
    scan_rx: Option<Receiver<Result<ScanResult, String>>>,
    transfer: bool,
    filter: String,

    iso: Option<PathBuf>,
    editions: Vec<wim::Edition>,
    edition: Option<u32>,
    editions_rx: Option<Receiver<Result<Vec<wim::Edition>, String>>>,

    output: Option<PathBuf>,
    build_rx: Option<Receiver<Result<i32, String>>>,
    build_log_path: Option<PathBuf>,
    build_log: String,
    last_log_read: Option<Instant>,

    status: String,
    error: Option<String>,
}

impl PatcherApp {
    fn new(cc: &eframe::CreationContext<'_>) -> Self {
        let mut app = Self {
            transfer: true,
            ..Default::default()
        };
        app.start_scan(&cc.egui_ctx);
        app
    }

    fn building(&self) -> bool {
        self.build_rx.is_some()
    }

    // --- список приложений ---

    fn start_scan(&mut self, ctx: &egui::Context) {
        self.apps.clear();
        self.unmatched.clear();
        self.error = None;
        self.status.clear();

        let (tx, rx) = mpsc::channel();
        self.scan_rx = Some(rx);
        let ctx = ctx.clone();
        thread::spawn(move || {
            let _ = tx.send(scan());
            ctx.request_repaint();
        });
    }

    fn poll_scan(&mut self) {
        let Some(result) = self.scan_rx.as_ref().and_then(|rx| rx.try_recv().ok()) else {
            return;
        };
        self.scan_rx = None;

        match result {
            Ok(scan) => {
                self.status = format!(
                    "Каталог: {}. Найдено: {}, нет в каталоге: {}",
                    scan.catalog_from,
                    scan.apps.len(),
                    scan.unmatched.len()
                );
                self.apps = scan.apps;
                self.unmatched = scan.unmatched;
            }
            Err(e) => self.error = Some(e),
        }
    }

    fn selected_list(&self) -> AppList {
        AppList {
            version: 1,
            apps: self
                .apps
                .iter()
                .filter(|a| a.selected)
                .map(|a| AppEntry {
                    id: a.id.clone(),
                    name: a.name.clone(),
                    source: a.source.clone(),
                })
                .collect(),
        }
    }

    fn save_list(&mut self) {
        let Some(path) = rfd::FileDialog::new()
            .add_filter("JSON", &["json"])
            .set_file_name("apps.json")
            .save_file()
        else {
            return;
        };

        let result = serde_json::to_string_pretty(&self.selected_list())
            .map_err(|e| e.to_string())
            .and_then(|json| std::fs::write(&path, json).map_err(|e| e.to_string()));

        match result {
            Ok(()) => self.status = format!("Список сохранён: {}", path.display()),
            Err(e) => self.error = Some(format!("Не удалось сохранить: {e}")),
        }
    }

    // --- ISO и редакции ---

    fn set_iso(&mut self, path: PathBuf, ctx: &egui::Context) {
        self.iso = Some(path.clone());
        self.error = None;
        self.editions.clear();
        self.edition = None;

        let (tx, rx) = mpsc::channel();
        self.editions_rx = Some(rx);
        let ctx = ctx.clone();
        thread::spawn(move || {
            let _ = tx.send(wim::editions_from_iso(&path));
            ctx.request_repaint();
        });
    }

    fn poll_editions(&mut self) {
        let Some(result) = self.editions_rx.as_ref().and_then(|rx| rx.try_recv().ok()) else {
            return;
        };
        self.editions_rx = None;

        match result {
            Ok(list) => {
                self.edition = list
                    .iter()
                    .find(|e| e.edition_id.eq_ignore_ascii_case("Professional"))
                    .or(list.first())
                    .map(|e| e.index);
                self.editions = list;
            }
            Err(e) => self.error = Some(format!("Не удалось прочитать редакции: {e}")),
        }
    }

    fn handle_drops(&mut self, ctx: &egui::Context) {
        let dropped: Vec<PathBuf> = ctx.input(|i| {
            i.raw
                .dropped_files
                .iter()
                .map(|f| f.path().to_path_buf())
                .filter(|p| !p.as_os_str().is_empty())
                .collect()
        });
        if self.building() {
            return;
        }
        for path in dropped {
            if is_iso(&path) {
                self.set_iso(path, ctx);
            } else {
                self.error = Some(format!("Это не ISO-файл: {}", path.display()));
            }
        }
    }

    // --- сборка ---

    fn start_build(&mut self, output: PathBuf, ctx: &egui::Context) {
        self.error = None;
        let (Some(iso), Some(index)) = (self.iso.clone(), self.edition) else {
            return;
        };
        let Some(root) = project_root() else {
            self.error = Some("Не найдена папка проекта: выше patcher.exe нет scripts\\build.ps1".into());
            return;
        };
        let Some(installer) = find_installer(&root) else {
            self.error = Some(
                "installer.exe не найден. Собери его: cargo build --release -p installer".into(),
            );
            return;
        };

        // payload: то, что copy-installer.ps1 положит в образ
        let payload = root.join("payload");
        let _ = std::fs::remove_dir_all(&payload);
        let prepared = std::fs::create_dir_all(&payload)
            .and_then(|_| std::fs::copy(&installer, payload.join("installer.exe")).map(|_| ()))
            .map_err(|e| e.to_string())
            .and_then(|_| {
                if !self.transfer {
                    return Ok(());
                }
                let json = serde_json::to_string_pretty(&self.selected_list())
                    .map_err(|e| e.to_string())?;
                std::fs::write(payload.join("apps.json"), json).map_err(|e| e.to_string())
            });
        if let Err(e) = prepared {
            self.error = Some(format!("Не удалось подготовить {}: {e}", payload.display()));
            return;
        }

        let log = std::env::temp_dir().join("patcher_build.log");
        let _ = std::fs::remove_file(&log);

        let job = BuildJob {
            root,
            iso,
            output: output.clone(),
            index,
            payload,
            log: log.clone(),
        };

        let (tx, rx) = mpsc::channel();
        let ctx = ctx.clone();
        thread::spawn(move || {
            let _ = tx.send(run_build(&job));
            ctx.request_repaint();
        });

        self.output = Some(output);
        self.build_rx = Some(rx);
        self.build_log_path = Some(log);
        self.build_log.clear();
        self.last_log_read = None;
        self.status = "Идёт сборка… Подтверди запуск в окне UAC.".into();
    }

    fn refresh_log(&mut self, force: bool) {
        let Some(path) = &self.build_log_path else { return };
        let due = self
            .last_log_read
            .is_none_or(|t| t.elapsed() >= Duration::from_millis(500));
        if force || due {
            if let Some(text) = read_log(path) {
                self.build_log = text;
            }
            self.last_log_read = Some(Instant::now());
        }
    }

    fn poll_build(&mut self, ctx: &egui::Context) {
        if !self.building() {
            return;
        }
        self.refresh_log(false);
        ctx.request_repaint_after(Duration::from_millis(500));

        let Some(result) = self.build_rx.as_ref().and_then(|rx| rx.try_recv().ok()) else {
            return;
        };
        self.build_rx = None;
        self.refresh_log(true);

        let out = self
            .output
            .as_ref()
            .map(|p| p.display().to_string())
            .unwrap_or_default();
        match result {
            Ok(0) => self.status = format!("Готово: {out}"),
            Ok(2) => {
                self.status = format!("Собрано: {out}");
                self.error = Some("Часть шагов завершилась с ошибками, смотри лог".into());
            }
            Ok(code) => {
                self.status.clear();
                self.error = Some(format!("Сборка прервана (код {code}), смотри лог"));
            }
            Err(e) => {
                self.status.clear();
                self.error = Some(e);
            }
        }
    }
}

impl eframe::App for PatcherApp {
    fn ui(&mut self, ui: &mut egui::Ui, _frame: &mut eframe::Frame) {
        let ctx = ui.ctx().clone();

        self.poll_scan();
        self.poll_editions();
        self.poll_build(&ctx);
        self.handle_drops(&ctx);

        let hovering = ctx.input(|i| !i.raw.hovered_files.is_empty());
        let scanning = self.scan_rx.is_some();
        let building = self.building();
        let mut rescan = false;
        let mut build_to: Option<PathBuf> = None;

        // --- Верх: ISO и редакция ---
        egui::Panel::top("iso").show(ui, |ui| {
            ui.add_space(8.0);
            ui.heading("Образ Windows");

            let fill = if hovering && !building {
                ui.visuals().selection.bg_fill
            } else {
                ui.visuals().extreme_bg_color
            };
            egui::Frame::group(ui.style()).fill(fill).show(ui, |ui| {
                ui.set_width(ui.available_width());
                ui.vertical_centered(|ui| {
                    ui.add_space(16.0);
                    match &self.iso {
                        Some(p) => ui.label(format!("ISO: {}", p.display())),
                        None => ui.label(RichText::new("Перетащи сюда ISO-файл").weak()),
                    };
                    ui.add_space(16.0);
                });
            });

            ui.add_enabled_ui(!building, |ui| {
                ui.horizontal(|ui| {
                    if ui.button("Выбрать ISO…").clicked() {
                        if let Some(p) =
                            rfd::FileDialog::new().add_filter("ISO", &["iso"]).pick_file()
                        {
                            self.set_iso(p, &ctx);
                        }
                    }

                    if self.editions_rx.is_some() {
                        ui.spinner();
                        ui.label("Читаю список редакций…");
                    } else if !self.editions.is_empty() {
                        ui.label("Редакция:");
                        let current = self
                            .editions
                            .iter()
                            .find(|e| Some(e.index) == self.edition)
                            .map(|e| e.label())
                            .unwrap_or_else(|| "Выбери редакцию".into());
                        egui::ComboBox::from_id_salt("edition")
                            .width(420.0)
                            .selected_text(current)
                            .show_ui(ui, |ui| {
                                for e in &self.editions {
                                    ui.selectable_value(&mut self.edition, Some(e.index), e.label());
                                }
                            });
                    }
                });
            });
            ui.add_space(8.0);
        });

        // --- Низ: статус, лог, кнопки ---
        egui::Panel::bottom("actions").show(ui, |ui| {
            ui.add_space(8.0);
            if let Some(e) = &self.error {
                ui.colored_label(ui.visuals().error_fg_color, e.as_str());
            }
            if !self.status.is_empty() {
                ui.horizontal(|ui| {
                    if building {
                        ui.spinner();
                    }
                    ui.label(RichText::new(self.status.as_str()).weak());
                });
            }

            if building || !self.build_log.is_empty() {
                egui::CollapsingHeader::new("Лог сборки")
                    .default_open(true)
                    .show(ui, |ui| {
                        egui::ScrollArea::vertical()
                            .max_height(200.0)
                            .stick_to_bottom(true)
                            .auto_shrink([false, true])
                            .show(ui, |ui| {
                                let text = if self.build_log.is_empty() {
                                    "Жду запуска…"
                                } else {
                                    self.build_log.as_str()
                                };
                                ui.label(RichText::new(text).monospace().small());
                            });
                    });
            }

            ui.horizontal(|ui| {
                let can_save = !self.apps.is_empty() && !scanning;
                if ui
                    .add_enabled(can_save, egui::Button::new("Сохранить список в JSON…"))
                    .clicked()
                {
                    self.save_list();
                }

                let can_build = self.edition.is_some()
                    && self.editions_rx.is_none()
                    && !scanning
                    && !building;
                if ui.add_enabled(can_build, egui::Button::new("Собрать образ…")).clicked() {
                    let default_name = self
                        .iso
                        .as_ref()
                        .and_then(|p| p.file_stem())
                        .map(|s| format!("{}-winlite.iso", s.to_string_lossy()))
                        .unwrap_or_else(|| "winlite.iso".into());
                    build_to = rfd::FileDialog::new()
                        .add_filter("ISO", &["iso"])
                        .set_file_name(default_name)
                        .save_file();
                }
            });
            ui.add_space(8.0);
        });

        // --- Центр: список приложений (всегда последним) ---
        egui::CentralPanel::default().show(ui, |ui| {
            ui.heading("Приложения");
            ui.add_enabled_ui(!building, |ui| {
                ui.checkbox(&mut self.transfer, "Перенести список приложений в новую систему");
            });
            ui.add_space(4.0);

            if scanning {
                ui.horizontal(|ui| {
                    ui.spinner();
                    ui.label("Читаю список установленных программ…");
                });
            }

            let filter = self.filter.to_lowercase();
            ui.add_enabled_ui(self.transfer && !scanning && !building, |ui| {
                ui.horizontal(|ui| {
                    ui.add(
                        egui::TextEdit::singleline(&mut self.filter)
                            .hint_text("Поиск по имени или ID")
                            .desired_width(240.0),
                    );
                    if ui.button("Выбрать все").clicked() {
                        self.apps.iter_mut().for_each(|a| a.selected = true);
                    }
                    if ui.button("Снять все").clicked() {
                        self.apps.iter_mut().for_each(|a| a.selected = false);
                    }
                    if ui.button("Обновить").clicked() {
                        rescan = true;
                    }
                });

                let selected = self.apps.iter().filter(|a| a.selected).count();
                ui.label(RichText::new(format!("Выбрано {selected} из {}", self.apps.len())).weak());
                ui.separator();

                egui::ScrollArea::vertical()
                    .auto_shrink([false, false])
                    .show(ui, |ui| {
                        let visible = self.apps.iter_mut().filter(|a| {
                            filter.is_empty()
                                || a.name.to_lowercase().contains(&filter)
                                || a.id.to_lowercase().contains(&filter)
                        });

                        for (i, app) in visible.enumerate() {
                            let fill = if i % 2 == 1 {
                                ui.visuals().faint_bg_color
                            } else {
                                egui::Color32::TRANSPARENT
                            };

                            egui::Frame::new()
                                .fill(fill)
                                .inner_margin(egui::Margin::symmetric(8, 4))
                                .show(ui, |ui| {
                                    ui.set_width(ui.available_width());
                                    ui.horizontal(|ui| {
                                        ui.checkbox(&mut app.selected, "");

                                        let meta_w = 150.0;
                                        let text_w = (ui.available_width() - meta_w).max(150.0);
                                        ui.vertical(|ui| {
                                            ui.set_width(text_w);
                                            let name = ui.add(
                                                egui::Label::new(RichText::new(&app.name).strong())
                                                    .truncate()
                                                    .sense(egui::Sense::click()),
                                            );
                                            if name.clicked() {
                                                app.selected = !app.selected;
                                            }
                                            ui.add(
                                                egui::Label::new(
                                                    RichText::new(&app.id).small().monospace().weak(),
                                                )
                                                .truncate(),
                                            );
                                        });

                                        let mut meta = app.version.clone();
                                        if app.source == "msstore" {
                                            meta.push_str("  ·  Store");
                                        }
                                        ui.label(RichText::new(meta).weak());
                                    });
                                });
                        }

                        if !self.unmatched.is_empty() {
                            ui.add_space(12.0);
                            egui::CollapsingHeader::new(format!(
                                "Нет в каталоге, переноситься не будут ({})",
                                self.unmatched.len()
                            ))
                            .default_open(false)
                            .show(ui, |ui| {
                                ui.label(
                                    RichText::new(
                                        "Чтобы добавить — впиши программу в config\\app-catalog.json и нажми «Обновить».",
                                    )
                                    .small()
                                    .weak(),
                                );
                                ui.add_space(4.0);
                                for name in &self.unmatched {
                                    ui.label(RichText::new(name).weak());
                                }
                            });
                        }
                    });
            });
        });

        if rescan {
            self.start_scan(&ctx);
        }
        if let Some(out) = build_to {
            self.start_build(out, &ctx);
        }
    }
}

fn main() -> eframe::Result {
    let options = eframe::NativeOptions {
        renderer: eframe::Renderer::Wgpu,
        viewport: egui::ViewportBuilder::default()
            .with_title("Patcher")
            .with_inner_size([820.0, 760.0])
            .with_min_inner_size([600.0, 520.0])
            .with_drag_and_drop(true),
        ..Default::default()
    };

    eframe::run_native(
        "Patcher",
        options,
        Box::new(|cc| Ok(Box::new(PatcherApp::new(cc)))),
    )
}
