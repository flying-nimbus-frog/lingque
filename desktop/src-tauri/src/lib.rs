mod agent;
mod engine;
mod relay;
mod store;

use crate::store::{Settings, Store};
use serde_json::json;
use std::sync::Arc;
use tauri::{AppHandle, Manager, State};
use tokio::sync::Mutex;

struct AppState {
    store: Arc<Store>,
    opencode: Arc<Mutex<agent::OpenCodeAgent>>,
}

fn app_config_path(app: &AppHandle) -> std::path::PathBuf {
    let dir = app
        .path()
        .app_config_dir()
        .unwrap_or_else(|_| std::path::PathBuf::from("."));
    let _ = std::fs::create_dir_all(&dir);
    dir.join("config.json")
}

// ---------- 设置 ----------

#[tauri::command]
fn settings_get(state: State<AppState>) -> Result<serde_json::Value, String> {
    Ok(serde_json::to_value(state.store.get()).map_err(|e| e.to_string())?)
}

#[tauri::command]
fn settings_save(settings: Settings, state: State<AppState>) -> Result<(), String> {
    state.store.set(settings);
    Ok(())
}

// ---------- 账号 ----------

#[tauri::command]
async fn account_login(
    relay_url: String,
    email: String,
    password: String,
    app: AppHandle,
    state: State<'_, AppState>,
) -> Result<serde_json::Value, String> {
    let base = relay_url.trim_end_matches('/').to_string();
    let resp = relay::login(&base, &email, &password).await?;
    state.store.update(|cfg| {
        cfg.relay_url = base.clone();
        cfg.email = email.clone();
        cfg.token = resp.token.clone();
    });
    engine::emit_status(&app, &state.store, &state.opencode).await;
    Ok(resp.user)
}

#[tauri::command]
async fn account_register(
    relay_url: String,
    email: String,
    password: String,
    app: AppHandle,
    state: State<'_, AppState>,
) -> Result<serde_json::Value, String> {
    let base = relay_url.trim_end_matches('/').to_string();
    let resp = relay::register(&base, &email, &password).await?;
    state.store.update(|cfg| {
        cfg.relay_url = base.clone();
        cfg.email = email.clone();
        cfg.token = resp.token.clone();
    });
    engine::emit_status(&app, &state.store, &state.opencode).await;
    Ok(resp.user)
}

// ---------- 设备 ----------

#[tauri::command]
async fn device_register(
    app: AppHandle,
    state: State<'_, AppState>,
) -> Result<serde_json::Value, String> {
    let s = state.store.get();
    if s.token.is_empty() {
        return Err("请先登录".into());
    }
    let hostname = machine_name();
    // 携带本机既有 device_id：同一台电脑重新注册时中继会复用旧记录，不占新增额度
    let resp = relay::register_device(
        &s.http_base(),
        &s.token,
        &format!("{hostname} ({})", s.email),
        &s.device_id,
    )
    .await?;
    state.store.update(|cfg| {
        cfg.device_token.clear();
        cfg.pending_id = resp.pending_id.clone();
        cfg.pending_token = resp.pending_token.clone();
        cfg.device_id = resp.pending_id.clone();
    });
    eprintln!(
        "[agentpilot] 待配对设备已创建，配对码 {:.6}（{:.6} 秒有效）",
        resp.pairing_code, resp.expires_in
    );
    engine::emit_status(&app, &state.store, &state.opencode).await;
    Ok(json!({
        "pairingCode": resp.pairing_code,
        "expiresIn": resp.expires_in,
    }))
}

/// 取 macOS 计算机名（如 "小彭的 MacBook Air"）；失败时兜底用 hostname 命令
fn machine_name() -> String {
    use std::process::Command;
    if let Ok(out) = Command::new("scutil")
        .args(["--get", "ComputerName"])
        .output()
    {
        let name = String::from_utf8_lossy(&out.stdout).trim().to_string();
        if !name.is_empty() && !name.contains('.') {
            return name;
        }
    }
    if let Ok(out) = Command::new("hostname").output() {
        let name = String::from_utf8_lossy(&out.stdout).trim().to_string();
        if !name.is_empty() && name != "localhost" && !name.contains('.') {
            return name;
        }
    }
    "Mac".into()
}

#[tauri::command]
async fn device_unbind(app: AppHandle, state: State<'_, AppState>) -> Result<(), String> {
    // 尽力删除中继侧设备记录释放额度；失败（设备在线/不存在）不阻塞退出
    let s = state.store.get();
    if !s.device_id.is_empty() && !s.token.is_empty() {
        let url = s.http_base();
        let (token, device_id) = (s.token.clone(), s.device_id.clone());
        if let Err(e) = relay::delete_device(&url, &token, &device_id).await {
            eprintln!("[agentpilot] 删除中继设备失败（忽略）: {e}");
        }
    }
    state.store.update(|cfg| {
        cfg.device_id.clear();
        cfg.device_token.clear();
        cfg.pending_id.clear();
        cfg.pending_token.clear();
    });
    engine::emit_status(&app, &state.store, &state.opencode).await;
    Ok(())
}

// ---------- Agent（嵌入 opencode） ----------

#[tauri::command]
async fn agent_detect(state: State<'_, AppState>) -> Result<serde_json::Value, String> {
    let s = state.store.get();
    let running = state.opencode.lock().await.running();
    Ok(json!({
        "engine": "opencode",
        "model": if s.opencode_model.is_empty() { "opencode默认(未指定)".to_string() } else { s.opencode_model.clone() },
        "variant": if s.opencode_variant.is_empty() { "默认".to_string() } else { s.opencode_variant.clone() },
        "running": running,
    }))
}

#[tauri::command]
async fn agent_model_save(
    model: String,
    variant: String,
    state: State<'_, AppState>,
) -> Result<(), String> {
    state.store.update(|cfg| {
        cfg.opencode_model = model.trim().into();
        cfg.opencode_variant = variant.trim().into();
    });
    Ok(())
}

#[tauri::command]
async fn agent_start(app: AppHandle, state: State<'_, AppState>) -> Result<serde_json::Value, String> {
    let dir = state.store.get().agent_dir;
    let mut oc = state.opencode.lock().await;
    oc.start(&dir).await?;
    drop(oc);
    engine::emit_status(&app, &state.store, &state.opencode).await;
    Ok(json!({"engine": "opencode"}))
}

#[tauri::command]
async fn agent_stop(app: AppHandle, state: State<'_, AppState>) -> Result<(), String> {
    state.opencode.lock().await.stop().await;
    engine::emit_status(&app, &state.store, &state.opencode).await;
    Ok(())
}

// ---------- 状态 ----------

#[tauri::command]
async fn engine_status(state: State<'_, AppState>) -> Result<serde_json::Value, String> {
    let s = state.store.get();
    let running = state.opencode.lock().await.running();
    Ok(json!({
        "paired": s.paired(),
        "pending": !s.pending_token.is_empty(),
        "loggedIn": !s.token.is_empty(),
        "agentRunning": running,
        "agentModel": if s.opencode_model.is_empty() { "opencode".to_string() } else { s.opencode_model.clone() },
        "online": engine::ONLINE.load(std::sync::atomic::Ordering::Relaxed),
    }))
}

// ---------- 窗口 ----------

#[tauri::command]
fn window_prefs_save(collapsed: bool, state: State<'_, AppState>) -> Result<(), String> {
    state.store.update(|cfg| {
        cfg.window_collapsed = collapsed;
    });
    Ok(())
}

// ---------- 启动 ----------

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    tauri::Builder::default()
        .plugin(tauri_plugin_opener::init())
        .setup(|app| {
            let handle = app.handle().clone();
            let path = app_config_path(&handle);
            let store = Arc::new(Store::load(path));
            let opencode = Arc::new(Mutex::new(agent::OpenCodeAgent::new(4097)));
            app.manage(AppState {
                store: Arc::clone(&store),
                opencode: Arc::clone(&opencode),
            });
            // 恢复窗口形态：折叠态小胶囊 / 展开态面板（位置由前端按吸附设置）
            let s0 = store.get();
            if let Some(win) = app.get_webview_window("main") {
                let (w, h) = if s0.window_collapsed { (400.0, 40.0) } else { (420.0, 300.0) };
                let _ = win.set_size(tauri::LogicalSize::new(w, h));
            }
            // 后台引擎（中继桥）
            let app2 = handle.clone();
            let store2 = Arc::clone(&store);
            let opencode2 = Arc::clone(&opencode);
            tauri::async_runtime::spawn(async move {
                engine::run(app2, store2, opencode2).await;
            });
            // Agent 自动启动：应用启动即拉起上次配置的 opencode（无需手动点"启动"）
            let app_a = handle.clone();
            let store_a = Arc::clone(&store);
            let opencode_a = Arc::clone(&opencode);
            tauri::async_runtime::spawn(async move {
                tokio::time::sleep(std::time::Duration::from_millis(800)).await;
                let dir = store_a.get().agent_dir;
                let mut oc = opencode_a.lock().await;
                match oc.start(&dir).await {
                    Ok(()) => eprintln!("[agentpilot] opencode 已自动启动"),
                    Err(e) => eprintln!("[agentpilot] opencode 自动启动失败: {e}"),
                }
                drop(oc);
                engine::emit_status(&app_a, &store_a, &opencode_a).await;
            });
            Ok(())
        })
        .on_window_event(|window, event| {
            // 点击 Dock 图标恢复隐藏的窗口
            if let tauri::WindowEvent::Focused(true) = event {
                if window.is_visible().unwrap_or(true) == false {
                    let _ = window.show();
                }
            }
        })
        .invoke_handler(tauri::generate_handler![
            settings_get,
            settings_save,
            account_login,
            account_register,
            device_register,
            device_unbind,
            agent_detect,
            agent_model_save,
            agent_start,
            agent_stop,
            engine_status,
            window_prefs_save,
        ])
        .build(tauri::generate_context!())
        .expect("error while building tauri application")
        .run(|app_handle, event| {
            // macOS：点击 Dock 图标恢复隐藏的窗口
            if let tauri::RunEvent::Reopen { .. } = event {
                if let Some(win) = app_handle.get_webview_window("main") {
                    let _ = win.show();
                    let _ = win.set_focus();
                }
            }
        });
}