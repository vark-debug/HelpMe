import Cocoa
import FinderSync

final class FinderSync: FIFinderSync {

    override init() {
        super.init()
        // 观察整个用户主目录，右键任何位置都可用
        // 注意：沙盒进程里 NSHomeDirectory()/~ 展开的是沙盒容器路径，必须用 getpwuid 拿真实主目录
        guard let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir else { return }
        let home = String(cString: UnsafePointer(dir))
        FIFinderSyncController.default().directoryURLs = [URL(fileURLWithPath: home)]
    }

    // Items / Container / Sidebar 三种都要实现，否则「右键空白处」不出现菜单
    override func menu(for menuKind: FIMenuKind) -> NSMenu {
        let menu = NSMenu(title: "")
        let item = NSMenuItem(title: "帮我", action: #selector(sendTask(_:)), keyEquivalent: "")
        item.image = Self.whiteSymbol("wand.and.stars")
        item.target = self
        menu.addItem(item)
        return menu
    }

    /// 白色 SF Symbol：非模板图，显式白色填充。
    private static func whiteSymbol(_ name: String, pointSize: CGFloat = 16) -> NSImage? {
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: name) else { return nil }
        let size = NSSize(width: pointSize, height: pointSize)
        return NSImage(size: size, flipped: false) { rect in
            symbol.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
            NSColor.white.setFill()
            rect.fill(using: .sourceAtop)
            return true
        }
    }

    @objc private func sendTask(_ sender: NSMenuItem) {
        let controller = FIFinderSyncController.default()
        let files = (controller.selectedItemURLs() ?? []).map(\.path)
        // 工作区语义：选中文件→第一个文件的父目录；空白处/文件夹→该目录本身
        let cwd = controller.targetedURL()?.path
            ?? files.first.map { URL(fileURLWithPath: $0).deletingLastPathComponent().path }
        guard let cwd else {
            HelpMeLog.warning("无法确定工作区目录", category: "finder-sync")
            return
        }

        // 1. 写 payload 文件（主 App 冷启动后会扫描补收）
        let submitted = TaskPayloadStore.submit(files: files, cwd: cwd)
        HelpMeLog.info("投递任务：文件数=\(files.count)，submitted=\(submitted)", category: "finder-sync")

        // 2. 拉起主 App（未运行才启动，避免对已运行实例触发 reopen 弹窗）
        // submit 内已同步广播即时通知，主 App 在运行时无需再走启动流程
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: IPCConstants.appBundleIdentifier)
            .contains { !$0.isTerminated }
        let appURL = Bundle(for: FinderSync.self).bundleURL
            .deletingLastPathComponent()  // PlugIns
            .deletingLastPathComponent()  // Contents
            .deletingLastPathComponent()  // HelpMe.app
        if !running, FileManager.default.fileExists(atPath: appURL.path) {
            HelpMeLog.info("主 App 未运行，启动应用：\(appURL.path)", category: "finder-sync")
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            Task { try? await NSWorkspace.shared.openApplication(at: appURL, configuration: config) }
        }
    }
}
