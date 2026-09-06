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
  cd desktop && OPENCODE_TARGET_ARCH=x64 PATH="/usr/bin:/bin:/usr/sbin:/sbin:$PATH" \
    npx tauri build --target x86_64-apple-darwin
  ```
  → `src-tauri/target/x86_64-apple-darwin/release/bundle/dmg/Lingque_<版本>_x64.dmg`
  **注意 Tauri 产物命名是 `x64`（不是 `x86_64`）**，官网下载链接必须同名。
- **fetch-opencode.mjs 交叉支持**（已实现，勿回退）：
  - `OPENCODE_TARGET_ARCH` 覆盖目标架构；交叉模式关掉 avx2/baseline 判断（本机 sysctl 探测不到目标机 CPU）
  - 交叉时用 `verifyCross`（Mach-O 头读 cputype）替代实跑 `--version`（x64 二进制在 arm64 上跑不了）
  - 下载用 `npm pack` 解包：`npm install` 会按本机 cpu 报 `notsup Valid cpu: x64 / Actual cpu: arm64`
  - 交叉构建后本机 `resources/opencode/opencode.exe` 变成 x64；下次本机构建 beforeBuild 会自动重拉 arm64（勿手工干预）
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

### 手机端 Windows 引擎嵌入（2026-09：仅新增文件，未动内核）

| 项目 | 值 |
|------|-----|
| 引擎 | 官方 `opencode-windows-x64` **单文件二进制**（~175MB，自带运行时，用户无需另装 opencode） |
| 嵌入方式 | `desktop/scripts/fetch-opencode.mjs` 已支持 `win32`（`platformMap` 含 win32→windows，`sourceBinary` 输出 `.exe`），在 Windows 上 `node scripts/fetch-opencode.mjs` 自动拉单文件进 `src-tauri/resources/opencode/opencode.exe` |
| 安装包体积 | 约 200MB（贴片单文件引擎，**不要**打包整个 node/运行时/源码，否则会到 2G+） |
| 构建 | `.github/workflows/build-win.yml`（`windows-latest`，tag `v*` 或手动触发）→ NSIS 安装包 |
| 产物 | `desktop/src-tauri/target/release/bundle/nsis/*.exe` |
| 签名 | 无证书时 NSIS 用 ad-hoc；正式发布需 Windows 代码签名（后续补） |

**要点**：Windows 只嵌官方单文件引擎，不 fork opencode 内核、不做 rebrand；`signMacOs` 已用 `os.platform() !== 'darwin'` 保护，Windows 不会误跑 codesign。Tauri `bundle.windows.nsis` 已配置（perMachine、Simplified Chinese+English、lzma）。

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

- **桌面端白屏/打包报错：** 先看 `docs/DESKTOP-TROUBLESHOOTING.md`（含 `failed to run xattr`、PATH 里假 `xattr` 的根因与解法）。
- **查看桌面端日志：** 从终端启动可看 stderr：`/Applications/Lingque.app/Contents/MacOS/desktop 2>&1`
- **手机发消息报"出错 opencode"：** 检查 `config.json` 中 `opencode_model` 是否为空；不为空时桌面端 `engine.rs:opencode_request()` 会尝试注入模型，若 provider 不存在则 opencode 报 `session.error`
- **模型列表不显示：** 手机端 `_load()` 调用 `GET /agent/models` → relay → 桌面端 → opencode `/provider`，任一环节断开都会导致 `_models` 为空
- **手机上出现多个同名 app：** 不同签名身份导致 iOS 视为不同 app，需手动删除多余的