/// 外部 opencode 服务客户端。
///
/// 灵雀**不打包、不启动、不内嵌** opencode：opencode 由用户自行安装并运行
/// （旧版 `opencode serve` 或官方 OpenCode 桌面版），灵雀只按配置的地址 +
/// 可选密码连接它，把手机端经中继下发的指令转发过去。
/// 旧版走 v1 `/session` 协议，桌面版 2.x 走 v2 `/api/*` 协议（由 `v2` 模块适配）。
use base64::Engine;
use serde_json::{json, Value};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;
use tokio::sync::mpsc;

/// 连接配置（地址/密码/目录）变化时唤醒 SSE 长连接，让 engine 用新配置重连
pub static CONFIG_CHANGED: tokio::sync::Notify = tokio::sync::Notify::const_new();

/// 外部服务协议版本
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum ApiMode {
    /// 旧版 `/session` REST（opencode CLI 1.x）
    Legacy,
    /// 新版 `/api/*`（OpenCode 桌面版 2.x）
    V2,
}

/// 外部服务的默认地址（opencode serve 的常用固定端口）
pub fn default_url() -> String {
    "http://127.0.0.1:4096".to_string()
}

/// 补全 scheme、去掉结尾斜杠；空值回退默认地址
pub fn normalize_url(input: &str) -> String {
    let mut u = input.trim().to_string();
    if u.is_empty() {
        return default_url();
    }
    if !u.starts_with("http://") && !u.starts_with("https://") {
        u = format!("http://{u}");
    }
    u.trim_end_matches('/').to_string()
}

pub(crate) fn auth_header(password: &str) -> String {
    let cred = base64::engine::general_purpose::STANDARD.encode(format!("opencode:{password}"));
    format!("Basic {cred}")
}

/// 探测外部 opencode 是否在线（不依赖客户端实例，供后台轮询直接调用）。
/// 兼容新旧两版健康检查路径。
pub async fn health(url: &str, password: &str) -> bool {
    let base = normalize_url(url);
    let client = match reqwest::Client::builder()
        .timeout(Duration::from_secs(4))
        .build()
    {
        Ok(c) => c,
        Err(_) => return false,
    };
    for path in ["/global/health", "/api/health"] {
        let mut req = client.get(format!("{base}{path}"));
        if !password.is_empty() {
            req = req.header("Authorization", auth_header(password));
        }
        if let Ok(res) = req.send().await {
            if res.status().is_success() {
                return true;
            }
        }
    }
    false
}

/// 是否本机地址（自动发现只对本机生效，避免覆盖用户手动配置的远程服务）
pub fn is_loopback(url: &str) -> bool {
    let u = normalize_url(url);
    u.starts_with("http://127.0.0.1")
        || u.starts_with("http://localhost")
        || u.starts_with("http://[::1]")
}

/// 本机候选服务地址：优先常用固定端口，其次从监听进程中找出 opencode。
/// 官方 OpenCode 桌面版内部的 `opencode-cli serve --service` 使用随机端口，
/// 只能通过进程名 + 监听端口反查。
pub fn candidate_urls() -> Vec<String> {
    let mut urls = vec![default_url(), "http://127.0.0.1:4097".to_string()];
    #[cfg(not(target_os = "windows"))]
    {
        if let Ok(out) = std::process::Command::new("lsof")
            .args(["-nP", "-iTCP", "-sTCP:LISTEN", "-Fpcn"])
            .output()
        {
            let text = String::from_utf8_lossy(&out.stdout);
            let mut comm = String::new();
            for line in text.lines() {
                if let Some(c) = line.strip_prefix('c') {
                    comm = c.to_lowercase();
                } else if let Some(n) = line.strip_prefix('n') {
                    if !comm.contains("opencode") {
                        continue;
                    }
                    if let Some(port) = n.rsplit(':').next().and_then(|p| p.parse::<u16>().ok()) {
                        let u = format!("http://127.0.0.1:{port}");
                        if !urls.contains(&u) {
                            urls.push(u);
                        }
                    }
                }
            }
        }
    }
    urls
}

/// 读取官方 OpenCode 桌面版后台服务凭据（service.json）。
/// 桌面版每次启动会随机端口并生成新密码，地址匹配时返回该密码。
pub fn service_password(url: &str) -> Option<String> {
    let state = std::env::var("XDG_STATE_HOME")
        .map(std::path::PathBuf::from)
        .unwrap_or_else(|_| {
            std::path::PathBuf::from(std::env::var("HOME").unwrap_or_default()).join(".local/state")
        });
    let path = state.join("opencode").join("service.json");
    let text = std::fs::read_to_string(path).ok()?;
    let v: Value = serde_json::from_str(&text).ok()?;
    let u = v.get("url")?.as_str()?;
    if normalize_url(u) != normalize_url(url) {
        return None;
    }
    v.get("password")?.as_str().map(|s| s.to_string())
}

/// 解析成功后的连接信息
pub struct Resolved {
    pub url: String,
    pub password: String,
    pub mode: ApiMode,
}

/// 探测一个地址：返回协议版本与可用凭据。
/// - v2：`/openapi.json` 能用 Basic 认证拿到 OpenAPI 文档
/// - legacy：`/session` 返回 JSON 数组
pub async fn resolve(url: &str, password: &str, dir: &str) -> Option<Resolved> {
    let url = normalize_url(url);
    let mut candidates: Vec<String> = Vec::new();
    if !password.is_empty() {
        candidates.push(password.to_string());
    }
    if let Some(p) = service_password(&url) {
        if !candidates.contains(&p) {
            candidates.push(p);
        }
    }
    if candidates.is_empty() {
        candidates.push(String::new());
    }
    for pw in candidates {
        if !health(&url, &pw).await {
            continue;
        }
        let c = OpenCodeClient::new(url.clone(), pw.clone(), dir.to_string());
        if let Ok((st, body)) = c.http_raw("GET", "/openapi.json", None).await {
            if st == 200 && body.get("openapi").is_some() {
                return Some(Resolved {
                    url,
                    password: pw,
                    mode: ApiMode::V2,
                });
            }
        }
        if let Ok((st, body)) = c.http_raw("GET", "/session", None).await {
            if st == 200 && body.is_array() {
                return Some(Resolved {
                    url,
                    password: pw,
                    mode: ApiMode::Legacy,
                });
            }
        }
    }
    None
}

/// 自动发现本机正在运行的 opencode HTTP 服务（灵雀只连接，不启动）。
pub async fn discover(dir: &str, password: &str) -> Option<Resolved> {
    for url in candidate_urls() {
        if let Some(r) = resolve(&url, password, dir).await {
            return Some(r);
        }
    }
    None
}

pub struct OpenCodeClient {
    pub url: String,
    pub password: String,
    /// 工作目录：opencode 支持按请求用 `x-opencode-directory` 指定，无需重启进程
    pub dir: String,
    mode: ApiMode,
    running: AtomicBool,
}

impl OpenCodeClient {
    pub fn new(url: String, password: String, dir: String) -> Self {
        OpenCodeClient {
            url: normalize_url(&url),
            password,
            dir,
            mode: ApiMode::Legacy,
            running: AtomicBool::new(false),
        }
    }

    /// 更新服务地址/密码/协议版本（连接成功或自动发现后调用）
    pub fn configure(&mut self, url: String, password: String, mode: ApiMode) {
        self.url = normalize_url(&url);
        self.password = password;
        self.mode = mode;
        self.running.store(false, Ordering::Relaxed);
        CONFIG_CHANGED.notify_waiters();
    }

    pub fn set_dir(&mut self, dir: String) {
        self.dir = dir;
        CONFIG_CHANGED.notify_waiters();
    }

    pub fn base_url(&self) -> String {
        normalize_url(&self.url)
    }

    pub fn password(&self) -> &str {
        &self.password
    }

    pub fn dir(&self) -> &str {
        &self.dir
    }

    pub fn mode(&self) -> ApiMode {
        self.mode
    }

    pub fn running(&self) -> bool {
        self.running.load(Ordering::Relaxed)
    }

    pub fn set_running(&self, running: bool) {
        self.running.store(running, Ordering::Relaxed);
    }

    /// 原始 HTTP 请求：返回 (status, JSON)，供 v2 适配层使用。
    /// 会自动带上 Basic 认证与 `x-opencode-directory`。
    pub(crate) async fn http_raw(
        &self,
        method: &str,
        path: &str,
        body: Option<Value>,
    ) -> Result<(u16, Value), String> {
        let client = reqwest::Client::builder()
            .timeout(Duration::from_secs(60))
            .build()
            .map_err(|e| format!("HTTP 客户端创建失败: {e}"))?;
        let url = format!("{}{}", self.base_url(), path);
        let mut req = client
            .request(
                reqwest::Method::from_bytes(method.to_uppercase().as_bytes())
                    .unwrap_or(reqwest::Method::GET),
                &url,
            )
            .header("Content-Type", "application/json");
        if !self.password.is_empty() {
            req = req.header("Authorization", auth_header(&self.password));
        }
        let dir = self.dir.trim();
        if !dir.is_empty() {
            req = req.header("x-opencode-directory", urlencoding::encode(dir).to_string());
        }
        if let Some(b) = body {
            req = req.json(&b);
        }
        let res = req
            .send()
            .await
            .map_err(|e| format!("opencode 请求失败（{url}）: {e}"))?;
        let status = res.status().as_u16();
        if status == 204 {
            return Ok((status, Value::Null));
        }
        let text = res.text().await.unwrap_or_default();
        let data: Value = serde_json::from_str(&text).unwrap_or(Value::Null);
        Ok((status, data))
    }

    /// SSE 事件流 → 转发通道（静态方法，不持锁）。
    /// 由 engine 的外层循环负责断线重连与配置刷新。
    pub async fn stream_events(
        url: String,
        password: String,
        dir: String,
        mode: ApiMode,
        tx: mpsc::UnboundedSender<Value>,
    ) {
        if mode == ApiMode::V2 {
            crate::v2::stream_events(url, password, dir, tx).await;
        } else {
            Self::stream_events_legacy(url, password, dir, tx).await;
        }
    }

    async fn stream_events_legacy(
        url: String,
        password: String,
        dir: String,
        tx: mpsc::UnboundedSender<Value>,
    ) {
        let client = reqwest::Client::new();
        let url = format!("{}/event", normalize_url(&url));
        let mut req = client.get(&url);
        if !password.is_empty() {
            req = req.header("Authorization", auth_header(&password));
        }
        if !dir.trim().is_empty() {
            req = req.header("x-opencode-directory", urlencoding::encode(dir.trim()).to_string());
        }
        let res = match req.send().await {
            Ok(r) => r,
            Err(_) => return,
        };
        let stream = res.bytes_stream();
        let mut stream = Box::pin(stream);
        use futures_util::StreamExt;
        let mut buf = String::new();
        loop {
            let chunk = tokio::select! {
                // 地址/密码/目录变化：主动断开旧连接，由 engine 外层循环用新配置重连
                _ = CONFIG_CHANGED.notified() => break,
                c = stream.next() => c,
            };
            let Some(chunk) = chunk else { break };
            let Ok(bytes) = chunk else { break };
            buf.push_str(&String::from_utf8_lossy(&bytes));
            while let Some(pos) = buf.find("\n\n") {
                let raw = buf[..pos].to_string();
                buf = buf[pos + 2..].to_string();
                for line in raw.lines() {
                    if let Some(data) = line.strip_prefix("data: ") {
                        if let Ok(ev) = serde_json::from_str::<Value>(data) {
                            let _ = tx.send(ev);
                        }
                    }
                }
            }
        }
    }

    /// 执行 opencode 指令（代理手机端 cmd 与本地请求）。
    /// v2 服务由 `v2` 模块做协议翻译；旧版直接转发。
    pub async fn request(
        &self,
        method: &str,
        path: &str,
        body: Option<Value>,
    ) -> Result<Value, String> {
        if self.mode == ApiMode::V2 {
            // 保持与旧版相同的 {ok,data}/{ok,error} 包装，引擎出口无需区分版本
            return match crate::v2::request(self, method, path, body).await {
                Ok(data) => Ok(json!({"ok": true, "data": data})),
                Err(e) => Ok(json!({"ok": false, "error": e})),
            };
        }
        self.request_legacy(method, path, body).await
    }

    async fn request_legacy(
        &self,
        method: &str,
        path: &str,
        body: Option<Value>,
    ) -> Result<Value, String> {
        let client = reqwest::Client::builder()
            .timeout(Duration::from_secs(60))
            .build()
            .map_err(|e| format!("HTTP 客户端创建失败: {e}"))?;
        let url = format!("{}{}", self.base_url(), path);
        let mut req = client
            .request(
                reqwest::Method::from_bytes(method.to_uppercase().as_bytes())
                    .unwrap_or(reqwest::Method::GET),
                &url,
            )
            .header("Content-Type", "application/json");
        if !self.password.is_empty() {
            req = req.header("Authorization", auth_header(&self.password));
        }
        let dir = self.dir.trim();
        if !dir.is_empty() {
            req = req.header("x-opencode-directory", urlencoding::encode(dir).to_string());
        }
        if let Some(b) = body {
            req = req.json(&b);
        }
        let res = req
            .send()
            .await
            .map_err(|e| format!("opencode 请求失败（{url}）: {e}"))?;
        let status = res.status();
        if status == 204 {
            return Ok(json!({"ok": true, "data": null}));
        }
        let text = res.text().await.unwrap_or_default();
        let data: Value = serde_json::from_str(&text).unwrap_or(Value::Null);
        if status.is_success() {
            Ok(json!({"ok": true, "data": data}))
        } else {
            let reason = data
                .get("message")
                .and_then(|m| m.as_str())
                .or_else(|| data.pointer("/data/message").and_then(|m| m.as_str()));
            let err = match reason {
                Some(m) => format!("HTTP {status} {path} ({m})"),
                None => format!("HTTP {status} {path}"),
            };
            Ok(json!({"ok": false, "error": err}))
        }
    }
}
