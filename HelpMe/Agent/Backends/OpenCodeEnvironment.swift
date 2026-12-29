import Foundation

/// opencode CLI 的探测与凭据状态读取（只读提供商名称，不读取 key 内容）。
enum OpenCodeEnvironment {

    /// 按常见安装位置探测 opencode 可执行文件；override 非空时只使用该路径。
    static func locateExecutable(override: String) -> URL? {
        let trimmed = override.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return FileManager.default.isExecutableFile(atPath: trimmed)
                ? URL(fileURLWithPath: trimmed)
                : nil
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var searchDirs = [
            "\(home)/.npm-global/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/.local/bin",
            "\(home)/.bun/bin",
            "\(home)/bin",
            "/usr/bin",
        ]
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            searchDirs = path.split(separator: ":").map(String.init) + searchDirs
        }
        for dir in searchDirs {
            let url = URL(fileURLWithPath: dir).appendingPathComponent("opencode")
            if FileManager.default.isExecutableFile(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    /// 返回 opencode auth.json 中已登录的提供商原始 ID；没有凭据文件时为空。
    static func loggedInProviderKeys() -> [String] {
        let authURL = dataHome.appendingPathComponent("opencode/auth.json")
        guard let data = try? Data(contentsOf: authURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        return object.keys.sorted()
    }

    /// 返回 opencode auth.json 中已登录的提供商显示名称；没有凭据文件时为空。
    static func loggedInProviders() -> [String] {
        loggedInProviderKeys().map(friendlyProviderName)
    }

    /// 读取 `opencode models` 的可用模型 ID 列表（形如 provider/model）。
    static func availableModels(executable: URL, environment: [String: String]) -> [String] {
        let process = Process()
        process.executableURL = executable
        process.arguments = ["models"]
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
            guard process.terminationStatus == 0,
                  let output = String(data: data, encoding: .utf8) else {
                return []
            }
            var seen = Set<String>()
            return output
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { line in
                    guard !line.isEmpty, !line.contains(where: \.isWhitespace),
                          let slash = line.firstIndex(of: "/"), slash != line.startIndex else {
                        return false
                    }
                    return seen.insert(line).inserted
                }
        } catch {
            return []
        }
    }

    private static var dataHome: URL {
        if let xdg = ProcessInfo.processInfo.environment["XDG_DATA_HOME"], !xdg.isEmpty {
            return URL(fileURLWithPath: xdg, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/share", isDirectory: true)
    }

    private static func friendlyProviderName(_ raw: String) -> String {
        let lower = raw.lowercased()
        if lower.contains("minimax") { return "MiniMax" }
        if lower.contains("deepseek") { return "DeepSeek" }
        if lower.contains("anthropic") || lower.contains("claude") { return "Anthropic" }
        if lower.contains("openai") { return "OpenAI" }
        if lower.contains("openrouter") { return "OpenRouter" }
        if lower.contains("google") || lower.contains("gemini") { return "Google" }
        return raw
    }
}
