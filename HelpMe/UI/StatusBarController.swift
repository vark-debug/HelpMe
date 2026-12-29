import AppKit

/// 状态栏常驻入口：图标 + 菜单（打开主界面 / 退出），可在设置中开关。
/// 关闭时右键/通知链路不受影响（后台 ≠ 暂停）。
@MainActor
final class StatusBarController {

    static let shared = StatusBarController()

    private var statusItem: NSStatusItem?
    /// 由 MainView 注入：openWindow(id: "main")
    var openMainWindow: (() -> Void)?

    private init() {}

    func setVisible(_ visible: Bool) {
        if visible {
            guard statusItem == nil else { return }
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = NSImage(
                systemSymbolName: "wand.and.stars",
                accessibilityDescription: "帮我"
            )
            item.menu = buildMenu()
            statusItem = item
        } else {
            guard let item = statusItem else { return }
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        let open = NSMenuItem(title: "打开主界面", action: #selector(openMain), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        menu.addItem(.separator())
        // 完全退出的唯一入口（关闭主窗口=后台运行，不退出）
        let quit = NSMenuItem(title: "退出帮我", action: #selector(quitApp), keyEquivalent: "")
        quit.target = self
        menu.addItem(quit)
        return menu
    }

    @objc private func openMain() {
        openMainWindow?()
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
