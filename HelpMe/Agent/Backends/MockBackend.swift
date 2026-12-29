#if DEBUG
import Foundation

/// 仅 DEBUG 构建可用的模拟后端：不访问网络，用于验证后端抽象、事件流与 UI 能力降级。
final class MockBackend: AgentBackend {

    let id = "mock"
    let displayName = "模拟后端（调试）"
    let capabilities = AgentCapabilities(
        supportsStreaming: true,
        supportsReasoning: true,
        supportsToolEvents: true,
        supportsSessionResume: false,
        supportsCancel: true,
        requiresWorkspace: false
    )

    func probe() -> BackendAvailability {
        .available(version: "1.0", credentialSummary: "仅 DEBUG 可用，无需配置")
    }

    func start(_ request: AgentTaskRequest, onEvent: @escaping (AgentEvent) -> Void) -> AgentRunHandle {
        let handle = MockRunHandle(onEvent: onEvent)
        handle.start(prompt: request.instruction)
        return handle
    }
}

private final class MockRunHandle: AgentRunHandle {

    private let onEvent: (AgentEvent) -> Void
    private var workItems: [DispatchWorkItem] = []
    private var finished = false

    var sessionID: String? { "mock-session" }

    init(onEvent: @escaping (AgentEvent) -> Void) {
        self.onEvent = onEvent
    }

    func start(prompt: String) {
        schedule(delay: 0.1) { [weak self] in
            self?.onEvent(.reasoningDelta("模拟推理：分析用户指令并准备回应。"))
        }
        schedule(delay: 0.25) { [weak self] in
            self?.onEvent(.toolActivity(ToolActivity(
                id: "mock-tool-1",
                name: "mock_tool",
                summary: "模拟工具调用",
                isFinished: true,
                isError: false
            )))
        }
        schedule(delay: 0.4) { [weak self] in
            self?.onEvent(.answerDelta("这是模拟回复："))
        }
        schedule(delay: 0.6) { [weak self] in
            let firstLine = prompt.split(separator: "\n").first.map(String.init) ?? prompt
            self?.onEvent(.answerDelta(String(firstLine.prefix(80))))
        }
        schedule(delay: 0.8) { [weak self] in
            guard let self, !self.finished else { return }
            self.finished = true
            self.onEvent(.finished(.completed))
        }
    }

    func cancel() {
        guard !finished else { return }
        finished = true
        workItems.forEach { $0.cancel() }
        onEvent(.finished(.cancelled))
    }

    private func schedule(delay: TimeInterval, _ block: @escaping () -> Void) {
        let item = DispatchWorkItem { [weak self] in
            guard let self, !self.finished else { return }
            block()
        }
        workItems.append(item)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }
}
#endif
