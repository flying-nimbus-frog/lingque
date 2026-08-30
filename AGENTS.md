# AGENTS.md — 本仓库智能体约束

这些规则对所有智能体（AI 编码助手）生效，违反即视为事故。

## 提交与推送

- **禁止主动提交（commit）或推送（push）**。只有用户明确说"提交/推送"后才能执行。
- 提交前必须 `git status` / `git diff` 检查，只提交本次任务相关文件，绝不提交密钥（`.env` 等）。
- 提交信息用中文，风格参考历史提交（如 `feat(mobile): ...`、`fix(relay): ...`）。

## 改码防误伤（重要）

远程改动容易误伤在用功能，改码必须遵守以下安全边界，违反视为事故：

- **改码前先建分支**（可用 `git switch -c <feature-branch>`）。改坏/误伤直接 `git checkout` 回基线，避免污染可用代码；除非用户明确要求，否则不要在主分支上直接改。
- **只改本次任务相关文件**。下手前先用 `git status` / `git diff` 看清改动范围，不顺手改无关文件、不删可用功能、不动公共模块接口。
- **改完必须自查 diff 并验证**：`git status` + `git diff` 核对改动；跑项目自带的检查（`desktop`: `tsc`/`tauri build`；`mobile`: `flutter analyze`/`flutter build`）确认零问题，能跑好再收尾。
- **大改动先问范围**：重构或批量改码时，先向用户确认「改哪些文件/影响哪些功能」，征得同意再动手，必要时用 question 在手机端确认。
- **不引入风险操作**：未经明确授权，不 `git push`、不批量删改、不改公共配置（`.env`/`Info.plist`/`AndroidManifest.xml` 敏感项）。
- 若改出问题且未提交：用 `git diff` 还原或 `git checkout -- <file>`；已提交则用 `git reset --hard <基线>` 回到回滚锚点。

## 品牌与 logo（唯一来源，重要）

- **logo 唯一来源：本仓库 `docs/logo/`**，所有图标/宣传图只从这里取，禁止在别处引入或保留其它设计稿。
- App 图标用 `docs/logo/app-icon-no-text.png`（无文字版）；登录页/宣传位可用带字版 `lingque_logo.*` 或 `app-icon.png`。
- 修改应用名/品牌时，iOS（`Info.plist`）与 Android（`AndroidManifest.xml`）两套显示名要同步改。

## 手机端构建与安装（iOS）

- 产品名：`灵雀 Lingque`（包名 `net.zhileai.lingque`，个人 Team `YOUR_TEAM_ID`）。
- 构建：`flutter analyze` 零问题后 `flutter build ios --release`。
- **安装一律用升级式**（`xcrun devicectl device install app`，不卸载），否则登录态（shared_preferences）会丢；禁止自定义 uninstall 后再装。
- 免费开发者证书有效期 7 天，到期需重新签名安装。

## 手机远控要点

- 配对标准方向：电脑出码 → 手机「设备」页点「配对」输码（按设备 ID 配对接口）；「添加设备」（反向出码）是废弃路径，勿引导。
- 聊天发送必须乐观回显（用户消息本地先上屏），不得等电脑回推。
- WebSocket 必须带看门狗（22s 无消息自动重连），避免 iOS 后台挂起后指令干等。

## 部署与运行环境

### 桌面端（Tauri）

| 项目 | 值 |
|------|-----|
| App 路径 | `/Applications/Lingque.app`（显示名「灵雀 Lingque」） |
| 二进制 | `/Applications/Lingque.app/Contents/MacOS/desktop` |
| Bundle ID | `net.zhileai.lingque`（与移动端一致） |
| 配置文件 | `~/Library/Application Support/net.zhileai.lingque/config.json` |
| 源码 | `desktop/src-tauri/` |
| 构建 | `cd desktop && PATH="/usr/bin:/bin:/usr/sbin:/sbin:$PATH" npx tauri build`（完整打包，含前端资源+签名；**勿**只跑 `cargo build --release` 再手动 `cp` 单个二进制） |
| 安装 | `rm -rf /Applications/Lingque.app && ditto desktop/src-tauri/target/release/bundle/macos/Lingque.app /Applications/Lingque.app`（用完整 `.app` 整包替换，`ditto` 保留签名/拓展属性；**勿**只替换 `Contents/MacOS/desktop`） |
| 重启 | `pkill -f Lingque && open /Applications/Lingque.app` |
| 排障文档 | 打包/白屏/`failed to run xattr` 等问题优先看 `docs/DESKTOP-TROUBLESHOOTING.md` |
| Xcode Team | `YOUR_TEAM_ID` |
| 证书 | `Apple Development: support@zhileai.net`（免费，7天有效） |

配置文件关键字段：
```json
{
  "relay_url": "https://relay.zhileai.net",
  "email": "...",
  "token": "JWT...",
  "device_token": "dt_...",
  "opencode_model": "",
  "opencode_variant": "high",
  "agent_dir": "/Users/example/PycharmProjects"
}
```

### opencode serve

| 项目 | 值 |
|------|-----|
| 路径 | `~/.bun/bin/opencode` |
| 端口 | `4097`（固定，桌面端启动时自动拉起） |
| 密码 | 动态生成，格式 `oc-remote-{timestamp}` |
| 获取密码 | `ps eww $(pgrep -f "opencode serve") \| grep OPENCODE_SERVER_PASSWORD` |
| 测试 API | `curl -u "opencode:<密码>" http://127.0.0.1:4097/global/health` |
| 模型列表 | `curl -u "opencode:<密码>" http://127.0.0.1:4097/provider` |

### Relay 中继

| 项目 | 值 |
|------|-----|
| 生产环境 | `https://relay.zhileai.net`（桌面端/手机端默认连接） |
| 本地测试 | `cd relay && python3 main.py`（端口 8011，需设环境变量） |
| 本地日志 | `/tmp/lq_relay_local.log`、`/tmp/lq_relay_local2.log` |
| 健康检查 | `curl http://127.0.0.1:8011/health` |

### 手机端（Flutter iOS）

| 项目 | 值 |
|------|-----|
| Bundle ID | `net.zhileai.lingque` |
| 源码 | `mobile/` |
| 构建 | `cd mobile && flutter clean && flutter pub get && flutter build ios --release` |
| 安装 | `xcrun devicectl device install app --device 9C393A20-05E0-5B46-9CF9-05BC753C2711 build/ios/iphoneos/Runner.app` |
| Device UUID | `9C393A20-05E0-5B46-9CF9-05BC753C2711`（iPhone 16） |
| analyze | `cd mobile && flutter analyze`（必须零问题再构建） |

**构建注意：** `ios/Runner/Runner.entitlements` 中 `aps-environment` 与免费证书不兼容，构建前需临时移除，构建后恢复：
```bash
# 构建前
cat > ios/Runner/Runner.entitlements << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict></dict></plist>
EOF
flutter build ios --release
# 构建后恢复
cat > ios/Runner/Runner.entitlements << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>aps-environment</key><string>development</string>
</dict></plist>
EOF
```

### 调试技巧

- **桌面端白屏/打包报错：** 先看 `docs/DESKTOP-TROUBLESHOOTING.md`（含 `failed to run xattr`、PATH 里假 `xattr` 的根因与解法）。
- **查看桌面端日志：** 从终端启动可看 stderr：`/Applications/Lingque.app/Contents/MacOS/desktop 2>&1`
- **手机发消息报"出错 opencode"：** 检查 `config.json` 中 `opencode_model` 是否为空；不为空时桌面端 `engine.rs:opencode_request()` 会尝试注入模型，若 provider 不存在则 opencode 报 `session.error`
- **模型列表不显示：** 手机端 `_load()` 调用 `GET /agent/models` → relay → 桌面端 → opencode `/provider`，任一环节断开都会导致 `_models` 为空
- **手机上出现多个同名 app：** 不同签名身份导致 iOS 视为不同 app，需手动删除多余的