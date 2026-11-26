use serde::{Deserialize, Serialize};
use std::path::PathBuf;
use std::sync::Mutex;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Settings {
    pub relay_url: String,
    pub email: String,
    pub token: String,
    pub device_id: String,
    pub device_token: String,
    pub pending_id: String,
    pub pending_token: String,
    #[serde(default)]
    pub window_collapsed: bool,
    /// Agent 工作目录（手机端 /agent/dir 切换，持久化；空 = 用户主目录）
    #[serde(default)]
    pub agent_dir: String,
    /// opencode 模型（provider/model 格式），空 = 跟随 opencode 默认
    #[serde(default = "default_model")]
    pub opencode_model: String,
    /// 思考力度变体（off / low / high / max），空 = 跟随模型默认
    #[serde(default = "default_variant")]
    pub opencode_variant: String,
    /// 外部 opencode 服务地址（用户自行运行 `opencode serve`；灵雀不启动它）
    #[serde(default = "default_opencode_url")]
    pub opencode_url: String,
    /// 外部 opencode 的访问密码（可选，对应 OPENCODE_SERVER_PASSWORD）
    #[serde(default)]
    pub opencode_password: String,
}

fn default_model() -> String {
    String::new()
}

fn default_variant() -> String {
    "high".to_string()
}

fn default_opencode_url() -> String {
    // opencode serve 的常用固定端口；默认值仅作占位，用户可在界面上改
    "http://127.0.0.1:4096".to_string()
}

impl Default for Settings {
    fn default() -> Self {
        Settings {
            relay_url: String::new(),
            email: String::new(),
            token: String::new(),
            device_id: String::new(),
            device_token: String::new(),
            pending_id: String::new(),
            pending_token: String::new(),
            window_collapsed: false,
            agent_dir: String::new(),
            opencode_model: default_model(),
            opencode_variant: default_variant(),
            opencode_url: default_opencode_url(),
            opencode_password: String::new(),
        }
    }
}

impl Settings {
    pub fn http_base(&self) -> String {
        self.relay_url.trim_end_matches('/').to_string()
    }
    pub fn ws_base(&self) -> String {
        self.relay_url
            .replace("https://", "wss://")
            .replace("http://", "ws://")
    }
    pub fn paired(&self) -> bool {
        !self.device_token.is_empty()
    }
}

pub struct Store {
    path: PathBuf,
    inner: Mutex<Settings>,
}

impl Store {
    pub fn load(path: PathBuf) -> Self {
        let settings = std::fs::read_to_string(&path)
            .ok()
            .and_then(|s| serde_json::from_str::<Settings>(&s).ok())
            .unwrap_or_default();
        Store {
            path,
            inner: Mutex::new(settings),
        }
    }

    pub fn get(&self) -> Settings {
        self.inner.lock().unwrap().clone()
    }

    pub fn set(&self, s: Settings) {
        *self.inner.lock().unwrap() = s.clone();
        let _ = std::fs::write(&self.path, serde_json::to_string_pretty(&s).unwrap());
    }

    pub fn update<F: FnOnce(&mut Settings)>(&self, f: F) {
        let mut s = self.inner.lock().unwrap();
        f(&mut s);
        let _ = std::fs::write(&self.path, serde_json::to_string_pretty(&*s).unwrap());
    }
}
