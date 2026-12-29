import Foundation

/// 扩展 → 主 App 的任务载荷。
/// 投递方式：写入 App Group 容器 pending/<taskId>.json，
/// 辅以 NSWorkspace.open（冷启动拉起）+ DistributedNotificationCenter（热通知）双保险。
struct TaskPayload: Codable {
    let taskId: String
    let timestamp: TimeInterval
    /// 工作区目录（dsh 的 workspace 根）
    let cwd: String
    /// 选中的文件/文件夹绝对路径列表
    let files: [String]
}

enum TaskPayloadStore {

    static var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: IPCConstants.appGroupID)
    }

    static var pendingDirectory: URL? {
        containerURL?.appendingPathComponent(IPCConstants.pendingDirectoryName, isDirectory: true)
    }

    /// 写入一条新任务并广播通知。文件写入失败返回 false。
    @discardableResult
    static func submit(files: [String], cwd: String) -> Bool {
        let payload = TaskPayload(
            taskId: UUID().uuidString,
            timestamp: Date().timeIntervalSince1970,
            cwd: cwd,
            files: files
        )
        guard let dir = pendingDirectory else { return false }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent("\(payload.taskId).json")
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(payload).write(to: url, options: .atomic)
        } catch {
            HelpMeLog.error("写入 payload 失败：\(error.localizedDescription)", category: "ipc")
            return false
        }
        // deliverImmediately 避免跨进程通知被延迟合并，右键「帮我」需要即时唤醒浮窗
        DistributedNotificationCenter.default().postNotificationName(
            IPCConstants.newTaskNotificationName,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
        return true
    }

    /// 读取并删除全部待处理任务（消费后文件即删除，避免重复处理）。
    static func consumeAll() -> [TaskPayload] {
        guard let dir = pendingDirectory else { return [] }
        return consumeAll(from: dir)
    }

    /// 指定目录消费 payload，便于测试与隔离验证。
    static func consumeAll(from dir: URL) -> [TaskPayload] {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return []
        }
        var payloads: [TaskPayload] = []
        for file in files where file.pathExtension == "json" {
            if let data = try? Data(contentsOf: file),
               let payload = try? JSONDecoder().decode(TaskPayload.self, from: data) {
                payloads.append(payload)
            }
            try? fm.removeItem(at: file)
        }
        return payloads.sorted { $0.timestamp < $1.timestamp }
    }
}
