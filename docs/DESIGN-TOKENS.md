# 灵雀设计令牌（Design Tokens）v2

> 来源：`docs/prototype/index-v2.html` 与 `docs/MASTER-PLAN.md` 阶段 0 定稿
> 代码实现：`mobile/lib/theme/lingque_theme.dart`（`LqColors` + `buildLingqueTheme()`）
> 决策：仅深色主题，所有颜色/圆角经令牌与 ThemeData 统一下发，不写死页面；后续加浅色只改主题层。

## 1. 颜色

| 令牌 | 值 | 用途 |
|------|-----|------|
| `bg` | `#08090C` | 页面底色（深空黑） |
| `surface` | `#15171E` | 卡片、气泡、底部导航 |
| `surfaceAlt` | `#111319` | 次级卡片、工具卡、代码块底 |
| `surfaceHigh` | `#1D2130` | 输入内代码块/浮层 |
| `line` | `#242835` | 分割线、边框 |
| `fg` | `#E9ECF3` | 主文字 |
| `dim` | `#8790A4` | 次级文字/图标 |
| `dim2` | `#6B7385` | 弱化提示/时间戳 |
| `accent` | `#4F7CFF` | 品牌主色（按钮、链接、选中态） |
| `accent2` | `#7C5CFF` | 品牌渐变终点（用户气泡、头像、主按钮） |
| `success` | `#35C07A` | 在线/成功/通过 |
| `warning` | `#D99A2B` | 思考态、待授权、警告标签 |
| `danger` | `#E5544B` | 危险操作、错误、离线解绑 |
| `dangerBg` | `#2A1715` | 错误横幅底 |
| `warningBg` | `#241C0E` | 警告横幅底 |
| `infoBg` | `#16213D` | 信息/思考胶囊底 |

品牌渐变：`linear-gradient(135deg, #4F7CFF → #7C5CFF)`（用户气泡、头像、发送按钮、升级按钮）。

## 2. 字体与层级

- 正文字号 15px / 行高 1.5；次级文字 12~13px；meta / 时间 10~11px。
- 等宽字体用于分数、日志、代码（`Menlo / monospace`）。
- 气泡：用户右侧品牌渐变白字（右下角小圆角 4px）；助手左侧 `surface` + `line` 边框（左下角小圆角 4px）。
- 思考/工具 meta：独立于气泡上方的胶囊行（思考琥珀色 `warning`，工具蓝色 `accent`），时间右对齐。
- 长回复默认折叠一行，右下角 `▾ 展开`；展开后可「▾ 收起」并出现全局收起悬浮按钮。

## 3. 圆角与间距

| 元素 | 圆角 |
|------|------|
| 大卡片 | 16px |
| 设备卡/输入框 | 14px |
| 气泡 | 16px（尾角 4px） |
| 胶囊/标签 | 99px |
| 底部弹层 | 顶部 20px |

页面水平边距 16px，卡片内边距 14~16px，模块间距 12px。

## 4. 组件映射（HTML → Flutter）

| 原型块 | Flutter 实现 |
|--------|--------------|
| `.tabbar` 三 Tab | `screens/home_shell.dart`（`NavigationBar` + `IndexedStack`，设备异常红点） |
| `.topbar` 状态行 | `screens/run_screen.dart` 顶部状态条（模型/思考/目录/会话） |
| `.bubble.user / .ai` | `widgets/message_bubble.dart` `MessageBubble` |
| `.meta-row` | `widgets/turn_summary.dart` `TurnSummaryRow` |
| `.fold` | `widgets/message_bubble.dart` `_CollapsibleAnswer` |
| 设备卡/额度 | `screens/devices_screen.dart` |
| 我的页 / 额度卡 / 分组 | `screens/me_screen.dart` |
| 授权/反馈/权限环 | 阶段 2 实现（当前仅结构占位） |

## 5. 阶段化约束

- 阶段 1 只保证深色主题与核心页面一致；
- 新增页面必须使用 `LqColors` / ThemeData，不新增硬编码浅色值；
- 浅色模式（阶段 1 之后评估）仅通过新增 `buildLingqueLightTheme()` 实现，不改页面。
