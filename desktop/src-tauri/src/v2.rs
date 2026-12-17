//! OpenCode 桌面版 2.x（v2 `/api/*`）→ 灵雀/手机端 v1 `/session` 协议适配。
//!
//! 手机端（Flutter）是为旧版 opencode 协议写的：`GET /session`、`POST /session`、
//! `prompt_async`、`POST /event` 等。官方 OpenCode 桌面版 2.x 只提供 `/api/*`
//! 新接口，且请求/响应/事件结构都不同。本模块在桌面端做一层翻译，使手机端
//! 无需改动即可继续使用。
use crate::agent::{auth_header, normalize_url, OpenCodeClient, CONFIG_CHANGED};
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet};
use std::sync::{LazyLock, Mutex};
use tokio::sync::mpsc;

/// v2 的 question 走 form 机制；缓存字段，答复时要知道字段 key。
struct FormCacheEntry {
    fields: Vec<Value>,
}

static FORMS: LazyLock<Mutex<HashMap<String, FormCacheEntry>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

fn http_err(status: u16, path: &str, data: &Value) -> String {
    let reason = data
        .get("message")
        .and_then(|m| m.as_str())
        .or_else(|| data.pointer("/data/message").and_then(|m| m.as_str()));
    match reason {
        Some(m) => format!("HTTP {status} {path} ({m})"),
        None => format!("HTTP {status} {path}"),
    }
}

fn map_session(s: &Value) -> Value {
    let id = s.get("id").cloned().unwrap_or(Value::Null);
    let title = s.get("title").cloned().unwrap_or(json!(""));
    let directory = s
        .pointer("/location/directory")
        .cloned()
        .unwrap_or(json!(""));
    let created = s.pointer("/time/created").cloned().unwrap_or(json!(0));
    let updated = s
        .pointer("/time/updated")
        .cloned()
        .unwrap_or_else(|| created.clone());
    json!({
        "id": id,
        "title": title,
        "directory": directory,
        "time": {"created": created, "updated": updated},
    })
}

fn guess_mime(name: &str) -> &'static str {
    let ext = name
        .rsplit('.')
        .next()
        .unwrap_or("")
        .to_lowercase();
    match ext.as_str() {
        "png" => "image/png",
        "jpg" | "jpeg" => "image/jpeg",
        "gif" => "image/gif",
        "webp" => "image/webp",
        "heic" => "image/heic",
        "bmp" => "image/bmp",
        "pdf" => "application/pdf",
        "txt" | "md" | "markdown" | "json" | "yaml" | "yml" | "xml" | "log" => "text/plain",
        "zip" => "application/zip",
        _ => "application/octet-stream",
    }
}

fn attachment_from_value(msg_id: &str, idx: usize, raw: &Value) -> Option<Value> {
    let str_at = |v: &Value, keys: &[&str]| -> String {
        for k in keys {
            if let Some(s) = v.get(*k).and_then(|x| x.as_str()) {
                if !s.trim().is_empty() {
                    return s.to_string();
                }
            }
        }
        String::new()
    };
    let source = raw.get("source").unwrap_or(&Value::Null);
    let mut path = str_at(raw, &["path", "filePath", "file_path"]);
    if path.is_empty() {
        path = str_at(source, &["path", "filePath", "file_path"]);
    }
    let mut url = str_at(raw, &["url", "uri"]);
    if url.is_empty() {
        url = str_at(source, &["url", "uri"]);
    }
    let mut name = str_at(raw, &["filename", "name", "title", "fileName"]);
    if name.is_empty() {
        let probe = if !path.is_empty() { &path } else { &url };
        if !probe.starts_with("data:") {
            name = probe
                .rsplit(['/', '\\'])
                .next()
                .unwrap_or(probe)
                .to_string();
        }
    }
    if name.is_empty() {
        name = "附件".into();
    }
    let mut mime = str_at(raw, &["mime", "mimeType", "contentType", "mediaType"]);
    if mime.is_empty() {
        mime = str_at(source, &["mime", "mimeType", "contentType", "mediaType"]);
    }
    if mime.is_empty() {
        mime = guess_mime(&name).to_string();
    }
    let size = raw
        .get("size")
        .and_then(|x| x.as_u64())
        .or_else(|| source.get("size").and_then(|x| x.as_u64()))
        .unwrap_or(0);
    if path.is_empty() && url.is_empty() && name == "附件" {
        return None;
    }
    let mut att = json!({
        "name": name,
        "mime": mime,
        "size": size,
    });
    if !path.is_empty() {
        att["path"] = json!(path);
        att["source"] = json!("desktop");
    }
    if !url.is_empty() {
        if url.starts_with("data:") {
            att["dataUrl"] = json!(url);
        } else {
            att["url"] = json!(url);
        }
    }
    Some(json!({
        "id": format!("{msg_id}:att:{idx}"),
        "type": "attachment",
        "messageID": msg_id,
        "attachment": att,
    }))
}

fn error_text_value(err: &Value) -> String {
    if let Some(s) = err.as_str() {
        if !s.trim().is_empty() {
            return s.to_string();
        }
    }
    if let Some(m) = err.get("message").and_then(|x| x.as_str()) {
        if !m.trim().is_empty() {
            return m.to_string();
        }
    }
    if let Some(m) = err.pointer("/data/message").and_then(|x| x.as_str()) {
        if !m.trim().is_empty() {
            return m.to_string();
        }
    }
    if let Some(n) = err.get("name").and_then(|x| x.as_str()) {
        if !n.trim().is_empty() {
            return n.to_string();
        }
    }
    let text = err.to_string();
    if text.is_empty() || text == "null" {
        "执行出错".into()
    } else {
        text
    }
}

/// v2 消息列表 → 手机端 v1 `{info, parts}` 结构（按时间正序）。
fn map_messages(data: &Value) -> Value {
    let empty = Vec::new();
    let arr = data
        .get("data")
        .and_then(|d| d.as_array())
        .unwrap_or(&empty);
    let mut out: Vec<Value> = Vec::new();
    // v2 按最新在前返回；手机端需要正序
    for m in arr.iter().rev() {
        let mtype = m.get("type").and_then(|t| t.as_str()).unwrap_or("");
        // idle / 压缩等过程消息在手机端没有对应渲染
        if mtype == "idle" || mtype.starts_with("compaction") {
            continue;
        }
        let id = m.get("id").and_then(|x| x.as_str()).unwrap_or("");
        let created = m
            .pointer("/time/created")
            .and_then(|x| x.as_u64())
            .unwrap_or(0);
        let role = if mtype == "user" { "user" } else { "assistant" };
        let mut parts: Vec<Value> = Vec::new();
        if role == "user" {
            let text = m.get("text").and_then(|x| x.as_str()).unwrap_or("");
            if !text.is_empty() {
                parts.push(json!({
                    "id": format!("{id}:text:0"),
                    "type": "text",
                    "text": text,
                    "messageID": id,
                }));
            }
            let mut att_ord = 0usize;
            if let Some(content) = m.get("content").and_then(|c| c.as_array()) {
                for c in content {
                    let t = c.get("type").and_then(|t| t.as_str()).unwrap_or("");
                    if matches!(t, "file" | "image" | "attachment" | "document") {
                        if let Some(p) = attachment_from_value(id, att_ord, c) {
                            parts.push(p);
                            att_ord += 1;
                        }
                    }
                }
            }
            if let Some(atts) = m.get("attachments").and_then(|a| a.as_array()) {
                for att in atts {
                    if let Some(p) = attachment_from_value(id, att_ord, att) {
                        parts.push(p);
                        att_ord += 1;
                    }
                }
            }
        } else {
            if let Some(content) = m.get("content").and_then(|c| c.as_array()) {
            let mut text_ord = 0usize;
            let mut reasoning_ord = 0usize;
            let mut att_ord = 0usize;
            for c in content {
                match c.get("type").and_then(|t| t.as_str()).unwrap_or("") {
                    "text" => {
                        parts.push(json!({
                            "id": format!("{id}:text:{text_ord}"),
                            "type": "text",
                            "text": c.get("text").cloned().unwrap_or(json!("")),
                            "messageID": id,
                        }));
                        text_ord += 1;
                    }
                    "reasoning" => {
                        parts.push(json!({
                            "id": format!("{id}:reasoning:{reasoning_ord}"),
                            "type": "reasoning",
                            "text": c.get("text").cloned().unwrap_or(json!("")),
                            "messageID": id,
                        }));
                        reasoning_ord += 1;
                    }
                    "tool" => {
                        parts.push(json!({
                            "id": c.get("id").cloned().unwrap_or(Value::Null),
                            "type": "tool",
                            "tool": c.get("name").cloned().unwrap_or(json!("tool")),
                            "state": c.get("state").cloned().unwrap_or(Value::Null),
                            "input": c.pointer("/state/input").cloned().unwrap_or(Value::Null),
                            "messageID": id,
                        }));
                    }
                    "file" | "image" | "attachment" | "document" => {
                        if let Some(p) = attachment_from_value(id, att_ord, c) {
                            parts.push(p);
                            att_ord += 1;
                        }
                    }
                    "error" => {
                        let msg = c
                            .get("text")
                            .or_else(|| c.get("message"))
                            .map(error_text_value)
                            .unwrap_or_else(|| error_text_value(c));
                        parts.push(json!({
                            "id": format!("{id}:error:0"),
                            "type": "error",
                            "text": msg,
                            "messageID": id,
                        }));
                    }
                    _ => {}
                }
            }
            }
            // 部分版本把执行错误放在 assistant message 顶层 error 字段
            if let Some(err) = m.get("error") {
                if !err.is_null() && !parts.iter().any(|p| p.get("type").and_then(|t| t.as_str()) == Some("error")) {
                    parts.push(json!({
                        "id": format!("{id}:error:0"),
                        "type": "error",
                        "text": error_text_value(err),
                        "messageID": id,
                    }));
                }
            }
        }
        out.push(json!({
            "info": {"id": id, "role": role, "time": {"created": created}},
            "parts": parts,
        }));
    }
    Value::Array(out)
}

fn prompt_text(body: &Option<Value>) -> String {
    body.as_ref()
        .and_then(|b| b.get("parts"))
        .and_then(|p| p.as_array())
        .map(|arr| {
            arr.iter()
                .filter(|p| p.get("type").and_then(|t| t.as_str()) == Some("text"))
                .filter_map(|p| p.get("text").and_then(|t| t.as_str()))
                .collect::<Vec<_>>()
                .join("\n")
        })
        .unwrap_or_default()
}

/// 旧版请求 → v2 请求
pub async fn request(
    oc: &OpenCodeClient,
    method: &str,
    path: &str,
    body: Option<Value>,
) -> Result<Value, String> {
    let (path_only, query) = path.split_once('?').unwrap_or((path, ""));
    let seg: Vec<&str> = path_only
        .trim_matches('/')
        .split('/')
        .filter(|s| !s.is_empty())
        .collect();
    let m = method.to_uppercase();
    let m = m.as_str();
    match (m, seg.as_slice()) {
        ("GET", ["session"]) => list_sessions(oc).await,
        ("POST", ["session"]) => create_session(oc, &body).await,
        ("GET", ["session", "status"]) => session_status(oc).await,
        ("POST", ["session", "abort"]) => abort_all(oc).await,
        ("GET", ["session", sid, "message"]) => session_messages(oc, sid, query).await,
        ("POST", ["session", sid, "prompt_async"]) => prompt(oc, sid, &body).await,
        ("POST", ["session", sid, "abort"]) => interrupt(oc, sid).await,
        ("POST", ["session", sid, "permissions", pid]) => {
            // 旧客户端兼容：把 v2 的 question 也当作权限卡片答复；form id 以 frm_ 开头
            if pid.starts_with("frm_") {
                form_reply(oc, sid, pid, &body).await
            } else {
                permission_reply(oc, sid, pid, &body).await
            }
        }
        ("POST", ["session", sid, "questions", fid, "answer"]) => {
            question_answer(oc, sid, fid, &body).await
        }
        ("DELETE", ["session", sid, "questions", fid]) => question_cancel(oc, sid, fid).await,
        ("PATCH", ["session", sid]) => rename_session(oc, sid, &body).await,
        _ => Err(format!("不支持的指令（v2 适配层）: {m} {path}")),
    }
}

async fn list_sessions(oc: &OpenCodeClient) -> Result<Value, String> {
    let (st, data) = oc.http_raw("GET", "/api/session", None).await?;
    if st >= 300 {
        return Err(http_err(st, "/api/session", &data));
    }
    let rows = data
        .get("data")
        .and_then(|d| d.as_array())
        .cloned()
        .unwrap_or_default();
    Ok(Value::Array(rows.iter().map(map_session).collect()))
}

async fn create_session(oc: &OpenCodeClient, body: &Option<Value>) -> Result<Value, String> {
    let title = body
        .as_ref()
        .and_then(|b| b.get("title"))
        .and_then(|t| t.as_str())
        .unwrap_or("手机新会话");
    let mut payload = json!({"title": title});
    if !oc.dir().trim().is_empty() {
        payload["location"] = json!({"directory": oc.dir()});
    }
    let (st, data) = oc.http_raw("POST", "/api/session", Some(payload)).await?;
    if st >= 300 {
        return Err(http_err(st, "/api/session", &data));
    }
    Ok(map_session(data.get("data").unwrap_or(&Value::Null)))
}

async fn session_status(oc: &OpenCodeClient) -> Result<Value, String> {
    let (st, data) = oc.http_raw("GET", "/api/session/active", None).await?;
    if st >= 300 {
        return Err(http_err(st, "/api/session/active", &data));
    }
    let mut out = serde_json::Map::new();
    if let Some(obj) = data.get("data").and_then(|d| d.as_object()) {
        for (sid, v) in obj {
            if v.get("type").and_then(|t| t.as_str()) == Some("running") {
                out.insert(sid.clone(), json!({"type": "busy"}));
            }
        }
    }
    Ok(Value::Object(out))
}

async fn session_messages(
    oc: &OpenCodeClient,
    sid: &str,
    query: &str,
) -> Result<Value, String> {
    let limit = query
        .split('&')
        .find_map(|kv| kv.strip_prefix("limit="))
        .unwrap_or("200");
    let path = format!("/api/session/{sid}/message?limit={limit}");
    let (st, data) = oc.http_raw("GET", &path, None).await?;
    if st >= 300 {
        return Err(http_err(st, &path, &data));
    }
    Ok(map_messages(&data))
}

async fn prompt(oc: &OpenCodeClient, sid: &str, body: &Option<Value>) -> Result<Value, String> {
    let text = prompt_text(body);
    if text.trim().is_empty() {
        return Err("消息内容为空".into());
    }
    // 手机端按消息下发模型/思考力度：v2 需要先切换会话模型
    if let Some(model) = body.as_ref().and_then(|b| b.get("model")) {
        let mid = model
            .get("modelID")
            .or_else(|| model.get("id"))
            .and_then(|x| x.as_str())
            .unwrap_or("");
        let pid = model
            .get("providerID")
            .and_then(|x| x.as_str())
            .unwrap_or("");
        if !mid.is_empty() && !pid.is_empty() {
            let mut mref = json!({"id": mid, "providerID": pid});
            if let Some(v) = model.get("variant").and_then(|x| x.as_str()) {
                if !v.is_empty() && v != "默认" {
                    mref["variant"] = json!(v);
                }
            }
            let p = format!("/api/session/{sid}/model");
            let (st, data) = oc
                .http_raw("POST", &p, Some(json!({"model": mref})))
                .await?;
            if st >= 300 {
                return Err(http_err(st, &p, &data));
            }
        }
    }
    let p = format!("/api/session/{sid}/prompt");
    let (st, data) = oc
        .http_raw("POST", &p, Some(json!({"text": text})))
        .await?;
    if st >= 300 {
        return Err(http_err(st, &p, &data));
    }
    Ok(json!({"ok": true}))
}

async fn interrupt(oc: &OpenCodeClient, sid: &str) -> Result<Value, String> {
    let p = format!("/api/session/{sid}/interrupt");
    let (st, data) = oc.http_raw("POST", &p, None).await?;
    if st >= 300 {
        return Err(http_err(st, &p, &data));
    }
    Ok(json!(true))
}

/// 手机端「运行」页用的是无会话 id 的 `/session/abort`：中断当前所有运行中的会话。
async fn abort_all(oc: &OpenCodeClient) -> Result<Value, String> {
    if let Ok((st, data)) = oc.http_raw("GET", "/api/session/active", None).await {
        if st < 300 {
            if let Some(obj) = data.get("data").and_then(|d| d.as_object()) {
                for (sid, v) in obj {
                    if v.get("type").and_then(|t| t.as_str()) == Some("running") {
                        let _ = oc
                            .http_raw(
                                "POST",
                                &format!("/api/session/{sid}/interrupt"),
                                None,
                            )
                            .await;
                    }
                }
            }
        }
    }
    Ok(json!(true))
}

async fn permission_reply(
    oc: &OpenCodeClient,
    sid: &str,
    pid: &str,
    body: &Option<Value>,
) -> Result<Value, String> {
    let resp = body
        .as_ref()
        .and_then(|b| b.get("response"))
        .and_then(|x| x.as_str())
        .unwrap_or("once");
    let decision = match resp {
        "always" => "always",
        "reject" => "reject",
        _ => "once",
    };
    let p = format!("/api/session/{sid}/permission/{pid}/reply");
    let (st, data) = oc
        .http_raw("POST", &p, Some(json!({"decision": decision})))
        .await?;
    if st == 404 {
        // 手机端依赖这个文案判断「权限已被处理」
        return Err(format!(
            "HTTP 404 /session/{sid}/permissions/{pid} (Permission request not found)"
        ));
    }
    if st >= 300 {
        return Err(http_err(st, &p, &data));
    }
    Ok(json!(true))
}

async fn form_fields(oc: &OpenCodeClient, sid: &str, fid: &str) -> Result<Vec<Value>, String> {
    if let Ok(m) = FORMS.lock() {
        if let Some(e) = m.get(fid) {
            return Ok(e.fields.clone());
        }
    }
    let p = format!("/api/session/{sid}/form/{fid}");
    let (st, data) = oc.http_raw("GET", &p, None).await?;
    if st >= 300 {
        return Err(http_err(st, &p, &data));
    }
    Ok(data
        .pointer("/data/fields")
        .and_then(|f| f.as_array())
        .cloned()
        .unwrap_or_default())
}

/// 结构化问题表单答复：answers 为完整字段 Map（key → 值），原样提交给 v2 form/reply。
async fn question_answer(
    oc: &OpenCodeClient,
    sid: &str,
    fid: &str,
    body: &Option<Value>,
) -> Result<Value, String> {
    let answers = body
        .as_ref()
        .and_then(|b| b.get("answers"))
        .cloned()
        .unwrap_or_else(|| json!({}));
    let p = format!("/api/session/{sid}/form/{fid}/reply");
    let (st, data) = oc
        .http_raw("POST", &p, Some(json!({"answer": answers})))
        .await?;
    if st == 404 {
        return Err(format!(
            "HTTP 404 /session/{sid}/questions/{fid} (Question request not found)"
        ));
    }
    if st >= 300 {
        return Err(http_err(st, &p, &data));
    }
    if let Ok(mut m) = FORMS.lock() {
        m.remove(fid);
    }
    Ok(json!(true))
}

/// 取消问题表单：等价于桌面端取消 question；已不存在视为已处理。
async fn question_cancel(oc: &OpenCodeClient, sid: &str, fid: &str) -> Result<Value, String> {
    let p = format!("/api/session/{sid}/form/{fid}");
    let (st, data) = oc.http_raw("DELETE", &p, None).await?;
    if st >= 300 && st != 404 {
        return Err(http_err(st, &p, &data));
    }
    if let Ok(mut m) = FORMS.lock() {
        m.remove(fid);
    }
    Ok(json!(true))
}

/// v2 的 question（form）→ 旧版手机端把它当权限卡片答复（兼容路径）：
/// 文本答案映射到第一个字段；取消则 DELETE 表单。
async fn form_reply(
    oc: &OpenCodeClient,
    sid: &str,
    fid: &str,
    body: &Option<Value>,
) -> Result<Value, String> {
    let resp = body
        .as_ref()
        .and_then(|b| b.get("response"))
        .and_then(|x| x.as_str())
        .unwrap_or("");
    if resp == "reject" {
        let p = format!("/api/session/{sid}/form/{fid}");
        let (st, data) = oc.http_raw("DELETE", &p, None).await?;
        if st >= 300 && st != 404 {
            return Err(http_err(st, &p, &data));
        }
        if let Ok(mut m) = FORMS.lock() {
            m.remove(fid);
        }
        return Ok(json!(true));
    }
    let fields = form_fields(oc, sid, fid).await?;
    let field = fields.first().cloned().unwrap_or_else(|| json!({}));
    let key = field
        .get("key")
        .and_then(|k| k.as_str())
        .unwrap_or("answer");
    let ftype = field
        .get("type")
        .and_then(|t| t.as_str())
        .unwrap_or("string");
    // 有固定选项时，把用户输入的 label/值映射到 option.value
    let mut text = resp.to_string();
    if let Some(opts) = field.get("options").and_then(|o| o.as_array()) {
        if let Some(hit) = opts.iter().find(|o| {
            o.get("label").and_then(|x| x.as_str()) == Some(resp)
                || o.get("value").and_then(|x| x.as_str()) == Some(resp)
        }) {
            if let Some(v) = hit.get("value").and_then(|x| x.as_str()) {
                text = v.to_string();
            }
        }
    }
    let value = match ftype {
        "multiselect" => json!([text]),
        "boolean" => json!(matches!(text.as_str(), "true" | "yes" | "1" | "是" | "同意")),
        "number" | "integer" => json!(text.parse::<f64>().unwrap_or(0.0)),
        _ => json!(text),
    };
    let p = format!("/api/session/{sid}/form/{fid}/reply");
    let (st, data) = oc
        .http_raw("POST", &p, Some(json!({"answer": {key: value}})))
        .await?;
    if st == 404 {
        return Err(format!(
            "HTTP 404 /session/{sid}/permissions/{fid} (Permission request not found)"
        ));
    }
    if st >= 300 {
        return Err(http_err(st, &p, &data));
    }
    if let Ok(mut m) = FORMS.lock() {
        m.remove(fid);
    }
    Ok(json!(true))
}

async fn rename_session(
    oc: &OpenCodeClient,
    sid: &str,
    body: &Option<Value>,
) -> Result<Value, String> {
    let title = body
        .as_ref()
        .and_then(|b| b.get("title"))
        .and_then(|t| t.as_str())
        .unwrap_or("");
    if title.is_empty() {
        return Ok(json!(true));
    }
    let p = format!("/api/session/{sid}");
    let (st, data) = oc
        .http_raw("PATCH", &p, Some(json!({"title": title})))
        .await?;
    if st >= 300 {
        return Err(http_err(st, &p, &data));
    }
    Ok(json!(true))
}

/// `/agent/models`：v2 `/api/model` → 手机端扁平模型列表
pub async fn models(oc: &OpenCodeClient) -> Result<Value, String> {
    let (st, data) = oc.http_raw("GET", "/api/model", None).await?;
    if st >= 300 {
        return Err(http_err(st, "/api/model", &data));
    }
    let mut out: Vec<Value> = Vec::new();
    let empty = Vec::new();
    let rows = data
        .get("data")
        .and_then(|d| d.as_array())
        .unwrap_or(&empty);
    for m in rows {
        if m.get("type").and_then(|t| t.as_str()) != Some("chat") {
            continue;
        }
        if m.pointer("/capabilities/tools").and_then(|t| t.as_bool()) == Some(false) {
            continue;
        }
        let mid = m
            .get("modelID")
            .or_else(|| m.get("id"))
            .and_then(|x| x.as_str())
            .unwrap_or("");
        let pid = m
            .get("providerID")
            .and_then(|x| x.as_str())
            .unwrap_or("");
        if mid.is_empty() || pid.is_empty() {
            continue;
        }
        let name = m.get("name").and_then(|x| x.as_str()).unwrap_or(mid);
        let mut variants = serde_json::Map::new();
        if let Some(vs) = m.get("variants").and_then(|x| x.as_array()) {
            for v in vs {
                if let Some(id) = v.get("id").and_then(|x| x.as_str()) {
                    variants.insert(id.to_string(), json!({}));
                }
            }
        }
        out.push(json!({
            "providerID": pid,
            "modelID": mid,
            "name": name,
            "variants": variants,
        }));
    }
    Ok(Value::Array(out))
}

// ---------- 事件翻译 ----------

fn v1(event_type: &str, properties: Value) -> Value {
    json!({"type": event_type, "properties": properties})
}

fn sid_of(d: &Value) -> &str {
    d.get("sessionID").and_then(|x| x.as_str()).unwrap_or("")
}

fn mid_of(d: &Value) -> &str {
    d.get("assistantMessageID")
        .and_then(|x| x.as_str())
        .unwrap_or("")
}

fn ordinal_of(d: &Value) -> u64 {
    d.get("ordinal").and_then(|x| x.as_u64()).unwrap_or(0)
}

pub struct EventAdapter {
    /// 已经发过 message.created 的消息 id
    messages: HashSet<String>,
    /// 工具 part id → 工具名
    tool_names: HashMap<String, String>,
    /// 工具 part id → 已解析的 input
    tool_inputs: HashMap<String, Value>,
}

impl EventAdapter {
    pub fn new() -> Self {
        EventAdapter {
            messages: HashSet::new(),
            tool_names: HashMap::new(),
            tool_inputs: HashMap::new(),
        }
    }

    fn ensure_message(&mut self, sid: &str, mid: &str, created: Value) -> Vec<Value> {
        if mid.is_empty() || !self.messages.insert(mid.to_string()) {
            return Vec::new();
        }
        vec![v1(
            "message.created",
            json!({
                "sessionID": sid,
                "info": {"id": mid, "role": "assistant", "time": {"created": created}},
            }),
        )]
    }

    pub fn translate(&mut self, ev: &Value) -> Vec<Value> {
        let t = ev.get("type").and_then(|x| x.as_str()).unwrap_or("");
        let d = ev.get("data").unwrap_or(&Value::Null);
        let sid = sid_of(d);
        let mid = mid_of(d);
        let created = ev.get("created").cloned().unwrap_or(json!(0));
        match t {
            "session.execution.started" => vec![v1(
                "session.status",
                json!({"sessionID": sid, "status": {"type": "busy"}}),
            )],
            "session.step.started" => self.ensure_message(sid, mid, created),
            "session.text.started" | "session.reasoning.started" => {
                let kind = if t.contains("reasoning") {
                    "reasoning"
                } else {
                    "text"
                };
                let pid = format!("{mid}:{kind}:{}", ordinal_of(d));
                let mut out = self.ensure_message(sid, mid, created);
                out.push(v1(
                    "message.part.updated",
                    json!({
                        "sessionID": sid,
                        "part": {
                            "id": pid,
                            "type": kind,
                            "text": "",
                            "messageID": mid,
                        },
                    }),
                ));
                out
            }
            "session.text.delta" | "session.reasoning.delta" => {
                let kind = if t.contains("reasoning") {
                    "reasoning"
                } else {
                    "text"
                };
                let pid = format!("{mid}:{kind}:{}", ordinal_of(d));
                vec![v1(
                    "message.part.delta",
                    json!({
                        "sessionID": sid,
                        "messageID": mid,
                        "partID": pid,
                        "delta": d.get("delta").cloned().unwrap_or(json!("")),
                    }),
                )]
            }
            "session.text.ended" | "session.reasoning.ended" => {
                let kind = if t.contains("reasoning") {
                    "reasoning"
                } else {
                    "text"
                };
                let pid = format!("{mid}:{kind}:{}", ordinal_of(d));
                let mut out = self.ensure_message(sid, mid, created);
                out.push(v1(
                    "message.part.updated",
                    json!({
                        "sessionID": sid,
                        "part": {
                            "id": pid,
                            "type": kind,
                            "text": d.get("text").cloned().unwrap_or(json!("")),
                            "messageID": mid,
                        },
                    }),
                ));
                out
            }
            "session.tool.input.started" => {
                let id = d.get("id").and_then(|x| x.as_str()).unwrap_or("");
                let name = d.get("name").and_then(|x| x.as_str()).unwrap_or("tool");
                if id.is_empty() {
                    return Vec::new();
                }
                self.tool_names.insert(id.to_string(), name.to_string());
                self.tool_inputs.insert(id.to_string(), json!({}));
                let mut out = self.ensure_message(sid, mid, created);
                out.push(v1(
                    "message.part.updated",
                    json!({
                        "sessionID": sid,
                        "part": {
                            "id": id,
                            "type": "tool",
                            "tool": name,
                            "state": {"status": "pending", "input": {}},
                            "messageID": mid,
                        },
                    }),
                ));
                out
            }
            "session.tool.called" => {
                let id = d.get("id").and_then(|x| x.as_str()).unwrap_or("");
                if id.is_empty() {
                    return Vec::new();
                }
                let input = d.get("input").cloned().unwrap_or(json!({}));
                self.tool_inputs.insert(id.to_string(), input.clone());
                let name = self
                    .tool_names
                    .get(id)
                    .cloned()
                    .unwrap_or_else(|| "tool".to_string());
                vec![v1(
                    "message.part.updated",
                    json!({
                        "sessionID": sid,
                        "part": {
                            "id": id,
                            "type": "tool",
                            "tool": name,
                            "state": {"status": "running", "input": input},
                            "messageID": mid,
                        },
                    }),
                )]
            }
            "session.tool.progress" => {
                let id = d.get("id").and_then(|x| x.as_str()).unwrap_or("");
                if id.is_empty() {
                    return Vec::new();
                }
                let input = self
                    .tool_inputs
                    .get(id)
                    .cloned()
                    .unwrap_or(json!({}));
                let name = self
                    .tool_names
                    .get(id)
                    .cloned()
                    .unwrap_or_else(|| "tool".to_string());
                vec![v1(
                    "message.part.updated",
                    json!({
                        "sessionID": sid,
                        "part": {
                            "id": id,
                            "type": "tool",
                            "tool": name,
                            "state": {
                                "status": "running",
                                "input": input,
                                "metadata": d.get("metadata").cloned().unwrap_or(Value::Null),
                            },
                            "messageID": mid,
                        },
                    }),
                )]
            }
            "session.tool.success" | "session.tool.failed" => {
                let id = d.get("id").and_then(|x| x.as_str()).unwrap_or("");
                if id.is_empty() {
                    return Vec::new();
                }
                let input = self
                    .tool_inputs
                    .get(id)
                    .cloned()
                    .unwrap_or(json!({}));
                let name = self
                    .tool_names
                    .get(id)
                    .cloned()
                    .unwrap_or_else(|| "tool".to_string());
                let ok = t == "session.tool.success";
                let mut state = json!({
                    "status": if ok { "completed" } else { "error" },
                    "input": input,
                });
                if let Some(content) = d.get("content") {
                    state["content"] = content.clone();
                }
                if let Some(meta) = d.get("metadata") {
                    state["metadata"] = meta.clone();
                }
                if !ok {
                    if let Some(err) = d.get("error") {
                        state["error"] = err.clone();
                    }
                }
                vec![v1(
                    "message.part.updated",
                    json!({
                        "sessionID": sid,
                        "part": {
                            "id": id,
                            "type": "tool",
                            "tool": name,
                            "state": state,
                            "messageID": mid,
                        },
                    }),
                )]
            }
            "session.execution.succeeded" | "session.execution.interrupted" => vec![
                v1(
                    "session.status",
                    json!({"sessionID": sid, "status": {"type": "idle"}}),
                ),
                v1("session.idle", json!({"sessionID": sid})),
            ],
            "session.execution.failed" => vec![v1(
                "session.error",
                json!({
                    "sessionID": sid,
                    "error": d.get("error").cloned().unwrap_or_else(|| d.clone()),
                }),
            )],
            "session.status" => vec![v1(
                "session.status",
                json!({
                    "sessionID": sid,
                    "status": d.get("status").cloned().unwrap_or(Value::Null),
                }),
            )],
            "session.idle" => vec![v1("session.idle", json!({"sessionID": sid}))],
            "permission.asked" => {
                let mut p = serde_json::Map::new();
                p.insert("id".into(), d.get("id").cloned().unwrap_or(Value::Null));
                p.insert("sessionID".into(), json!(sid));
                p.insert(
                    "permission".into(),
                    d.get("action").cloned().unwrap_or(json!("unknown")),
                );
                p.insert(
                    "patterns".into(),
                    d.get("resources").cloned().unwrap_or(json!([])),
                );
                p.insert(
                    "userText".into(),
                    d.get("message").cloned().unwrap_or(Value::Null),
                );
                // metadata 为空时不要塞 {}，让手机端回退到 patterns 显示资源
                if let Some(m) = d.get("metadata") {
                    let has = m.as_object().map(|o| !o.is_empty()).unwrap_or(false);
                    if has {
                        p.insert("metadata".into(), m.clone());
                    }
                }
                vec![v1("permission.asked", Value::Object(p))]
            }
            "permission.replied" => {
                // v2 事件字段是 requestID，不是 id
                let pid = d
                    .get("requestID")
                    .or_else(|| d.get("id"))
                    .cloned()
                    .unwrap_or(Value::Null);
                vec![v1(
                    "permission.replied",
                    json!({"id": pid, "sessionID": sid}),
                )]
            }
            "session.inbox.enqueued" => {
                let inbox = d
                    .get("inboxID")
                    .and_then(|x| x.as_str())
                    .unwrap_or("");
                let text = d
                    .pointer("/item/payload/text")
                    .and_then(|x| x.as_str())
                    .unwrap_or("");
                if inbox.is_empty() || text.is_empty() {
                    return Vec::new();
                }
                vec![
                    v1(
                        "message.created",
                        json!({
                            "sessionID": sid,
                            "info": {
                                "id": inbox,
                                "role": "user",
                                "time": {"created": created},
                            },
                        }),
                    ),
                    v1(
                        "message.part.updated",
                        json!({
                            "sessionID": sid,
                            "part": {
                                "id": format!("{inbox}:text:0"),
                                "type": "text",
                                "text": text,
                                "messageID": inbox,
                            },
                        }),
                    ),
                ]
            }
            "form.created" => {
                let form = d.get("form").cloned().unwrap_or(Value::Null);
                let fid = form.get("id").and_then(|x| x.as_str()).unwrap_or("");
                let fsid = form
                    .get("sessionID")
                    .and_then(|x| x.as_str())
                    .unwrap_or("");
                let title = form.get("title").and_then(|x| x.as_str()).unwrap_or("");
                let fields = form.get("fields").cloned().unwrap_or(json!([]));
                if fid.is_empty() {
                    return Vec::new();
                }
                let field_vec = fields.as_array().cloned().unwrap_or_default();
                if let Ok(mut m) = FORMS.lock() {
                    m.insert(
                        fid.to_string(),
                        FormCacheEntry {
                            fields: field_vec,
                        },
                    );
                }
                // 结构化问题事件：完整字段交给手机端渲染表单
                vec![v1(
                    "question.asked",
                    json!({
                        "id": fid,
                        "sessionID": fsid,
                        "title": title,
                        "metadata": form.get("metadata").cloned().unwrap_or(json!({})),
                        "fields": fields.clone(),
                    }),
                )]
            }
            "form.replied" | "form.cancelled" => {
                let fid = d.get("id").and_then(|x| x.as_str()).unwrap_or("");
                let fsid = d
                    .get("sessionID")
                    .and_then(|x| x.as_str())
                    .unwrap_or("");
                if fid.is_empty() {
                    return Vec::new();
                }
                if let Ok(mut m) = FORMS.lock() {
                    m.remove(fid);
                }
                vec![v1(
                    "question.replied",
                    json!({"id": fid, "sessionID": fsid}),
                )]
            }
            _ => Vec::new(),
        }
    }
}

/// 订阅 v2 `/api/event`，把事件翻译成手机端认识的 v1 事件。
pub async fn stream_events(
    url: String,
    password: String,
    dir: String,
    tx: mpsc::UnboundedSender<Value>,
) {
    let client = reqwest::Client::new();
    let url = format!("{}/api/event", normalize_url(&url));
    let mut req = client.get(&url);
    if !password.is_empty() {
        req = req.header("Authorization", auth_header(&password));
    }
    // v2 的 /api/event 是全局事件流；不要带 x-opencode-directory，
    // 否则只能收到该目录的事件（手机可能查看其它目录的历史会话）。
    let _ = dir;
    let res = match req.send().await {
        Ok(r) => r,
        Err(_) => return,
    };
    if !res.status().is_success() {
        return;
    }
    let stream = res.bytes_stream();
    let mut stream = Box::pin(stream);
    use futures_util::StreamExt;
    let mut buf = String::new();
    let mut adapter = EventAdapter::new();
    loop {
        let chunk = tokio::select! {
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
                        for out in adapter.translate(&ev) {
                            let _ = tx.send(out);
                        }
                    }
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::agent::{discover, ApiMode, OpenCodeClient};

    fn ev(t: &str, data: Value) -> Value {
        json!({"id":"evt_test","created":1000,"type":t,"data":data})
    }

    #[test]
    fn translates_stream_and_tool_events() {
        let mut a = EventAdapter::new();
        let sid = "ses_test";
        let mid = "msg_assistant";
        let out = a.translate(&ev(
            "session.step.started",
            json!({"sessionID": sid, "assistantMessageID": mid}),
        ));
        assert_eq!(out[0]["type"], "message.created");
        assert_eq!(out[0]["properties"]["info"]["id"], mid);

        let out = a.translate(&ev(
            "session.text.started",
            json!({"sessionID": sid, "assistantMessageID": mid, "ordinal": 0}),
        ));
        assert_eq!(out[0]["type"], "message.part.updated");
        let pid = out[0]["properties"]["part"]["id"].as_str().unwrap().to_string();
        assert_eq!(pid, format!("{mid}:text:0"));

        let out = a.translate(&ev(
            "session.text.delta",
            json!({"sessionID": sid, "assistantMessageID": mid, "ordinal": 0, "delta": "好"}),
        ));
        assert_eq!(out[0]["type"], "message.part.delta");
        assert_eq!(out[0]["properties"]["partID"], pid);

        // 工具：input.started 记住名字 → called 带 input → success 带结果
        let tid = "prt_tool";
        a.translate(&ev(
            "session.tool.input.started",
            json!({"sessionID": sid, "assistantMessageID": mid, "id": tid, "name": "bash"}),
        ));
        let out = a.translate(&ev(
            "session.tool.called",
            json!({"sessionID": sid, "assistantMessageID": mid, "id": tid, "input": {"command": "echo ok"}}),
        ));
        assert_eq!(out[0]["properties"]["part"]["tool"], "bash");
        assert_eq!(out[0]["properties"]["part"]["state"]["status"], "running");

        let out = a.translate(&ev(
            "session.tool.success",
            json!({"sessionID": sid, "assistantMessageID": mid, "id": tid,
                   "content": [{"type": "text", "text": "ok"}],
                   "metadata": {"status": "completed"}}),
        ));
        assert_eq!(out[0]["properties"]["part"]["state"]["status"], "completed");
        assert_eq!(
            out[0]["properties"]["part"]["state"]["input"]["command"],
            "echo ok"
        );

        let out = a.translate(&ev("session.execution.succeeded", json!({"sessionID": sid})));
        assert!(out.iter().any(|e| e["type"] == "session.idle"));
    }

    #[test]
    fn maps_user_and_assistant_history() {
        let data = json!({"data": [
            {"id": "msg_a", "type": "assistant", "time": {"created": 2},
             "content": [
                {"type": "reasoning", "text": "想"},
                {"type": "text", "text": "答"},
                {"type": "tool", "id": "prt_1", "name": "bash",
                 "state": {"status": "completed", "input": {"command": "ls"}}}
             ]},
            {"id": "msg_u", "type": "user", "time": {"created": 1}, "text": "你好"},
            {"id": "msg_idle", "type": "idle", "time": {"created": 3}}
        ]});
        let out = map_messages(&data);
        let arr = out.as_array().unwrap();
        assert_eq!(arr.len(), 2); // idle 被过滤
        assert_eq!(arr[0]["info"]["role"], "user");
        assert_eq!(arr[0]["parts"][0]["text"], "你好");
        assert_eq!(arr[1]["info"]["role"], "assistant");
        assert_eq!(arr[1]["parts"][0]["type"], "reasoning");
        assert_eq!(arr[1]["parts"][1]["type"], "text");
        assert_eq!(arr[1]["parts"][2]["type"], "tool");
    }

    #[test]
    fn maps_attachment_parts() {
        let data = json!({"data": [
            {"id": "msg_a", "type": "assistant", "time": {"created": 2}, "content": [
                {"type": "text", "text": "看这张图"},
                {"type": "image", "filename": "shot.png", "mime": "image/png", "path": "/tmp/shot.png", "size": 123}
            ]},
            {"id": "msg_u", "type": "user", "time": {"created": 1}, "text": "看图",
             "content": [{"type": "file", "filename": "doc.pdf", "mime": "application/pdf", "url": "https://x/y.pdf"}]}
        ]});
        let out = map_messages(&data);
        let arr = out.as_array().unwrap();
        assert_eq!(arr[0]["parts"][1]["type"], "attachment");
        assert_eq!(arr[0]["parts"][1]["attachment"]["name"], "doc.pdf");
        assert_eq!(arr[1]["parts"][1]["type"], "attachment");
        assert_eq!(arr[1]["parts"][1]["attachment"]["path"], "/tmp/shot.png");
        assert_eq!(arr[1]["parts"][1]["attachment"]["source"], "desktop");
    }

    #[test]
    fn maps_error_parts() {
        let data = json!({"data": [
            {"id": "msg_err", "type": "assistant", "time": {"created": 2},
             "error": {"message": "模型额度不足"}}
        ]});
        let out = map_messages(&data);
        let arr = out.as_array().unwrap();
        assert_eq!(arr[0]["parts"][0]["type"], "error");
        assert_eq!(arr[0]["parts"][0]["text"], "模型额度不足");
    }

    #[test]
    fn translates_permission_events() {
        let mut a = EventAdapter::new();
        let out = a.translate(&ev(
            "permission.asked",
            json!({
                "id": "per_1", "sessionID": "ses_1", "action": "external_directory",
                "resources": ["/tmp/x/*"], "save": ["/tmp/x/*"],
                "source": {"type": "tool", "messageID": "msg_1", "id": "call_1"}
            }),
        ));
        assert_eq!(out[0]["type"], "permission.asked");
        assert_eq!(out[0]["properties"]["permission"], "external_directory");
        assert_eq!(out[0]["properties"]["patterns"][0], "/tmp/x/*");
        // metadata 为空时省略，手机端会回退显示 patterns
        assert!(out[0]["properties"].get("metadata").is_none());

        let out = a.translate(&ev(
            "permission.replied",
            json!({"sessionID": "ses_1", "requestID": "per_1", "reply": "once"}),
        ));
        assert_eq!(out[0]["type"], "permission.replied");
        assert_eq!(out[0]["properties"]["id"], "per_1");
    }

    #[test]
    fn translates_form_to_question() {
        let mut a = EventAdapter::new();
        let out = a.translate(&ev(
            "form.created",
            json!({"form": {
                "id": "frm_1", "sessionID": "ses_1", "title": "选颜色",
                "fields": [
                    {"key": "color", "type": "string", "title": "颜色",
                     "options": [{"value": "blue", "label": "蓝色"}]},
                    {"key": "confirm", "type": "boolean", "title": "确认", "required": true}
                ]
            }}),
        ));
        assert_eq!(out[0]["type"], "question.asked");
        assert_eq!(out[0]["properties"]["id"], "frm_1");
        assert_eq!(out[0]["properties"]["sessionID"], "ses_1");
        assert_eq!(out[0]["properties"]["title"], "选颜色");
        assert_eq!(out[0]["properties"]["fields"][0]["key"], "color");
        assert_eq!(out[0]["properties"]["fields"][1]["type"], "boolean");

        let out = a.translate(&ev(
            "form.replied",
            json!({"id": "frm_1", "sessionID": "ses_1", "answer": {"color": "blue"}}),
        ));
        assert_eq!(out[0]["type"], "question.replied");
    }

    /// 真实连接本机 OpenCode 桌面版（需要它正在运行）：
    /// `cargo test --lib live_v2_roundtrip -- --ignored --nocapture`
    #[tokio::test]
    #[ignore]
    async fn live_v2_roundtrip() {
        let dir = std::env::var("LQ_V2_TEST_DIR").unwrap_or_else(|_| "/tmp/lq_v2_test".into());
        let found = discover(&dir, "")
            .await
            .expect("未发现本机 opencode");
        assert_eq!(found.mode, ApiMode::V2);
        println!("found {} {:?}", found.url, found.mode);
        let oc = OpenCodeClient::new(found.url.clone(), found.password.clone(), dir.clone());
        let sessions = request(&oc, "GET", "/session", None).await.unwrap();
        assert!(sessions.is_array());
        println!("sessions={}", sessions.as_array().unwrap().len());
        let models = models(&oc).await.unwrap();
        assert!(!models.as_array().unwrap().is_empty());
        println!("models={}", models.as_array().unwrap().len());
        let status = request(&oc, "GET", "/session/status", None).await.unwrap();
        assert!(status.is_object());

        // 完整链路：SSE → 建会话 → 发消息 → 翻译后的事件 → 历史消息
        let (tx, mut rx) = mpsc::unbounded_channel();
        let (u, p) = (found.url.clone(), found.password.clone());
        tokio::spawn(async move {
            stream_events(u, p, dir.clone(), tx).await;
        });
        tokio::time::sleep(tokio::time::Duration::from_secs(1)).await;

        let s = request(
            &oc,
            "POST",
            "/session",
            Some(json!({"title": "adapter live test"})),
        )
        .await
        .unwrap();
        let id = s["id"].as_str().unwrap().to_string();
        request(
            &oc,
            "POST",
            &format!("/session/{id}/prompt_async"),
            Some(json!({"parts": [{"type": "text", "text": "Reply with exactly: ok"}]})),
        )
        .await
        .unwrap();

        let mut kinds: std::collections::HashSet<String> = std::collections::HashSet::new();
        let deadline = tokio::time::Instant::now() + tokio::time::Duration::from_secs(45);
        while tokio::time::Instant::now() < deadline {
            match tokio::time::timeout(tokio::time::Duration::from_secs(5), rx.recv()).await {
                Ok(Some(v)) => {
                    let t = v["type"].as_str().unwrap_or("").to_string();
                    if v["properties"]["sessionID"].as_str() == Some(id.as_str()) {
                        kinds.insert(t.clone());
                    }
                    if t == "session.idle" {
                        break;
                    }
                }
                Ok(None) => break,
                Err(_) => continue,
            }
        }
        println!("translated events: {:?}", kinds);
        assert!(kinds.contains("message.created"), "no message.created");
        assert!(
            kinds.contains("message.part.delta") || kinds.contains("message.part.updated"),
            "no part update"
        );
        assert!(kinds.contains("session.idle"), "no session.idle");

        let msgs = request(&oc, "GET", &format!("/session/{id}/message?limit=50"), None)
            .await
            .unwrap();
        println!("history messages={}", msgs.as_array().unwrap().len());

        // form（question）：多字段 + 选项 + 必填 → 结构化 answers 答复 → 状态 answered
        let (_, created) = oc
            .http_raw(
                "POST",
                &format!("/api/session/{id}/form"),
                Some(json!({
                    "title": "测试提问",
                    "fields": [
                        {"key": "plan", "type": "string", "title": "方案", "required": true,
                         "options": [{"value": "blue", "label": "蓝色"}, {"value": "red", "label": "红色"}],
                         "custom": false},
                        {"key": "confirm", "type": "boolean", "title": "确认", "required": true}
                    ]
                })),
            )
            .await
            .unwrap();
        let fid = created["data"]["id"].as_str().unwrap().to_string();
        // 缺必填字段应被拒绝（验证后端校验与错误透传）
        let err = request(
            &oc,
            "POST",
            &format!("/session/{id}/questions/{fid}/answer"),
            Some(json!({"answers": {"plan": "blue"}})),
        )
        .await
        .unwrap_err();
        println!("missing field err={err}");
        assert!(err.contains("Missing required form field"));
        // 完整字段答复成功
        request(
            &oc,
            "POST",
            &format!("/session/{id}/questions/{fid}/answer"),
            Some(json!({"answers": {"plan": "blue", "confirm": true}})),
        )
        .await
        .unwrap();
        let (_, detail) = oc
            .http_raw("GET", &format!("/api/session/{id}/form/{fid}"), None)
            .await
            .unwrap();
        let state = detail.pointer("/data/state/status").and_then(|x| x.as_str());
        println!("form state={state:?}");
        assert_eq!(state, Some("answered"));

        // 取消路径：新建表单后走新的 questions DELETE 指令
        let (_, created2) = oc
            .http_raw(
                "POST",
                &format!("/api/session/{id}/form"),
                Some(json!({
                    "title": "取消测试",
                    "fields": [{"key": "ans", "type": "string", "title": "答案"}]
                })),
            )
            .await
            .unwrap();
        let fid2 = created2["data"]["id"].as_str().unwrap().to_string();
        request(
            &oc,
            "DELETE",
            &format!("/session/{id}/questions/{fid2}"),
            None,
        )
        .await
        .unwrap();

        let _ = oc
            .http_raw("DELETE", &format!("/api/session/{id}"), None)
            .await;
    }

    /// 真实连接本机 OpenCode 桌面版，仅验证 v2 question 结构化表单链路：
    /// 多字段必填校验 → 完整 answers 成功 → 取消 DELETE 成功。
    /// `LQ_V2_TEST_DIR=<valid dir> cargo test --lib live_v2_questions -- --ignored --nocapture`
    #[tokio::test]
    #[ignore]
    async fn live_v2_questions() {
        let dir = std::env::var("LQ_V2_TEST_DIR").unwrap_or_else(|_| {
            std::env::current_dir()
                .map(|p| p.to_string_lossy().to_string())
                .unwrap_or_else(|_| ".".into())
        });
        let found = discover(&dir, "").await.expect("未发现本机 opencode");
        assert_eq!(found.mode, ApiMode::V2);
        let oc = OpenCodeClient::new(found.url.clone(), found.password.clone(), dir);
        let s = request(
            &oc,
            "POST",
            "/session",
            Some(json!({"title": "adapter question live test"})),
        )
        .await
        .unwrap();
        let id = s["id"].as_str().unwrap().to_string();

        let (_, created) = oc
            .http_raw(
                "POST",
                &format!("/api/session/{id}/form"),
                Some(json!({
                    "title": "请选择方案",
                    "fields": [
                        {"key": "plan", "type": "string", "title": "方案", "required": true,
                         "options": [{"value": "A", "label": "方案A"}, {"value": "B", "label": "方案B"}],
                         "custom": false},
                        {"key": "confirm", "type": "boolean", "title": "确认", "required": true}
                    ]
                })),
            )
            .await
            .unwrap();
        let fid = created["data"]["id"].as_str().unwrap().to_string();

        let err = request(
            &oc,
            "POST",
            &format!("/session/{id}/questions/{fid}/answer"),
            Some(json!({"answers": {"plan": "A"}})),
        )
        .await
        .unwrap_err();
        assert!(err.contains("Missing required form field"), "{err}");

        request(
            &oc,
            "POST",
            &format!("/session/{id}/questions/{fid}/answer"),
            Some(json!({"answers": {"plan": "A", "confirm": true}})),
        )
        .await
        .unwrap();
        let (_, detail) = oc
            .http_raw("GET", &format!("/api/session/{id}/form/{fid}"), None)
            .await
            .unwrap();
        assert_eq!(
            detail.pointer("/data/state/status").and_then(|x| x.as_str()),
            Some("answered")
        );

        let (_, created2) = oc
            .http_raw(
                "POST",
                &format!("/api/session/{id}/form"),
                Some(json!({
                    "title": "取消测试",
                    "fields": [{"key": "ans", "type": "string", "title": "答案"}]
                })),
            )
            .await
            .unwrap();
        let fid2 = created2["data"]["id"].as_str().unwrap().to_string();
        question_cancel(&oc, &id, &fid2).await.unwrap();
        let (st, detail2) = oc
            .http_raw("GET", &format!("/api/session/{id}/form/{fid2}"), None)
            .await
            .unwrap();
        assert_eq!(st, 200);
        assert_eq!(
            detail2
                .pointer("/data/state/status")
                .and_then(|x| x.as_str()),
            Some("cancelled")
        );

        let _ = oc
            .http_raw("DELETE", &format!("/api/session/{id}"), None)
            .await;
    }
}
