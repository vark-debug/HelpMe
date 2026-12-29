import Foundation

/// 扩展与主 App 共享的 IPC 常量。
/// 注意：修改 App Group id 需同时更新 project.yml 中两个 target 的 entitlements。
enum IPCConstants {
    static let appGroupID = "group.com.xucangshu.helpme"

    /// 主 App 的 bundle id（与 project.yml 中 HelpMe target 保持一致）
    static let appBundleIdentifier = "com.xucangshu.helpme.dev"

    /// 扩展投递新任务后向主 App 广播的通知名
    static let newTaskNotificationName = Notification.Name("com.xucangshu.helpme.newTask")

    /// App Group 容器内暂存任务 payload 的子目录
    static let pendingDirectoryName = "pending"
}
