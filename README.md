# 帮我 · HelpMe

一个原生 macOS 小工具：在 Finder 里右键文件或文件夹，或者按下全局快捷键 `⌃⌥H`，唤起一个 Liquid Glass 指令浮窗，把自然语言交给本地 AI Agent 执行。

它不替代终端或 IDE，而是把「选中文件 → 说一句要做什么 → 看结果」压缩成一步：压缩视频、批量截图、整理文件、检查代码……都可以直接在当前 Finder 目录里完成。

## 截图

<p align="center">
  <img src="docs/images/main-window.png" width="300" alt="主界面">
  <img src="docs/images/command-panel.png" width="440" alt="指令浮窗">
</p>

<p align="center">
  <img src="docs/images/notification.png" width="520" alt="通知提醒">
</p>

## 功能特性

- **首次启动引导**：分步完成系统权限配置（辅助功能、Finder 自动化、Finder 扩展、通知、语音）、AI 后端连接与常规设置；权限状态自动刷新，支持从主界面右上角「新手引导」重新打开。
- **Finder 右键入口**：在任意文件或文件夹上右键选择「帮我」，自动把当前目录与选中项作为任务上下文。
- **全局快捷键**：`⌃⌥H` 随时唤起指令浮窗，自动聚焦输入框，无需再点击。
- **Liquid Glass 界面**：macOS 26 使用系统原生 `glassEffect` 与玻璃按钮；旧系统自动回退到 `ultraThinMaterial` 和边框样式。
- **流式执行反馈**：实时展示推理过程、工具调用与最终回答，支持停止任务。
- **继续追问**：任务完成后可在结果浮窗中继续追问，复用同一会话上下文。
- **格式化输入**：支持文本输入，也支持语音输入（本机语音识别）。
- **最近任务与最近指令**：主界面保留历史任务，浮窗保留最近使用过的指令。
- **系统通知**：任务开始 / 完成后发送通知，点击通知直接打开结果浮窗；设置页可手动发送测试通知。
- **多 AI 后端**：内置 `dsh`（DeepSeek Harness）与 `opencode`，通过统一协议可扩展更多后端。
- **常驻后台**：无 Dock 图标，关闭主窗口即转入后台运行；状态栏图标可控制显示与退出。
- **开机启动**：基于 `SMAppService` 的登录项，可在设置中开关。
- **完整探测与诊断**：设置页探测后端入口、版本、Profile、凭据状态，并提供测试连接。

## 工作流程

```text
Finder 右键「帮我」 / 全局快捷键 ⌃⌥H
                │
                ▼
        指令浮窗（Liquid Glass 无边框面板）
                │
                ▼
     TaskStore 任务编排 / 持久化 / 通知
                │
                ▼
   AgentBackend（dsh / opencode / mock）
                │
                ▼
   流式推理 / 工具调用 / 结果浮窗 / 继续追问
```

### Finder 扩展通信

1. Finder 扩展把任务写入 App Group 共享目录，并携带当前文件夹与选中文件列表；
2. 通过 `DistributedNotificationCenter` 即时通知主 App（`deliverImmediately: true`）；
3. 主 App 在后台常驻并禁用 App Nap，收到通知后立即显示并聚焦浮窗；
4. 如果主 App 尚未运行，扩展会静默拉起主 App，启动时自动消费待处理任务。

## AI 后端

| 后端 | 说明 | 环境要求 |
| --- | --- | --- |
| `dsh`（DeepSeek Harness） | 默认后端，使用 `headless-acct` profile，复用桌面版登录凭据，不需要额外填写 API Key | 安装并登录 DeepSeek Harness 桌面版；或自行安装 `dsh` CLI |
| `opencode` | 调用 `opencode` CLI，可选择模型并复用其登录凭据 | 安装 `opencode` CLI，完成 `opencode auth login` |
| `mock`（仅 Debug） | 用于界面与测试的模拟后端 | 无 |

后端通过 `AgentBackend` 协议接入：实现 `probe()` 与 `start(_:onEvent:)` 即可。任务请求、事件与能力声明都做了后端无关的抽象，UI 不依赖具体 CLI。

## 系统要求

- 运行：macOS 13.0 及以上
- Liquid Glass 效果：macOS 26.0 及以上（旧系统自动降级）
- 构建：Xcode 26 及以上、Swift 5.10、[XcodeGen](https://github.com/yonaskolb/XcodeGen)
- 需要至少安装并登录一个 AI 后端（`dsh` 或 `opencode`）

## 快速开始

### 1. 生成工程并构建

```bash
brew install xcodegen

cd HelpMe
xcodegen generate
open HelpMe.xcodeproj
```

也可以用命令行构建与测试：

```bash
xcodebuild -project HelpMe.xcodeproj -scheme HelpMe -configuration Debug -destination 'platform=macOS' build
xcodebuild test -project HelpMe.xcodeproj -scheme HelpMe -destination 'platform=macOS'
```

> 工程使用 `project.yml` 管理。`project.yml` 中保留了原开发者的 `DEVELOPMENT_TEAM`、Bundle ID 与 App Group；在其他机器上构建前，请改成你自己的签名团队和标识，然后重新执行 `xcodegen generate`：
>
> - `DEVELOPMENT_TEAM`
> - `com.xucangshu.helpme.dev`
> - `com.xucangshu.helpme.dev.FinderSync`
> - `group.com.xucangshu.helpme`（App 与 Finder 扩展的 entitlements 中同步修改）

### 2. 启用 Finder 扩展

将 `HelpMe.app` 放到 `/Applications` 后启动，在系统设置中启用 Finder 扩展：

- 「系统设置 → 通用 → 登录项与扩展 → 访达扩展」中勾选「帮我 Finder 扩展」
- 如右键菜单未出现，重启 Finder：`killall Finder`

### 3. 授予所需权限

首次启动会进入新手引导，按步骤检测并打开对应的系统设置页面；之后也可以在「系统设置 → 隐私与安全性」中手动配置：

| 权限 | 用途 |
| --- | --- |
| 辅助功能 | 全局快捷键 `⌃⌥H`（CGEventTap） |
| 自动化（Finder） | 读取当前 Finder 窗口目录与选中项 |
| 麦克风与语音识别 | 语音输入指令 |
| 通知 | 任务状态提醒与结果入口 |

### 4. 选择后端并测试连接

打开主界面，在「AI 后端」中选择 `dsh` 或 `opencode`，点击「测试连接」确认入口可用即可开始使用。

## 项目结构

```text
HelpMe/
├── HelpMe/                    # 主 App
│   ├── Agent/
│   │   ├── Backends/         # dsh / opencode / mock 后端实现
│   │   ├── Process/          # 子进程流式读取
│   │   ├── TaskStore.swift   # 任务编排、记录持久化、通知
│   │   └── HotKeyManager.swift # ⌃⌥H 全局热键与 Finder 探测
│   ├── UI/                   # 主界面、指令浮窗、结果窗口、设置与玻璃样式
│   ├── HistoryStore.swift    # 最近指令历史
│   ├── Onboarding/           # 首次启动引导与系统权限中心
│   └── HelpMeApp.swift       # App 生命周期与任务消费者
├── FinderSync/               # Finder 右键扩展
├── Shared/                   # App Group 任务载荷、IPC 常量、日志
├── HelpMeTests/              # 单元测试
├── Design/                   # App 图标源文件与 icns
└── project.yml               # XcodeGen 工程配置
```

## 开发说明

- **IPC 载荷**：`Shared/TaskPayload.swift` 定义写入 App Group 的任务结构；`consumeAll()` 原子消费待处理任务，避免重复执行。
- **后端环境**：主 App 不是从终端启动，默认没有 shell PATH；后端探测会主动搜索 Homebrew、npm、`~/.local/bin` 等常见位置。子进程环境使用白名单方式构造，避免外部 API Key 干扰桌面版凭据。
- **应用生命周期**：`LSUIElement = true`，主窗口关闭后继续后台运行；完全退出请使用状态栏菜单。
- **界面兼容**：`UI/GlassStyle.swift` 统一封装 Liquid Glass 与旧系统回退，其余视图只依赖语义化的玻璃表面与按钮修饰器。

## 测试

```bash
xcodebuild test -project HelpMe.xcodeproj -scheme HelpMe -destination 'platform=macOS'
```

当前包含 15 个单元测试，覆盖后端探测、任务状态机、会话续聊、IPC 载荷消费、通知与记录持久化等模块。

## 已知说明

- 这是一个个人实验性项目（版本 `0.1.0`），尚未做 Developer ID 签名与公证分发，需要根据自己的签名配置构建运行。
- Finder 右键菜单依赖 Finder Sync 扩展，需要应用位于稳定的安装位置并完成扩展授权。
- AI 能力取决于本机安装的后端版本与登录状态，项目本身不内置模型或 API Key。

## License

本项目基于 [Apache License 2.0](LICENSE) 开源。
