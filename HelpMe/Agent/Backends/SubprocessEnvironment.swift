import Foundation

/// 各 CLI 后端共用的子进程环境与探测工具：
/// 只传递运行必需的环境变量，避免把启动终端/IDE 的无关凭据带给 Agent。
enum SubprocessEnvironment {

    static func make(excludedKeys: Set<String> = []) -> [String: String] {
        let inherited = ProcessInfo.processInfo.environment
        var env: [String: String] = [:]
        let allowedKeys = [
            "HOME", "USER", "LOGNAME", "SHELL", "TERM",
            "LANG", "LANGUAGE", "TMPDIR",
            "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_STATE_HOME", "XDG_CACHE_HOME",
        ]
        for key in allowedKeys {
            if let value = inherited[key], !value.isEmpty {
                env[key] = value
            }
        }
        for (key, value) in inherited where key.hasPrefix("LC_") {
            env[key] = value
        }

        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let extraDirs = [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/.npm-global/bin",
            "\(home)/.local/bin",
            "\(home)/.bun/bin",
            "\(home)/bin",
        ]
        var dirs = (inherited["PATH"] ?? "/usr/bin:/bin").split(separator: ":").map(String.init)
        for dir in extraDirs where !dirs.contains(dir) {
            dirs.append(dir)
        }
        env["PATH"] = dirs.joined(separator: ":")

        for key in excludedKeys {
            env.removeValue(forKey: key)
        }
        return env
    }

    /// 读取 CLI `--version` 的 stdout（stderr 丢弃），返回去空白后的版本文本。
    static func version(of url: URL, environment: [String: String]) -> String? {
        let process = Process()
        process.executableURL = url
        process.arguments = ["--version"]
        process.environment = environment
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        do {
            try process.run()
            let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            _ = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            return nil
        }
    }
}
