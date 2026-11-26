# 桌面端 Lingque 排障记录（Troubleshooting）

> 本文记录多次真实的排障过程，供**任何智能体（AI 编码助手）**在遇到相似问题时参考。
> 目标是复现「问题 → 排查逻辑 → 根因 → 解决方案」的完整推理路径，而非只给结论。
> 最后提交时间：2026-09-04
>
> **2026-11 更新（灵雀与 opencode 解绑）**：桌面端不再打包/启动/内嵌 opencode，`resources/opencode/opencode.exe`
> 与 `fetch-opencode.mjs` 已移除，主窗口也不再是 opencode 官方 Web UI。opencode 由用户自行启动，
> 灵雀只做连接桥：旧版 CLI（v1 `/session`）与官方 OpenCode 桌面版 2.x（v2 `/api/*`）都支持，
> v2 由 `desktop/src-tauri/src/v2.rs` 翻译。本文中与「嵌入引擎 / 对话窗口白屏 / 引擎架构错配」
> 相关的内容（§C 等）仅作历史档案。

---

## 0. 先说结论（给没时间看完整过程的人）

本机曾出现三类桌面端异常，各自根因差异极大，**先按窗口标题区分再排查**：

| 症状 | 对应窗口 | 根因 | 解法 |
|------|---------|------|------|
| 主窗口 UI 缺失/旧 | `Lingque`（420×560 设备窗） | 未打完整 `.app` / 被假 `xattr` 破坏 bundle | 见下方 §A（xattr）、§C（架构错配） |
| 对话窗口全白 | `灵雀 Lingque`（980×720 对话窗） | 打包进了 x86_64 引擎（arm64 机配 x64 opencode.exe） | 见下方 §C（架构错配） |
| 订阅卡显示「无法查询订阅状态」 | 设备窗订阅卡 | Tauri 2 AppManifest 白名单模式下主窗口 capability 缺权限 | 见下方 §D（ACL 白名单） |

---

## A. 主窗口白屏 / bundle 损坏（老坑：假 xattr）

**根因不是前端代码，也不是后端引擎，而是打包环节被环境里的一个「假 xattr」破坏：**

- `PATH` 里有一个自定义的 `xattr`：`/Users/xiaopeng/.local/bin/xattr`（一个 234 字节的 **Python shim**，来自 conda/miniforge 环境），它排在系统 `/usr/bin/xattr` 前面。
- Tauri 在 macOS 打包（bundle）阶段需要调用系统 `xattr` 清理扩展属性，但因为 PATH 命中这个残缺 shim，导致：
  ```
  failed to bundle project: failed to remove extra attributes from app bundle: `failed to run xattr`
  ```
- bundle 阶段失败 → 生成的 `.app` 不完整 → 前端资源没被正确组装 → 白屏。

**解法**：让 Tauri 用系统 `xattr` 重新完整打包：
```bash
PATH="/usr/bin:/bin:/usr/sbin:/sbin:$PATH" npx tauri build
```
用完整生成的 `.app`（而非只替换单个二进制）安装：
```bash
SRC=desktop/src-tauri/target/release/bundle/macos/Lingque.app
rm -rf /Applications/Lingque.app
ditto "$SRC" /Applications/Lingque.app      # ditto 保留签名/拓展属性，别用 cp -R
codesign --verify --deep --strict /Applications/Lingque.app && echo 签名OK
open /Applications/Lingque.app
```

---

## 1. 症状

- 双击 `/Applications/Lingque.app`：弹出窗口，标题栏显示「Lingque」，**内容区全白**。
- 有时「一会可以一会白屏」（不稳定）。
- 窗口尺寸看起来是 820×600，而不是 Tauri 配置里的 420×300（这也是「没跑对产物」的强烈信号之一）。

---

## 2. 排查逻辑（决策树）

排障要**先从能确定的分层入手**，避免在二进制里瞎考古。自底向上验证：

### 2.1 先确认「后端引擎」是否正常 ✅

Tauri 桌面端是「Rust 后端 + Web 前端」两层。后端负责连接中继、拉起 opencode、转发手机的指令。

**做法**：从终端启动，看 stderr / 日志：
```bash
/Applications/Lingque.app/Contents/MacOS/desktop  2>&1
```

实测日志：
```
[engine] 尝试连接中继: wss://relay.zhileai.net/ws/device?token=dt_...
[engine] WS 已建立
[engine] 🟢 已连接中继
[lingque] opencode 已自动启动
[engine] cmd GET /agent/models -> ok=true (966ms) ...  # 手机指令正常转发
```
- 中继连上、opencode 自动启动、能响应 `/agent/models`、`/session/prompt_async` 等指令 → **后端引擎完全正常**。
- **结论**：问题不在 Rust 后端，问题在前端渲染或打包。

> 💡 判据：后端是「黑盒」能力可运行；白屏是「白盒」表现。后端能吃到手机的指令，就证明链路通到 opencode，白屏只可能发生在「webview 没加载到前端资源」这一环。

### 2.2 确认前端 `dist` 是否正常 ✅

核心疑问：前端代码本身有没有 bug？还是资源没被打进去？

**做法**：单独跑前端构建，看产物是否对：
```bash
cd desktop && npm run build
```
结果正常：
```
dist/index.html                 4.79 kB
dist/assets/index-pbB-iYwQ.css  5.45 kB
dist/assets/index-CdutxUKK.js   6.17 kB
✓ built in 102ms
```
- 且 `dist/index.html` 里能看到新 UI：title「灵雀 Lingque」、`tab-device`/`tab-agent`/`tab-log` 三个页签、`log-view` 等 ID 齐全。
- **结论**：前端源码 / `dist` 是好的，问题出在「`dist` 是否被正确嵌入到最终二进制」。

### 2.3 用 dev 模式交叉验证「前端代码 vs 打包问题」✅

在 `tauri dev`（vite dev server + debug 二进制）下，如果界面能正常渲染，几乎可以断定「前端代码没 bug，是生产打包环节的问题」。

```bash
cd desktop && npm run tauri dev
```
- Vite: `http://localhost:1420/` ready。
- 日志里看到 engine 正常响应指令。
- **（结合手机上观察到的「偶尔能显示」）** → 前端渲染能力在，问题在 release 产物。

> ⚠️ 排障期间要**先 pkill 冲突进程**（用户手动开的旧 `.app`、多余的 vite、几个同名 `desktop`），否则窗口多、互相干扰，容易误判。

### 2.4 检查「前端资源有没有进到产物」—— 这里有个大坑 ⚠️

**直觉做法（其实是错的）**：用 `strings` / `grep` 在二进制里搜前端字符串，判断资源是否嵌入。
```bash
strings target/release/desktop | grep -c "tab-device"   # → 0
grep -a "tab-device" target/release/desktop             # → 0
```
搜到 `0`，看似「资源没嵌入」——**但这不可靠！**

**为什么**：Tauri 2 会把 `frontendDist`（`dist/`）下的前端资源**压缩后嵌入**二进制。压缩后，原始文本 `tab-device`、`topbar`、`log-view` 就**搜不到了，属正常现象**。二进制里那些 `search` 能命中的 `<html`、`doctype`、`assets/index` 往往是 **wry / tauri 框架内部自带的默认页模板**，不是我们的 `dist/index.html`。

> ✅ **正确的判断依据**（确凿证据，不是猜）：
> 1. `tauri build` 是否**正常结束**（有没有报错）。这是最硬的证据。
> 2. `.app` 是否**结构完整**、`codesign --verify --deep --strict` 是否通过。
> 3. 安装的是**完整 `.app`（`tauri build` 产物）**，而不是手动 `cp` 出来的单个二进制。

所以：**不要因为「二进制里搜不到前端字符串」就断定资源缺失。** 要看打包命令的退出状态。

### 2.5 真正定位到根因：`tauri build` 报 `failed to run xattr` 🎯

之前一直绕路，是因为我最初用「只替换 `Contents/MacOS/desktop` 单个二进制」的方式来安装（AGENTS.md 里的老写法）。这种做法在 Tauri 2 下不可靠，且掩盖了真正的打包错误。直到跑**完整** `tauri build` 才看到真凶：

```
failed to bundle project: failed to remove extra attributes from app bundle: `failed to run xattr`
```

**排查 `xattr` 命令去哪了：**
```bash
which xattr
# → /Users/xiaopeng/.local/bin/xattr      ← 不是系统路径！
ls -l /usr/bin/xattr                       # 系统版存在：118KB 的二进制
file /Users/xiaopeng/.local/bin/xattr
# → a /Users/xiaopeng/miniforge3/bin/python3.12 script text executable, ASCII text
wc -c /Users/xiaopeng/.local/bin/xattr
# → 234 字节的 Python 脚本
```

**真相大白**：
- 这台机器 `PATH` 里有个来自 miniforge/conda 环境的**自定义 `xattr`**（234 字节的 Python shim），排在 `/usr/bin` 之前。
- Tauri 在 macOS bundle 阶段会用 `xattr` 清理 app bundle 的扩展属性，结果调到了这个残缺 shim → `failed to run xattr` → **bundle 失败**。
- bundle 失败 → 每次装出来的 `.app` 都不完整 → 白屏 / 时好时坏。

---

## 3. 解决方案（可复现步骤）

```bash
# 0) 清理冲突进程
pkill -f "/Applications/Lingque.app/Contents/MacOS/desktop" 2>/dev/null
pkill -f "tauri dev" 2>/dev/null
pkill -f vite 2>/dev/null

# 1) 关键：让 Tauri 用【系统】xattr 重新打包
cd desktop
PATH="/usr/bin:/bin:/usr/sbin:/sbin:$PATH" npx tauri build

# 2) 用完整 .app 安装（ditto 保留签名/拓展属性，别用 cp -R）
SRC=desktop/src-tauri/target/release/bundle/macos/Lingque.app
rm -rf /Applications/Lingque.app
ditto "$SRC" /Applications/Lingque.app

# 3) 验证签名
codesign --verify --deep --strict /Applications/Lingque.app && echo "签名校验通过"

# 4) 启动
open /Applications/Lingque.app
```

**成功标志**：
```
Bundling Lingque.app (.../bundle/macos/Lingque.app)
Signing with identity "Apple Development: 2857824134@qq.com (GR825C3992)"
Finished 2 bundles at:
  .../bundle/macos/Lingque.app
  .../bundle/dmg/Lingque_0.1.0_aarch64.dmg
```
窗口应显示新 UI：顶栏「灵雀 Lingque」+ 设备 / Agent / 日志 三个页签，尺寸 420×300。

---

## 4. 避坑清单（给其他智能体）

1. **不要只替换单个二进制**：AGENTS.md 里早年写法 `rm -f .../desktop && cp target/release/desktop .../desktop` 在 Tauri 2 下不可靠。应优先用完整 `tauri build` 产物（`.app`）整包安装；替换整包用 `ditto`（保留签名与扩展属性），不要用 `cp -R`。
2. **`strings`/`grep` 在二进制里搜不到前端字符串 ≠ 资源缺失**。Tauri 2 把前端资源压缩嵌入，明文搜不到是正常的。要看 `tauri build` 的退出状态，而不是二进制内容。
3. **PATH 里的环境 shim 会坑打包工具**。遇到「莫名缺工具/工具行为怪异」时先 `which <cmd>` 看是不是命中了假的可执行文件；优先用 `PATH="/usr/bin:/bin:/usr/sbin:/sbin:$PATH"` 重新执行。
4. **排障时先杀干净旧进程**（用户手动开的旧 app、多个同名进程、vite）。否则窗口互相干扰、误判。
5. **前后端分层定位**：先确认后端（`desktop 2>&1` 看能否连中继、转指令），再谈前端/打包。后端能反复响应手机的指令，基本就排除了后端。
6. **用 dev 模式交叉验证**：`npm run tauri dev` 若界面正常，基本可判定是生产打包问题而非前端代码 bug。
7. 白屏伴随异常窗口尺寸（如 820×600 而非配置的 420×300）→ 强烈提示运行的不是新编译的产物。

---

## 5. 附：本次环境相关命令速查

| 目的 | 命令 |
|------|------|
| 看后端是否正常 | `/Applications/Lingque.app/Contents/MacOS/desktop 2>&1` |
| 只构建前端 | `cd desktop && npm run build` |
| dev 模式排查 | `cd desktop && npm run tauri dev` |
| 完整打包（带修复） | `PATH="/usr/bin:/bin:/usr/sbin:/sbin:$PATH" npx tauri build` |
| 验证打包产物签名 | `codesign --verify --deep --strict .../Lingque.app` |

---

## C. 对话窗口白屏（新坑：opencode 引擎架构错配，2026-09-04）

**症状**：设备窗（`Lingque`）正常，但「对话」窗口（`灵雀 Lingque`，980×720）整窗空白；窗口存在、标题正确，仅内容全白。

**排查路径**（关键：先分清是哪个窗口白屏）：
1. `curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:4097/` → 200（服务正常）
2. 逐个 `curl` `/` 里的 JS/CSS 资产 → 全部 200（Web UI 资源正常）
3. `/Applications/Lingque.app/Contents/MacOS/desktop 2>&1` 启动看 stderr：**未见前端报错，但注意 opencode 的 `--version` 警告**：
   ```
   warn: CPU lacks AVX support, strange crashes may occur. Reinstall Bun or use *-baseline build
   ```
4. `file` 引擎二进制 → 发现架构错配：
   ```bash
   file desktop/src-tauri/resources/opencode/opencode.exe
   # → Mach-O 64-bit executable x86_64   ← 本机是 Apple M4 (arm64)!
   ```
5. 翻旧史：本机交叉构建过 x64 dmg，`resources/opencode/opencode.exe` 被那次构建写入 x64 版。而 `fetch-opencode.mjs` 的 `verify()` 只判 `spawnSync(bin, ["--version"]).status === 0`——**Rosetta 2 下 x64 二进制 `--version` 也能返回 0** → 误判「已有可用二进制」跳过下载 → 每次 `tauri build` 都打包 x64 引擎进 arm64 app → opencode Web UI 在缺 AVX 的运行时里崩溃 → 对话窗口白屏。主窗不受影响（前端在 Tauri 里，opencode 引擎只在后台 serve）。

**修复**（已固化进 `desktop/scripts/fetch-opencode.mjs`，勿回退）：
- `verify()` 改为**先读 Mach-O 头比对 cputype 与本机架构一致**，再跑 `--version`：
  ```js
  const b = fs.readFileSync(bin)
  const cpu = b.readUInt32LE(4) // 小端 Mach-O cputype
  const want = nativeArch === "x64" ? 0x01000007 : 0x0100000c // CPU_TYPE_X86_64 / ARM64
  if (cpu !== want) return false
  ```
- 排查/修复命令：
  ```bash
  file desktop/src-tauri/resources/opencode/opencode.exe   # arm64 才对
  rm desktop/src-tauri/resources/opencode/opencode.exe     # 删掉 x64 残留
  node desktop/scripts/fetch-opencode.mjs                  # 重拉 arm64
  PATH="/usr/bin:/bin:/usr/sbin:/sbin:$PATH" npx tauri build   # 完整重打包
  ```

**避坑清单**：
1. **交叉构建有副作用**：`OPENCODE_TARGET_ARCH=x64` 构建会把本机 `resources/opencode/opencode.exe` 覆盖成 x64。交叉构建后**一定要执行一次本机构建**（beforeBuild 的 fetch 会自动重拉 arm64），否则下次 `tauri build` 打出的 arm64 app 里是错的引擎。
2. Rosetta 会骗过「只测 exit code」的校验：**所有跨架构判断一律看 Mach-O cputype，不要依赖 `--version` 退出码**。
3. 「对话窗口白屏但主窗正常」是这个坑的专属特征；主窗也白请先看 §A xattr。

---

## D. 订阅卡显示「无法查询订阅状态」（ACL 白名单漏授权，2026-09-04）

**症状**：设备窗订阅卡提示「无法查询订阅状态，稍后重试」，`/api/subscription` 接口用真实 token curl 却返回 200 正常。

**根因**：`desktop/src-tauri/build.rs` 用了 `AppManifest::commands(&[...])` 白名单模式。Tauri 2 规则：**一旦声明 AppManifest commands，所有命令（含自定义 IPC）都必须由 capability 显式授权**，主窗口走 `capabilities/default.json`（windows: ["main"]），对话窗口走 `capabilities/dialog.json`（remote）。只给 dialog.json 加 `allow-subscription-*`、漏了 default.json → 主窗口 `invoke("subscription_status")` 被 ACL 拒绝 → 前端 catch 吞错 → 显示「无法查询订阅状态」。

**规避**：
- 新增/调整 IPC 命令后，**两处都要登记**：`build.rs` 的 `commands(&[...])` + `capabilities/default.json` 与 `capabilities/dialog.json` 的 `allow-<command>`（按窗口实际用到的命令，别图省事只改一处）。
- `dialog_inject.js` 用的命令清单 → dialog.json；`main.ts` 用的命令清单 → default.json，详见两文件顶部注释。
- 判断技巧：ACL 拒绝在 WebView console 里是 `command xxx not allowed`；前端常见写法是 `catch` 掉不显示。用「真实接口 curl 正常但 UI 报错」的组合就能快速锁定是本进程层权限问题。

---

## 附：与本文相关的代码遗留项（待办）

排查中发现以下**与本次白屏无关、但仍存在的问题**，供后续处理：

- `desktop/src-tauri/src/lib.rs` 仍有 `window_prefs_save` 命令、`store.rs` 仍存 `window_collapsed` 字段，且 `lib.rs:246` 启动时按 `s0.window_collapsed` 改窗口尺寸（400×40 / 420×300）。但前端已被重构为固定标准窗口，且不再调用 `window_prefs_save`。老用户 config.json 若残留 `window_collapsed: true` 会把窗口 reseize 成 400×40，导致 UI 错乱。→ 建议清理这组死代码。
- `desktop/src/main.ts` 监听了 `listen<string>("log", ...)`，但 `engine.rs` 从未 `emit` 过 `log` 事件，日志页签无数据源。→ 建议后端补发或前端去掉该页签。
- `.brand-logo` 用 CSS 渐变，未取自 `docs/logo/`，违反 AGENTS.md 的「logo 唯一来源」规范。
