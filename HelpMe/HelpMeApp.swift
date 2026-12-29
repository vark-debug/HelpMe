import Cocoa
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {

    private let panelController = FloatingPanelController()
    private var backgroundActivity: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 后台常驻监听热键/右键指令：禁止 App Nap 延迟唤醒浮窗
        backgroundActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated],
            reason: "监听全局快捷键与 Finder 右键指令"
        )
        // 通知：处理中/完成提醒 + 点击唤起结果浮窗
        TaskStore.shared.onOpenResult = { [weak self] recordID in
            self?.panelController.presentResult(recordID: recordID)
        }
        // 首次启动把通知授权交给引导页申请，避免系统弹窗抢在引导之前出现
        let onboardingCompleted = UserDefaults.standard.bool(forKey: "hasCompletedOnboarding")
        TaskStore.shared.configureNotifications(requestAuthorization: onboardingCompleted)

        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleNewTaskNotification),
            name: IPCConstants.newTaskNotificationName,
            object: nil
        )
        consumePending() // 启动时扫描 pending 目录，兜底冷启动期间错过的通知

        // 全局热键 ⌃⌥H：仅当前台是 Finder 时响应（⌥Space/⌃⌥Space 均被系统占用，见方案文档坑清单）
        HotKeyManager.shared.registerControlOptionH { [weak self] in
            self?.handleHotKey()
        }
    }

    private func handleHotKey() {
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "nil"
        HotKeyLog.log("热键处理：前台=\(front)")
        guard front == "com.apple.finder" else {
            return // 前台不是 Finder，不响应
        }
        // NSAppleScript 非线程安全，必须主线程执行（几十毫秒可接受）
        let info = FinderProbe.frontWindowInfo()
        guard let cwd = info.cwd else {
            if info.errorCode == -1743 {
                showAutomationPermissionAlert()
            } else {
                HotKeyLog.log("Finder 探测未返回工作区目录")
            }
            return
        }
        HotKeyLog.log("Finder 探测成功，文件数=\(info.files.count)")
        let payload = TaskPayload(
            taskId: UUID().uuidString,
            timestamp: Date().timeIntervalSince1970,
            cwd: cwd,
            files: info.files
        )
        panelController.present(task: payload)
    }

    private func showAutomationPermissionAlert() {
        let alert = NSAlert()
        alert.messageText = "需要「自动化」权限"
        alert.informativeText = "热键需要读取 Finder 当前文件夹和选中的文件。\n请在 系统设置 → 隐私与安全性 → 自动化 中允许「帮我」控制 Finder，然后再次按 ⌃⌥H。"
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "稍后")
        if alert.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func handleNewTaskNotification() {
        HelpMeLog.info("收到 Finder 右键任务通知", category: "ipc")
        consumePending()
    }

    /// 关闭主窗口只退回后台状态栏运行，不退出应用
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// 启动台/Dock 点击已运行的后台实例时，重新打开主界面
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            NotificationCenter.default.post(name: .reopenMainWindow, object: nil)
        }
        return true
    }

    /// 完全退出前停掉所有运行中的任务；最多等待 2 秒让 dsh 优雅退出
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard TaskStore.shared.hasRunningTasks else { return .terminateNow }
        TaskStore.shared.stopAllRunning()
        let deadline = Date().addingTimeInterval(2)
        func waitOrReply() {
            if !TaskStore.shared.hasRunningTasks || Date() >= deadline {
                NSApp.reply(toApplicationShouldTerminate: true)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: waitOrReply)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: waitOrReply)
        return .terminateLater
    }

    private func consumePending() {
        let payloads = TaskPayloadStore.consumeAll()
        guard !payloads.isEmpty else { return }
        DispatchQueue.main.async {
            // 按投递时间顺序处理全部待办任务；输入浮窗忙时由 FloatingPanelController 排队
            for payload in payloads {
                self.panelController.present(task: payload)
            }
        }
    }
}

@main
struct HelpMeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // 主界面：单实例窗口（重复点击「打开主界面」只前置已有窗口，不会多开）
        Window("帮我", id: "main") {
            MainView()
        }
        .defaultSize(width: 520, height: 720)
        .windowResizability(.contentSize)
    }
}
