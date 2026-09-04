use serde::Deserialize;
use serde_json::json;

#[derive(Debug, Deserialize)]
pub struct LoginResp {
    pub token: String,
    pub user: serde_json::Value,
}

#[derive(Debug, Deserialize)]
pub struct RegisterDeviceResp {
    #[serde(rename = "pendingID")]
    pub pending_id: String,
    #[serde(rename = "pendingToken")]
    pub pending_token: String,
    #[serde(rename = "pairingCode")]
    pub pairing_code: String,
    #[serde(rename = "expiresIn")]
    pub expires_in: u64,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PairStatus {
    pub status: String,
    #[serde(default)]
    pub device_token: Option<String>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SubOrderResp {
    pub order_id: String,
    pub fee: f64,
    pub url_qrcode: String,
}

/// 查询订阅状态（未订阅 / 订阅有效至何时 / 下次费用）。
/// 返回 relay /api/subscription 的原始 JSON，错误时 Err(字符串)。
pub async fn subscription(base: &str, token: &str) -> Result<serde_json::Value, String> {
    let url = format!("{}/api/subscription", base);
    let client = reqwest::Client::new();
    let res = client
        .get(&url)
        .bearer_auth(token)
        .send()
        .await
        .map_err(|e| e.to_string())?;
    let status = res.status();
    let body: serde_json::Value = res.json().await.map_err(|e| e.to_string())?;
    if !status.is_success() {
        let msg = body
            .get("detail")
            .and_then(|d| d.as_str())
            .unwrap_or("查询订阅状态失败");
        return Err(msg.to_string());
    }
    Ok(body)
}

/// 创建微信支付订阅订单，返回 {orderId, fee, urlQrcode}。
pub async fn sub_order(base: &str, token: &str) -> Result<SubOrderResp, String> {
    let url = format!("{}/api/pay/order", base);
    let client = reqwest::Client::new();
    let res = client
        .post(&url)
        .bearer_auth(token)
        .json(&json!({"channel": "wechat"}))
        .send()
        .await
        .map_err(|e| e.to_string())?;
    let status = res.status();
    let body: serde_json::Value = res.json().await.map_err(|e| e.to_string())?;
    if !status.is_success() {
        let msg = body
            .get("detail")
            .and_then(|d| d.as_str())
            .unwrap_or("创建订单失败");
        return Err(msg.to_string());
    }
    serde_json::from_value(body).map_err(|e| e.to_string())
}

/// 轮询订单支付状态，返回 "pending" / "paid" / "expired" / "closed" 等。
pub async fn sub_order_status(base: &str, token: &str, order_id: &str) -> Result<String, String> {
    let url = format!("{}/api/pay/status?orderId={}", base, order_id);
    let client = reqwest::Client::new();
    let res = client
        .get(&url)
        .bearer_auth(token)
        .send()
        .await
        .map_err(|e| e.to_string())?;
    let status = res.status();
    let body: serde_json::Value = res.json().await.map_err(|e| e.to_string())?;
    if !status.is_success() {
        let msg = body
            .get("detail")
            .and_then(|d| d.as_str())
            .unwrap_or("查询订单失败");
        return Err(msg.to_string());
    }
    body.get("status")
        .and_then(|s| s.as_str())
        .map(|s| s.to_string())
        .ok_or_else(|| "订单状态缺失".into())
}

pub async fn login(base: &str, email: &str, password: &str) -> Result<LoginResp, String> {
    let url = format!("{}/api/login", base);
    let client = reqwest::Client::new();
    let res = client
        .post(&url)
        .json(&json!({"email": email, "password": password}))
        .send()
        .await
        .map_err(|e| e.to_string())?;
    let status = res.status();
    let body: serde_json::Value = res.json().await.map_err(|e| e.to_string())?;
    if !status.is_success() {
        let msg = body.get("detail").and_then(|d| d.as_str()).unwrap_or("登录失败");
        return Err(msg.to_string());
    }
    serde_json::from_value(body).map_err(|e| e.to_string())
}

pub async fn register(base: &str, email: &str, password: &str) -> Result<LoginResp, String> {
    let url = format!("{}/api/register", base);
    let client = reqwest::Client::new();
    let res = client
        .post(&url)
        .json(&json!({"email": email, "password": password}))
        .send()
        .await
        .map_err(|e| e.to_string())?;
    let status = res.status();
    let body: serde_json::Value = res.json().await.map_err(|e| e.to_string())?;
    if !status.is_success() {
        let msg = body
            .get("detail")
            .and_then(|d| d.as_str())
            .unwrap_or("注册失败");
        return Err(msg.to_string());
    }
    serde_json::from_value(body).map_err(|e| e.to_string())
}

pub async fn register_device(
    base: &str,
    token: &str,
    name: &str,
    device_id: &str,
) -> Result<RegisterDeviceResp, String> {
    let url = format!("{}/api/devices", base);
    let client = reqwest::Client::new();
    let mut payload = serde_json::Map::new();
    payload.insert("name".to_string(), json!(name));
    if !device_id.is_empty() {
        payload.insert("deviceID".to_string(), json!(device_id));
    }
    let res = client
        .post(&url)
        .bearer_auth(token)
        .json(&serde_json::Value::Object(payload))
        .send()
        .await
        .map_err(|e| e.to_string())?;
    let status = res.status();
    let body: serde_json::Value = res.json().await.map_err(|e| e.to_string())?;
    if !status.is_success() {
        let msg = body
            .get("detail")
            .and_then(|d| d.as_str())
            .unwrap_or("设备注册失败");
        return Err(msg.to_string());
    }
    serde_json::from_value(body).map_err(|e| e.to_string())
}

/// 删除中继上的设备记录（仅「解绑设备」调用，释放免费额度）。
/// 注意：退出登录不删除记录，只断开连接（见 engine::kick_ws），保留重登录免配对。
/// 失败（设备在线/记录不存在/网络异常）时由调用方忽略，仅清本地。
pub async fn delete_device(base: &str, token: &str, device_id: &str) -> Result<(), String> {
    let url = format!("{}/api/devices/{}", base, device_id);
    let client = reqwest::Client::new();
    let res = client
        .delete(&url)
        .bearer_auth(token)
        .send()
        .await
        .map_err(|e| e.to_string())?;
    if res.status().is_success() {
        Ok(())
    } else {
        Err(format!("HTTP {}", res.status()))
    }
}

pub async fn pair_status(base: &str, device_id: &str, pending_token: &str) -> Result<PairStatus, String> {
    let url = format!(
        "{}/api/devices/{}/status?token={}",
        base, device_id, pending_token
    );
    let client = reqwest::Client::new();
    let res = client.get(&url).send().await.map_err(|e| e.to_string())?;
    let status = res.status();
    let body: serde_json::Value = res.json().await.map_err(|e| e.to_string())?;
    if status == 404 || status == 410 {
        let msg = body
            .get("detail")
            .and_then(|d| d.as_str())
            .unwrap_or("配对请求失效");
        return Err(msg.to_string());
    }
    if !status.is_success() {
        return Err("查询配对状态失败".into());
    }
    serde_json::from_value(body).map_err(|e| e.to_string())
}
