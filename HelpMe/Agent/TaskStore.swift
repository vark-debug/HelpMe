import AppKit
import Combine
import Foundation
import UserNotifications

/// 一次后台执行的可观察记录：任务在后台跑，UI 与通知都读它。
/// 这里只依赖通用 Agent 模型，不认识具体后端（dsh 等）。
final class RunRecord {
    let id: String
    let createdAt: Date
    let payload: TaskPayload
    let instruction: String
    let backendID: String
    let backendName: String
    let capabilities: AgentCapabilities
    var handle: AgentRunHandle?
    var state: AgentRunState
    var reasoning: String
    var answer: String
    var tools: [ToolActivity]
    var sessionID: String?
    var onChange: (() -> Void)?

    init(
        id: String = UUID().uuidString,
        createdAt: Date = Date(),
        payload: TaskPayload,
        instruction: String,
        backendID: String,
        backendName: String,
        capabilities: AgentCapabilities,
        state: AgentRunState = .running,
        reasoning: String = "",
        answer: String = "",
        tools: [ToolActivity] = [],
        sessionID: String? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.payload = payload
        self.instruction = instruction
        self.backendID = backendID
        self.backendName = backendName
        self.capabilities = capabilities
        self.state = state
        self.reasoning = reasoning
        self.answer = answer
        self.tools = tools
        self.sessionID = sessionID
    }

    func applyToolActivity(_ activity: ToolActivity) {
        if let id = activity.id,
           let index = tools.firstIndex(where: { $0.id == id }) {
            tools[index] = activity
        } else {
            tools.append(activity)
        }
    }
}

/// 已结束任务的持久化快照（用于重启后回看结果与继续追问）。
struct TaskRecordSnapshot: Codable {
    let id: String
    let createdAt: TimeInterval
    let instruction: String
    let cwd: String
    let files: [String]
    let backendID: String
    let backendName: String
    let capabilities: AgentCapabilities
    let stateCode: String
    let failureMessage: String?
    let reasoning: String
    let answer: String
    let tools: [ToolActivity]
    let sessionID: String?

    init(record: RunRecord) {
        self.id = record.id
        self.createdAt = record.createdAt.timeIntervalSince1970
        self.instruction = record.instruction
        self.cwd = record.payload.cwd
        self.files = record.payload.files
        self.backendID = record.backendID
        self.backendName = record.backendName
        self.capabilities = record.capabilities
        switch record.state {
        case .completed:
            self.stateCode = "completed"
            self.failureMessage = nil
        case .stopped:
            self.stateCode = "stopped"
            self.failureMessage = nil
        case .failed(let message):
            self.stateCode = "failed"
            self.failureMessage = message
        case .running:
            self.stateCode = "running"
            self.failureMessage = nil
        }
        self.reasoning = record.reasoning
        self.answer = record.answer
        self.tools = record.tools
        self.sessionID = record.sessionID
    }

    func makeRecord() -> RunRecord? {
        let state: AgentRunState
        switch stateCode {
        case "completed":
            state = .completed
        case "stopped":
            state = .stopped
        case "failed":
            state = .failed(failureMessage ?? "任务失败")
        default:
            return nil
        }
        let payload = TaskPayload(taskId: id, timestamp: createdAt, cwd: cwd, files: files)
        return RunRecord(
            id: id,
            createdAt: Date(timeIntervalSince1970: createdAt),
            payload: payload,
            instruction: instruction,
            backendID: backendID,
            backendName: backendName,
            capabilities: capabilities,
            state: state,
            reasoning: reasoning,
            answer: answer,
            tools: tools,
            sessionID: sessionID
        )
    }
}

/// 后台任务编排：发送后浮窗关闭，任务后台执行，状态经系统通知触达，
/// 点击通知由 FloatingPanelController 打开结果浮窗。
/// 已结束任务持久化到 Application Support，重启后仍可回看与继续追问。
final class TaskStore: NSObject, UNUserNotificationCenterDelegate, ObservableObject {

    static let shared = TaskStore()

    private(set) var records: [String: RunRecord] = [:]
    /// 已结束任务（按时间倒序），供主界面历史列表观察。
    @Published private(set) var historyRecords: [RunRecord] = []
    /// 点击通知 → 打开结果浮窗（由 FloatingPanelController 注入）
    var onOpenResult: ((String) -> Void)?

    private let recordsURL: URL
    private let backendRegistry: AgentBackendRegistry
    private let notificationsEnabled: Bool
    private let maxRecords: Int

    private static let runningCategory = "RUNNING"
    private static let finishedCategory = "FINISHED"
    private static let stopAction = "STOP"
    private static let openFolderAction = "OPEN_FOLDER"
    private static let recordIDKey = "recordId"
    private static let cwdKey = "cwd"
    private static let legacySelfTestID = "self-test"
    private static let testNotificationID = "notification-test"

    /// 默认存储在 ~/Library/Application Support/HelpMe/records.json
    private static var defaultRecordsURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base
            .appendingPathComponent("HelpMe", isDirectory: true)
            .appendingPathComponent("records.json")
    }

    init(
        recordsURL: URL? = nil,
        backendRegistry: AgentBackendRegistry = .shared,
        notificationsEnabled: Bool = true,
        maxRecords: Int = 20
    ) {
        self.recordsURL = recordsURL ?? Self.defaultRecordsURL
        self.backendRegistry = backendRegistry
        self.notificationsEnabled = notificationsEnabled
        self.maxRecords = max(1, maxRecords)
        super.init()
        loadPersistedRecords()
    }

    private var center: UNUserNotificationCenter { UNUserNotificationCenter.current() }

    // MARK: - 通知配置

    func configureNotifications(requestAuthorization: Bool = true) {
        guard notificationsEnabled else { return }
        HelpMeLog.info("configureNotifications 开始", category: "notification")
        center.delegate = self
        let stop = UNNotificationAction(
            identifier: Self.stopAction, title: "停止", options: [.destructive]
        )
        let openFolder = UNNotificationAction(
            identifier: Self.openFolderAction, title: "打开文件夹", options: []
        )
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.runningCategory, actions: [stop], intentIdentifiers: []),
            UNNotificationCategory(identifier: Self.finishedCategory, actions: [openFolder], intentIdentifiers: [])
        ])
        // 清理旧版本自动发送的试验性自检通知
        center.removeDeliveredNotifications(withIdentifiers: [Self.legacySelfTestID])
        center.removePendingNotificationRequests(withIdentifiers: [Self.legacySelfTestID])
        if requestAuthorization {
            center.requestAuthorization(options: [.alert, .sound]) { granted, error in
                HelpMeLog.info(
                    "通知授权结果 granted=\(granted)，error=\(error.map { $0.localizedDescription } ?? "无")",
                    category: "notification"
                )
            }
        }
        HelpMeLog.info("configureNotifications 完成（requestAuthorization=\(requestAuthorization)）", category: "notification")
    }

    /// 手动发送测试通知；回调返回 nil 表示已提交系统通知，否则返回给用户看的错误文案。
    func sendTestNotification(completion: @escaping (String?) -> Void) {
        guard notificationsEnabled else {
            DispatchQueue.main.async { completion("当前环境未启用通知") }
            return
        }
        let deliver: () -> Void = { [weak self] in
            guard let self else { return }
            let content = UNMutableNotificationContent()
            content.title = "帮我 · 通知测试"
            content.body = "如果你看到这条通知，说明系统通知链路正常。"
            content.sound = .default
            let request = UNNotificationRequest(
                identifier: Self.testNotificationID,
                content: content,
                trigger: nil
            )
            // 先移除上一条测试通知，避免同 identifier 静默替换导致看不到横幅
            self.center.removeDeliveredNotifications(withIdentifiers: [Self.testNotificationID])
            self.center.add(request) { error in
                HelpMeLog.info(
                    "测试通知发送 err=\(error.map { $0.localizedDescription } ?? "无")",
                    category: "notification"
                )
                DispatchQueue.main.async {
                    completion(error.map { "发送失败：\($0.localizedDescription)" })
                }
            }
        }
        center.getNotificationSettings { [weak self] settings in
            guard let self else { return }
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral:
                deliver()
            case .notDetermined:
                self.center.requestAuthorization(options: [.alert, .sound]) { granted, error in
                    if granted {
                        deliver()
                    } else {
                        DispatchQueue.main.async {
                            completion(error.map { "发送失败：\($0.localizedDescription)" }
                                ?? "通知权限未开启，请在 系统设置 → 通知 中允许「帮我」")
                        }
                    }
                }
            case .denied:
                DispatchQueue.main.async {
                    completion("通知权限未开启，请在 系统设置 → 通知 中允许「帮我」")
                }
            @unknown default:
                DispatchQueue.main.async { completion("通知权限状态未知，无法发送测试通知") }
            }
        }
    }

    // MARK: - 任务生命周期

    @discardableResult
    func start(payload: TaskPayload, instruction: String) -> RunRecord? {
        guard let backend = backendRegistry.selectedBackend else { return nil }
        return start(payload: payload, instruction: instruction, backend: backend, sessionID: nil)
    }

    /// 在结果窗口继续追问：沿用原任务的后端、工作区与会话 ID。
    @discardableResult
    func startFollowUp(recordID: String, instruction: String) -> RunRecord? {
        let text = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty,
              let parent = records[recordID],
              parent.state != .running,
              parent.capabilities.supportsSessionResume,
              let sessionID = parent.sessionID,
              !sessionID.isEmpty,
              let backend = backendRegistry.backend(withID: parent.backendID) else {
            return nil
        }
        return start(payload: parent.payload, instruction: text, backend: backend, sessionID: sessionID)
    }

    @discardableResult
    private func start(
        payload: TaskPayload,
        instruction: String,
        backend: AgentBackend,
        sessionID: String?
    ) -> RunRecord? {
        let record = RunRecord(
            payload: payload,
            instruction: instruction,
            backendID: backend.id,
            backendName: backend.displayName,
            capabilities: backend.capabilities,
            sessionID: sessionID
        )
        records[record.id] = record
        trimRecords()
        refreshHistoryRecords()

        let request = AgentTaskRequest(
            instruction: instruction,
            workspace: payload.cwd,
            files: payload.files,
            sessionID: sessionID,
            timeout: nil
        )
        var activeHandle: AgentRunHandle?
        let handle = backend.start(request) { [weak self, weak record] event in
            guard let self, let record else { return }
            if let latestSession = activeHandle?.sessionID ?? record.handle?.sessionID,
               !latestSession.isEmpty {
                record.sessionID = latestSession
            }
            switch event {
            case .reasoningDelta(let chunk):
                record.reasoning += chunk
                record.onChange?()
            case .answerDelta(let chunk):
                record.answer += chunk
                record.onChange?()
            case .toolActivity(let activity):
                record.applyToolActivity(activity)
                record.onChange?()
            case .diagnostic:
                break
            case .finished(let outcome):
                record.state = AgentRunState(outcome: outcome)
                if let latestSession = activeHandle?.sessionID ?? record.handle?.sessionID,
                   !latestSession.isEmpty {
                    record.sessionID = latestSession
                }
                record.onChange?()
                guard self.records[record.id] != nil else { return }
                self.refreshHistoryRecords()
                self.persistRecords()
                self.postFinishNotification(record)
            }
        }
        activeHandle = handle
        record.handle = handle
        if let captured = handle.sessionID, !captured.isEmpty {
            record.sessionID = captured
        }
        if record.state == .running {
            postStartNotification(record)
        }
        return record
    }

    func stop(_ recordID: String) {
        let action: () -> Void = { [weak self] in
            self?.records[recordID]?.handle?.cancel()
        }
        if Thread.isMainThread {
            action()
        } else {
            DispatchQueue.main.async(execute: action)
        }
    }

    /// 完全退出前停掉所有运行中的任务
    func stopAllRunning() {
        for record in records.values where record.state == .running {
            record.handle?.cancel()
        }
    }

    var hasRunningTasks: Bool {
        records.values.contains { $0.state == .running }
    }

    func record(withID id: String) -> RunRecord? {
        records[id]
    }

    private func trimRecords() {
        guard records.count > maxRecords else { return }
        // 按创建时间淘汰最旧记录（UUID 排序不是时间顺序）
        let sorted = records.values.sorted { $0.createdAt < $1.createdAt }
        for stale in sorted.prefix(records.count - maxRecords) {
            stale.handle?.cancel()
            records.removeValue(forKey: stale.id)
        }
        refreshHistoryRecords()
        persistRecords()
    }

    // MARK: - 持久化

    private func refreshHistoryRecords() {
        historyRecords = records.values
            .filter { $0.state != .running }
            .sorted { $0.createdAt > $1.createdAt }
    }

    private func persistRecords() {
        let snapshots = records.values
            .filter { $0.state != .running }
            .sorted { $0.createdAt > $1.createdAt }
            .prefix(maxRecords)
            .map(TaskRecordSnapshot.init(record:))
        do {
            try FileManager.default.createDirectory(
                at: recordsURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try JSONEncoder().encode(Array(snapshots))
            try data.write(to: recordsURL, options: .atomic)
        } catch {
            HelpMeLog.error("保存任务记录失败：\(error.localizedDescription)", category: "store")
        }
    }

    private func loadPersistedRecords() {
        defer { refreshHistoryRecords() }
        guard let data = try? Data(contentsOf: recordsURL),
              let snapshots = try? JSONDecoder().decode([TaskRecordSnapshot].self, from: data) else {
            return
        }
        for snapshot in snapshots {
            guard let record = snapshot.makeRecord() else { continue }
            records[record.id] = record
        }
        if records.count > maxRecords {
            let sorted = records.values.sorted { $0.createdAt < $1.createdAt }
            for stale in sorted.prefix(records.count - maxRecords) {
                records.removeValue(forKey: stale.id)
            }
        }
    }

    // MARK: - 通知发送

    private func postStartNotification(_ record: RunRecord) {
        guard notificationsEnabled else { return }
        let content = UNMutableNotificationContent()
        content.title = "帮我 · 处理中"
        content.body = String(record.instruction.prefix(60))
        content.userInfo = [Self.recordIDKey: record.id]
        content.categoryIdentifier = Self.runningCategory
        add(content: content, id: "start-\(record.id)")
    }

    private func postFinishNotification(_ record: RunRecord?) {
        guard notificationsEnabled, let record else { return }
        let content = UNMutableNotificationContent()
        var userInfo: [String: Any] = [Self.recordIDKey: record.id]
        switch record.state {
        case .completed:
            content.title = "帮我 · 已完成"
            let firstLine = record.answer.split(separator: "\n").first.map(String.init) ?? ""
            content.body = firstLine.isEmpty ? record.instruction : firstLine
            // 完成的任务可能在工作区产出文件，提供一键打开
            content.categoryIdentifier = Self.finishedCategory
            userInfo[Self.cwdKey] = record.payload.cwd
        case .stopped:
            content.title = "帮我 · 已停止"
            content.body = record.instruction
        case .failed(let message):
            content.title = "帮我 · 处理失败"
            let firstError = message.split(separator: "\n").first.map(String.init) ?? ""
            content.body = firstError.isEmpty ? record.instruction : String(firstError.prefix(120))
        case .running:
            return
        }
        if !record.backendName.isEmpty {
            content.subtitle = record.backendName
        }
        content.userInfo = userInfo
        content.sound = .default
        // 结束时撤销通知中心里残留的「处理中」通知（已投递 + 待投递），只留结果通知
        let startID = "start-\(record.id)"
        center.removeDeliveredNotifications(withIdentifiers: [startID])
        center.removePendingNotificationRequests(withIdentifiers: [startID])
        add(content: content, id: "finish-\(record.id)")
    }

    private func add(content: UNMutableNotificationContent, id: String) {
        guard notificationsEnabled else { return }
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        center.add(request) { error in
            if let error {
                HelpMeLog.error("通知发送失败：\(error.localizedDescription)", category: "notification")
            }
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        let id = userInfo[Self.recordIDKey] as? String
        if response.actionIdentifier == Self.stopAction {
            if let id { stop(id) }
        } else if response.actionIdentifier == Self.openFolderAction {
            if let cwd = userInfo[Self.cwdKey] as? String {
                NSWorkspace.shared.open(URL(fileURLWithPath: cwd))
                NSApp.activate(ignoringOtherApps: true)
            }
        } else if let id {
            DispatchQueue.main.async { [weak self] in
                NSApp.activate(ignoringOtherApps: true)
                self?.onOpenResult?(id)
            }
        }
        completionHandler()
    }
}
