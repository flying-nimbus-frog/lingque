mod agent;
mod engine;
mod relay;
mod store;
mod v2;

use crate::store::{Settings, Store};
use serde_json::json;
use std::sync::Arc;
use tauri::{AppHandle, Manager, State};
use tokio::sync::Mutex;

struct AppState {
    store: Arc<Store>,
    opencode: Arc<Mutex<agent::OpenCodeClient>>,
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

// ---------- 外部 opencode 连接（灵雀不打包、不启动 opencode） ----------

fn mode_name(mode: agent::ApiMode) -> &'static str {
    match mode {
        agent::ApiMode::Legacy => "legacy",
        agent::ApiMode::V2 => "v2",
    }
}

/// 保存外部 opencode 地址/密码，并立即探测一次。
/// 支持旧版 `opencode serve`（v1 协议）与官方 OpenCode 桌面版 2.x（v2 协议，
/// 自动从 `~/.local/state/opencode/service.json` 读取访问密码）。
#[tauri::command]
async fn opencode_connect(
    url: String,
    password: String,
    app: AppHandle,
    state: State<'_, AppState>,
) -> Result<serde_json::Value, String> {
    let url = agent::normalize_url(&url);
    let entered = password.clone();
    let dir = state.store.get().agent_dir;
    let resolved = agent::resolve(&url, &password, &dir).await.ok_or_else(|| {
        format!(
            "连接失败：{url} 无响应或缺少访问密码。OpenCode 桌面版会自动读取本机凭据，请确认它正在运行"
        )
    })?;
    state.store.update(|cfg| {
        cfg.opencode_url = resolved.url.clone();
        // 桌面版自动读取的凭据不落盘；只有用户手填且确实有效的密码才持久化
        cfg.opencode_password = if entered == resolved.password {
            entered
        } else {
            String::new()
        };
    });
    {
        let mut oc = state.opencode.lock().await;
        oc.configure(
            resolved.url.clone(),
            resolved.password.clone(),
            resolved.mode,
        );
        oc.set_running(true);
    }
    engine::emit_status(&app, &state.store, &state.opencode).await;
    Ok(json!({
        "connected": true,
        "url": resolved.url,
        "mode": mode_name(resolved.mode),
    }))
}

/// 自动发现本机正在运行的 opencode（含官方 OpenCode 桌面版），保存并连接。
#[tauri::command]
async fn opencode_discover(
    app: AppHandle,
    state: State<'_, AppState>,
) -> Result<serde_json::Value, String> {
    let s = state.store.get();
    let found = agent::discover(&s.agent_dir, &s.opencode_password)
        .await
        .ok_or_else(|| {
            "未发现本机 opencode 服务：请确认已运行 `opencode serve` 或已打开 OpenCode 桌面版"
                .to_string()
        })?;
    state.store.update(|cfg| cfg.opencode_url = found.url.clone());
    {
        let mut oc = state.opencode.lock().await;
        oc.configure(found.url.clone(), found.password.clone(), found.mode);
        oc.set_running(true);
    }
    lq_log!(
        "[lingque] 自动发现本机 opencode: {} ({:?})",
        found.url,
        found.mode
    );
    engine::emit_status(&app, &state.store, &state.opencode).await;
    Ok(json!({
        "url": found.url,
        "mode": mode_name(found.mode),
        "connected": true,
    }))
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

// ---------- Agent（连接外部 opencode） ----------

#[tauri::command]
async fn agent_detect(state: State<'_, AppState>) -> Result<serde_json::Value, String> {
    let s = state.store.get();
    let running = state.opencode.lock().await.running();
    Ok(json!({
        "engine": "opencode",
        "url": s.opencode_url,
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
    // 「重连」语义：灵雀不启动 opencode，只解析/发现用户自己运行的实例
    let ok = connect_existing(&state.store, &state.opencode).await;
    engine::emit_status(&app, &state.store, &state.opencode).await;
    if ok {
        Ok(json!({"engine": "opencode", "running": true}))
    } else {
        Err("opencode 未连接：请先打开 OpenCode 桌面版，或运行 opencode serve --port 4096".into())
    }
}

#[tauri::command]
async fn agent_stop(app: AppHandle, state: State<'_, AppState>) -> Result<(), String> {
    // 灵雀不拥有外部 opencode 进程：这里只置为「断开」，不 kill 用户的服务
    state.opencode.lock().await.set_running(false);
    engine::emit_status(&app, &state.store, &state.opencode).await;
    Ok(())
}

// ---------- 窗口 ----------

/// 聚焦主窗口（登录 / 配对 / 外部 opencode 连接）。
#[tauri::command]
fn focus_device(app: AppHandle) -> Result<(), String> {
    if let Some(w) = app.get_webview_window("main") {
        let _ = w.show();
        let _ = w.set_focus();
    }
    Ok(())
}

/// 「去订阅」：显示或聚焦独立订阅窗口（只有订阅信息+微信二维码，无账号/设备内容）。
/// 窗口被用户关闭时仅隐藏（见 on_window_event），未支付/半途取消随时可点回来；
/// 若窗口被系统销毁则重建，不报错。
#[tauri::command]
fn open_sub(app: AppHandle) -> Result<(), String> {
    use tauri::{WebviewUrl, WebviewWindowBuilder};
    if let Some(w) = app.get_webview_window("sub") {
        // 统一恢复到正常可见可交互状态（防隐藏/最小化/失焦等残留状态）
        let _ = w.unminimize();
        let _ = w.show();
        let _ = w.set_focus();
        return Ok(());
    }
    WebviewWindowBuilder::new(&app, "sub", WebviewUrl::App("sub.html".into()))
        .title("订阅灵雀")
        .inner_size(380.0, 560.0)
        .min_inner_size(340.0, 480.0)
        .build()
        .map_err(|e| e.to_string())?;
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
    let (running, mode) = {
        let oc = state.opencode.lock().await;
        (oc.running(), mode_name(oc.mode()))
    };
    Ok(json!({
        "paired": s.paired(),
        "pending": !s.pending_token.is_empty(),
        "loggedIn": !s.token.is_empty(),
        "email": s.email.clone(),
        "agentRunning": running,
        "agentModel": if s.opencode_model.is_empty() { "opencode".to_string() } else { s.opencode_model.clone() },
        "agentUrl": s.opencode_url.clone(),
        "agentMode": mode,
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

/// 解析/发现可用连接并写入客户端：
/// 1. 先按已配置地址解析（v2 会自动读取 service.json 凭据）
/// 2. 本机地址连不上时扫描本机 opencode 实例
/// 3. 远端地址只解析，不扫描本机
async fn connect_existing(
    store: &Arc<Store>,
    oc: &Arc<Mutex<agent::OpenCodeClient>>,
) -> bool {
    let s = store.get();
    let mut found = agent::resolve(&s.opencode_url, &s.opencode_password, &s.agent_dir).await;
    if found.is_none()
        && (s.opencode_url.trim().is_empty() || agent::is_loopback(&s.opencode_url))
    {
        found = agent::discover(&s.agent_dir, &s.opencode_password).await;
    }
    match found {
        Some(r) => {
            let mut c = oc.lock().await;
            let changed = r.url != c.base_url()
                || r.password != c.password()
                || r.mode != c.mode();
            if changed {
                lq_log!("[lingque] opencode 已连接: {} ({:?})", r.url, r.mode);
                store.update(|cfg| cfg.opencode_url = r.url.clone());
                c.configure(r.url.clone(), r.password.clone(), r.mode);
            }
            c.set_running(true);
            true
        }
        None => {
            oc.lock().await.set_running(false);
            false
        }
    }
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    tauri::Builder::default()
        .plugin(tauri_plugin_opener::init())
        .setup(|app| {
            let handle = app.handle().clone();
            engine::set_log_app(handle.clone());
            let path = app_config_path(&handle);
            let store = Arc::new(Store::load(path));
            // 只做连接桥：外部 opencode 由用户自行安装/启动，灵雀不打包、不代启
            let s0 = store.get();
            let opencode = Arc::new(Mutex::new(agent::OpenCodeClient::new(
                s0.opencode_url.clone(),
                s0.opencode_password.clone(),
                s0.agent_dir.clone(),
            )));
            app.manage(AppState {
                store: Arc::clone(&store),
                opencode: Arc::clone(&opencode),
            });
            // 主窗口就是灵雀本体（账号 / 配对 / 订阅 / 外部 opencode 连接）
            if let Some(win) = app.get_webview_window("main") {
                let _ = win.show();
                let _ = win.set_focus();
            }
            // 后台引擎（中继桥）：手机端经中继遥控依赖它
            let app2 = handle.clone();
            let store2 = Arc::clone(&store);
            let opencode2 = Arc::clone(&opencode);
            tauri::async_runtime::spawn(async move {
                engine::run(app2, store2, opencode2).await;
            });
            // 后台探测外部 opencode 在线状态（用户可能在灵雀之外启停它）
            let app_h = handle.clone();
            let store_h = Arc::clone(&store);
            let opencode_h = Arc::clone(&opencode);
            tauri::async_runtime::spawn(async move {
                // 启动先解析一次（桌面版会从 service.json 自动取凭据）
                let mut ok = connect_existing(&store_h, &opencode_h).await;
                let mut last: Option<bool> = Some(ok);
                engine::emit_status(&app_h, &store_h, &opencode_h).await;
                let mut misses = 0u32;
                let mut tick = 0u32;
                loop {
                    tokio::time::sleep(std::time::Duration::from_secs(3)).await;
                    tick = tick.wrapping_add(1);
                    let s = store_h.get();
                    let healthy = agent::health(&s.opencode_url, &s.opencode_password).await;
                    if healthy {
                        misses = 0;
                        ok = true;
                    } else {
                        misses = misses.saturating_add(1);
                    }
                    // 每 ~30 秒复核一次（凭据可能随 OpenCode 重启变化）；
                    // 连续 15 秒连不上也重新扫描本机。
                    if tick % 10 == 0 || (!healthy && misses >= 5) {
                        ok = connect_existing(&store_h, &opencode_h).await;
                        misses = 0;
                    }
                    opencode_h.lock().await.set_running(ok);
                    if last != Some(ok) {
                        last = Some(ok);
                        engine::emit_status(&app_h, &store_h, &opencode_h).await;
                    }
                }
            });
            Ok(())
        })
        .on_window_event(|window, event| {
            // 订阅窗关闭时仅隐藏（不退出/不销毁）：未支付关掉随时可点「去订阅」回来，不丢状态
            if let tauri::WindowEvent::CloseRequested { api, .. } = event {
                if window.label() == "sub" {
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
            opencode_connect,
            opencode_discover,
            agent_detect,
            agent_model_save,
            agent_start,
            agent_stop,
            agent_req,
            focus_device,
            open_sub,
            engine_status,
            window_prefs_save,
        ])
        .build(tauri::generate_context!())
        .expect("error while building tauri application")
        .run(|app_handle, event| {
            // macOS：点击 Dock 图标恢复灵雀主窗口
            if let tauri::RunEvent::Reopen { .. } = event {
                if let Some(w) = app_handle.get_webview_window("main") {
                    let _ = w.show();
                    let _ = w.set_focus();
                }
            }
        });
}