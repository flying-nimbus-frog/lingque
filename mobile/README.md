# OpenCode Remote 手机端（Flutter）

登录账号 → 看到你的电脑 → 指挥 opencode 干活，权限在手机上审批。

## 一、安装 Flutter

macOS 推荐 Homebrew：

```bash
brew install --cask flutter
flutter doctor   # 确认 iOS/Android 工具链
```

（其他平台见 https://docs.flutter.dev/get-started/install）

## 二、生成工程并运行

```bash
cd mobile
# 首次：生成 iOS/Android 平台工程（不会覆盖 lib/）
flutter create --org dev.opencode --project-name opencode_remote .
flutter pub get
flutter run      # 选择目标设备（模拟器或真机）
```

真机运行需：iOS 用 Xcode 签名（个人付费开发者账号（$99/年）直装调试，免费账号亦可开发调试但 7 天签名限制），Android 开 USB 调试；或 `flutter run -d <device>`。

## 三、使用流程

1. 打开 App → 输入中继服务器地址（如 `https://relay.example.com`）→ 注册/登录
2. 设备列表 → 选在线的那台电脑
3. 首页对话工作台：默认显示当前会话消息流（仅用户/助手正文，不显示思考与工具过程）+ 常驻输入区；输入框左侧 `💬/＋` 按钮打开「上下文」面板（新建任务 / 切换会话 / 新任务工作目录），新建任务为空白对话页
   - 输入框旁 `📎` 可发送图片/文件附件（Relay 上传，≤20MB、最多 5 个）；电脑端发来的图片/文件以缩略图/文件卡片展示，支持全屏看图与文本预览
   - 语音输入方式可在「我的 → 语音输入方式」配置：长按说话松开发送（上滑取消）或点一下开始/再点一下结束转写后手动发送
   - 助手正文富文本渲染：代码块语法高亮/复制/长代码折叠；Mermaid 图表离线渲染（全屏缩放、复制源码、失败回退源码）；Markdown 表格支持横向滚动；另支持 LaTeX 数学公式（行内 `$...$` / 块级 `$$...$$` 或 ```math）、Diff 高亮、JSON/YAML 折叠树、CSV/TSV 表格、ANSI 终端着色、SVG 预览、HTML 源码+沙盒预览；消息与电脑文件预览共用
4. 顶部两个数字入口：`⚠ 待处理 N` 展开待处理中心（逐项「处理」打开表单/授权抽屉）；`⚡ 任务 N` 展开任务中心（进行中 / 已完成 / 出错，点任务切换首页对话，右侧「详情」进只读详情）
5. 右上角 `⋯` 菜单：设备管理、我的、历史回执（按天分组）、浏览电脑文件、刷新、切换设备；历史页或任务中心「详情」里的「打开对话」可切回首页继续聊

## 四、结构

```
lib/
├── main.dart                # 入口 + 登录态恢复
├── api/
│   ├── protocol.dart        # 协议模型（与 PROTOCOL.md 对应）
│   ├── relay.dart           # REST(账号) + WS(实时) 客户端，指令带超时
│   ├── prompt_actions.dart  # 待处理问题/权限拉取、提交、取消
│   ├── attachments.dart     # Relay 附件上传/下载
│   └── session_preview.dart # 任务回执摘要解析与加载
├── screens/
│   ├── workbench_screen.dart # 默认首页：对话工作台 + 待处理/任务数字入口 + 常驻输入区
│   ├── task_detail_screen.dart # 任务只读详情：概览/过程/变更（可「打开对话」回首页）
│   ├── history_screen.dart # 历史回执（按天分组的已完成任务）
│   ├── login_screen.dart   # 登录/注册
│   ├── forgot_password_screen.dart
│   ├── devices_screen.dart # 设备列表（在线/离线/配对/额度）
│   ├── me_screen.dart      # 我的（套餐/设备/设置/危险操作区）
│   └── files_screen.dart   # 电脑文件浏览与预览
├── state/pending_center.dart # 待处理队列排序/计数/进度标签
├── state/task_center.dart  # 任务中心分类（进行中/已完成/出错）
├── theme/lingque_theme.dart # 深色设计令牌 + 全局 ThemeData
├── widgets/                # 消息气泡、附件预览、工具卡片、问题/权限卡片与底部抽屉、通用状态组件
└── store/session_store.dart # token 持久化（shared_preferences）
```

## 五、依赖

- `http`：REST
- `web_socket_channel`：WS 实时通道（含断线自动重连）
- `shared_preferences`：token 本地存储

## 六、注意

- 服务器必须 HTTPS/WSS（iOS ATS 默认禁明文 HTTP）
- WS 断线自动重连；聊天流式事件只在 App 前台时推送（后台保活/推送为 v2.1）
