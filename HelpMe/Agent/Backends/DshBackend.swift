import Foundation

/// dsh 后端适配器：封装可执行文件探测、headless-acct profile 与 JSONL 事件映射。
/// 对上层只暴露 AgentBackend 协议，不再泄漏 DshRunner/DshRunState 等类型。
final class DshBackend: AgentBackend {

    static let defaultTimeout: TimeInterval = 600

    let id = "dsh"
    let displayName = "dsh"
    let capabilities = AgentCapabilities(
        supportsStreaming: true,
        supportsReasoning: true,
        supportsToolEvents: false,
        supportsSessionResume: true,
        supportsCancel: true,
        requiresWorkspace: true
    )

    private var cachedVersion: String?

    func probe() -> BackendAvailability {
        guard let url = DshEnvironment.locateDsh() else {
            return .unavailable(
                "未找到 dsh。请安装 DeepSeek Harness 桌面版（自动使用其内置 dsh），或在终端执行 npm install -g @deepseek-ai/dsh。"
            )
        }
        if cachedVersion == nil {
            cachedVersion = DshEnvironment.version(at: url)
        }
        guard DshEnvironment.hasHeadlessAccountProfile else {
            return .unavailable(
                "未找到 \(DshEnvironment.profileName) 配置，请先打开 DeepSeek Harness 桌面版完成登录与初始化。",
                executablePath: url.path,
                version: cachedVersion,
                profile: DshEnvironment.profileName
            )
        }
        return .available(
            executablePath: url.path,
            version: cachedVersion,
            profile: DshEnvironment.profileName,
            credentialSummary: "使用桌面版登录凭据，无需填写 API Key"
        )
    }

    func start(_ request: AgentTaskRequest, onEvent: @escaping (AgentEvent) -> Void) -> AgentRunHandle {
        let handle = DshRunHandle(request: request, onEvent: onEvent)
        handle.start()
        return handle
    }
}

private final class DshRunHandle: AgentRunHandle {

    private let request: AgentTaskRequest
    private let onEvent: (AgentEvent) -> Void
    private let timeout: TimeInterval

    private var processRunner: ProcessStreamRunner?
    private var diagnosticsTail: [String] = []
    private var accumulatedReasoning = ""
    private var accumulatedAnswer = ""
    private var sessionIDValue: String?
    private var finished = false

    init(request: AgentTaskRequest, onEvent: @escaping (AgentEvent) -> Void) {
        self.request = request
        self.onEvent = onEvent
        self.timeout = request.timeout ?? DshBackend.defaultTimeout
    }

    var sessionID: String? { sessionIDValue }

    func start() {
        guard DshEnvironment.hasHeadlessAccountProfile else {
            let message = "未找到 \(DshEnvironment.profileName) 配置，请先打开 DeepSeek Harness 桌面版完成登录与初始化。"
            DispatchQueue.main.async { [weak self] in self?.finish(.failed(message)) }
            return
        }
        guard let dshURL = DshEnvironment.locateDsh() else {
            let message = "未找到 dsh。请安装 DeepSeek Harness 桌面版（自动使用其内置 dsh），或在终端执行 npm install -g @deepseek-ai/dsh。"
            DispatchQueue.main.async { [weak self] in self?.finish(.failed(message)) }
            return
        }

        var arguments = ["--profile", DshEnvironment.profileName, "--json"]
        if let sessionID = request.sessionID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !sessionID.isEmpty {
            arguments += ["--session-id", sessionID]
        }
        arguments.append("-")
        let configuration = ProcessStreamRunner.Configuration(
            executableURL: dshURL,
            arguments: arguments,
            workingDirectory: URL(fileURLWithPath: request.workspace),
            environment: DshEnvironment.subprocessEnvironment(),
            stdinText: Self.taskText(request: request),
            timeout: timeout
        )
        let runner = ProcessStreamRunner()
        processRunner = runner
        runner.start(
            configuration,
            onStdoutLine: { [weak self] line in self?.processStdoutLine(line) },
            onStderrLine: { [weak self] line in self?.processStderrLine(line) },
            onFinish: { [weak self] completion in self?.handleCompletion(completion) }
        )
    }

    func cancel() {
        processRunner?.cancel()
    }

    // MARK: - 流式解析

    private func processStdoutLine(_ rawLine: String) {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return }
        guard let data = line.data(using: .utf8),
              let event = try? JSONDecoder().decode(DshJSONEvent.self, from: data) else {
            recordDiagnostic(line)
            return
        }
        if let sid = event.sessionId, !sid.isEmpty {
            sessionIDValue = sid
        }
        switch event.type {
        case "thinking":
            guard let text = event.text, !text.isEmpty else { return }
            let delta = Self.consume(text, accumulated: &accumulatedReasoning)
            if !delta.isEmpty { onEvent(.reasoningDelta(delta)) }
        case "text":
            guard let text = event.text, !text.isEmpty else { return }
            let delta = Self.consume(text, accumulated: &accumulatedAnswer)
            if !delta.isEmpty { onEvent(.answerDelta(delta)) }
        case "final":
            guard let text = event.text, !text.isEmpty else { return }
            guard !accumulatedAnswer.isEmpty else {
                accumulatedAnswer = text
                onEvent(.answerDelta(text))
                return
            }
            // final 通常是已流式输出文本的汇总，只补全尚未输出的后缀，避免重复
            if text.hasPrefix(accumulatedAnswer), text.count > accumulatedAnswer.count {
                let delta = String(text.dropFirst(accumulatedAnswer.count))
                accumulatedAnswer = text
                onEvent(.answerDelta(delta))
            }
        case "error", "fatal":
            let message = [event.message, event.text]
                .compactMap { $0 }
                .first { !$0.isEmpty } ?? "未知错误"
            recordDiagnostic(message)
        default:
            break
        }
    }

    private func processStderrLine(_ rawLine: String) {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return }
        recordDiagnostic(line)
    }

    private func recordDiagnostic(_ line: String) {
        diagnosticsTail.append(line)
        if diagnosticsTail.count > 20 {
            diagnosticsTail.removeFirst(diagnosticsTail.count - 20)
        }
        onEvent(.diagnostic(line))
    }

    private func handleCompletion(_ completion: ProcessStreamRunner.Completion) {
        if let launchError = completion.launchError {
            finish(.failed("无法启动 dsh：\(launchError)"))
        } else if completion.timedOut {
            finish(.failed("任务执行超时（\(Int(timeout)) 秒）"))
        } else if completion.cancelled || completion.status == 15 || completion.status == 143 {
            finish(.cancelled)
        } else if completion.status == 0 {
            finish(.completed)
        } else {
            let tail = diagnosticsTail.suffix(6).joined(separator: "\n")
            finish(.failed(tail.isEmpty ? "dsh 退出码 \(completion.status)" : tail))
        }
    }

    private func finish(_ outcome: AgentOutcome) {
        guard !finished else { return }
        finished = true
        onEvent(.finished(outcome))
    }

    /// 兼容增量与整段重发两种流式形态：能剥离已有前缀时只返回新增部分。
    private static func consume(_ incoming: String, accumulated: inout String) -> String {
        if accumulated.isEmpty {
            accumulated = incoming
            return incoming
        }
        if incoming == accumulated {
            return ""
        }
        if incoming.hasPrefix(accumulated), incoming.count > accumulated.count {
            let delta = String(incoming.dropFirst(accumulated.count))
            accumulated = incoming
            return delta
        }
        accumulated += incoming
        return incoming
    }

    /// 任务文本：用户指令在前，选中文件绝对路径逐行列出（规避 shell 转义问题）。
    private static func taskText(request: AgentTaskRequest) -> String {
        var text = request.instruction
        if !request.files.isEmpty {
            text += "\n\n用户在 Finder 中选中的文件（绝对路径，每行一个）：\n"
            text += request.files.map { "- \($0)" }.joined(separator: "\n")
        }
        return text
    }
}

struct DshJSONEvent: Decodable {
    let type: String
    let text: String?
    let message: String?
    let sessionId: String?
}
