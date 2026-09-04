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

/// 注入到 opencode 官方 WebView 的灵雀状态条脚本（origin=127.0.0.1:4097）
const DIALOG_INJECT: &str = include_str!("dialog_inject.js");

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
        // 换账号登录：清除旧账号的设备绑定，避免残留设备连错账号；
        // 同一账号重新登录则保留设备，无需重新配对。
        if !cfg.email.is_empty() && cfg.email != email {
            cfg.device_id.clear();
            cfg.device_token.clear();
            cfg.pending_id.clear();
            cfg.pending_token.clear();
        }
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
    lq_log!(
        "[lingque] 待配对设备已创建，配对码 {:.6}（{:.6} 秒有效）",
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
async fn account_logout(app: AppHandle, state: State<'_, AppState>) -> Result<(), String> {
    // 清账号登录态（token/email），保留设备绑定：
    // 同一账号重新登录后无需重新配对；真正清除设备用「解绑设备」。
    state.store.update(|cfg| {
        cfg.token.clear();
        cfg.email.clear();
    });
    // 断开与中继的设备通道：退出登录后手机端该设备立即离线、不能发指令；
    // 不删中继设备记录，重登录后 engine 恢复在线。
    engine::kick_ws();
    engine::emit_status(&app, &state.store, &state.opencode).await;
    Ok(())
}

// ---------- 订阅 ----------

#[tauri::command]
async fn subscription_status(state: State<'_, AppState>) -> Result<serde_json::Value, String> {
    let s = state.store.get();
    if s.token.is_empty() {
        return Err("请先登录".into());
    }
    relay::subscription(&s.http_base(), &s.token).await
}

#[tauri::command]
async fn subscription_order(state: State<'_, AppState>) -> Result<serde_json::Value, String> {
    let s = state.store.get();
    if s.token.is_empty() {
        return Err("请先登录".into());
    }
    let r = relay::sub_order(&s.http_base(), &s.token).await?;
    lq_log!("[lingque] 订阅订单已创建: {}（¥{}）", r.order_id, r.fee);
    Ok(json!({
        "orderId": r.order_id,
        "fee": r.fee,
        "urlQrcode": r.url_qrcode,
    }))
}

#[tauri::command]
async fn subscription_poll(order_id: String, state: State<'_, AppState>) -> Result<String, String> {
    let s = state.store.get();
    if s.token.is_empty() {
        return Err("请先登录".into());
    }
    relay::sub_order_status(&s.http_base(), &s.token, &order_id).await
}

// ---------- API Key 管理（读写 opencode 的 auth.json，避免用户手改文件） ----------

fn opencode_auth_path() -> std::path::PathBuf {
    let home = std::env::var("HOME").unwrap_or_default();
    std::path::PathBuf::from(home).join(".local/share/opencode/auth.json")
}

/// 读取 opencode auth.json 中的 provider 列表（含脱敏用完整 key）。
#[tauri::command]
async fn config_get() -> Result<serde_json::Value, String> {
    let p = opencode_auth_path();
    let mut providers: Vec<serde_json::Value> = Vec::new();
    if let Ok(text) = std::fs::read_to_string(&p) {
        if let Ok(v) = serde_json::from_str::<serde_json::Value>(&text) {
            if let Some(obj) = v.as_object() {
                for (name, val) in obj {
                    let typ = val.get("type").and_then(|t| t.as_str()).unwrap_or("api").to_string();
                    let key = val.get("key").and_then(|k| k.as_str()).unwrap_or("").to_string();
                    providers.push(json!({"name": name, "type": typ, "key": key}));
                }
            }
        }
    }
    providers.sort_by(|a, b| a["name"].as_str().cmp(&b["name"].as_str()));
    Ok(json!({"path": p.display().to_string(), "providers": providers}))
}

/// 更新/新增 provider 的 API key；key 为空则删除该 provider。
#[tauri::command]
async fn config_set(provider: String, key: String, oc_type: Option<String>) -> Result<(), String> {
    let p = opencode_auth_path();
    let mut v: serde_json::Value = if p.exists() {
        let text = std::fs::read_to_string(&p).map_err(|e| e.to_string())?;
        serde_json::from_str(&text).unwrap_or_else(|_| json!({}))
    } else {
        json!({})
    };
    if let Some(o) = v.as_object_mut() {
        if key.trim().is_empty() {
            o.remove(&provider);
        } else {
            let t = oc_type.unwrap_or_else(|| "api".into());
            o.insert(
                provider.clone(),
                json!({"type": t, "key": key.trim()}),
            );
        }
    }
    if let Some(dir) = p.parent() {
        std::fs::create_dir_all(dir).map_err(|e| e.to_string())?;
    }
    std::fs::write(&p, serde_json::to_string_pretty(&v).map_err(|e| e.to_string())?)
        .map_err(|e| e.to_string())?;
    Ok(())
}

#[tauri::command]
async fn device_unbind(app: AppHandle, state: State<'_, AppState>) -> Result<(), String> {
    // 尽力删除中继侧设备记录释放额度；失败（设备在线/不存在）不阻塞退出
    let s = state.store.get();
    if !s.device_id.is_empty() && !s.token.is_empty() {
        let url = s.http_base();
        let (token, device_id) = (s.token.clone(), s.device_id.clone());
        if let Err(e) = relay::delete_device(&url, &token, &device_id).await {
            lq_log!("[lingque] 删除中继设备失败（忽略）: {e}");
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

// ---------- 本地对话（桌面端直接与嵌入的 opencode 交互，不走中继） ----------

/// 创建（或聚焦）承载官方 opencode Web UI 的主窗口，并注入灵雀顶部状态条。
fn create_dialog_window(app: &AppHandle) -> Result<(), String> {
    use tauri::{WebviewUrl, WebviewWindowBuilder};
    if let Some(w) = app.get_webview_window("dialog") {
        let _ = w.show();
        let _ = w.set_focus();
        return Ok(());
    }
    let url: tauri::Url = "http://127.0.0.1:4097/"
        .parse()
        .map_err(|e| format!("URL 解析失败: {e}"))?;
    WebviewWindowBuilder::new(app, "dialog", WebviewUrl::External(url))
        .title("灵雀 Lingque")
        .inner_size(980.0, 720.0)
        .min_inner_size(720.0, 520.0)
        .initialization_script(DIALOG_INJECT)
        .build()
        .map_err(|e| e.to_string())?;
    Ok(())
}

/// 打开（或聚焦）对话主窗口。
#[tauri::command]
fn open_dialog(app: AppHandle) -> Result<(), String> {
    create_dialog_window(&app)
}

/// 聚焦设备管理小窗口（登录 / 配对 / 解绑）。
#[tauri::command]
fn focus_device(app: AppHandle) -> Result<(), String> {
    if let Some(w) = app.get_webview_window("main") {
        let _ = w.show();
        let _ = w.set_focus();
    }
    Ok(())
}

/// 通用本地指令：把会话/消息/prompt/权限/目录/模型等请求直接发往本地 opencode。
/// 与手机端经中继 `cmd` 的路径共用 `local_request` 分派，行为一致。
#[tauri::command]
async fn agent_req(
    method: String,
    path: String,
    body: Option<serde_json::Value>,
    state: State<'_, AppState>,
) -> Result<serde_json::Value, String> {
    engine::local_request(&state.opencode, &state.store, &method, &path, body).await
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
        "email": s.email.clone(),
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
            engine::set_log_app(handle.clone());
            let path = app_config_path(&handle);
            let store = Arc::new(Store::load(path));
            let mut opencode = agent::OpenCodeAgent::new(4097);
            // 绑定随 app 分发的 opencode 可执行（开箱即用）；打包后位于资源目录 resources/opencode/
            if let Ok(res_dir) = handle.path().resource_dir() {
                for rel in [
                    "resources/opencode/opencode.exe",
                    "opencode/opencode.exe",
                    "opencode.exe",
                ] {
                    let p = res_dir.join(rel);
                    if std::path::Path::new(&p).exists() {
                        opencode.set_bundled_bin(p);
                        break;
                    }
                }
            }
            let opencode = Arc::new(Mutex::new(opencode));
            app.manage(AppState {
                store: Arc::clone(&store),
                opencode: Arc::clone(&opencode),
            });
            // 恢复窗口形态：折叠态小胶囊 / 展开态面板（位置由前端按吸附设置）
            let s0 = store.get();
            if let Some(win) = app.get_webview_window("main") {
                let (w, h) = if s0.window_collapsed { (400.0, 40.0) } else { (420.0, 560.0) };
                let _ = win.set_size(tauri::LogicalSize::new(w, h));
                // 设备管理小窗口初始隐藏；主界面是 opencode 对话窗口
                let _ = win.hide();
            }
            // 后台引擎（中继桥）：手机端经中继遥控依赖它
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
                let started = match oc.start(&dir).await {
                    Ok(()) => {
                        lq_log!("[lingque] opencode 已自动启动");
                        true
                    }
                    Err(e) => {
                        lq_log!("[lingque] opencode 自动启动失败: {e}");
                        false
                    }
                };
                drop(oc);
                // opencode 就绪后再打开主界面（官方 UI + 灵雀状态条）
                if started {
                    let _ = create_dialog_window(&app_a);
                }
                engine::emit_status(&app_a, &store_a, &opencode_a).await;
            });
            Ok(())
        })
        .on_window_event(|window, event| {
            // 设备小窗口被关闭时仅隐藏（不退出），保持主界面 dialog 不受影响
            if let tauri::WindowEvent::CloseRequested { api, .. } = event {
                if window.label() == "main" {
                    api.prevent_close();
                    let _ = window.hide();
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
            account_logout,
            subscription_status,
            subscription_order,
            subscription_poll,
            config_get,
            config_set,
            agent_detect,
            agent_model_save,
            agent_start,
            agent_stop,
            agent_req,
            open_dialog,
            focus_device,
            engine_status,
            window_prefs_save,
        ])
        .build(tauri::generate_context!())
        .expect("error while building tauri application")
        .run(|app_handle, event| {
            // macOS：点击 Dock 图标恢复主界面（opencode 对话窗口）
            if let tauri::RunEvent::Reopen { .. } = event {
                let _ = create_dialog_window(app_handle);
            }
        });
}