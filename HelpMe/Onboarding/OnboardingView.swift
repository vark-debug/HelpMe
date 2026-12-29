import AppKit
import ServiceManagement
import SwiftUI

/// 首次启动引导：欢迎 → 系统权限 → AI 后端 → 完成。
struct OnboardingView: View {
    let onFinish: () -> Void
    let onSkip: () -> Void

    @State private var step = 0
    @StateObject private var permissions = PermissionCenter()
    @ObservedObject private var registry = AgentBackendRegistry.shared
    @AppStorage("showStatusBar") private var showStatusBar = true

    @State private var launchAtLogin = false
    @State private var launchAtLoginError: String?
    @State private var notificationMessage: String?
    @State private var notificationSucceeded = false
    @State private var backendName = ""
    @State private var backendReady: Bool?

    private let stepCount = 4

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    stepHeader
                    stepContent
                }
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            footer
        }
        .onAppear {
            permissions.startMonitoring()
            refreshLaunchAtLoginStatus()
        }
        .onDisappear {
            permissions.stopMonitoring()
        }
    }

    // MARK: - 顶部进度

    private var topBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                ForEach(0..<stepCount, id: \.self) { index in
                    Capsule()
                        .fill(index <= step ? Color.accentColor : Color.primary.opacity(0.12))
                        .frame(width: index == step ? 22 : 12, height: 5)
                        .animation(.easeInOut(duration: 0.2), value: step)
                }
            }
            Text("步骤 \(step + 1) / \(stepCount)")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            if step < stepCount - 1 {
                Button("稍后设置") {
                    onSkip()
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 4)
    }

    // MARK: - 步骤头部

    private var stepInfo: (icon: String, title: String, subtitle: String) {
        switch step {
        case 0:
            return ("hand.wave", "欢迎使用帮我", "在 Finder 里说一句，把重复操作交给本地 AI Agent。")
        case 1:
            return ("lock.shield", "配置系统权限", "这些权限用于响应快捷键、读取 Finder 并推送结果。完成授权后回到本窗口会自动刷新状态。")
        case 2:
            return ("cpu", "连接 AI 后端", "选择一个本机后端并测试连接，之后可随时在主界面调整。")
        default:
            return ("checkmark.seal", "准备就绪", "确认以下状态后就可以开始使用了。")
        }
    }

    private var stepHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                if step == 0 {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 44, height: 44)
                } else {
                    Image(systemName: stepInfo.icon)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(.blue)
                        .frame(width: 40, height: 40)
                        .background(Color.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                Text(stepInfo.title)
                    .font(.title2.bold())
            }
            Text(stepInfo.subtitle)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - 步骤内容

    @ViewBuilder
    private var stepContent: some View {
        switch step {
        case 0: welcomeStep
        case 1: permissionsStep
        case 2: backendStep
        default: finishStep
        }
    }

    private var welcomeStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionCard {
                VStack(alignment: .leading, spacing: 8) {
                    welcomeRow(
                        icon: "cursorarrow.click.2",
                        title: "Finder 右键「帮我」",
                        detail: "自动带入当前文件夹与选中的文件作为工作区"
                    )
                    welcomeRow(
                        icon: "keyboard",
                        title: "⌃⌥H 全局快捷键",
                        detail: "在 Finder 前台随时唤起指令浮窗，打开即可直接输入"
                    )
                    welcomeRow(
                        icon: "sparkles",
                        title: "本地 AI Agent",
                        detail: "支持 dsh 与 opencode，流式展示推理、工具调用与最终结果"
                    )
                }
            }
            Label("接下来会带你完成系统权限和 AI 后端配置，通常只需要一分钟。", systemImage: "info.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 2)
        }
    }

    private func welcomeRow(icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.blue)
                .frame(width: 28, height: 28)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.medium))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(9)
        .helpMeGlassInset(cornerRadius: 11)
    }

    // MARK: - 系统权限

    private var permissionsStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionCard { permissionSummary }
            sectionCard {
                VStack(alignment: .leading, spacing: 8) {
                    sectionTitle("核心权限", icon: "checkmark.shield")
                    accessibilityRow
                    automationRow
                    finderExtensionRow
                }
            }
            sectionCard {
                VStack(alignment: .leading, spacing: 8) {
                    sectionTitle("推荐权限", icon: "bell")
                    notificationRow
                    if let message = notificationMessage {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(notificationSucceeded ? Color.secondary : Color.red)
                            .padding(.horizontal, 2)
                    }
                }
            }
            sectionCard {
                VStack(alignment: .leading, spacing: 8) {
                    sectionTitle("语音输入（可选）", icon: "waveform")
                    microphoneRow
                    speechRow
                }
            }
        }
    }

    private var permissionSummary: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: permissions.coreReadyCount == permissions.coreTotalCount
                  ? "checkmark.seal.fill" : "shield.lefthalf.filled")
                .font(.title3)
                .foregroundStyle(permissions.coreReadyCount == permissions.coreTotalCount ? Color.green : Color.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("核心权限 \(permissions.coreReadyCount)/\(permissions.coreTotalCount) 已就绪")
                    .font(.callout.weight(.medium))
                Text("修改系统设置后回到本窗口会自动刷新")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("重新检测") {
                permissions.refresh()
            }
            .helpMeGlassButton()
            .controlSize(.small)
        }
    }

    private func sectionTitle(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon)
            .font(.subheadline.weight(.semibold))
    }

    private var accessibilityRow: some View {
        PermissionRow(
            icon: "keyboard",
            title: "全局快捷键",
            detail: "使用 ⌃⌥H 唤起指令浮窗，需要开启「辅助功能」权限",
            state: permissions.accessibility,
            actionTitle: permissions.accessibility == .granted ? nil : "去开启",
            action: { permissions.requestAccessibility() }
        )
    }

    private var automationRow: some View {
        let actionTitle: String?
        let action: (() -> Void)?
        switch permissions.finderAutomation {
        case .granted:
            actionTitle = nil
            action = nil
        case .denied:
            actionTitle = "打开设置"
            action = { permissions.openAutomationSettings() }
        default:
            actionTitle = "测试权限"
            action = { permissions.testFinderAutomation() }
        }
        return PermissionRow(
            icon: "folder.badge.gearshape",
            title: "读取 Finder",
            detail: "快捷键唤起时获取当前文件夹和选中的文件，需要允许「自动化」控制 Finder",
            state: permissions.finderAutomation,
            actionTitle: actionTitle,
            action: action
        )
    }

    private var finderExtensionRow: some View {
        PermissionRow(
            icon: "cursorarrow.click.2",
            title: "Finder 右键菜单",
            detail: "在「访达扩展」中启用「帮我 Finder 扩展」；启用后如右键菜单未出现，可重启 Finder",
            state: permissions.finderExtension,
            actionTitle: permissions.finderExtension == .granted ? "管理" : "去启用",
            action: { permissions.openFinderExtensionSettings() }
        )
    }

    private var notificationRow: some View {
        let actionTitle: String
        let action: () -> Void
        switch permissions.notifications {
        case .granted:
            actionTitle = "测试通知"
            action = { sendNotificationTest() }
        case .denied:
            actionTitle = "打开设置"
            action = { permissions.openNotificationSettings() }
        case .notDetermined, .pending:
            actionTitle = "允许"
            action = { permissions.requestNotifications() }
        }
        return PermissionRow(
            icon: "bell.badge",
            title: "任务通知",
            detail: "任务进度与完成时发送提醒，点击通知可直接打开结果浮窗",
            state: permissions.notifications,
            actionTitle: actionTitle,
            action: action
        )
    }

    private var microphoneRow: some View {
        let actionTitle: String?
        let action: (() -> Void)?
        switch permissions.microphone {
        case .granted:
            actionTitle = nil
            action = nil
        case .denied:
            actionTitle = "打开设置"
            action = { permissions.openMicrophoneSettings() }
        case .notDetermined, .pending:
            actionTitle = "授权"
            action = { permissions.requestMicrophone() }
        }
        return PermissionRow(
            icon: "mic",
            title: "麦克风",
            detail: "语音输入指令时录制音频；仅在选择「语音启动」时需要",
            state: permissions.microphone,
            actionTitle: actionTitle,
            action: action,
            optional: true
        )
    }

    private var speechRow: some View {
        let actionTitle: String?
        let action: (() -> Void)?
        switch permissions.speech {
        case .granted:
            actionTitle = nil
            action = nil
        case .denied:
            actionTitle = "打开设置"
            action = { permissions.openSpeechSettings() }
        case .notDetermined, .pending:
            actionTitle = "授权"
            action = { permissions.requestSpeech() }
        }
        return PermissionRow(
            icon: "waveform",
            title: "语音识别",
            detail: "把语音转成指令文本，识别优先在本机完成",
            state: permissions.speech,
            actionTitle: actionTitle,
            action: action,
            optional: true
        )
    }

    private func sendNotificationTest() {
        notificationMessage = nil
        TaskStore.shared.sendTestNotification { message in
            Task { @MainActor in
                notificationSucceeded = message == nil
                notificationMessage = message ?? "已发送，请留意系统通知"
            }
        }
    }

    // MARK: - AI 后端

    private var backendStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("需要本机已安装并登录对应后端；dsh 默认复用 DeepSeek Harness 桌面版凭据，无需填写 API Key。", systemImage: "info.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            SetupView()
        }
    }

    // MARK: - 完成

    private var finishStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionCard {
                VStack(alignment: .leading, spacing: 8) {
                    summaryRow(
                        icon: "lock.shield",
                        title: "系统权限",
                        detail: "核心权限 \(permissions.coreReadyCount)/\(permissions.coreTotalCount) 已就绪",
                        state: permissions.coreReadyCount == permissions.coreTotalCount ? .granted : .denied
                    )
                    summaryRow(
                        icon: "cpu",
                        title: "AI 后端",
                        detail: backendDetailText,
                        state: backendReady == true ? .granted : (backendReady == false ? .denied : .pending)
                    )
                }
            }
            sectionCard {
                VStack(alignment: .leading, spacing: 8) {
                    sectionTitle("常规设置", icon: "gearshape")
                    Toggle("开机启动", isOn: Binding(
                        get: { launchAtLogin },
                        set: { setLaunchAtLogin($0) }
                    ))
                    Toggle("常驻状态栏（后台入口与完全退出）", isOn: $showStatusBar)
                    if let error = launchAtLoginError {
                        Text(error).font(.caption).foregroundStyle(.red)
                    }
                }
            }
            sectionCard {
                VStack(alignment: .leading, spacing: 8) {
                    sectionTitle("快捷使用", icon: "lightbulb")
                    Label("在 Finder 中右键文件或文件夹，选择「帮我」", systemImage: "cursorarrow.click.2")
                        .font(.caption)
                    Label("在 Finder 前台按 ⌃⌥H 唤起指令浮窗", systemImage: "keyboard")
                        .font(.caption)
                    Text("关闭主窗口后会在后台继续运行；之后可以在主界面右上角的「新手引导」重新打开本引导。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var backendDetailText: String {
        if backendName.isEmpty {
            return "尚未选择后端，可在主界面继续配置"
        }
        switch backendReady {
        case true: return "\(backendName) 已连接"
        case false: return "\(backendName) 当前不可用，可在主界面继续配置"
        case nil: return "正在检测 \(backendName)…"
        }
    }

    private func prepareCompletionStep() {
        refreshLaunchAtLoginStatus()
        let backend = registry.selectedBackend
        backendName = backend?.displayName ?? ""
        backendReady = nil
        guard let backend else {
            backendReady = false
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let available = backend.probe().isAvailable
            DispatchQueue.main.async {
                backendReady = available
            }
        }
    }

    private func summaryRow(icon: String, title: String, detail: String, state: PermissionState) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.blue)
                .frame(width: 28, height: 28)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.medium))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            PermissionStatusBadge(state: state, grantedText: "已就绪", deniedText: "待完善", pendingText: "检测中")
        }
        .padding(9)
        .helpMeGlassInset(cornerRadius: 11)
    }

    // MARK: - 底部操作

    private var footer: some View {
        HStack(spacing: 10) {
            if step > 0 {
                Button("上一步") {
                    step -= 1
                }
                .helpMeGlassButton()
            }
            Spacer()
            Button(primaryButtonTitle) {
                advance()
            }
            .helpMeGlassButton(prominent: true)
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 18)
    }

    private var primaryButtonTitle: String {
        switch step {
        case 0: return "开始配置"
        case 1, 2: return "下一步"
        default: return "开始使用"
        }
    }

    private func advance() {
        guard step < stepCount - 1 else {
            onFinish()
            return
        }
        step += 1
        if step == stepCount - 1 {
            prepareCompletionStep()
        }
    }

    // MARK: - 通用布局

    private func sectionCard<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .helpMeGlassSurface()
    }

    // MARK: - 开机启动

    private func refreshLaunchAtLoginStatus() {
        let status = SMAppService.mainApp.status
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
            HelpMeLog.info("引导页开机启动已更新为：\(launchAtLogin ? "开启" : "关闭")", category: "login-item")
        } catch {
            refreshLaunchAtLoginStatus()
            launchAtLoginError = "设置失败：\(error.localizedDescription)"
            HelpMeLog.error("引导页设置开机启动失败：\(error.localizedDescription)", category: "login-item")
        }
    }
}

// MARK: - 权限行与状态徽标

private struct PermissionRow: View {
    let icon: String
    let title: String
    let detail: String
    let state: PermissionState
    let actionTitle: String?
    let action: (() -> Void)?
    var optional: Bool = false

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.blue)
                .frame(width: 28, height: 28)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title).font(.callout.weight(.medium))
                    if optional {
                        Text("可选")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.08), in: Capsule())
                    }
                    PermissionStatusBadge(state: state)
                }
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .helpMeGlassButton()
                    .controlSize(.small)
            }
        }
        .padding(9)
        .helpMeGlassInset(cornerRadius: 11)
    }
}

private struct PermissionStatusBadge: View {
    let state: PermissionState
    var grantedText: String = "已就绪"
    var deniedText: String = "未授权"
    var pendingText: String = "待确认"

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: symbol)
            Text(text)
        }
        .font(.caption2.weight(.medium))
        .foregroundStyle(color)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(color.opacity(0.14), in: Capsule())
    }

    private var text: String {
        switch state {
        case .granted: return grantedText
        case .denied: return deniedText
        case .notDetermined: return "未设置"
        case .pending: return pendingText
        }
    }

    private var symbol: String {
        switch state {
        case .granted: return "checkmark.circle.fill"
        case .denied: return "exclamationmark.triangle.fill"
        case .notDetermined, .pending: return "circle.dashed"
        }
    }

    private var color: Color {
        switch state {
        case .granted: return .green
        case .denied: return .orange
        case .notDetermined, .pending: return .secondary
        }
    }
}
