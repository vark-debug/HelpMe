import AppKit
import SwiftUI
import ServiceManagement

/// 主界面：启动方式选择 + 通用设置（状态栏/开机启动）+ AI 后端设置 + 最近任务 + 使用说明。
struct MainView: View {
    /// 启动方式：dialogue=对话框（当前唯一实现），voice=语音（未来新增）
    @AppStorage("launchMode") private var launchMode = LaunchMode.dialogue.rawValue
    @AppStorage("showStatusBar") private var showStatusBar = true
    @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding = false
    @ObservedObject private var taskStore = TaskStore.shared
    @State private var showOnboarding = false
    @State private var launchAtLogin = false
    @State private var launchAtLoginError: String?
    @State private var notificationTestMessage: String?
    @State private var notificationTestSucceeded = false
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            liquidBackdrop
            if showOnboarding {
                OnboardingView(
                    onFinish: finishOnboarding,
                    onSkip: finishOnboarding
                )
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        header
                        sectionCard { launchModeSection }
                        sectionCard { generalSection }
                        SetupView()
                        if !taskStore.historyRecords.isEmpty {
                            sectionCard { recentTasksSection }
                        }
                        sectionCard { usageSection }
                    }
                    .padding(20)
                    .frame(width: 520, alignment: .leading)
                }
            }
        }
        .frame(width: 520, height: 720)
        .onAppear {
            // 状态栏「打开主界面」需要 SwiftUI 的 openWindow 能力，从视图注入
            StatusBarController.shared.openMainWindow = { openWindow(id: "main") }
            StatusBarController.shared.setVisible(showStatusBar)
            refreshLaunchAtLoginStatus()
            if !hasCompletedOnboarding {
                showOnboarding = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .reopenMainWindow)) { _ in
            openWindow(id: "main")
        }
        .onChange(of: showStatusBar) { visible in
            StatusBarController.shared.setVisible(visible)
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 38, height: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text("帮我")
                    .font(.title2.bold())
                Text("Finder 右键或 ⌃⌥H 唤起指令浮窗")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                showOnboarding = true
            } label: {
                Label("新手引导", systemImage: "sparkles")
            }
            .helpMeGlassButton()
            .controlSize(.small)
            .help("重新查看首次启动引导")
        }
        .padding(.horizontal, 2)
    }

    private func finishOnboarding() {
        hasCompletedOnboarding = true
        showOnboarding = false
        refreshLaunchAtLoginStatus()
    }

    /// 蓝到白的半透明渐变底色，让 Liquid Glass 卡片能折射出环境色与高光。
    private var liquidBackdrop: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
            Color(nsColor: .windowBackgroundColor).opacity(colorScheme == .dark ? 0.32 : 0.30)
            LinearGradient(
                colors: [
                    Color(red: 0.38, green: 0.63, blue: 1.0).opacity(colorScheme == .dark ? 0.55 : 0.66),
                    Color(red: 0.72, green: 0.85, blue: 1.0).opacity(colorScheme == .dark ? 0.25 : 0.40),
                    Color.white.opacity(colorScheme == .dark ? 0.18 : 0.85)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        .ignoresSafeArea()
    }

    private func sectionCard<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .helpMeGlassSurface()
    }

    // MARK: - 启动方式

    private var launchModeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("启动方式", systemImage: "slider.horizontal.3")
                .font(.headline)
            Picker("", selection: $launchMode) {
                Text("对话框启动").tag(LaunchMode.dialogue.rawValue)
                Text("语音启动").tag(LaunchMode.voice.rawValue)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            Text(launchMode == LaunchMode.voice.rawValue
                 ? "浮窗打开后自动开始录音，说完点停止按钮结束"
                 : "浮窗打开后手动输入指令")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - 通用设置

    private var generalSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("通用", systemImage: "gearshape")
                .font(.headline)
            Toggle("常驻状态栏（后台入口与完全退出）", isOn: $showStatusBar)
            Toggle("开机启动", isOn: Binding(
                get: { launchAtLogin },
                set: { setLaunchAtLogin($0) }
            ))
            if let error = launchAtLoginError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            Divider()
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("通知测试")
                    Text("手动发送一条测试通知，确认系统通知是否正常")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("发送测试通知") {
                    sendTestNotification()
                }
                .helpMeGlassButton()
            }
            if let notificationTestMessage {
                Text(notificationTestMessage)
                    .font(.caption)
                    .foregroundStyle(notificationTestSucceeded ? Color.secondary : Color.red)
            }
        }
    }

    private func sendTestNotification() {
        notificationTestMessage = nil
        TaskStore.shared.sendTestNotification { errorMessage in
            notificationTestSucceeded = errorMessage == nil
            notificationTestMessage = errorMessage ?? "已发送，请留意系统通知"
        }
    }

    private func refreshLaunchAtLoginStatus() {
        let status = SMAppService.mainApp.status
        HelpMeLog.info("开机启动状态：\(status.rawValue)", category: "login-item")
        launchAtLogin = status == .enabled || status == .requiresApproval
        if status == .requiresApproval {
            launchAtLoginError = "已注册，但需在 系统设置 → 通用 → 登录项 中允许「帮我」"
        } else {
            launchAtLoginError = nil
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginError = nil
        do {
            if enabled {
                if SMAppService.mainApp.status != .enabled && SMAppService.mainApp.status != .requiresApproval {
                    try SMAppService.mainApp.register()
                }
            } else if SMAppService.mainApp.status != .notRegistered {
                try SMAppService.mainApp.unregister()
            }
            refreshLaunchAtLoginStatus()
            HelpMeLog.info("开机启动已更新为：\(launchAtLogin ? "开启" : "关闭")", category: "login-item")
        } catch {
            refreshLaunchAtLoginStatus()
            launchAtLoginError = "设置失败：\(error.localizedDescription)"
            HelpMeLog.error("设置开机启动失败：\(error.localizedDescription)", category: "login-item")
        }
    }

    private var recentTasksSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("最近任务", systemImage: "clock.arrow.circlepath")
                .font(.headline)
            ForEach(Array(taskStore.historyRecords.prefix(3)), id: \.id) { record in
                Button {
                    openRecord(record.id)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: statusSymbol(for: record.state))
                            .font(.caption)
                            .foregroundStyle(statusColor(for: record.state))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(record.instruction)
                                .font(.caption)
                                .lineLimit(1)
                            Text("\(record.backendName) · \(record.createdAt.formatted(.relative(presentation: .named)))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(statusText(for: record.state))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .helpMeGlassInset(cornerRadius: 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func openRecord(_ id: String) {
        NSApp.activate(ignoringOtherApps: true)
        TaskStore.shared.onOpenResult?(id)
    }

    private func statusText(for state: AgentRunState) -> String {
        switch state {
        case .running: return "执行中"
        case .completed: return "已完成"
        case .stopped: return "已停止"
        case .failed: return "失败"
        }
    }

    private func statusSymbol(for state: AgentRunState) -> String {
        switch state {
        case .running: return "ellipsis.circle"
        case .completed: return "checkmark.circle.fill"
        case .stopped: return "stop.circle"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    private func statusColor(for state: AgentRunState) -> Color {
        switch state {
        case .running: return .secondary
        case .completed: return .green
        case .stopped: return .secondary
        case .failed: return .orange
        }
    }

    private var usageSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("使用说明", systemImage: "questionmark.circle")
                .font(.headline)
            Text("1. 在 Finder 中右键文件或文件夹，选择「帮我」\n2. 浮窗中输入指令，发送后浮窗关闭\n3. 处理过程与结果通过系统通知回执，点击通知或「最近任务」查看详情，支持继续追问\n4. 关闭本窗口即转入后台运行；完全退出请使用状态栏菜单")
                .font(.caption)
                .foregroundStyle(.secondary)
            Label("环境要求", systemImage: "checklist")
                .font(.subheadline)
                .padding(.top, 4)
            Text("• dsh：安装并登录 DeepSeek Harness 桌面版（自动使用内置 dsh）\n• opencode（可选）：安装并执行 opencode auth login，在「AI 后端」中选择模型\n• 热键 ⌃⌥H 需开启「辅助功能」权限；读取 Finder 需允许「自动化」权限")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

enum LaunchMode: String {
    case dialogue
    case voice
}

extension Notification.Name {
    static let reopenMainWindow = Notification.Name("reopenMainWindow")
}
