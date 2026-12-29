import AppKit
import SwiftUI

/// 后端设置页：选择 AI 后端、展示通用探测信息、发送测试指令。
/// UI 只依赖 AgentBackend 协议，不感知具体后端实现。
struct SetupView: View {
    @ObservedObject private var registry = AgentBackendRegistry.shared
    @State private var availability: BackendAvailability?
    @State private var testing = false
    @State private var testResult: String?
    @State private var testHandle: AgentRunHandle?
    @State private var testSandboxDir: URL?

    private var selectedBackend: AgentBackend? { registry.selectedBackend }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            backendPicker
            if let backend = selectedBackend {
                backendStatus(backend)
                if let opencode = backend as? OpenCodeBackend {
                    Divider()
                    OpenCodeSettingsSection(backend: opencode) { refresh() }
                }
                Divider()
                testSection(backend)
            } else {
                Label("没有已注册的 AI 后端", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .helpMeGlassSurface()
        .onAppear(perform: refresh)
        .onChange(of: registry.selectedBackendID) { _ in
            stopTest()
            refresh()
        }
        .onDisappear {
            stopTest()
            cleanupTestSandbox()
        }
    }

    // MARK: - 子视图

    private var backendPicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("AI 后端", systemImage: "cpu")
                .font(.headline)
            if registry.backends.count > 1 {
                Picker("当前后端", selection: Binding(
                    get: { registry.selectedBackendID },
                    set: { selectBackend($0) }
                )) {
                    ForEach(registry.backends, id: \.id) { backend in
                        Text(backend.displayName).tag(backend.id)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            } else if let backend = selectedBackend {
                Text(backend.displayName)
                    .font(.callout)
            }
        }
    }

    @ViewBuilder
    private func backendStatus(_ backend: AgentBackend) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let availability {
                if availability.isAvailable {
                    Label {
                        availabilityDetails(availability)
                    } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Label {
                            availabilityDetails(availability)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                        if let message = availability.message, !message.isEmpty {
                            Text(message)
                                .font(.caption)
                                .foregroundStyle(.orange)
                                .textSelection(.enabled)
                        }
                    }
                }
            } else {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("正在探测 \(backend.displayName)…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func availabilityDetails(_ info: BackendAvailability) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let path = info.executablePath, !path.isEmpty {
                Text("入口：\(path)")
                    .font(.caption)
                    .textSelection(.enabled)
            }
            if let version = info.version, !version.isEmpty {
                Text("版本 \(version)").font(.caption).foregroundStyle(.secondary)
            }
            if let profile = info.profile, !profile.isEmpty {
                Text("Profile：\(profile)").font(.caption).foregroundStyle(.secondary)
            }
            if let credential = info.credentialSummary, !credential.isEmpty {
                Text(credential).font(.caption).foregroundStyle(.secondary)
            }
            if let message = info.message, !message.isEmpty, info.isAvailable {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func testSection(_ backend: AgentBackend) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("测试连接", systemImage: "bolt.horizontal.circle")
                .font(.headline)
            Button {
                runConnectionTest(backend)
            } label: {
                if testing {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("测试中…")
                    }
                } else {
                    Text("发送测试指令（\(backend.displayName)）")
                }
            }
            .helpMeGlassButton(prominent: true)
            .disabled(availability?.isAvailable != true || testing)
            if let result = testResult {
                Text(result)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
    }

    // MARK: - 动作

    /// 首次选择无工作区沙盒限制的后端时提示权限风险，确认后再切换。
    private func selectBackend(_ id: String) {
        guard let backend = registry.backend(withID: id) else { return }
        if !backend.capabilities.restrictsWritesToWorkspace {
            let acknowledgedKey = "backendRiskAcknowledged.\(backend.id)"
            if !UserDefaults.standard.bool(forKey: acknowledgedKey) {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "安全提示：\(backend.displayName)"
                alert.informativeText = "\(backend.displayName) 没有与 dsh 等效的工作区沙盒，任务执行时可能修改工作区外文件。\n\n请只在信任任务指令与工作区内容时使用。"
                alert.addButton(withTitle: "仍要切换")
                alert.addButton(withTitle: "取消")
                guard alert.runModal() == .alertFirstButtonReturn else { return }
                UserDefaults.standard.set(true, forKey: acknowledgedKey)
            }
        }
        registry.select(id)
    }

    private func refresh() {
        guard let backend = selectedBackend else {
            availability = nil
            return
        }
        availability = backend.probe()
    }

    private func runConnectionTest(_ backend: AgentBackend) {
        stopTest()
        cleanupTestSandbox()
        let currentAvailability = backend.probe()
        availability = currentAvailability
        guard currentAvailability.isAvailable else {
            testResult = "无法开始测试：\(currentAvailability.message ?? "后端不可用")"
            return
        }
        testing = true
        testResult = nil

        let sandboxDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("helpme-test-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: sandboxDir, withIntermediateDirectories: true)
        } catch {
            testing = false
            testResult = "创建测试目录失败：\(error.localizedDescription)"
            return
        }
        testSandboxDir = sandboxDir

        let request = AgentTaskRequest(
            instruction: "回复 OK 两个字母即可",
            workspace: sandboxDir.path,
            files: [],
            sessionID: nil,
            timeout: 60
        )
        let box = TestResultBox()
        let handle = backend.start(request) { event in
            switch event {
            case .answerDelta(let chunk):
                box.answer += chunk
            case .reasoningDelta, .toolActivity, .diagnostic:
                break
            case .finished(let outcome):
                box.finished = true
                testHandle = nil
                testing = false
                cleanupTestSandbox()
                switch outcome {
                case .completed:
                    let answer = box.answer.trimmingCharacters(in: .whitespacesAndNewlines)
                    testResult = answer.isEmpty
                        ? "（已完成但无回复内容）"
                        : "\(backend.displayName) 回复：\(answer)"
                case .cancelled:
                    testResult = "测试已停止"
                case .failed(let message):
                    testResult = "测试失败：\(message)"
                }
            }
        }
        if box.finished {
            handle.cancel()
        } else {
            testHandle = handle
        }
    }

    private func stopTest() {
        testHandle?.cancel()
        testHandle = nil
        testing = false
    }

    private func cleanupTestSandbox() {
        guard let dir = testSandboxDir else { return }
        try? FileManager.default.removeItem(at: dir)
        testSandboxDir = nil
    }
}

private final class TestResultBox {
    var answer = ""
    var finished = false
}

/// opencode 专属配置：模型与可执行路径覆盖，修改后自动持久化，点击重新探测刷新状态。
private struct OpenCodeSettingsSection: View {
    @ObservedObject var backend: OpenCodeBackend
    let onRefresh: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("opencode 配置", systemImage: "terminal")
                .font(.headline)
            if backend.availableModels.isEmpty {
                TextField("模型（provider/model，留空用默认）", text: $backend.model)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(onRefresh)
            } else {
                Picker("模型", selection: $backend.model) {
                    Text("（opencode 默认模型）").tag("")
                    if !backend.model.isEmpty && !backend.availableModels.contains(backend.model) {
                        Text("\(backend.model)（不在可用列表）").tag(backend.model)
                    }
                    ForEach(backend.availableModels, id: \.self) { model in
                        Text(model).tag(model)
                    }
                }
                .onChange(of: backend.model) { _ in onRefresh() }
            }
            TextField("可执行文件路径（留空自动探测）", text: $backend.executablePathOverride)
                .textFieldStyle(.roundedBorder)
                .onSubmit(onRefresh)
            HStack {
                Text("模型列表来自 opencode models；凭据由 opencode 自身管理，可先执行 opencode auth login。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("重新探测") {
                    backend.reloadModels()
                    onRefresh()
                }
                .helpMeGlassButton()
            }
            Text("提示：该后端没有 dsh 的工作区沙盒，可能修改工作区外文件。")
                .font(.caption)
                .foregroundStyle(.orange)
        }
    }
}
