#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod data;

use std::sync::{
    atomic::{AtomicU64, Ordering},
    Arc,
};
use tauri::{
    menu::{Menu, MenuItem},
    tray::TrayIconBuilder,
    AppHandle, Emitter, Manager, WebviewUrl, WebviewWindow, WebviewWindowBuilder, WindowEvent,
};

const MAIN: &str = "main";
const WIDGET: &str = "widget";
const TRAY: &str = "quota";

#[derive(Default)]
struct ScanState(Arc<AtomicU64>);

fn stop_scan(app: &AppHandle) {
    app.state::<ScanState>().0.fetch_add(1, Ordering::Relaxed);
}

fn show_main(app: &AppHandle) -> tauri::Result<()> {
    if let Some(window) = app.get_webview_window(MAIN) {
        window.unminimize()?;
        window.show()?;
        window.set_focus()?;
        window.emit("app-opened", ())?;
    }
    Ok(())
}

fn hide_main(window: &WebviewWindow) -> tauri::Result<()> {
    stop_scan(window.app_handle());
    window.emit("app-hidden", ())?;
    window.hide()
}

#[cfg(windows)]
fn show_at_tray(app: &AppHandle, rect: tauri::Rect) -> tauri::Result<()> {
    let Some(window) = app.get_webview_window(MAIN) else {
        return Ok(());
    };
    if window.is_visible()? && window.is_focused()? {
        return hide_main(&window);
    }
    let point = rect.position.to_physical::<f64>(window.scale_factor()?);
    if let Some(monitor) = window.monitor_from_point(point.x, point.y)? {
        let work = monitor.work_area();
        let size = rect.size.to_physical::<f64>(monitor.scale_factor());
        let panel = window.outer_size()?;
        let gap = (8.0 * monitor.scale_factor()).round() as i32;
        let left = work.position.x;
        let top = work.position.y;
        let right = left + work.size.width as i32;
        let bottom = top + work.size.height as i32;
        let target_x = (point.x + size.width / 2.0) as i32 - panel.width as i32 / 2;
        let target_y = if point.y < f64::from(top) {
            (point.y + size.height) as i32 + gap
        } else {
            (point.y as i32 - panel.height as i32 - gap).min(bottom - panel.height as i32 - gap)
        };
        let x = target_x.clamp(left, (right - panel.width as i32).max(left));
        let y = target_y.clamp(top, (bottom - panel.height as i32).max(top));
        let _ = window.set_position(tauri::PhysicalPosition::new(x, y));
    }
    show_main(app)
}

fn setup(app: &AppHandle) -> Result<(), Box<dyn std::error::Error>> {
    let main = WebviewWindowBuilder::new(app, MAIN, WebviewUrl::App("index.html".into()))
        .title("ai额度计 · AI Quota Bar")
        .inner_size(398.0, 626.0)
        .min_inner_size(320.0, 430.0)
        .visible(false)
        .center()
        .build()?;
    let close_window = main.clone();
    main.on_window_event(move |event| {
        if let WindowEvent::CloseRequested { api, .. } = event {
            api.prevent_close();
            let _ = hide_main(&close_window);
        }
    });
    show_main(app)?;

    let open = MenuItem::with_id(app, "open", "打开额度面板", true, None::<&str>)?;
    let widget = MenuItem::with_id(app, "widget", "显示 / 隐藏小窗", true, None::<&str>)?;
    let quit = MenuItem::with_id(app, "quit", "退出 ai额度计", true, None::<&str>)?;
    let menu = Menu::with_items(app, &[&open, &widget, &quit])?;
    if let Some(icon) = app.default_window_icon().cloned() {
        let tray = TrayIconBuilder::with_id(TRAY)
            .icon(icon)
            .tooltip("AI Quota Bar")
            .menu(&menu)
            .show_menu_on_left_click(cfg!(target_os = "linux"))
            .on_menu_event(|app, event| match event.id().as_ref() {
                "open" => {
                    let _ = show_main(app);
                }
                "widget" => {
                    let _ = toggle_widget(app);
                }
                "quit" => app.exit(0),
                _ => {}
            });
        #[cfg(windows)]
        let tray = tray.on_tray_icon_event(|tray, event| {
            use tauri::tray::{MouseButton, MouseButtonState, TrayIconEvent};
            if let TrayIconEvent::Click {
                button: MouseButton::Left,
                button_state: MouseButtonState::Up,
                rect,
                ..
            } = event
            {
                let _ =
                    show_at_tray(tray.app_handle(), rect).or_else(|_| show_main(tray.app_handle()));
            }
        });
        // A missing Linux tray host must not block the launcher/window entry point.
        if let Err(error) = tray.build(app) {
            eprintln!("Tray unavailable: {error}");
        }
    }
    Ok(())
}

fn widget_window(app: &AppHandle) -> tauri::Result<WebviewWindow> {
    if let Some(window) = app.get_webview_window(WIDGET) {
        return Ok(window);
    }
    WebviewWindowBuilder::new(app, WIDGET, WebviewUrl::App("widget.html".into()))
        .title("ai额度计小窗")
        .inner_size(256.0, 282.0)
        .resizable(false)
        .decorations(false)
        .always_on_top(true)
        .skip_taskbar(true)
        .visible(false)
        .build()
}

fn toggle_widget(app: &AppHandle) -> tauri::Result<bool> {
    if let Some(window) = app.get_webview_window(WIDGET) {
        if window.is_visible()? {
            window.close()?;
            return Ok(false);
        }
    }
    let window = widget_window(app)?;
    window.show()?;
    Ok(true)
}

#[tauri::command]
async fn read_providers(app: AppHandle) -> Result<Vec<data::Provider>, String> {
    let providers = tauri::async_runtime::spawn_blocking(data::load_providers)
        .await
        .map_err(|error| error.to_string())?;
    if let Some(tray) = app.tray_by_id(TRAY) {
        let text = providers.first().map(|codex| {
            let percent = |value: Option<f64>| {
                value.map_or("—".to_string(), |value| format!("{value:.1}%"))
            };
            format!(
                "AI Quota Bar · Codex\n5h {} · 周 {}",
                percent(codex.primary_remaining_percent),
                percent(codex.secondary_remaining_percent)
            )
        });
        let _ = tray.set_tooltip(text);
    }
    Ok(providers)
}

#[tauri::command]
async fn read_usage(
    app: AppHandle,
    provider: String,
    start: Option<i64>,
    end: i64,
) -> Result<Option<Vec<data::Bucket>>, String> {
    const EARLIEST: i64 = 1_000_000_000_000;
    const LATEST: i64 = 8_000_000_000_000;
    if !(EARLIEST..=LATEST).contains(&end)
        || start.is_some_and(|start| !(EARLIEST..=end).contains(&start))
    {
        return Err("无效的统计时间范围".into());
    }
    let generation = app.state::<ScanState>().0.clone();
    let ticket = generation.fetch_add(1, Ordering::Relaxed) + 1;
    tauri::async_runtime::spawn_blocking(move || {
        data::scan_usage(&provider, start, end, &generation, ticket)
    })
    .await
    .map_err(|error| error.to_string())
}

#[tauri::command]
fn conceal(window: WebviewWindow) -> Result<(), String> {
    let result = if window.label() == MAIN {
        hide_main(&window)
    } else {
        window.close()
    };
    result.map_err(|error| error.to_string())
}

#[tauri::command]
async fn widget(app: AppHandle) -> Result<bool, String> {
    toggle_widget(&app).map_err(|error| error.to_string())
}

#[tauri::command]
fn configure_widget(app: AppHandle, pinned: bool) -> Result<(), String> {
    if let Some(window) = app.get_webview_window(WIDGET) {
        window
            .set_always_on_top(pinned)
            .map_err(|error| error.to_string())?;
    }
    Ok(())
}

#[tauri::command]
fn open_details(app: AppHandle, provider: String) -> Result<(), String> {
    show_main(&app)
        .and_then(|_| app.emit_to(MAIN, "select-provider", provider))
        .map_err(|error| error.to_string())
}

#[tauri::command]
fn harness_location() -> String {
    data::harness_dir().to_string_lossy().into_owned()
}

#[tauri::command]
fn quit_app(app: AppHandle) {
    app.exit(0);
}

fn main() {
    tauri::Builder::default()
        .plugin(tauri_plugin_single_instance::init(|app, _, _| {
            let _ = show_main(app);
        }))
        .manage(ScanState::default())
        .setup(|app| setup(app.handle()))
        .invoke_handler(tauri::generate_handler![
            read_providers,
            read_usage,
            conceal,
            widget,
            configure_widget,
            open_details,
            harness_location,
            quit_app,
        ])
        .run(tauri::generate_context!())
        .expect("无法启动 AI Quota Bar");
}
