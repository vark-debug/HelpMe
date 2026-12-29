import AppKit
import Foundation

/// dsh 运行环境探测与配置。
/// 要点：GUI App 没有 shell PATH，必须按常见安装位置主动探测；
/// 子进程（含 dsh 内部执行的 shell 命令）需要修补后的完整 PATH。
enum DshEnvironment {

    private static let desktopBundleID = "com.deepseek.dsh"

    /// 应用固定使用的 profile：启用 credentials / authorization / deepseek-account，
    /// 凭据由桌面版登录态管理（~/.dsh/.credentials.yaml），不再从环境变量读取 API Key。
    static let profileName = "headless-acct"

    static var hasHeadlessAccountProfile: Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: profileDirectory.path, isDirectory: &isDir)
            && isDir.boolValue
    }

    /// 按当前 PATH、Homebrew、npm 全局、系统路径顺序探测 dsh 可执行文件；
    /// 都未命中时回退到 DeepSeek Harness 桌面版内置的 dsh 入口。
    static func locateDsh() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let dirs = [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/.npm-global/bin",
            "\(home)/.local/bin",
            "\(home)/bin",
            "/usr/bin",
            "/bin",
        ]
        // 当前进程 PATH 里的位置优先（终端调试启动时天然覆盖）
        var searchDirs = dirs
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            searchDirs = path.split(separator: ":").map(String.init) + dirs
        }
        for dir in searchDirs {
            let url = URL(fileURLWithPath: dir).appendingPathComponent("dsh")
            if FileManager.default.isExecutableFile(atPath: url.path) {
                return url
            }
        }
        return desktopBundledDsh()
    }

    /// 桌面版内置 dsh 包装脚本：`DeepSeek Harness.app/Contents/Resources/runtime/cli/bin/dsh`。
    /// 它通过 ELECTRON_RUN_AS_NODE 运行 asar 内的 dsh-desktop-host CLI，支持 --profile headless。
    private static func desktopBundledDsh() -> URL? {
        var appURLs: [URL] = []
        if let registered = NSWorkspace.shared.urlForApplication(withBundleIdentifier: desktopBundleID) {
            appURLs.append(registered)
        }
        appURLs.append(URL(fileURLWithPath: "/Applications/DeepSeek Harness.app"))
        appURLs.append(
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Applications/DeepSeek Harness.app")
        )
        for appURL in appURLs {
            let url = appURL.appendingPathComponent("Contents/Resources/runtime/cli/bin/dsh")
            if FileManager.default.isExecutableFile(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    /// 只读取 stdout，stderr 的插件诊断信息不进入版本显示。
    static func version(at url: URL) -> String? {
        SubprocessEnvironment.version(of: url, environment: subprocessEnvironment())
    }

    static var dshHome: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".dsh", isDirectory: true)
    }

    static var profileDirectory: URL {
        dshHome.appendingPathComponent("profiles/\(profileName)", isDirectory: true)
    }

    /// 子进程环境白名单：dsh 不继承外部 DEEPSEEK_API_KEY，避免遮蔽桌面版凭据存储。
    static func subprocessEnvironment() -> [String: String] {
        SubprocessEnvironment.make(excludedKeys: ["DEEPSEEK_API_KEY"])
    }
}
