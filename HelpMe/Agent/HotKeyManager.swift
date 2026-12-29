import AppKit
import CoreGraphics

/// 热键诊断日志：统一走系统日志（subsystem=com.xucangshu.helpme，category=hotkey）。
enum HotKeyLog {
    static func log(_ message: String) {
        HelpMeLog.info(message, category: "hotkey")
    }
}

/// 全局热键（CGEventTap）：监听 ⌃⌥H 按下并吞掉该事件。
/// 需要「辅助功能」权限；未授权时每 5 秒自动重试，授权后即刻生效。
/// 弃用路线：Carbon RegisterEventHotKey 在 macOS 26 上注册成功但不派发事件。
final class HotKeyManager {

    static let shared = HotKeyManager()
    private var handler: (() -> Void)?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var retryTimer: Timer?
    private var didPromptPermission = false

    private static let hKeyCode: Int64 = 4 // kVK_ANSI_H
    private static let hotkeyFlags: CGEventFlags = [.maskControl, .maskAlternate]

    func registerControlOptionH(_ handler: @escaping () -> Void) {
        self.handler = handler
        startTap()
    }

    private func startTap() {
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, _ in
            guard type == .keyDown else { return Unmanaged.passUnretained(event) }
            let flags = event.flags.intersection([.maskControl, .maskAlternate, .maskCommand, .maskShift])
            if event.getIntegerValueField(.keyboardEventKeycode) == HotKeyManager.hKeyCode,
               flags == HotKeyManager.hotkeyFlags {
                HotKeyLog.log("⌃⌥H 命中")
                DispatchQueue.main.async { HotKeyManager.shared.handler?() }
                return nil // 吞掉，避免泄漏给前台 App
            }
            return Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(
            tap: CGEventTapLocation(rawValue: 1)!,      // kCGSessionEventTap
            place: CGEventTapPlacement(rawValue: 0)!,   // kCGHeadInsertEventTap
            options: CGEventTapOptions(rawValue: 0)!,   // kCGEventTapOptionDefault（可吞事件）
            eventsOfInterest: mask,
            callback: callback,
            userInfo: nil
        ) else {
            HotKeyLog.log("EventTap 创建失败，等待「辅助功能」授权，5 秒后自动重试")
            promptPermissionOnce()
            scheduleRetry()
            return
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = source
        retryTimer?.invalidate()
        HotKeyLog.log("全局热键 ⌃⌥H 已注册（CGEventTap）")
    }

    private func scheduleRetry() {
        retryTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in
            self?.startTap()
        }
    }

    private func promptPermissionOnce() {
        guard !didPromptPermission else { return }
        didPromptPermission = true
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.messageText = "需要「辅助功能」权限"
            alert.informativeText = "热键 ⌃⌥H 依赖辅助功能权限。\n请到 系统设置 → 隐私与安全性 → 辅助功能，添加当前运行的 HelpMe.app 并打开开关。授权后自动生效（无需重启）。"
            alert.addButton(withTitle: "知道了")
            alert.runModal()
        }
    }
}

/// 探测前台 Finder 窗口：当前文件夹 + 选中项。
/// 首次调用会触发「HelpMe 想要控制 Finder」的自动化授权弹窗。
enum FinderProbe {

    /// 返回 (工作区目录, 选中文件路径, 错误码)。无 Finder 窗口打开或被拒绝时返回空。
    static func frontWindowInfo() -> (cwd: String?, files: [String], errorCode: Int?) {
        let source = """
        tell application "Finder"
            if (count of Finder windows) is 0 then return ""
            set folderPath to POSIX path of (target of front Finder window as alias)
            set selPaths to ""
            try
                repeat with f in (get selection)
                    set selPaths to selPaths & POSIX path of (f as alias) & linefeed
                end repeat
            end try
            return folderPath & linefeed & selPaths
        end tell
        """
        guard let script = NSAppleScript(source: source) else { return (nil, [], nil) }
        var error: NSDictionary?
        let output = script.executeAndReturnError(&error)
        if let error {
            let message = error["NSAppleScriptErrorMessage"] as? String ?? "未知错误"
            let code = error["NSAppleScriptErrorNumber"] as? Int ?? 0
            HotKeyLog.log("Finder 探测失败 code=\(code): \(message)")
            return (nil, [], code)
        }
        let lines = output.stringValue?
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty } ?? []
        guard let cwd = lines.first else { return (nil, [], nil) }
        return (cwd, Array(lines.dropFirst()), nil)
    }
}
