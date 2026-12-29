import AppKit
import ApplicationServices
import AVFoundation
import Combine
import Speech
import UserNotifications

/// 引导页与设置页共用的权限状态。
enum PermissionState: Equatable {
    case granted
    case denied
    case notDetermined
    /// 需要用户手动确认或触发一次检测（例如 Finder 自动化 / Finder 扩展）
    case pending
}

/// 首次启动引导使用的权限中心：查询、申请并打开对应的系统设置页面。
@MainActor
final class PermissionCenter: ObservableObject {

    @Published private(set) var accessibility: PermissionState = .denied
    @Published private(set) var finderAutomation: PermissionState = .pending
    @Published private(set) var finderExtension: PermissionState = .pending
    @Published private(set) var notifications: PermissionState = .notDetermined
    @Published private(set) var microphone: PermissionState = .notDetermined
    @Published private(set) var speech: PermissionState = .notDetermined

    /// 核心权限：辅助功能、读取 Finder、Finder 右键扩展。
    var coreReadyCount: Int {
        [accessibility, finderAutomation, finderExtension]
            .filter { $0 == .granted }
            .count
    }

    let coreTotalCount = 3

    private var activationObserver: NSObjectProtocol?

    // MARK: - 生命周期

    func startMonitoring() {
        refresh()
        guard activationObserver == nil else { return }
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                // 用户从系统设置返回时，自动刷新所有权限状态；曾被拒绝的 Finder 自动化再静默复测一次
                self.refresh()
                if self.finderAutomation == .denied {
                    self.testFinderAutomation()
                }
            }
        }
    }

    func stopMonitoring() {
        if let observer = activationObserver {
            NotificationCenter.default.removeObserver(observer)
            activationObserver = nil
        }
    }

    func refresh() {
        refreshLocalStates()
        refreshNotificationSettings()
        refreshFinderExtension()
    }

    private func refreshLocalStates() {
        accessibility = AXIsProcessTrusted() ? .granted : .denied
        microphone = Self.map(AVCaptureDevice.authorizationStatus(for: .audio))
        speech = Self.map(SFSpeechRecognizer.authorizationStatus())
    }

    // MARK: - 通知

    private func refreshNotificationSettings() {
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            let state = Self.map(settings.authorizationStatus)
            Task { @MainActor in
                self?.notifications = state
            }
        }
    }

    func requestNotifications() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] granted, _ in
            Task { @MainActor in
                self?.notifications = granted ? .granted : .denied
                self?.refreshNotificationSettings()
            }
        }
    }

    func openNotificationSettings() {
        openSettings("x-apple.systempreferences:com.apple.Notifications-Settings.extension")
    }

    // MARK: - 辅助功能

    func requestAccessibility() {
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [promptKey: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        openAccessibilitySettings()
        refreshLocalStates()
    }

    func openAccessibilitySettings() {
        openSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    // MARK: - Finder 自动化

    /// 主动触发一次 Finder AppleEvent，用于确认自动化权限是否已允许。
    func testFinderAutomation() {
        guard let script = NSAppleScript(source: "tell application \"Finder\" to get name") else {
            finderAutomation = .pending
            return
        }
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        if let error {
            let code = error["NSAppleScriptErrorNumber"] as? Int ?? 0
            finderAutomation = code == -1743 ? .denied : .pending
            HelpMeLog.info("引导页 Finder 自动化检测 code=\(code)", category: "onboarding")
        } else {
            finderAutomation = result.stringValue != nil ? .granted : .pending
        }
    }

    func openAutomationSettings() {
        openSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")
    }

    // MARK: - Finder 扩展

    func refreshFinderExtension() {
        let identifier = (Bundle.main.bundleIdentifier ?? "com.xucangshu.helpme.dev") + ".FinderSync"
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let state = Self.readFinderExtensionState(identifier: identifier)
            Task { @MainActor in
                self?.finderExtension = state
            }
        }
    }

    func openFinderExtensionSettings() {
        openSettings(
            "x-apple.systempreferences:com.apple.ExtensionsPreferences?extensionPointIdentifier=com.apple.FinderSync",
            fallback: "x-apple.systempreferences:com.apple.ExtensionsPreferences"
        )
    }

    // MARK: - 语音（可选）

    func requestMicrophone() {
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
            Task { @MainActor in self?.refreshLocalStates() }
        }
    }

    func openMicrophoneSettings() {
        openSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
    }

    func requestSpeech() {
        SFSpeechRecognizer.requestAuthorization { [weak self] _ in
            Task { @MainActor in self?.refreshLocalStates() }
        }
    }

    func openSpeechSettings() {
        openSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition")
    }

    // MARK: - 系统设置入口

    private func openSettings(_ primary: String, fallback: String? = nil) {
        if let url = URL(string: primary), NSWorkspace.shared.open(url) {
            return
        }
        if let fallback, let url = URL(string: fallback) {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - 状态映射

    private static func map(_ status: AVAuthorizationStatus) -> PermissionState {
        switch status {
        case .authorized: return .granted
        case .denied, .restricted: return .denied
        case .notDetermined: return .notDetermined
        @unknown default: return .pending
        }
    }

    private static func map(_ status: SFSpeechRecognizerAuthorizationStatus) -> PermissionState {
        switch status {
        case .authorized: return .granted
        case .denied, .restricted: return .denied
        case .notDetermined: return .notDetermined
        @unknown default: return .pending
        }
    }

    private static func map(_ status: UNAuthorizationStatus) -> PermissionState {
        switch status {
        case .authorized, .provisional, .ephemeral: return .granted
        case .denied: return .denied
        case .notDetermined: return .notDetermined
        @unknown default: return .pending
        }
    }

    /// 通过 pluginkit 读取 Finder 扩展的用户启用状态。
    private nonisolated static func readFinderExtensionState(identifier: String) -> PermissionState {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
        process.arguments = ["-m", "-i", identifier]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        do {
            try process.run()
        } catch {
            return .pending
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard let output = String(data: data, encoding: .utf8),
              let line = output.split(whereSeparator: \.isNewline)
                  .first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else {
            return .pending
        }
        switch line.first {
        case "+", "!": return .granted
        case "-": return .denied
        default: return .pending
        }
    }
}
