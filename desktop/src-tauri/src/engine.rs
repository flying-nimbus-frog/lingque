use crate::agent::OpenCodeClient;
use crate::relay;
use crate::store::Store;
use futures_util::{SinkExt, StreamExt};
use serde_json::{json, Value};
use std::future::Future;
use std::sync::atomic::Ordering;
use std::sync::Arc;
use tauri::{AppHandle, Emitter};
use tokio::net::TcpStream;
use tokio::sync::{mpsc, Mutex};
use tokio_tungstenite::tungstenite::Message as WsMessage;
use tokio_tungstenite::{MaybeTlsStream, WebSocketStream};

/// 最近收到的待审批权限事件缓存（手机端错过提醒后可通过 /agent/permissions 补授权）
static PENDING_PERMS: std::sync::Mutex<Vec<Value>> = std::sync::Mutex::new(Vec::new());
/// 与中继连接的真实状态（唯一真源：UI 的「设备 · 在线/离线」只读它）
pub static ONLINE: std::sync::atomic::AtomicBool =
    std::sync::atomic::AtomicBool::new(false);
/// 账号退出登录时唤醒 engine 断开设备通道。
/// 用 notify_waiters（不带 permit）：仅在有人等待时生效，无等待者时通知直接丢失，
/// 不会误伤后续连接。
pub static KICK: tokio::sync::Notify = tokio::sync::Notify::const_new();

pub fn kick_ws() {
    KICK.notify_waiters();
}
/// 已完成自动命名的会话（避免反复 PATCH）
static TITLED: std::sync::LazyLock<std::sync::Mutex<std::collections::HashSet<String>>> =
    std::sync::LazyLock::new(|| std::sync::Mutex::new(std::collections::HashSet::new()));
/// 全局 AppHandle：日志双通道（终端 stderr + UI「运行日志」）
static LOG_APP: std::sync::OnceLock<AppHandle> = std::sync::OnceLock::new();

pub fn set_log_app(app: AppHandle) {
    let _ = LOG_APP.set(app);
}

/// 一条日志：写入终端 stderr，同通道推送到前端「运行日志」
pub fn log_line(msg: impl Into<String>) {
    let msg = msg.into();
    eprintln!("{msg}");
    if let Some(app) = LOG_APP.get() {
        let _ = app.emit("log", msg);
    }
}

/// 日志宏：格式串兼容原 `eprintln!`，同时转发到 UI 日志页签
#[macro_export]
macro_rules! lq_log {
    ($($arg:tt)*) => {{
        $crate::engine::log_line(format!($($arg)*));
    }};
}

/// 从用户首条消息提取会话标题（首行前 16 字）
fn auto_title(text: &str) -> String {
    let line = text.trim().lines().next().unwrap_or("").trim();
    let n = line.chars().count();
    let mut title: String = line.chars().take(16).collect();
    if n > 16 {
        title.push('…');
    }
    if title.trim().is_empty() {
        title = "手机新会话".into();
    }
    title
}

/// 首次消息到达时，把默认标题（手机新会话等）替换为消息摘要
async fn maybe_auto_title(
    opencode: &Arc<Mutex<OpenCodeClient>>,
    sid: &str,
    text: &str,
    forced_model: String,
    forced_variant: String,
) {
    if sid.is_empty() || text.trim().is_empty() {
        return;
    }
    {
        let mut titled = TITLED.lock().unwrap();
        if titled.contains(sid) {
            return;
        }
        titled.insert(sid.to_string());
    }
    // 查当前标题是否为默认值
    let Ok(list) = opencode_request(opencode, "GET", "/session", None, forced_model.clone(), forced_variant.clone()).await else {
        return;
    };
    let is_default = list
        .as_array()
        .map(|arr| {
            arr.iter().any(|s| {
                s.get("id").and_then(|i| i.as_str()) == Some(sid)
                    && {
                        let t = s.get("title").and_then(|t| t.as_str()).unwrap_or("");
                        t.is_empty() || t == "手机新会话" || t == "未命名会话"
                    }
            })
        })
        .unwrap_or(false);
    if is_default {
        let title = auto_title(text);
        let path = format!("/session/{sid}");
        let _ = opencode_request(
            opencode,
            "PATCH",
            &path,
            Some(json!({"title": title})),
            forced_model,
            forced_variant,
        )
        .await;
    }
}

type WsStream = WebSocketStream<MaybeTlsStream<TcpStream>>;
type WsSink = futures_util::stream::SplitSink<WsStream, WsMessage>;

fn now_secs() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

pub async fn run(app: AppHandle, store: Arc<Store>, opencode: Arc<Mutex<OpenCodeClient>>) {
    // opencode SSE 事件 → 中继
    let (agent_tx, mut agent_rx) = mpsc::unbounded_channel::<Value>();
    let opencode_sse = Arc::clone(&opencode);
    let _sse_fwd = tokio::spawn(async move {
        loop {
            let (url, password, dir, mode) = {
                let a = opencode_sse.lock().await;
                (
                    a.base_url(),
                    a.password().to_string(),
                    a.dir().to_string(),
                    a.mode(),
                )
            };
            OpenCodeClient::stream_events(url, password, dir, mode, agent_tx.clone()).await;
            tokio::time::sleep(std::time::Duration::from_secs(2)).await;
        }
    });
    let mut last_pair_poll = 0u64;
    let mut ws_sink: Option<WsSink> = None;
    let mut ws_reader: Option<mpsc::Receiver<Value>> = None;
    let mut ping_interval: Option<tokio::time::Interval> = None;
    loop {
        let s = store.get();
        let base = s.http_base();

        // ---------- 配对阶段 ----------
        if !s.paired() && !s.pending_token.is_empty() && !s.pending_id.is_empty() {
            if now_secs().saturating_sub(last_pair_poll) >= 3 {
                last_pair_poll = now_secs();
                match relay::pair_status(&base, &s.pending_id, &s.pending_token).await {
                    Ok(ps) if ps.status == "active" => {
                        if let Some(dt) = ps.device_token {
                            lq_log!("[engine] 配对成功，设备已激活");
                            store.update(|cfg| {
                                cfg.device_token = dt;
                                cfg.pending_id.clear();
                                cfg.pending_token.clear();
                            });
                        }
                    }
                    Ok(_) => {}
                    Err(e) => {
                        if e.contains("过期") {
                            lq_log!("[engine] 配对码已过期: {e}，请重新注册设备");
                            store.update(|cfg| {
                                cfg.pending_id.clear();
                                cfg.pending_token.clear();
                            });
                        }
                    }
                }
            }
            emit_status(&app, &store, &opencode).await;
            tokio::time::sleep(std::time::Duration::from_secs(1)).await;
            continue;
        }

        // ---------- 设备在线阶段 ----------
        // 未登录时不连中继（配对状态保留，重新登录后自动恢复在线）
        if s.paired() && !s.token.is_empty() {
            // 断线时丢弃积压事件，防止内存膨胀
            if ws_sink.is_none() {
                while agent_rx.try_recv().is_ok() {}
                let url = format!("{}/ws/device?token={}", s.ws_base(), s.device_token);
                lq_log!("[engine] 尝试连接中继: {}", &url[..60.min(url.len())]);
                match tokio_tungstenite::connect_async(&url).await {
                    Ok((sock, _)) => {
                        lq_log!("[engine] WS 已建立");
                        let (sink, stream) = sock.split();
                        ws_sink = Some(sink);
                        // 读循环：中继 → 通道（忽略 Ping/Pong 等协议帧，仅 Text 转发）
                        let (tx_read, rx_read) = mpsc::channel::<Value>(64);
                        tokio::spawn(async move {
                            let mut stream = stream;
                            loop {
                                match stream.next().await {
                                    Some(Ok(WsMessage::Text(t))) => {
                                        if let Ok(v) = serde_json::from_str::<Value>(&t) {
                                            if tx_read.send(v).await.is_err() {
                                                break;
                                            }
                                        }
                                    }
                                    Some(Ok(_)) => {} // 协议帧（Ping/Pong/Binary），忽略
                                    _ => break,      // 关闭或错误
                                }
                            }
                        });
                        ws_reader = Some(rx_read);
                        ping_interval = Some(tokio::time::interval(std::time::Duration::from_secs(25)));
                        lq_log!("[engine] 🟢 已连接中继");
                        ONLINE.store(true, Ordering::Relaxed);
                        emit_status(&app, &store, &opencode).await;
                    }
                    Err(e) => {
                        lq_log!("[engine] WS 连接失败: {e}");
                        lq_log!("[engine] 🔴 中继连接失败: {e}");
                        ONLINE.store(false, Ordering::Relaxed);
                        emit_status(&app, &store, &opencode).await;
                        tokio::time::sleep(std::time::Duration::from_secs(5)).await;
                        continue;
                    }
                }
            }

            let mut disconnected = false;
            if let Some(sink) = ws_sink.as_mut() {
                let recv_relay: std::pin::Pin<Box<dyn Future<Output = Option<Value>> + Send>> =
                    match ws_reader.as_mut() {
                        Some(rx) => Box::pin(rx.recv()),
                        None => Box::pin(std::future::ready(None)),
                    };
                let recv_agent: std::pin::Pin<Box<dyn Future<Output = Option<Value>> + Send>> =
                    Box::pin(agent_rx.recv());
                                let ping_fut: std::pin::Pin<Box<dyn Future<Output = bool> + Send>> =
                    match ping_interval.as_mut() {
                        Some(iv) => Box::pin(async move {
                            iv.tick().await;
                            true
                        }),
                        None => Box::pin(std::future::pending()),
                    };
                let kick_fut: std::pin::Pin<Box<dyn Future<Output = ()> + Send>> =
                    Box::pin(KICK.notified());
                tokio::select! {
                    msg = recv_relay => {
                        match msg {
                            Some(v) => {
                                if store.get().token.is_empty() {
                                    // 账号已退出登录：不再处理手机端指令，直接断开
                                    disconnected = true;
                                } else {
                                    handle_relay_msg(sink, &v, &opencode, &store).await;
                                }
                            }
                            None => disconnected = true,
                        }
                    }
                    ev = recv_agent => {
                        if let Some(ev) = ev {
                            // 桌面端活动页实时显示
                            let _ = app.emit("agent-event", &ev);
                            // 缓存待审批权限：手机端错过提醒后可通过 /agent/permissions 补授权
                            let et = ev.get("type").and_then(|t| t.as_str()).unwrap_or("");
                            if et == "permission.asked" || et == "question.asked" {
                                let sid = ev.pointer("/properties/sessionID").cloned().unwrap_or(Value::Null);
                                let pid = ev.pointer("/properties/id").cloned().unwrap_or(Value::Null);
                                let mut perms = PENDING_PERMS.lock().unwrap();
                                perms.retain(|p| {
                                    p.get("type").and_then(|t| t.as_str()) != Some(et)
                                        || p.pointer("/properties/sessionID").cloned().unwrap_or(Value::Null) != sid
                                        || p.pointer("/properties/id").cloned().unwrap_or(Value::Null) != pid
                                });
                                perms.push(ev.clone());
                                if perms.len() > 20 {
                                    perms.remove(0);
                                }
                            } else if et == "permission.replied" || et == "question.replied" {
                                // 缓存里是 *.asked 事件，replied 事件 id 与对应 asked 相同，按 id 移除
                                let pid = ev.pointer("/properties/id").cloned().unwrap_or(Value::Null);
                                let mut perms = PENDING_PERMS.lock().unwrap();
                                perms.retain(|p| {
                                    p.pointer("/properties/id").cloned().unwrap_or(Value::Null) != pid
                                });
                            }
                            // 注：session.idle / session.error 不再清除权限缓存——
                            // 手机端错过提醒后可通过 /agent/permissions 补授权（未答复前一直保留，
                            // 上限 10 条；答复后 above 按 permission.replied 清除）。
                            // 按协议包装后转发（中继只认 {"type":"event","event":<原始事件>}）
                            let wrapped = json!({"type": "event", "event": ev});
                            let _ = sink.send(WsMessage::Text(serde_json::to_string(&wrapped).unwrap())).await;
                        }
                    }
                    _ = ping_fut => {
                        let _ = sink.send(WsMessage::Text(r#"{"type":"ping"}"#.into())).await;
                    }
                    _ = kick_fut => {
                        // 账号退出登录（kick_ws）：断开设备通道，循环重判后不再重连
                        disconnected = true;
                    }
                }
            }

            if disconnected {
                lq_log!("[engine] 🔌 中继连接断开，重连中…");
                ws_sink = None;
                ws_reader = None;
                ping_interval = None;
                ONLINE.store(false, Ordering::Relaxed);
                emit_status(&app, &store, &opencode).await;
            }
            // 无睡眠：select! 本身会挂起等待事件，保证流式事件零节流
            continue;
        }

        // ---------- 未登录/未注册 ----------
        // 连接清理：解绑后放开旧连接，避免状态残留
        if ws_sink.is_some() {
            ws_sink = None;
            ws_reader = None;
            ping_interval = None;
            ONLINE.store(false, Ordering::Relaxed);
            emit_status(&app, &store, &opencode).await;
        }
        tokio::time::sleep(std::time::Duration::from_secs(3)).await;
    }
}

async fn handle_relay_msg(
    sink: &mut WsSink,
    msg: &Value,
    opencode: &Arc<Mutex<OpenCodeClient>>,
    store: &Arc<Store>,
) {
    let t = msg.get("type").and_then(|v| v.as_str()).unwrap_or("");
    match t {
        "ping" => {
            let _ = sink
                .send(WsMessage::Text(r#"{"type":"pong"}"#.into()))
                .await;
        }
        "cmd" => {
            let id = msg.get("id").cloned().unwrap_or(Value::Null);
            let inner = msg.get("cmd").cloned().unwrap_or(Value::Null);
            let method = inner
                .get("method")
                .and_then(|m| m.as_str())
                .unwrap_or("GET")
                .to_string();
            let path = inner
                .get("path")
                .and_then(|p| p.as_str())
                .unwrap_or("/")
                .to_string();
            let body = inner.get("body").cloned();
            let path_clean = path.split('?').next().unwrap_or(&path).to_string();
            lq_log!("[engine] 📨 收到指令 {method} {path_clean}");

            let opencode_c = Arc::clone(opencode);
            let store_c = Arc::clone(store);
            let id_task = id.clone();
            let method_task = method.clone();
            let path_full = path.clone();
            let start = std::time::Instant::now();
            let reply = tokio::spawn(async move {
                let id = id_task;
                // 桌面端自定义指令（目录浏览/工作目录切换/引擎状态/权限缓存），不转发给 opencode
                let data = local_request(&opencode_c, &store_c, &method_task, &path_full, body).await;
                let mut out = json!({"type": "cmd.result", "id": id});
                match data {
                    Ok(d) => {
                        out["ok"] = Value::Bool(true);
                        out["data"] = d;
                    }
                    Err(e) => {
                        out["ok"] = Value::Bool(false);
                        out["error"] = Value::String(e);
                    }
                }
                out
            })
            .await
            .unwrap_or(json!({"type": "cmd.result", "id": id, "ok": false, "error": "内部错误"}));
            let elapsed = start.elapsed().as_millis();
            let ok = reply.get("ok").and_then(|o| o.as_bool()).unwrap_or(false);
            let err = reply
                .get("error")
                .and_then(|e| e.as_str())
                .unwrap_or("");
            // 权限/问题答复指令（成功，或已被等价的未处理 404/409）之后：
            // 清理待审批/待回答缓存，避免卡片过期后又被 /agent/* 补回来。
            if ok || is_prompt_gone(&err) {
                if let Some((sid, pid)) = parse_prunable_prompt_path(&path_clean) {
                    prune_pending_perm(&sid, &pid);
                }
            }
            if ok {
                lq_log!("[engine] ✅ 指令完成 {method} {path_clean} ({elapsed}ms)");
            } else {
                lq_log!("[engine] ❌ 指令失败 {method} {path_clean}: {err}");
            }
            lq_log!("[engine] cmd {method} {path_clean} -> ok={ok} ({elapsed}ms) {err}");
            let _ = sink
                .send(WsMessage::Text(serde_json::to_string(&reply).unwrap()))
                .await;
        }
        _ => {}
    }
}

/// 解析会结束待确认项的指令路径：
/// - `/session/{sid}/permissions/{pid}`（权限答复）
/// - `/session/{sid}/questions/{fid}`（取消问题）与 `.../{fid}/answer`（提交问题）
fn parse_prunable_prompt_path(path: &str) -> Option<(String, String)> {
    let p = path.split('?').next().unwrap_or(path);
    let parts: Vec<&str> = p.split('/').filter(|s| !s.is_empty()).collect();
    match parts.as_slice() {
        ["session", sid, "permissions", pid] => {
            Some((sid.to_string(), pid.to_string()))
        }
        ["session", sid, "questions", fid] => {
            Some((sid.to_string(), fid.to_string()))
        }
        ["session", sid, "questions", fid, "answer"] => {
            Some((sid.to_string(), fid.to_string()))
        }
        _ => None,
    }
}

/// 目标已不存在的错误：同样视为该项已被处理，应清理缓存。
fn is_prompt_gone(err: &str) -> bool {
    let e = err.to_lowercase();
    e.contains("not found")
        || e.contains("already settled")
        || e.contains("formnotfound")
        || e.contains("formalreadysettled")
        || e.contains("404")
        || e.contains("409")
}

/// 从待审批缓存移除指定权限（权限已被答复，或 opencode 已不认它（404 同样视为已处理））
fn prune_pending_perm(sid: &str, pid: &str) {
    let mut perms = PENDING_PERMS.lock().unwrap();
    perms.retain(|p| {
        p.pointer("/properties/sessionID").cloned().unwrap_or(Value::Null)
            != Value::String(sid.to_string())
            || p.pointer("/properties/id").cloned().unwrap_or(Value::Null)
                != Value::String(pid.to_string())
    });
}

pub async fn emit_status(
    app: &AppHandle,
    store: &Store,
    opencode: &Mutex<OpenCodeClient>,
) {
    let s = store.get();
    let oc = opencode.lock().await;
    let oc_running = oc.running();
    let mode = match oc.mode() {
        crate::agent::ApiMode::Legacy => "legacy",
        crate::agent::ApiMode::V2 => "v2",
    };
    drop(oc);
    let _ = app.emit(
        "engine-status",
        json!({
            "loggedIn": !s.token.is_empty(),
            "paired": s.paired(),
            "pending": !s.pending_token.is_empty(),
            "online": ONLINE.load(std::sync::atomic::Ordering::Relaxed),
            "agentRunning": oc_running,
            "agentModel": "opencode",
            "agentUrl": s.opencode_url,
            "agentMode": mode,
        }),
    );
}

/// 本地指令路由：会话/消息/权限/prompt 转发给 opencode；/dir /file /agent/* 等由桌面端直接处理。
/// 手机端（经中继 cmd）与桌面端（本地直接对话）共用同一入口，保证行为一致。
///
/// 注意：`path` 必须是包含 query 的完整路径（/dir、/file、/search 依赖 query 参数）。
pub async fn local_request(
    opencode: &Arc<Mutex<OpenCodeClient>>,
    store: &Arc<Store>,
    method: &str,
    path: &str,
    body: Option<Value>,
) -> Result<Value, String> {
    let path_clean = path.split('?').next().unwrap_or(path).to_string();
    // 桌面端自定义指令（目录浏览/工作目录切换/引擎状态/权限缓存），不转发给 opencode
    if path_clean.starts_with("/dir")
        || path_clean.starts_with("/file")
        || path_clean.starts_with("/search")
        || path_clean.starts_with("/agent/")
    {
        return custom_command(opencode, method, path, body, store).await;
    }
    // 手机端消息带附件：先从 Relay 下载到本机，再把本机路径注入 prompt 文本
    let mut body = body;
    if method.eq_ignore_ascii_case("POST") && path_clean.ends_with("/prompt_async") {
        let sid = path_clean
            .trim_start_matches("/session/")
            .trim_end_matches("/prompt_async");
        let title_text = prompt_title_text(&body);
        if let Some(b) = body.as_mut() {
            hydrate_attachments(store, b).await?;
        }
        let s = store.get();
        if !title_text.trim().is_empty() {
            maybe_auto_title(opencode, sid, &title_text, s.opencode_model.clone(), s.opencode_variant.clone()).await;
        }
    }
    let s = store.get();
    opencode_request(
        opencode,
        method,
        &path_clean,
        body,
        s.opencode_model.clone(),
        s.opencode_variant.clone(),
    )
    .await
}

fn attachments_dir() -> std::path::PathBuf {
    std::path::PathBuf::from(home_dir())
        .join(".lingque")
        .join("attachments")
}

fn safe_file_name(raw: &str) -> String {
    let base = raw.rsplit(['/', '\\']).next().unwrap_or(raw);
    let cleaned: String = base
        .chars()
        .filter(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '_' | '-' | ' '))
        .take(80)
        .collect();
    let trimmed = cleaned.trim().trim_start_matches('.');
    if trimmed.is_empty() {
        "attachment".into()
    } else {
        trimmed.to_string()
    }
}

fn prompt_title_text(body: &Option<Value>) -> String {
    body.as_ref()
        .and_then(|b| b.get("parts"))
        .and_then(|p| p.as_array())
        .map(|arr| {
            let texts: Vec<String> = arr
                .iter()
                .filter(|p| p.get("type").and_then(|t| t.as_str()) == Some("text"))
                .filter_map(|p| p.get("text").and_then(|t| t.as_str()))
                .map(|t| t.trim().to_string())
                .filter(|t| !t.is_empty())
                .collect();
            if !texts.is_empty() {
                return texts.join(" ");
            }
            arr.iter()
                .find_map(|p| {
                    let a = p.get("attachment").unwrap_or(p);
                    if p.get("type").and_then(|t| t.as_str()) != Some("text") {
                        a.get("name").and_then(|n| n.as_str()).map(|s| s.to_string())
                    } else {
                        None
                    }
                })
                .unwrap_or_default()
        })
        .unwrap_or_default()
}

/// 把 body.parts 里的 attachment part 从 Relay 下载到本机，替换为文本路径引用。
async fn hydrate_attachments(store: &Arc<Store>, body: &mut Value) -> Result<(), String> {
    let Some(parts) = body.get("parts").and_then(|p| p.as_array()).cloned() else {
        return Ok(());
    };
    let mut kept: Vec<Value> = Vec::new();
    let mut refs: Vec<Value> = Vec::new();
    let mut any = false;
    for part in parts {
        let ptype = part.get("type").and_then(|t| t.as_str()).unwrap_or("");
        if !matches!(ptype, "attachment" | "file" | "image") {
            kept.push(part);
            continue;
        }
        any = true;
        let att = part.get("attachment").unwrap_or(&part);
        let id = att
            .get("id")
            .and_then(|v| v.as_str())
            .or_else(|| part.get("id").and_then(|v| v.as_str()))
            .unwrap_or("");
        let raw_name = att
            .get("name")
            .and_then(|v| v.as_str())
            .or_else(|| att.get("filename").and_then(|v| v.as_str()))
            .unwrap_or("attachment");
        let name = safe_file_name(raw_name);
        let mime = att
            .get("mime")
            .and_then(|v| v.as_str())
            .unwrap_or("application/octet-stream");
        if let Some(existing) = att.get("path").and_then(|v| v.as_str()) {
            if !existing.is_empty() && std::path::Path::new(existing).is_file() {
                refs.push(json!({
                    "type": "text",
                    "text": format!("[附件: {name} ({mime})]\n本机路径: {existing}\n"),
                }));
                continue;
            }
        }
        if !id.starts_with("att_") {
            return Err(format!("附件缺少有效 id: {name}"));
        }
        let s = store.get();
        if s.token.is_empty() {
            return Err("未登录，无法下载附件".into());
        }
        let url = format!("{}/api/attachments/{}", s.http_base(), id);
        let client = reqwest::Client::builder()
            .timeout(std::time::Duration::from_secs(60))
            .build()
            .map_err(|e| format!("下载附件失败: {e}"))?;
        let res = client
            .get(&url)
            .bearer_auth(&s.token)
            .send()
            .await
            .map_err(|e| format!("下载附件失败: {e}"))?;
        if !res.status().is_success() {
            return Err(format!("下载附件失败 HTTP {}", res.status().as_u16()));
        }
        let bytes = res
            .bytes()
            .await
            .map_err(|e| format!("读取附件失败: {e}"))?;
        let dir = attachments_dir();
        std::fs::create_dir_all(&dir).map_err(|e| format!("创建附件目录失败: {e}"))?;
        let file_path = dir.join(format!("{}_{}", &id[..id.len().min(24)], name));
        std::fs::write(&file_path, &bytes).map_err(|e| format!("保存附件失败: {e}"))?;
        let path_str = file_path.to_string_lossy().to_string();
        refs.push(json!({
            "type": "text",
            "text": format!(
                "[附件: {name} ({mime}, {} bytes)]\n本机路径: {path_str}\n",
                bytes.len()
            ),
        }));
    }
    if any {
        if let Some(obj) = body.as_object_mut() {
            kept.extend(refs);
            obj.insert("parts".into(), Value::Array(kept));
        }
    }
    Ok(())
}

/// 指令转发到外部 opencode 服务（用户自行运行的实例）
async fn opencode_request(
    opencode: &Mutex<OpenCodeClient>,
    method: &str,
    path: &str,
    body: Option<Value>,
    forced_model: String,
    forced_variant: String,
) -> Result<Value, String> {
    let oc = opencode.lock().await;
    if !oc.running() {
        return Err(
            "opencode 未连接：请先在电脑上运行 opencode serve，并在灵雀里填写服务地址".into(),
        );
    }
    // 指定模型/思考力度：在 prompt 请求中注入 model 对象，避免使用 opencode 默认模型
    // opencode 的 model 字段需要对象格式 {providerID, modelID, variant?}
    // 注意：旧默认值 "deepseek/deepseek-v4-flash" 拆分后 providerID="deepseek" 不存在于 opencode，
    // 需要跳过注入，让 opencode 使用自身配置的默认模型。
    let mut body = body;
    if !forced_model.is_empty()
        && forced_model != "deepseek/deepseek-v4-flash"
        && path.ends_with("/prompt_async")
    {
        let (provider, model_id) = match forced_model.split_once('/') {
            Some((p, m)) => (p.to_string(), m.to_string()),
            None => ("deepseek".to_string(), forced_model.clone()),
        };
        let mut model_obj = json!({"providerID": provider, "modelID": model_id});
        // 思考力度透传：off / low / high / max（对应 deepseek-v4-flash 的 reasoning effort，off 关闭思考）
        let v = forced_variant.trim();
        if !v.is_empty() && v != "默认" {
            model_obj["variant"] = Value::String(v.to_string());
        }
        if let Some(b) = body.as_mut() {
            if b.get("model").is_none() {
                b["model"] = model_obj;
            }
        } else {
            body = Some(json!({"model": model_obj}));
        }
    }
    let r = oc.request(method, path, body).await?;
    if r.get("ok").and_then(|o| o.as_bool()).unwrap_or(false) {
        Ok(r.get("data").cloned().unwrap_or(Value::Null))
    } else {
        Err(r
            .get("error")
            .and_then(|e| e.as_str())
            .unwrap_or("opencode 指令失败")
            .to_string())
    }
}

/// 桌面端自定义指令（不转发给 opencode）：
/// - GET  /dir?path=<url编码的绝对路径>    → 列出子目录与文件 {path, parent, dirs, files}
/// - GET  /file?path=<url编码的绝对路径>   → 读文件内容（文本/图片/base64）
/// - GET  /search?path=<...>&q=<关键词>    → 递归搜索目录下的文件/文件夹
/// - GET  /agent/status                    → {engine, dir, model, running}
/// - GET  /agent/permissions               → 待审批权限缓存（补授权用）
/// - POST /agent/dir {dir}                 → 切换工作目录（按请求头透传给外部 opencode，不重启进程）
async fn custom_command(
    opencode: &Arc<Mutex<OpenCodeClient>>,
    method: &str,
    path: &str,
    body: Option<Value>,
    store: &Arc<Store>,
) -> Result<Value, String> {
    let m = method.to_uppercase();
    let m = m.as_str();
    // 目录浏览
    if m == "GET" && path.starts_with("/dir") {
        let query = path.split('?').nth(1).unwrap_or("");
        let raw = query
            .split('&')
            .find_map(|kv| kv.strip_prefix("path="))
            .unwrap_or("");
        let decoded = if raw.is_empty() {
            home_dir()
        } else {
            urlencoding::decode(raw)
                .map_err(|_| "路径解码失败".to_string())?
                .to_string()
        };
        return list_dir(&decoded);
    }
    // 文件内容读取（只读，供手机端预览）
    if m == "GET" && path.starts_with("/file") {
        let query = path.split('?').nth(1).unwrap_or("");
        let raw = query
            .split('&')
            .find_map(|kv| kv.strip_prefix("path="))
            .unwrap_or("");
        let decoded = if raw.is_empty() {
            home_dir()
        } else {
            urlencoding::decode(raw)
                .map_err(|_| "路径解码失败".to_string())?
                .to_string()
        };
        return read_file(&decoded);
    }
    // 递归搜索：path=起始目录，q=关键词（大小写不敏感，匹配文件名）
    if m == "GET" && path.starts_with("/search") {
        let query = path.split('?').nth(1).unwrap_or("");
        let mut root = home_dir();
        let mut needle = String::new();
        for kv in query.split('&') {
            if let Some(v) = kv.strip_prefix("path=") {
                if let Ok(d) = urlencoding::decode(v) {
                    root = d.to_string();
                }
            } else if let Some(v) = kv.strip_prefix("q=") {
                if let Ok(d) = urlencoding::decode(v) {
                    needle = d.to_string();
                }
            }
        }
        if needle.trim().is_empty() {
            return Err("缺少搜索关键词 q".into());
        }
        return search_dir(&root, needle.trim());
    }
    // 引擎状态（手机端「运行」页用）
    if m == "GET" && path == "/agent/status" {
        let s = store.get();
        let oc = opencode.lock().await;
        let running = oc.running();
        let url = oc.base_url();
        drop(oc);
        return Ok(json!({
            "engine": "opencode",
            "dir": s.agent_dir,
            "model": "opencode",
            "running": running,
            "url": url,
        }));
    }
    // 待审批权限缓存（手机端错过提醒后补授权用；不含问题表单）
    if m == "GET" && path == "/agent/permissions" {
        let perms: Vec<Value> = PENDING_PERMS
            .lock()
            .unwrap()
            .iter()
            .filter(|p| p.get("type").and_then(|t| t.as_str()) == Some("permission.asked"))
            .cloned()
            .collect();
        return Ok(json!({"permissions": perms}));
    }
    // 待回答的问题表单缓存（手机端错过事件/离线恢复后补答用）
    if m == "GET" && path == "/agent/questions" {
        let questions: Vec<Value> = PENDING_PERMS
            .lock()
            .unwrap()
            .iter()
            .filter(|p| p.get("type").and_then(|t| t.as_str()) == Some("question.asked"))
            .cloned()
            .collect();
        return Ok(json!({"questions": questions}));
    }
    // 可用模型列表（手机端模型选择器用）
    if m == "GET" && path == "/agent/models" {
        lq_log!("[engine] 📋 收到 /agent/models 请求");
        let oc = opencode.lock().await;
        if !oc.running() {
            lq_log!("[engine] ❌ /agent/models: opencode 未连接");
            return Err(
                "opencode 未连接：请先在电脑上运行 opencode serve，并在灵雀里填写服务地址".into(),
            );
        }
        if oc.mode() == crate::agent::ApiMode::V2 {
            let models = crate::v2::models(&oc).await?;
            let count = models.as_array().map(|a| a.len()).unwrap_or(0);
            lq_log!("[engine] ✅ /agent/models: 返回 {count} 个模型（v2）");
            return Ok(models);
        }
        let r = oc.request("GET", "/provider", None).await?;
        // request() 返回 {"ok": true, "data": {...}}，需取 data 才是 /provider 响应本体
        let provider = r.get("data").unwrap_or(&Value::Null);
        let models = extract_models(provider);
        let count = models.as_array().map(|a| a.len()).unwrap_or(0);
        lq_log!("[engine] ✅ /agent/models: 返回 {count} 个模型");
        return Ok(models);
    }
    // 新建目录（手机端文件浏览页创建）
    if m == "POST" && path == "/agent/mkdir" {
        let dir = body
            .as_ref()
            .and_then(|b| b.get("dir"))
            .and_then(|d| d.as_str())
            .ok_or("缺少 dir 参数")?
            .to_string();
        if dir.is_empty() {
            return Err("目录路径不能为空".into());
        }
        std::fs::create_dir_all(&dir)
            .map_err(|e| format!("创建目录失败: {e}"))?;
        lq_log!("[agent] 📁 新建目录: {dir}");
        return Ok(json!({"ok": true, "dir": dir}));
    }
    // 切换工作目录（手机端目录浏览器选择后调用）
    if m == "POST" && path == "/agent/dir" {
        let dir = body
            .as_ref()
            .and_then(|b| b.get("dir"))
            .and_then(|d| d.as_str())
            .ok_or("缺少 dir 参数")?
            .to_string();
        if dir.is_empty() {
            return Err("目录不能为空".into());
        }
        if !std::path::Path::new(&dir).is_dir() {
            return Err(format!("目录不存在: {dir}"));
        }
        store.update(|cfg| cfg.agent_dir = dir.clone());
        {
            // opencode 支持按请求指定目录（x-opencode-directory），无需重启外部进程
            let mut oc = opencode.lock().await;
            oc.set_dir(dir.clone());
        }
        lq_log!("[engine] 📂 工作目录已切换: {dir}");
        return Ok(json!({"dir": dir, "applied": "x-opencode-directory"}));
    }
    Err(format!("未知指令: {m} {path}"))
}

fn home_dir() -> String {
    std::env::var("HOME").unwrap_or_else(|_| "/".into())
}

/// 从 opencode /provider 响应中提取扁平模型列表
/// 只返回 api（内置）和 env（本地 key）类型的 provider，过滤 custom（第三方聚合）。
/// deepseek 特例：虽然 source=custom，但它是直连官方端点的标准 provider，需放行供手机端选择。
/// 输入: {"all": [{"id": "hpc-ai", "source": "custom", "models": {...}}]}
/// 输出: [{"providerID": "opencode-go", "modelID": "deepseek-v4-flash", "name": "DeepSeek V4 Flash"}]
fn extract_models(provider_resp: &Value) -> Value {
    let mut models: Vec<Value> = Vec::new();
    if let Some(all) = provider_resp.get("all").and_then(|a| a.as_array()) {
        for provider in all {
            let pid = provider.get("id").and_then(|i| i.as_str()).unwrap_or("");
            let source = provider.get("source").and_then(|s| s.as_str()).unwrap_or("");
            // 只保留内置和本地 key 类型的 provider；deepseek 特例放行
            if source != "api" && source != "env" && pid != "deepseek" {
                continue;
            }
            if let Some(obj) = provider.get("models").and_then(|m| m.as_object()) {
                for (mid, minfo) in obj {
                    let name = minfo
                        .get("name")
                        .and_then(|n| n.as_str())
                        .unwrap_or(mid);
                    let variants = minfo
                        .get("variants")
                        .cloned()
                        .unwrap_or_else(|| json!({}));
                    models.push(json!({
                        "providerID": pid,
                        "modelID": mid,
                        "name": name,
                        "variants": variants,
                    }));
                }
            }
        }
    }
    Value::Array(models)
}

/// 列出目录内容：子目录 + 文件（均按名称排序），供手机端文件浏览器使用。
/// 返回 {path, parent, dirs:[{name,path}], files:[{name,path,size,modified}]}
fn list_dir(dir: &str) -> Result<Value, String> {
    let p = std::path::Path::new(dir);
    if !p.is_dir() {
        return Err(format!("目录不存在: {dir}"));
    }
    let mut dirs: Vec<Value> = Vec::new();
    let mut files: Vec<Value> = Vec::new();
    if let Ok(rd) = std::fs::read_dir(p) {
        for entry in rd.flatten() {
            let ft = match entry.file_type() {
                Ok(ft) => ft,
                Err(_) => continue,
            };
            let name = entry.file_name().to_string_lossy().to_string();
            let path = entry.path().to_string_lossy().to_string();
            if ft.is_dir() {
                dirs.push(json!({"name": name, "path": path}));
                if dirs.len() >= 300 {
                    break;
                }
            } else if ft.is_file() {
                let size = entry.metadata().map(|m| m.len()).unwrap_or(0);
                let modified = entry
                    .metadata()
                    .and_then(|m| m.modified())
                    .map(|t| t.duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0))
                    .unwrap_or(0);
                files.push(json!({
                    "name": name,
                    "path": path,
                    "size": size,
                    "modified": modified,
                }));
                if dirs.len() + files.len() >= 500 {
                    break;
                }
            }
        }
        dirs.sort_by(|a, b| a["name"].as_str().cmp(&b["name"].as_str()));
        files.sort_by(|a, b| a["name"].as_str().cmp(&b["name"].as_str()));
    }
    let parent = p
        .parent()
        .map(|x| x.to_string_lossy().to_string())
        .unwrap_or_default();
    Ok(json!({"path": dir, "parent": parent, "dirs": dirs, "files": files}))
}

/// 递归搜索文件名包含关键词的条目（大小写不敏感），最多 300 条。
/// 返回 {path, query, count, results:[{name,path,size,modified,isDir}]}
fn search_dir(root: &str, needle: &str) -> Result<Value, String> {
    let root = root.trim_end_matches('/').to_string();
    let p = std::path::Path::new(&root);
    if !p.is_dir() {
        return Err(format!("目录不存在: {root}"));
    }
    let needle_lower = needle.to_lowercase();
    let mut results: Vec<Value> = Vec::new();
    let mut stack: Vec<String> = vec![root.clone()];
    // 限制遍历深度，避免搜到系统深处太慢
    const MAX_DEPTH: usize = 8;
    const MAX_RESULTS: usize = 300;
    while let Some(dir) = stack.pop() {
        if results.len() >= MAX_RESULTS {
            break;
        }
        let depth = dir.matches('/').count().saturating_sub(root.matches('/').count());
        let Ok(rd) = std::fs::read_dir(&dir) else { continue };
        for entry in rd.flatten() {
            if results.len() >= MAX_RESULTS {
                break;
            }
            let Ok(ft) = entry.file_type() else { continue };
            let name = entry.file_name().to_string_lossy().to_string();
            let path = entry.path().to_string_lossy().to_string();
            let is_dir = ft.is_dir();
            // 只收集直接匹配的，不用再对目录内部单独判断（继续递归即可）
            if name.to_lowercase().contains(&needle_lower) {
                let size = if ft.is_file() {
                    entry.metadata().map(|m| m.len()).unwrap_or(0)
                } else {
                    0
                };
                let modified = entry
                    .metadata()
                    .and_then(|m| m.modified())
                    .map(|t| t.duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0))
                    .unwrap_or(0);
                results.push(json!({
                    "name": name,
                    "path": path,
                    "size": size,
                    "modified": modified,
                    "isDir": is_dir,
                }));
            }
            // 子目录入栈（限深）
            if ft.is_dir() && depth < MAX_DEPTH {
                stack.push(path);
            }
        }
    }
    results.sort_by(|a, b| {
        let ad = a.get("isDir").and_then(|d| d.as_bool()).unwrap_or(false);
        let bd = b.get("isDir").and_then(|d| d.as_bool()).unwrap_or(false);
        bd.cmp(&ad).then_with(|| a["name"].as_str().cmp(&b["name"].as_str()))
    });
    let truncated = results.len() >= MAX_RESULTS;
    Ok(json!({
        "path": root,
        "query": needle,
        "count": results.len(),
        "truncated": truncated,
        "results": results,
    }))
}

/// 读文件内容供手机端预览。只读，不区分文本/图片，统一 UTF-8 文本返回；
/// 二进制（含不可解文本）返回 base64 + mime 由手机端自行渲染。
/// 返回 {path, name, size, kind: "text"|"image"|"binary", content, truncated}
fn read_file(path: &str) -> Result<Value, String> {
    let p = std::path::Path::new(path);
    if !p.is_file() {
        return Err(format!("文件不存在: {path}"));
    }
    let meta = std::fs::metadata(p).map_err(|e| format!("读取失败: {e}"))?;
    let size = meta.len();
    let name = p
        .file_name()
        .map(|n| n.to_string_lossy().to_string())
        .unwrap_or_else(|| path.to_string());

    const TEXT_MAX: u64 = 512 * 1024; // 文本预览上限 512KB
    const IMG_MAX: u64 = 10 * 1024 * 1024; // 图片/二进制上限 10MB
    const BIN_MAX: u64 = 10 * 1024 * 1024;

    // 扩展名判断类型
    let ext = p
        .extension()
        .map(|e| e.to_string_lossy().to_lowercase())
        .unwrap_or_default();
    let is_image = matches!(
        ext.as_str(),
        "png" | "jpg" | "jpeg" | "gif" | "webp" | "bmp" | "ico" | "heic"
    );
    let is_text = matches!(
        ext.as_str(),
        "txt" | "md" | "markdown" | "json" | "yaml" | "yml" | "toml" | "xml" | "csv"
            | "log" | "ini" | "conf" | "js" | "ts" | "tsx" | "jsx" | "dart" | "py"
            | "rs" | "go" | "java" | "kt" | "swift" | "c" | "h" | "cpp" | "hpp"
            | "css" | "scss" | "html" | "sh" | "zsh" | "sql" | "env" | "gitignore"
    );

    if !is_image && !is_text {
        // 二进制附件（PDF / 文档 / 压缩包等）：base64 返回，供手机展示/下载
        if size > BIN_MAX {
            return Ok(json!({
                "path": path, "name": name, "size": size, "kind": "binary",
                "mime": "application/octet-stream", "content": "", "truncated": true,
            }));
        }
        use std::io::Read;
        let mut f = std::fs::File::open(p).map_err(|e| format!("读取失败: {e}"))?;
        let mut buf = vec![0u8; size as usize];
        f.read_exact(&mut buf).map_err(|e| format!("读取失败: {e}"))?;
        use base64::Engine;
        let b64 = base64::engine::general_purpose::STANDARD.encode(&buf);
        let mime = match ext.as_str() {
            "pdf" => "application/pdf",
            "zip" => "application/zip",
            "gz" => "application/gzip",
            "doc" => "application/msword",
            "docx" => "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
            "xls" => "application/vnd.ms-excel",
            "xlsx" => "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            "ppt" => "application/vnd.ms-powerpoint",
            "pptx" => "application/vnd.openxmlformats-officedocument.presentationml.presentation",
            _ => "application/octet-stream",
        };
        return Ok(json!({
            "path": path, "name": name, "size": size, "kind": "binary",
            "mime": mime, "content": b64, "truncated": false,
        }));
    }

    // 图片超过上限：不返回内容（手机端提示文件过大）
    if size > IMG_MAX && is_image {
        return Ok(json!({
            "path": path, "name": name, "size": size, "kind": "image",
            "content": "", "truncated": true,
        }));
    }
    use std::io::Read;
    let mut f = std::fs::File::open(p).map_err(|e| format!("读取失败: {e}"))?;
    let take = if is_image {
        size.min(IMG_MAX) as usize
    } else {
        size.min(TEXT_MAX) as usize
    };
    let mut buf = vec![0u8; take];
    let mut total = 0usize;
    while total < take {
        let n = f.read(&mut buf[total..]).map_err(|e| format!("读取失败: {e}"))?;
        if n == 0 {
            break;
        }
        total += n;
    }
    buf.truncate(total);
    let truncated = (total as u64) < size;
    let content = buf;

    if is_image {
        use base64::Engine;
        let b64 = base64::engine::general_purpose::STANDARD.encode(&content);
        let mime = match ext.as_str() {
            "png" => "image/png",
            "jpg" | "jpeg" => "image/jpeg",
            "gif" => "image/gif",
            "webp" => "image/webp",
            "bmp" => "image/bmp",
            "ico" => "image/x-icon",
            "heic" => "image/heic",
            _ => "application/octet-stream",
        };
        return Ok(json!({
            "path": path, "name": name, "size": size, "kind": "image",
            "mime": mime, "content": b64, "truncated": truncated,
        }));
    }

    // 文本：按 UTF-8 解码（丢失二进制字节）
    let text = String::from_utf8_lossy(&content).to_string();
    Ok(json!({
        "path": path, "name": name, "size": size, "kind": "text",
        "content": text, "truncated": truncated,
    }))
}

#[cfg(test)]
mod prompt_path_tests {
    use super::*;

    #[test]
    fn parses_permission_and_question_paths() {
        assert_eq!(
            parse_prunable_prompt_path("/session/s1/permissions/per_1"),
            Some(("s1".into(), "per_1".into()))
        );
        assert_eq!(
            parse_prunable_prompt_path("/session/s1/questions/frm_1/answer"),
            Some(("s1".into(), "frm_1".into()))
        );
        assert_eq!(
            parse_prunable_prompt_path("/session/s1/questions/frm_1?x=1"),
            Some(("s1".into(), "frm_1".into()))
        );
        assert_eq!(parse_prunable_prompt_path("/session/s1/prompt_async"), None);
    }

    #[test]
    fn detects_gone_errors() {
        assert!(is_prompt_gone("HTTP 404 /session/s/questions/f (Question request not found)"));
        assert!(is_prompt_gone("409 Form already settled"));
        assert!(!is_prompt_gone("连接超时"));
    }
}
