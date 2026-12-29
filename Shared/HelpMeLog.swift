import Foundation
import os

/// 统一日志：写入 macOS Unified Logging（Console.app / `log stream --predicate 'subsystem == "com.xucangshu.helpme"'`）。
/// 调用方不要把完整文件路径、指令正文或凭据写入日志。
enum HelpMeLog {
    private static let subsystem = "com.xucangshu.helpme"

    static func info(_ message: String, category: String = "app") {
        Logger(subsystem: subsystem, category: category).info("\(message, privacy: .public)")
    }

    static func warning(_ message: String, category: String = "app") {
        Logger(subsystem: subsystem, category: category).warning("\(message, privacy: .public)")
    }

    static func error(_ message: String, category: String = "app") {
        Logger(subsystem: subsystem, category: category).error("\(message, privacy: .public)")
    }
}
