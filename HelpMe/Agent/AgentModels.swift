import Foundation

/// 与具体后端无关的任务请求。
struct AgentTaskRequest {
    let instruction: String
    let workspace: String
    let files: [String]
    var sessionID: String?
    /// 为 nil 时使用后端默认超时
    var timeout: TimeInterval?
}

struct ToolActivity: Equatable, Codable {
    let id: String?
    let name: String
    let summary: String
    let isFinished: Bool
    let isError: Bool
}

/// 后端执行过程中上报的事件；约定所有事件都在主队列回调。
enum AgentEvent {
    case reasoningDelta(String)
    case answerDelta(String)
    case toolActivity(ToolActivity)
    case diagnostic(String)
    case finished(AgentOutcome)
}

enum AgentOutcome: Equatable {
    case completed
    case cancelled
    case failed(String)
}

/// RunRecord / UI 使用的运行状态（由 AgentOutcome 映射，保留 P1 的“已停止”语义）。
enum AgentRunState: Equatable {
    case running
    case completed
    case stopped
    case failed(String)

    init(outcome: AgentOutcome) {
        switch outcome {
        case .completed:
            self = .completed
        case .cancelled:
            self = .stopped
        case .failed(let message):
            self = .failed(message)
        }
    }
}

struct AgentCapabilities: Codable {
    var supportsStreaming: Bool = true
    var supportsReasoning: Bool = true
    var supportsToolEvents: Bool = false
    var supportsSessionResume: Bool = false
    var supportsCancel: Bool = true
    /// 是否需要真实工作区目录（纯 HTTP API 后端可能为 false）
    var requiresWorkspace: Bool = true
    /// 是否通过沙盒把写入限制在工作区内；为 false 时首次选择该后端需提示风险
    var restrictsWritesToWorkspace: Bool = true
}

/// 后端探测结果：可用性、可执行入口/服务地址、版本、profile 与凭据说明。
struct BackendAvailability: Equatable {
    let isAvailable: Bool
    let executablePath: String?
    let version: String?
    let profile: String?
    let credentialSummary: String?
    /// 不可用原因或附加提示
    let message: String?

    static func available(
        executablePath: String? = nil,
        version: String? = nil,
        profile: String? = nil,
        credentialSummary: String? = nil,
        message: String? = nil
    ) -> BackendAvailability {
        BackendAvailability(
            isAvailable: true,
            executablePath: executablePath,
            version: version,
            profile: profile,
            credentialSummary: credentialSummary,
            message: message
        )
    }

    static func unavailable(
        _ message: String,
        executablePath: String? = nil,
        version: String? = nil,
        profile: String? = nil,
        credentialSummary: String? = nil
    ) -> BackendAvailability {
        BackendAvailability(
            isAvailable: false,
            executablePath: executablePath,
            version: version,
            profile: profile,
            credentialSummary: credentialSummary,
            message: message
        )
    }
}

/// 一次执行的控制句柄。
protocol AgentRunHandle: AnyObject {
    func cancel()
    var sessionID: String? { get }
}

extension AgentRunHandle {
    var sessionID: String? { nil }
}

/// 可插拔 AI 后端协议：设置页只依赖 probe/displayName/capabilities，
/// 任务编排只依赖 start 返回的事件流与句柄。
protocol AgentBackend: AnyObject {
    var id: String { get }
    var displayName: String { get }
    var capabilities: AgentCapabilities { get }
    /// 同步探测（可能启动一次轻量版本检查）
    func probe() -> BackendAvailability
    /// 启动任务；事件保证在主队列回调，结束必发一次 `.finished`
    func start(_ request: AgentTaskRequest, onEvent: @escaping (AgentEvent) -> Void) -> AgentRunHandle
}
