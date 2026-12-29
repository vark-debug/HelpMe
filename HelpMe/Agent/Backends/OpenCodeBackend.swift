import Combine
import Foundation

/// opencode CLI 后端适配器：`opencode run --format json` 的 JSONL 事件映射为通用 AgentEvent。
/// 与 dsh 不同，opencode 不提供等效的工作区文件写入沙盒，因此能力上显式声明风险。
final class OpenCodeBackend: AgentBackend, ObservableObject {

    static let defaultTimeout: TimeInterval = 600
    static let executablePathKey = "opencodeExecutablePath"
    static let modelKey = "opencodeModel"

    let id = "opencode"
    let displayName = "opencode"
    let capabilities = AgentCapabilities(
        supportsStreaming: true,
        supportsReasoning: true,
        supportsToolEvents: true,
        supportsSessionResume: true,
        supportsCancel: true,
        requiresWorkspace: true,
        restrictsWritesToWorkspace: false
    )

    /// 可执行文件路径覆盖，留空则自动探测。
    @Published var executablePathOverride: String {
        didSet { defaults.set(executablePathOverride, forKey: Self.executablePathKey) }
    }

    /// opencode 模型，格式 provider/model；留空时使用 opencode 自身的默认模型配置。
    @Published var model: String {
        didSet { defaults.set(model, forKey: Self.modelKey) }
    }

    @Published private(set) var availableModels: [String] = []

    private let defaults: UserDefaults
    private var cachedVersion: String?
    private var cachedVersionPath: String?
    private var cachedModelsPath: String?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.executablePathOverride = defaults.string(forKey: Self.executablePathKey) ?? ""
        self.model = defaults.string(forKey: Self.modelKey) ?? ""
    }

    /// 强制重新读取 `opencode models` 列表（设置页“重新探测”按钮使用）。
    func reloadModels() {
        guard let url = OpenCodeEnvironment.locateExecutable(
            override: executablePathOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        ) else {
            availableModels = []
            cachedModelsPath = nil
            return
        }
        availableModels = OpenCodeEnvironment.availableModels(
            executable: url,
            environment: SubprocessEnvironment.make()
        )
        cachedModelsPath = url.path
    }

    func probe() -> BackendAvailability {
        let override = executablePathOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = OpenCodeEnvironment.locateExecutable(override: override) else {
            if !override.isEmpty {
                return .unavailable("设置的可执行路径不可用：\(override)。请检查路径，或清空以自动探测。")
            }
            return .unavailable(
                "未找到 opencode。请安装 opencode CLI（例如 npm install -g opencode-ai），或在上方填写可执行文件路径。"
            )
        }
        let environment = SubprocessEnvironment.make()
        if cachedVersionPath != url.path {
            cachedVersion = SubprocessEnvironment.version(of: url, environment: environment)
            cachedVersionPath = url.path
        }
        if cachedModelsPath != url.path {
            availableModels = OpenCodeEnvironment.availableModels(executable: url, environment: environment)
            cachedModelsPath = url.path
        }

        let modelValue = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let providers = OpenCodeEnvironment.loggedInProviders()
        guard !providers.isEmpty else {
            return .unavailable(
                "未检测到 opencode 登录凭据。请先在终端执行 opencode auth login 配置模型提供商，并选择模型。",
                executablePath: url.path,
                version: cachedVersion,
                credentialSummary: "未检测到登录凭据"
            )
        }
        let credentialSummary = "已登录提供商：\(providers.joined(separator: "、"))"

        if !modelValue.isEmpty && !availableModels.isEmpty && !availableModels.contains(modelValue) {
            let suggestion = suggestedModel()
            let hint = suggestion.map { "例如 \($0)" } ?? "provider/model"
            return .unavailable(
                "模型“\(modelValue)”不在 opencode 可用模型列表中。请从上方下拉列表选择，或填写有效的 provider/model（\(hint)）。",
                executablePath: url.path,
                version: cachedVersion,
                credentialSummary: credentialSummary
            )
        }

        let modelNote = modelValue.isEmpty
            ? "未填写模型，将使用 opencode 默认模型"
            : "模型：\(modelValue)"
        return .available(
            executablePath: url.path,
            version: cachedVersion,
            credentialSummary: credentialSummary,
            message: "\(modelNote)。凭据有效性请通过测试连接确认。"
        )
    }

    /// 优先从已登录提供商的可用模型中给出一个示例。
    private func suggestedModel() -> String? {
        let providerKeys = OpenCodeEnvironment.loggedInProviderKeys()
        for key in providerKeys {
            if let model = availableModels.first(where: { $0.hasPrefix(key + "/") }) {
                return model
            }
        }
        return availableModels.first
    }

    func start(_ request: AgentTaskRequest, onEvent: @escaping (AgentEvent) -> Void) -> AgentRunHandle {
        let override = executablePathOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = OpenCodeEnvironment.locateExecutable(override: override)
        let handle = OpenCodeRunHandle(
            request: request,
            executableURL: url,
            model: model.trimmingCharacters(in: .whitespacesAndNewlines),
            missingExecutableMessage: override.isEmpty
                ? "未找到 opencode。请安装 opencode CLI（例如 npm install -g opencode-ai），或在上方填写可执行文件路径。"
                : "设置的可执行路径不可用：\(override)。请检查路径，或清空以自动探测。",
            onEvent: onEvent
        )
        handle.start()
        return handle
    }
}

private final class OpenCodeRunHandle: AgentRunHandle {

    private let request: AgentTaskRequest
    private let executableURL: URL?
    private let model: String
    private let missingExecutableMessage: String
    private let onEvent: (AgentEvent) -> Void
    private let timeout: TimeInterval

    private var processRunner: ProcessStreamRunner?
    private var diagnosticsTail: [String] = []
    private var lastError: String?
    private var sessionIDValue: String?
    private var answerPartText: [String: String] = [:]
    private var reasoningPartText: [String: String] = [:]
    private var hasEmittedAnswer = false
    private var hasEmittedReasoning = false
    private var finished = false

    init(
        request: AgentTaskRequest,
        executableURL: URL?,
        model: String,
        missingExecutableMessage: String,
        onEvent: @escaping (AgentEvent) -> Void
    ) {
        self.request = request
        self.executableURL = executableURL
        self.model = model
        self.missingExecutableMessage = missingExecutableMessage
        self.onEvent = onEvent
        self.timeout = request.timeout ?? OpenCodeBackend.defaultTimeout
    }

    var sessionID: String? { sessionIDValue }

    func start() {
        guard let executableURL else {
            DispatchQueue.main.async { [weak self] in
                self?.finish(.failed(self?.missingExecutableMessage ?? "未找到 opencode"))
            }
            return
        }

        var arguments = [
            "run", "--format", "json", "--thinking",
            "--dir", request.workspace,
            "--auto",
        ]
        if !model.isEmpty {
            arguments += ["--model", model]
        }
        if let sessionID = request.sessionID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !sessionID.isEmpty {
            arguments += ["--session", sessionID]
        }
        arguments += ["--", Self.taskText(request: request)]

        let configuration = ProcessStreamRunner.Configuration(
            executableURL: executableURL,
            arguments: arguments,
            workingDirectory: URL(fileURLWithPath: request.workspace),
            environment: SubprocessEnvironment.make(),
            stdinText: nil,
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
              let event = try? JSONDecoder().decode(OpenCodeJSONEvent.self, from: data) else {
            recordDiagnostic(line)
            return
        }
        if let sessionID = event.sessionID, !sessionID.isEmpty {
            sessionIDValue = sessionID
        }
        switch event.type {
        case "text":
            guard let part = event.part, let text = part.text, !text.isEmpty else { return }
            emitPartDelta(text, partID: part.id, kind: .answer)
        case "reasoning":
            guard let part = event.part, let text = part.text, !text.isEmpty else { return }
            emitPartDelta(text, partID: part.id, kind: .reasoning)
        case "tool_use":
            guard let part = event.part else { return }
            guard part.type == "tool" || part.type == nil else { return }
            let name = part.tool ?? "tool"
            let status = part.state?.status ?? ""
            let isFinished = status == "completed" || status == "error"
            let isError = status == "error"
            let summary = part.state?.title ?? ""
            onEvent(.toolActivity(ToolActivity(
                id: part.callID ?? part.id,
                name: name,
                summary: summary,
                isFinished: isFinished,
                isError: isError
            )))
        case "error":
            var message = Self.errorMessage(from: event.error) ?? "未知错误"
            if message.contains("Unexpected server error") {
                message += "（请确认模型为 opencode models 中列出的 provider/model，例如 deepseek/deepseek-flash；详情见 ~/.local/share/opencode/log/opencode.log）"
            }
            lastError = message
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

    private enum PartKind {
        case answer
        case reasoning
    }

    /// opencode 的 text/reasoning 事件可能整段重发：按 part id 记录已消费文本，只上报新增部分。
    private func emitPartDelta(_ incoming: String, partID: String?, kind: PartKind) {
        let key = partID ?? "__default__"
        switch kind {
        case .answer:
            let existing = answerPartText[key] ?? ""
            if existing.isEmpty {
                let prefix = hasEmittedAnswer ? "\n\n" : ""
                answerPartText[key] = incoming
                hasEmittedAnswer = true
                onEvent(.answerDelta(prefix + incoming))
            } else if incoming == existing {
                return
            } else if incoming.hasPrefix(existing) {
                let delta = String(incoming.dropFirst(existing.count))
                guard !delta.isEmpty else { return }
                answerPartText[key] = incoming
                onEvent(.answerDelta(delta))
            } else {
                answerPartText[key] = existing + incoming
                onEvent(.answerDelta(incoming))
            }
        case .reasoning:
            let existing = reasoningPartText[key] ?? ""
            if existing.isEmpty {
                let prefix = hasEmittedReasoning ? "\n\n" : ""
                reasoningPartText[key] = incoming
                hasEmittedReasoning = true
                onEvent(.reasoningDelta(prefix + incoming))
            } else if incoming == existing {
                return
            } else if incoming.hasPrefix(existing) {
                let delta = String(incoming.dropFirst(existing.count))
                guard !delta.isEmpty else { return }
                reasoningPartText[key] = incoming
                onEvent(.reasoningDelta(delta))
            } else {
                reasoningPartText[key] = existing + incoming
                onEvent(.reasoningDelta(incoming))
            }
        }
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
            finish(.failed("无法启动 opencode：\(launchError)"))
        } else if completion.timedOut {
            finish(.failed("任务执行超时（\(Int(timeout)) 秒）"))
        } else if completion.cancelled || completion.status == 15 || completion.status == 143 {
            finish(.cancelled)
        } else if completion.status == 0 {
            if let lastError, !hasEmittedAnswer {
                finish(.failed(lastError))
            } else {
                finish(.completed)
            }
        } else if let lastError {
            finish(.failed(lastError))
        } else {
            let tail = diagnosticsTail.suffix(6).joined(separator: "\n")
            finish(.failed(tail.isEmpty ? "opencode 退出码 \(completion.status)" : tail))
        }
    }

    private func finish(_ outcome: AgentOutcome) {
        guard !finished else { return }
        finished = true
        onEvent(.finished(outcome))
    }

    private static func errorMessage(from error: OpenCodeErrorPayload?) -> String? {
        guard let error else { return nil }
        let candidates = [error.data?.message, error.message, error.name]
        return candidates.compactMap { $0 }.first { !$0.isEmpty }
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

struct OpenCodeJSONEvent: Decodable {
    let type: String
    let sessionID: String?
    let part: OpenCodePart?
    let error: OpenCodeErrorPayload?
}

struct OpenCodePart: Decodable {
    let id: String?
    let type: String?
    let text: String?
    let tool: String?
    let callID: String?
    let state: OpenCodeToolState?
}

struct OpenCodeToolState: Decodable {
    let status: String?
    let title: String?
}

struct OpenCodeErrorPayload: Decodable {
    let name: String?
    let message: String?
    let data: OpenCodeErrorData?
}

struct OpenCodeErrorData: Decodable {
    let message: String?
}
