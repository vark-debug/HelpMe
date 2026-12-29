import AppKit
import SwiftUI

/// 非激活浮动面板：不抢 Finder 焦点，Esc 关闭。
/// 两态：输入态（TaskInputView）→ 发送后关闭浮窗转后台执行（TaskStore），
/// 点击通知唤起结果态（ResultView）。
final class FloatingPanelController {

    private var panel: NSPanel?
    private var queuedTasks: [TaskPayload] = []
    private var isShowingInput = false

    func present(task: TaskPayload) {
        guard !isShowingInput else {
            queuedTasks.append(task)
            return
        }
        presentInput(task)
    }

    private func presentInput(_ task: TaskPayload) {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        isShowingInput = true
        let inputView = TaskInputView(
            payload: task,
            onStart: { [weak self] instruction in
                guard let self else { return }
                self.beginBackgroundRun(task: task, instruction: instruction)
                self.inputDidClose()
            },
            onClose: { [weak self] in
                self?.panel?.orderOut(nil)
                self?.inputDidClose()
            }
        )
        setContent(inputView, on: panel)
        // 只让非激活浮窗成为 key，不激活整个 App（避免把主窗口一并抬到 Finder 前面）
        panel.makeKeyAndOrderFront(nil)
        HelpMeLog.info("输入浮窗已显示并聚焦", category: "panel")
    }

    private func inputDidClose() {
        isShowingInput = false
        guard !queuedTasks.isEmpty else { return }
        let next = queuedTasks.removeFirst()
        DispatchQueue.main.async { [weak self] in
            self?.presentInput(next)
        }
    }

    // MARK: - 后台执行

    private func beginBackgroundRun(task: TaskPayload, instruction: String) {
        panel?.orderOut(nil) // 发送即关闭，不挡工作区
        guard let backend = AgentBackendRegistry.shared.selectedBackend else {
            queuedTasks.removeAll()
            showSetupHint(message: "没有已注册的 AI 后端，请先在设置页选择后端。")
            return
        }
        let availability = backend.probe()
        guard availability.isAvailable else {
            queuedTasks.removeAll()
            let message = availability.message ?? "\(backend.displayName) 当前不可用，请在设置页检查配置。"
            showSetupHint(message: message)
            return
        }
        TaskStore.shared.start(payload: task, instruction: instruction)
    }

    /// 通知点击 → 打开结果浮窗（执行中实时刷新，结束后静态展示）。
    func presentResult(recordID: String) {
        guard let record = TaskStore.shared.record(withID: recordID) else { return }
        isShowingInput = false
        let panel = self.panel ?? makePanel()
        self.panel = panel
        let resultView = ResultView(
            record: record,
            onClose: { [weak panel] in panel?.orderOut(nil) },
            onShowRecord: { [weak self] id in self?.presentResult(recordID: id) }
        )
        setContent(resultView, on: panel)
        panel.makeKeyAndOrderFront(nil)
    }

    private func showSetupHint(message: String) {
        guard let panel else { return }
        let alert = NSAlert()
        alert.messageText = "AI 后端不可用"
        alert.informativeText = message
        alert.addButton(withTitle: "打开设置")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn {
            DispatchQueue.main.async {
                NSApp.activate(ignoringOtherApps: true)
                StatusBarController.shared.openMainWindow?()
            }
        }
        panel.orderOut(nil)
    }

    // MARK: - 私有

    private func setContent(_ view: some View, on panel: NSPanel) {
        let hosting = NSHostingView(rootView: view)
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentView = hosting
        let size = hosting.fittingSize
        if size.width > 1, size.height > 1 {
            panel.setContentSize(size)
        }
        panel.center()
    }

    private func makePanel() -> NSPanel {
        let panel = GlassPanel(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 220),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        // 透明无边框窗口：避免系统标题栏文字/窗口描边与 SwiftUI 玻璃圆角叠在一起
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.becomesKeyOnlyIfNeeded = true // 不激活整个 App，点击输入框才成为 key
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        return panel
    }
}

/// 无边框浮窗默认不能成为 key，这里放开以支持输入框和快捷键。
private final class GlassPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
