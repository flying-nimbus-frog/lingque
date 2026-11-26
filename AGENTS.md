# AGENTS.md — 本仓库智能体约束

这些规则对所有智能体（AI 编码助手）生效，违反即视为事故。
> 通用安全改码流程见全局 skill `safe-edit`（改码时自动触发，含建分支/划范围/diff 自审/验证）；本文件只列本项目**特有**的约束。

## 提交与推送

- **禁止主动提交（commit）或推送（push）**。只有用户明确说"提交/推送"后才能执行。
- 提交前必须 `git status` / `git diff` 检查，只提交本次任务相关文件，绝不提交密钥（`.env` 等）。
- 提交信息用中文，风格参考历史提交（如 `feat(mobile): ...`、`fix(relay): ...`）。

## 品牌与 logo（唯一来源，重要）

- **logo 唯一来源：本仓库 `docs/logo/`**，所有图标/宣传图只从这里取，禁止在别处引入或保留其它设计稿。
- App 图标用 `docs/logo/app-icon-no-text.png`（无文字版）；登录页/宣传位可用带字版 `lingque_logo.*` 或 `app-icon.png`。
- 修改应用名/品牌时，iOS（`Info.plist`）与 Android（`AndroidManifest.xml`）两套显示名要同步改。

## 手机端构建与安装（iOS）

- 产品名：`灵雀 Lingque`（包名 `net.zhileai.lingque`，个人 Team `YOUR_TEAM_ID`）。
- 构建：`flutter analyze` 零问题后 `flutter build ios --release`。
- **安装一律用升级式**（`xcrun devicectl device install app`，不卸载），否则登录态（shared_preferences）会丢；禁止自定义 uninstall 后再装。
- **Apple Developer 个人付费账号**（$99/年，Team `YOUR_TEAM_ID`，邮箱 support@zhileai.net）——支持 TestFlight 与 App Store 上架能力；
  安装包 profile 有效期为一年（非 7 天），到期需重新生成签名安装。

## 手机远控要点

- 配对标准方向：电脑出码 → 手机「设备」页点「配对」输码（按设备 ID 配对接口）；「添加设备」（反向出码）是废弃路径，勿引导。
- 聊天发送必须乐观回显（用户消息本地先上屏），不得等电脑回推。
- WebSocket 必须带看门狗（22s 无消息自动重连），避免 iOS 后台挂起后指令干等。

## 部署与运行环境

### 桌面端（Tauri）

> **2026-11 起灵雀与 opencode 解绑**：桌面端不打包、不启动、不内嵌 opencode（无内嵌 Web UI、无 `opencode.exe` 资源）；opencode 由用户自行安装运行，灵雀只做连接桥（账号 / 配对 / 中继 / 指令转发）。
>
> **协议适配**：兼容两类服务——旧版 `opencode serve`（v1 `/session`）与官方 OpenCode 桌面版 2.x（v2 `/api/*`）。v2 由 `desktop/src-tauri/src/v2.rs` 做请求/响应/事件翻译，手机端无需改动。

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
| 证书 | `Apple Development: support@zhileai.net`（**Apple Developer 个人付费账号 $99/年**，证书一年有效） |

#### dmg 双架构构建（Apple Silicon + Intel，2026-08 已验证）

- **arm64**（本机默认）：`cd desktop && PATH="/usr/bin:/bin:/usr/sbin:/sbin:$PATH" npx tauri build`
  → `src-tauri/target/release/bundle/dmg/Lingque_<版本>_aarch64.dmg`
- **Intel x86_64**（本机交叉编译，无需 Intel 电脑）：
  ```bash
  rustup target add x86_64-apple-darwin
  cd desktop && PATH="/usr/bin:/bin:/usr/sbin:/sbin:$PATH" \
    npx tauri build --target x86_64-apple-darwin
  ```
  → `src-tauri/target/x86_64-apple-darwin/release/bundle/dmg/Lingque_<版本>_x64.dmg`
  **注意 Tauri 产物命名是 `x64`（不是 `x86_64`）**，官网下载链接必须同名。
- **不再需要 `fetch-opencode.mjs` / `OPENCODE_TARGET_ARCH`**（2026-11 解绑）：
  灵雀不再打包、不启动、不内嵌 opencode，双架构构建只编译前端 + Tauri 壳（产物几 MB）。
  历史「引擎架构错配 → 对话窗口白屏」问题随之消失，相关排查仅作档案保留。
- **GitHub Actions 兜底**（`.github/workflows/build-dmg.yml`，tag `v*` 或手动触发；macos-13=x64 / macos-14=arm64 矩阵）：
  - 踩过两个坑：① 忘了 `npm ci` → `npx tauri` not found（现在有了）；② 云端无本机证书 →
    `tauri.conf.json` 的 `signingIdentity` 报 keychain 找不到 → 必须 `--config '{"bundle":{"macOS":{"signingIdentity":"-"}}}'` ad-hoc 签名
- **官网发布**：dmg 复制到 `~/PycharmProjects/myprd/lingque-website/public/downloads/`（同名替换）并同步该站
  `src/pages/index.astro` 的 `downloads` 数组与 `src/layouts/Layout.astro` 下载链接；发布流程见该站 `AGENTS.md`
  （挂载式部署：`npm run build` → rsync `dist/` → `docker compose up -d`，秒级，勿再重建镜像）

配置文件关键字段：
```json
{
  "relay_url": "https://relay.zhileai.net",
  "email": "...",
  "token": "JWT...",
  "device_token": "dt_...",
  "opencode_model": "",
  "opencode_variant": "high",
  "opencode_url": "http://127.0.0.1:4096",
  "opencode_password": "",
  "agent_dir": "/Users/example/PycharmProjects"
}
```

### opencode 服务（用户自行运行，灵雀不代启）

| 项目 | 值 |
|------|-----|
| 旧版 CLI | `opencode serve --port 4096`（v1 `/session` 协议，端口需与灵雀里填的一致） |
| 官方桌面版 2.x | 打开 `OpenCode.app` 即可；内部 `opencode-cli serve --service` 用**随机端口**，凭据在 `~/.local/state/opencode/service.json`（`url` + `password`，Basic 认证 `opencode:<password>`） |
| 自动发现 | 灵雀扫描本机 opencode 监听端口 + 探测协议；桌面版凭据自动读取、不落盘，重启换端口会自动重连 |
| 连接配置 | 灵雀主窗口「opencode 连接」卡：可「自动发现」，也可手填地址/密码 |
| 测试 API | 旧版 `curl http://127.0.0.1:4096/global/health`；新版 `curl -u "opencode:<密码>" http://127.0.0.1:<端口>/openapi.json` |
| 模型列表 | 旧版 `/provider`；新版 `/api/model`（灵雀统一转成手机端格式） |

灵雀启动时**不会**拉起 opencode；后台每 3 秒探测健康状态、约 30 秒复核一次凭据，用户单独启停 opencode 后界面状态会自动更新。

### Relay 中继

| 项目 | 值 |
|------|-----|
| 生产环境 | `https://relay.zhileai.net`（桌面端/手机端默认连接） |
| 本地测试 | `cd relay && python3 main.py`（端口 8011，需设环境变量） |
| 本地日志 | `/tmp/lq_relay_local.log`、`/tmp/lq_relay_local2.log` |
| 健康检查 | `curl http://127.0.0.1:8011/health` |


### 桌面端 Windows 构建（2026-11 起不再嵌引擎）

| 项目 | 值 |
|------|-----|
| 构建 | `.github/workflows/build-win.yml`（`windows-latest`，tag `v*` 或手动触发）→ NSIS 安装包 |
| 产物 | `desktop/src-tauri/target/release/bundle/nsis/*.exe` |
| 安装包体积 | 仅前端 + Tauri 壳（几 MB，不再贴 175MB 的 opencode 单文件） |
| opencode | 用户自行安装并运行 `opencode serve`，在灵雀界面填写地址连接 |
| 签名 | 无证书时 NSIS 用 ad-hoc；正式发布需 Windows 代码签名（后续补） |

**要点**：`fetch-opencode.mjs` 已删除；`beforeBuildCommand` 只跑 `npm run build`。Windows 与 macOS 行为一致：灵雀只做连接桥。

### 手机端（Flutter iOS）

| 项目 | 值 |
|------|-----|
| Bundle ID | `net.zhileai.lingque` |
| 源码 | `mobile/` |
| 构建 | `cd mobile && flutter clean && flutter pub get && flutter build ios --release` |
| 安装 | `xcrun devicectl device install app --device 9C393A20-05E0-5B46-9CF9-05BC753C2711 build/ios/iphoneos/Runner.app` |
| Device UUID | `9C393A20-05E0-5B46-9CF9-05BC753C2711`（iPhone 16） |
| analyze | `cd mobile && flutter analyze`（必须零问题再构建） |

**构建注意：** `ios/Runner/Runner.entitlements` 中 `aps-environment` 与当前「未配置 Push 能力的签名档案」不兼容（付费账号本可申请推送，推送开启前按此流程），构建前需临时移除，构建后恢复：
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

- **桌面端白屏/打包报错：** 先看 `docs/DESKTOP-TROUBLESHOOTING.md`（含 `failed to run xattr`、PATH 里假 `xattr`、AppManifest 白名单漏授权等坑；文档里「opencode 引擎架构错配」一节自 2026-11 解绑后已不适用）。
- **手机发消息报「opencode 未连接」：** 确认 OpenCode 桌面版已打开（或 `opencode serve` 在跑），再到灵雀「opencode 连接」点「自动发现」；chip 变绿即在线。
- **手机端报 405 / 流式不显示：** 说明连到了不兼容的服务或 v2 适配层出错。看桌面端 stderr 里 `[engine]` 日志；v2 适配逻辑在 `desktop/src-tauri/src/v2.rs`，可用 `cargo test --lib live_v2_roundtrip -- --ignored --nocapture` 做真实链路自检。
- **查看桌面端日志：** 从终端启动可看 stderr：`/Applications/Lingque.app/Contents/MacOS/desktop 2>&1`
- **手机发消息报"出错 opencode"：** 检查 `config.json` 中 `opencode_model` 是否为空；不为空时桌面端 `engine.rs:opencode_request()` 会尝试注入模型，若 provider 不存在则 opencode 报 `session.error`
- **模型列表不显示：** 手机端 `_load()` 调用 `GET /agent/models` → relay → 桌面端 → 旧版 `/provider` 或新版 `/api/model`，任一环节断开都会导致 `_models` 为空
- **手机上出现多个同名 app：** 不同签名身份导致 iOS 视为不同 app，需手动删除多余的