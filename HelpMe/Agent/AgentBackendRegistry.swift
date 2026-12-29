import Combine
import Foundation

/// 后端注册表与当前选择持久化。
final class AgentBackendRegistry: ObservableObject {

    static let shared = AgentBackendRegistry()

    private static let selectedKey = "selectedAgentBackendID"

    @Published private(set) var backends: [AgentBackend] = []
    @Published private(set) var selectedBackendID: String = ""

    private let defaults: UserDefaults

    convenience init(defaults: UserDefaults = .standard) {
        var builtIn: [AgentBackend] = [DshBackend(), OpenCodeBackend()]
        #if DEBUG
        builtIn.append(MockBackend())
        #endif
        self.init(backends: builtIn, defaults: defaults)
    }

    /// 测试或嵌入场景可注入后端列表。
    init(backends builtIn: [AgentBackend], defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.backends = builtIn

        if let stored = defaults.string(forKey: Self.selectedKey),
           builtIn.contains(where: { $0.id == stored }) {
            selectedBackendID = stored
        } else {
            selectedBackendID = builtIn.first?.id ?? ""
        }
    }

    var selectedBackend: AgentBackend? {
        backends.first(where: { $0.id == selectedBackendID }) ?? backends.first
    }

    func select(_ id: String) {
        guard backends.contains(where: { $0.id == id }) else { return }
        selectedBackendID = id
        defaults.set(id, forKey: Self.selectedKey)
    }

    func backend(withID id: String) -> AgentBackend? {
        backends.first(where: { $0.id == id })
    }
}
