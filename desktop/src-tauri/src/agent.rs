/// 外部 opencode 服务客户端。
///
/// 灵雀**不打包、不启动、不内嵌** opencode：opencode 由用户自行安装并运行
/// （例如 `opencode serve --port 4096`），灵雀只按配置的地址 + 可选密码连接它，
/// 把手机端经中继下发的指令转发过去。两者可独立安装、独立升级、独立退出。
use base64::Engine;
use serde_json::{json, Value};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;
use tokio::sync::mpsc;

/// 连接配置（地址/密码/目录）变化时唤醒 SSE 长连接，让 engine 用新配置重连
pub static CONFIG_CHANGED: tokio::sync::Notify = tokio::sync::Notify::const_new();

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

fn auth_header(password: &str) -> String {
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

/// 自动发现本机正在运行的 opencode HTTP 服务（灵雀只连接，不启动）。
/// 只接受兼容手机端 `/session` 协议的实例，跳过 OpenCode 桌面版内置的 v2 服务。
pub async fn discover(password: &str) -> Option<String> {
    for url in candidate_urls() {
        if health(&url, password).await && legacy_compatible(&url, password).await {
            return Some(url);
        }
    }
    None
}

/// 手机端协议（旧版 `/session` REST）兼容性探测：
/// 用一个不存在的会话 id 请求 abort 路由，不产生任何数据。
/// OpenCode 桌面版的新服务只暴露 `/api/*`，对旧路由返回 405 Method Not Allowed。
pub async fn legacy_compatible(url: &str, password: &str) -> bool {
    let base = normalize_url(url);
    let client = match reqwest::Client::builder()
        .timeout(Duration::from_secs(3))
        .build()
    {
        Ok(c) => c,
        Err(_) => return false,
    };
    let mut req = client
        .post(format!("{base}/session/__lingque_probe__/abort"))
        .json(&json!({}));
    if !password.is_empty() {
        req = req.header("Authorization", auth_header(password));
    }
    match req.send().await {
        Ok(r) => r.status().as_u16() != 405,
        Err(_) => false,
    }
}

pub struct OpenCodeClient {
    pub url: String,
    pub password: String,
    /// 工作目录：opencode 支持按请求用 `x-opencode-directory` 指定，无需重启进程
    pub dir: String,
    running: AtomicBool,
}

impl OpenCodeClient {
    pub fn new(url: String, password: String, dir: String) -> Self {
        OpenCodeClient {
            url: normalize_url(&url),
            password,
            dir,
            running: AtomicBool::new(false),
        }
    }

    /// 更新服务地址/密码（用户在界面上修改后调用）
    pub fn configure(&mut self, url: String, password: String) {
        self.url = normalize_url(&url);
        self.password = password;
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

    pub fn running(&self) -> bool {
        self.running.load(Ordering::Relaxed)
    }

    pub fn set_running(&self, running: bool) {
        self.running.store(running, Ordering::Relaxed);
    }

    /// 主动探测一次并更新在线状态
    pub async fn probe(&self) -> bool {
        let ok = health(&self.base_url(), &self.password).await;
        self.set_running(ok);
        ok
    }

    /// SSE 事件流 → 转发通道（静态方法，不持锁）。
    /// 由 engine 的外层循环负责断线重连与配置刷新。
    pub async fn stream_events(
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
                            // 只发原始 opencode 事件；包装由引擎出口统一完成
                            let _ = tx.send(ev);
                        }
                    }
                }
            }
        }
    }

    /// 执行 opencode REST 指令（代理手机端 cmd 与本地请求）
    pub async fn request(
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
            // 附上响应体里的原因（如 Session not found / Permission request not found），
            // 手机端可据此区分「会话不存在」与「该权限已被处理」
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
