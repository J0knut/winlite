#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

use std::collections::HashSet;
use std::os::windows::process::CommandExt;
use std::path::PathBuf;
use std::process::Command;
use std::sync::mpsc::{self, Receiver, Sender};
use std::thread;
use std::time::Duration;

use eframe::egui::{self, RichText};
use serde::Deserialize;
use winreg::enums::{HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE};
use winreg::RegKey;

const CREATE_NO_WINDOW: u32 = 0x0800_0000;

/// Полный каталог вшит в exe: на новой системе папки проекта нет.
const CATALOG: &str = include_str!("../../../config/app-catalog.json");

// ---------- Аргументы ----------
//   installer.exe                       -> C:\ProgramData\WinLite\apps.json
//   installer.exe C:\путь\apps.json     -> свой список
//   installer.exe --dry-run [путь]      -> ничего не ставит, только показывает команды

struct Args {
    list: PathBuf,
    dry_run: bool,
}

fn parse_args() -> Args {
    let mut list = None;
    let mut dry_run = false;
    for a in std::env::args().skip(1) {
        if a.eq_ignore_ascii_case("--dry-run") {
            dry_run = true;
        } else {
            list = Some(PathBuf::from(a));
        }
    }
    let list = list.unwrap_or_else(|| {
        let base = std::env::var("ProgramData").unwrap_or_else(|_| r"C:\ProgramData".into());
        PathBuf::from(base).join(r"WinLite\apps.json")
    });
    Args { list, dry_run }
}

// ---------- Данные ----------

#[derive(Deserialize)]
struct CatalogEntry {
    id: String,
    name: String,
    #[serde(default)]
    category: String,
    #[serde(rename = "match", default)]
    patterns: Vec<String>,
    #[serde(default = "default_source")]
    source: String,
}

#[derive(Deserialize)]
struct AppList {
    #[serde(default)]
    apps: Vec<AppEntry>,
}

#[derive(Deserialize)]
struct AppEntry {
    id: String,
    name: String,
    #[serde(default = "default_source")]
    source: String,
}

fn default_source() -> String {
    "winget".into()
}

#[derive(Clone, PartialEq)]
enum State {
    Idle,
    /// найдено в «Установленных приложениях» этой системы
    Present(String),
    Queued,
    Installing,
    Done,
    /// winget сам сказал, что пакет уже стоит
    Already,
    Failed(String),
    DryRun(String),
}

impl State {
    fn is_installed(&self) -> bool {
        matches!(self, State::Present(_) | State::Done | State::Already)
    }
}

struct Item {
    id: String,
    name: String,
    category: String,
    source: String,
    patterns: Vec<String>,
    selected: bool,
    state: State,
}

fn load_items(list_path: &PathBuf) -> (Vec<Item>, Vec<String>) {
    let mut notes = Vec::new();

    let catalog: Vec<CatalogEntry> =
        match serde_json::from_str(CATALOG.trim_start_matches('\u{feff}')) {
            Ok(c) => c,
            Err(e) => {
                notes.push(format!("Встроенный каталог повреждён: {e}"));
                Vec::new()
            }
        };

    let chosen: Vec<AppEntry> = match std::fs::read_to_string(list_path) {
        Ok(text) => match serde_json::from_str::<AppList>(text.trim_start_matches('\u{feff}')) {
            Ok(list) => {
                notes.push(format!("Перенесено со старой системы: {}", list.apps.len()));
                list.apps
            }
            Err(e) => {
                notes.push(format!("Не удалось прочитать {}: {e}", list_path.display()));
                Vec::new()
            }
        },
        Err(_) => {
            notes.push("Список со старой системы не найден, отметь нужное вручную".into());
            Vec::new()
        }
    };

    let picked: HashSet<String> = chosen.iter().map(|a| a.id.to_lowercase()).collect();
    let mut items: Vec<Item> = catalog
        .into_iter()
        .map(|c| Item {
            selected: picked.contains(&c.id.to_lowercase()),
            id: c.id,
            name: c.name,
            category: if c.category.is_empty() { "Другое".into() } else { c.category },
            source: c.source,
            patterns: c.patterns,
            state: State::Idle,
        })
        .collect();

    // то, что было в apps.json, но чего нет во встроенном каталоге
    let known: HashSet<String> = items.iter().map(|i| i.id.to_lowercase()).collect();
    let extra: Vec<Item> = chosen
        .into_iter()
        .filter(|a| !known.contains(&a.id.to_lowercase()))
        .map(|a| Item {
            patterns: vec![a.name.clone()],
            id: a.id,
            name: a.name,
            category: "Перенесённые".into(),
            source: a.source,
            selected: true,
            state: State::Idle,
        })
        .collect();
    items.splice(0..0, extra);

    (items, notes)
}

// ---------- Что уже установлено (та же логика, что в patcher) ----------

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

fn find_key(keys: &[(String, usize)], name: &str) -> Option<usize> {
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

/// (название, версия) всего, что видно в «Установленных приложениях».
fn read_uninstall() -> Vec<(String, String)> {
    let roots = [
        (HKEY_LOCAL_MACHINE, r"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall"),
        (HKEY_LOCAL_MACHINE, r"SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall"),
        (HKEY_CURRENT_USER, r"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall"),
    ];
    let mut out = Vec::new();
    for (hive, path) in roots {
        let Ok(root) = RegKey::predef(hive).open_subkey(path) else { continue };
        for key in root.enum_keys().flatten() {
            let Ok(k) = root.open_subkey(&key) else { continue };
            let Ok(name) = k.get_value::<String, _>("DisplayName") else { continue };
            let name = name.trim().to_string();
            if name.is_empty()
                || k.get_value::<u32, _>("SystemComponent").unwrap_or(0) == 1
                || k.get_value::<String, _>("ParentKeyName").is_ok()
            {
                continue;
            }
            let version = k.get_value::<String, _>("DisplayVersion").unwrap_or_default();
            out.push((name, version));
        }
    }
    out
}

/// Помечает всё, что уже стоит в этой системе. Возвращает, сколько нашлось.
fn detect_installed(items: &mut [Item]) -> usize {
    let keys: Vec<(String, usize)> = items
        .iter()
        .enumerate()
        .flat_map(|(i, it)| it.patterns.iter().map(move |p| (normalize(p), i)))
        .filter(|(k, _)| !k.is_empty())
        .collect();

    let mut found = 0;
    for (name, version) in read_uninstall() {
        let Some(i) = find_key(&keys, &name) else { continue };
        let it = &mut items[i];
        if matches!(it.state, State::Idle | State::Failed(_) | State::DryRun(_)) {
            it.state = State::Present(version);
            it.selected = false;
            found += 1;
        }
    }
    found
}

// ---------- winget ----------

fn winget_ok() -> bool {
    Command::new("winget")
        .arg("--version")
        .creation_flags(CREATE_NO_WINDOW)
        .output()
        .map(|o| o.status.success())
        .unwrap_or(false)
}

/// На свежей системе winget регистрируется в фоне после первого входа.
/// Пробуем ускорить регистрацию и ждём до 5 минут.
fn ensure_winget() -> Result<(), String> {
    if winget_ok() {
        return Ok(());
    }
    let _ = Command::new("powershell")
        .args([
            "-NoProfile",
            "-ExecutionPolicy",
            "Bypass",
            "-Command",
            "Add-AppxPackage -RegisterByFamilyName -MainPackage Microsoft.DesktopAppInstaller_8wekyb3d8bbwe",
        ])
        .creation_flags(CREATE_NO_WINDOW)
        .output();

    for _ in 0..60 {
        if winget_ok() {
            return Ok(());
        }
        thread::sleep(Duration::from_secs(5));
    }
    Err("winget не появился. Проверь интернет и что App Installer не вырезан из образа".into())
}

fn winget_args(id: &str, source: &str) -> Vec<String> {
    [
        "install", "--id", id, "--exact", "--source", source, "--silent",
        "--accept-package-agreements", "--accept-source-agreements", "--disable-interactivity",
    ]
    .iter()
    .map(|s| s.to_string())
    .collect()
}

fn install(id: &str, source: &str, dry_run: bool) -> State {
    let args = winget_args(id, source);
    if dry_run {
        thread::sleep(Duration::from_millis(150));
        return State::DryRun(format!("winget {}", args.join(" ")));
    }

    let out = match Command::new("winget").args(&args).creation_flags(CREATE_NO_WINDOW).output() {
        Ok(o) => o,
        Err(e) => return State::Failed(format!("Не удалось запустить winget: {e}")),
    };
    let code = out.status.code().unwrap_or(-1) as u32;
    match code {
        0 => State::Done,
        // «обновлений нет» и «пакет уже установлен»
        0x8A15_002B | 0x8A15_0061 => State::Already,
        _ => {
            let text = String::from_utf8_lossy(&out.stdout);
            let last = text
                .lines()
                .map(|l| l.rsplit('\r').next().unwrap_or("").trim())
                .filter(|l| !l.is_empty())
                .last()
                .unwrap_or("")
                .to_string();
            State::Failed(format!("Код 0x{code:08X}. {last}"))
        }
    }
}

// ---------- Приложение ----------

enum Event {
    Winget(Result<(), String>),
    Started(usize),
    Finished(usize, State),
    AllDone,
}

enum WingetState {
    Checking,
    Ready,
    Error(String),
}

struct InstallerApp {
    items: Vec<Item>,
    notes: Vec<String>,
    dry_run: bool,
    filter: String,
    only_selected: bool,
    hide_installed: bool,
    winget: WingetState,
    installing: bool,
    tx: Sender<Event>,
    rx: Receiver<Event>,
}

impl InstallerApp {
    fn new(cc: &eframe::CreationContext<'_>, args: Args) -> Self {
        let (tx, rx) = mpsc::channel();
        let (mut items, mut notes) = load_items(&args.list);
        let found = detect_installed(&mut items);
        notes.push(format!("уже установлено в этой системе: {found}"));

        let mut app = Self {
            items,
            notes,
            dry_run: args.dry_run,
            filter: String::new(),
            only_selected: false,
            hide_installed: false,
            winget: WingetState::Checking,
            installing: false,
            tx,
            rx,
        };
        app.check_winget(&cc.egui_ctx);
        app
    }

    fn check_winget(&mut self, ctx: &egui::Context) {
        self.winget = WingetState::Checking;
        let tx = self.tx.clone();
        let ctx = ctx.clone();
        thread::spawn(move || {
            let _ = tx.send(Event::Winget(ensure_winget()));
            ctx.request_repaint();
        });
    }

    fn start_install(&mut self, ctx: &egui::Context) {
        // перед запуском ещё раз смотрим, что уже стоит
        detect_installed(&mut self.items);

        let jobs: Vec<(usize, String, String)> = self
            .items
            .iter()
            .enumerate()
            .filter(|(_, i)| i.selected && !i.state.is_installed())
            .map(|(n, i)| (n, i.id.clone(), i.source.clone()))
            .collect();
        if jobs.is_empty() {
            return;
        }
        for (n, _, _) in &jobs {
            self.items[*n].state = State::Queued;
        }
        self.installing = true;

        let dry_run = self.dry_run;
        let tx = self.tx.clone();
        let ctx = ctx.clone();
        thread::spawn(move || {
            for (n, id, source) in jobs {
                let _ = tx.send(Event::Started(n));
                ctx.request_repaint();
                let state = install(&id, &source, dry_run);
                let _ = tx.send(Event::Finished(n, state));
                ctx.request_repaint();
            }
            let _ = tx.send(Event::AllDone);
            ctx.request_repaint();
        });
    }

    fn poll(&mut self) {
        while let Ok(ev) = self.rx.try_recv() {
            match ev {
                Event::Winget(r) => {
                    self.winget = match r {
                        Ok(()) => WingetState::Ready,
                        Err(e) => WingetState::Error(e),
                    }
                }
                Event::Started(n) => self.items[n].state = State::Installing,
                Event::Finished(n, s) => {
                    let ok = matches!(s, State::Done | State::Already);
                    self.items[n].state = s;
                    if ok {
                        self.items[n].selected = false;
                    }
                }
                Event::AllDone => self.installing = false,
            }
        }
    }
}

fn row(ui: &mut egui::Ui, it: &mut Item, locked: bool) {
    ui.horizontal(|ui| {
        let can_toggle = !locked && !it.state.is_installed();
        ui.add_enabled_ui(can_toggle, |ui| {
            ui.checkbox(&mut it.selected, RichText::new(&it.name).strong());
        });
        ui.label(RichText::new(&it.id).small().monospace().weak());
        ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
            let green = egui::Color32::from_rgb(90, 180, 100);
            match &it.state {
                State::Idle => {}
                State::Present(ver) => {
                    let text = if ver.is_empty() {
                        "уже установлено".to_string()
                    } else {
                        format!("уже установлено, {ver}")
                    };
                    ui.label(RichText::new(text).weak());
                }
                State::Queued => {
                    ui.label(RichText::new("в очереди").weak());
                }
                State::Installing => {
                    ui.spinner();
                }
                State::Done => {
                    ui.colored_label(green, "установлено");
                }
                State::Already => {
                    ui.label(RichText::new("уже стоит").weak());
                }
                State::Failed(msg) => {
                    ui.colored_label(ui.visuals().error_fg_color, "ошибка")
                        .on_hover_text(msg.as_str());
                }
                State::DryRun(cmd) => {
                    ui.label(RichText::new("проверка").weak()).on_hover_text(cmd.as_str());
                }
            }
        });
    });
}

impl eframe::App for InstallerApp {
    fn ui(&mut self, ui: &mut egui::Ui, _frame: &mut eframe::Frame) {
        let ctx = ui.ctx().clone();
        self.poll();

        let mut recheck = false;
        let mut install_clicked = false;
        let installing = self.installing;

        // --- Верх ---
        egui::Panel::top("head").show(ui, |ui| {
            ui.add_space(8.0);
            ui.heading("Установка приложений");
            if self.dry_run {
                ui.colored_label(
                    egui::Color32::from_rgb(220, 170, 60),
                    "Режим проверки: ничего не устанавливается, только показываются команды",
                );
            }
            ui.label(RichText::new(self.notes.join(" · ")).weak());
            ui.horizontal(|ui| match &self.winget {
                WingetState::Checking => {
                    ui.spinner();
                    ui.label("Жду winget: на свежей системе он появляется через пару минут после входа, нужен интернет…");
                }
                WingetState::Ready => {
                    ui.label(RichText::new("winget готов").weak());
                }
                WingetState::Error(e) => {
                    ui.colored_label(ui.visuals().error_fg_color, e.as_str());
                    if ui.button("Проверить ещё раз").clicked() {
                        recheck = true;
                    }
                }
            });
            ui.add_space(8.0);
        });

        // --- Низ ---
        let to_install = self
            .items
            .iter()
            .filter(|i| i.selected && !i.state.is_installed())
            .count();
        let done = self
            .items
            .iter()
            .filter(|i| matches!(i.state, State::Done | State::Already))
            .count();
        let failed = self
            .items
            .iter()
            .filter(|i| matches!(i.state, State::Failed(_)))
            .count();

        egui::Panel::bottom("actions").show(ui, |ui| {
            ui.add_space(8.0);
            if done + failed > 0 {
                ui.label(format!("Установлено: {done}, с ошибкой: {failed}"));
                if failed > 0 {
                    ui.label(
                        RichText::new("Наведи на «ошибка», чтобы увидеть причину. Повторный запуск поставит только неудавшиеся.")
                            .small()
                            .weak(),
                    );
                }
            }
            ui.horizontal(|ui| {
                let can = matches!(self.winget, WingetState::Ready) && !installing && to_install > 0;
                let label = if self.dry_run {
                    format!("Проверить выбранные ({to_install})")
                } else {
                    format!("Установить выбранные ({to_install})")
                };
                if ui.add_enabled(can, egui::Button::new(label)).clicked() {
                    install_clicked = true;
                }
                if installing {
                    ui.spinner();
                    ui.label("Идёт установка, программы ставятся по очереди…");
                }
            });
            ui.add_space(8.0);
        });

        // --- Центр: список по категориям ---
        let mut cats: Vec<String> = Vec::new();
        for it in &self.items {
            if !cats.contains(&it.category) {
                cats.push(it.category.clone());
            }
        }
        let filter = self.filter.to_lowercase();

        egui::CentralPanel::default().show(ui, |ui| {
            ui.horizontal(|ui| {
                ui.add(
                    egui::TextEdit::singleline(&mut self.filter)
                        .hint_text("Поиск по имени или ID")
                        .desired_width(220.0),
                );
                ui.checkbox(&mut self.only_selected, "Только отмеченные");
                ui.checkbox(&mut self.hide_installed, "Скрыть установленные");
                ui.add_enabled_ui(!installing, |ui| {
                    if ui.button("Снять все").clicked() {
                        self.items.iter_mut().for_each(|i| i.selected = false);
                    }
                });
            });
            ui.separator();

            let only = self.only_selected;
            let hide = self.hide_installed;
            egui::ScrollArea::vertical()
                .auto_shrink([false, false])
                .show(ui, |ui| {
                    for cat in &cats {
                        let idx: Vec<usize> = self
                            .items
                            .iter()
                            .enumerate()
                            .filter(|(_, i)| {
                                &i.category == cat
                                    && (!only || i.selected)
                                    && (!hide || !i.state.is_installed())
                                    && (filter.is_empty()
                                        || i.name.to_lowercase().contains(&filter)
                                        || i.id.to_lowercase().contains(&filter))
                            })
                            .map(|(n, _)| n)
                            .collect();
                        if idx.is_empty() {
                            continue;
                        }
                        let sel = idx.iter().filter(|&&n| self.items[n].selected).count();
                        let have = idx.iter().filter(|&&n| self.items[n].state.is_installed()).count();

                        egui::CollapsingHeader::new(format!(
                            "{cat}  (выбрано {sel}, установлено {have}, всего {})",
                            idx.len()
                        ))
                        .id_salt(cat)
                        .default_open(sel > 0)
                        .show(ui, |ui| {
                            for n in idx {
                                row(ui, &mut self.items[n], installing);
                            }
                        });
                    }
                });
        });

        if recheck {
            self.check_winget(&ctx);
        }
        if install_clicked {
            self.start_install(&ctx);
        }
    }
}

fn main() -> eframe::Result {
    let args = parse_args();
    let title = if args.dry_run { "Installer — проверка" } else { "Installer" };
    let options = eframe::NativeOptions {
        renderer: eframe::Renderer::Wgpu,
        viewport: egui::ViewportBuilder::default()
            .with_title(title)
            .with_inner_size([820.0, 720.0])
            .with_min_inner_size([600.0, 480.0]),
        ..Default::default()
    };

    eframe::run_native(
        "Installer",
        options,
        Box::new(move |cc| Ok(Box::new(InstallerApp::new(cc, args)))),
    )
}
