import AppKit
import SwiftUI

/// 结果浮窗：展示 RunRecord 的推理（折叠）+ 工具活动 + 结果 + 状态，执行中可停止。
/// 由通知点击唤起；执行未结束时实时刷新。
struct ResultView: View {
    let record: RunRecord
    let onClose: () -> Void
    var onShowRecord: ((String) -> Void)? = nil

    @State private var reasoning = ""
    @State private var answer = ""
    @State private var tools: [ToolActivity] = []
    @State private var state: AgentRunState = .running
    @State private var sessionID: String?
    @State private var showReasoning = false
    @State private var showTools = false
    @State private var followUpText = ""
    @State private var followUpError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if !record.instruction.isEmpty {
                Text(record.instruction)
                    .font(.callout)
                    .textSelection(.enabled)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if record.capabilities.supportsReasoning && !reasoning.isEmpty {
                            reasoningSection
                        }
                        if record.capabilities.supportsToolEvents && !tools.isEmpty {
                            toolsSection
                        }
                        if !answer.isEmpty {
                            answerSection
                        }
                        if case .failed(let message) = state {
                            failureSection(message)
                        }
                        if state == .running && answer.isEmpty && reasoning.isEmpty {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("准备中…")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .helpMeGlassInset(cornerRadius: 14)
                .frame(maxHeight: .infinity) // 撑满固定面板高度，结果区可滚动
                .onChange(of: reasoning) { _ in withAnimation { proxy.scrollTo("bottom") } }
                .onChange(of: answer) { _ in withAnimation { proxy.scrollTo("bottom") } }
                .onChange(of: tools) { _ in withAnimation { proxy.scrollTo("bottom") } }
            }
            if canFollowUp {
                followUpSection
            }
            footer
        }
        .padding(16)
        .frame(width: 540, height: 680)
        .helpMeGlassSurface(cornerRadius: HelpMeGlassStyle.panelRadius)
        .background(Button("关闭") { onClose() }.keyboardShortcut(.escape, modifiers: []).opacity(0))
        .onAppear {
            syncFromRecord()
            record.onChange = { DispatchQueue.main.async { syncFromRecord() } }
        }
        .onDisappear { record.onChange = nil }
    }

    // MARK: - 子视图

    private var header: some View {
        HStack {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 24, height: 24)
            Text("帮我")
                .font(.headline)
            if !record.backendName.isEmpty {
                Text(record.backendName)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(.primary.opacity(0.08), in: Capsule())
            }
            Spacer()
            statusBadge
        }
    }

    @ViewBuilder private var statusBadge: some View {
        switch state {
        case .running:
            HStack(spacing: 4) {
                ProgressView().controlSize(.mini)
                Text("执行中").font(.caption).foregroundStyle(.secondary)
            }
        case .completed:
            Label("已完成", systemImage: "checkmark.circle.fill")
                .font(.caption).foregroundStyle(.green)
        case .stopped:
            Label("已停止", systemImage: "stop.circle")
                .font(.caption).foregroundStyle(.secondary)
        case .failed:
            Label("失败", systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(.orange)
        }
    }

    private var reasoningSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation { showReasoning.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "brain").font(.caption)
                    Text("推理过程").font(.caption)
                    Image(systemName: showReasoning ? "chevron.up" : "chevron.down").font(.caption2)
                }
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            if showReasoning {
                Text(reasoning)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .helpMeGlassInset(cornerRadius: 12)
    }

    private var toolsSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation { showTools.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "hammer").font(.caption)
                    Text("工具活动（\(tools.count)）").font(.caption)
                    Image(systemName: showTools ? "chevron.up" : "chevron.down").font(.caption2)
                }
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            if showTools {
                ForEach(Array(tools.enumerated()), id: \.offset) { _, tool in
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Image(systemName: tool.isError
                              ? "xmark.circle.fill"
                              : (tool.isFinished ? "checkmark.circle.fill" : "clock"))
                            .font(.caption2)
                        Text(tool.summary.isEmpty ? tool.name : "\(tool.name)：\(tool.summary)")
                            .font(.caption2)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .foregroundStyle(tool.isError ? Color.orange : Color.secondary)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .helpMeGlassInset(cornerRadius: 12)
    }

    private var canFollowUp: Bool {
        guard state != .running,
              record.capabilities.supportsSessionResume,
              let sessionID,
              !sessionID.isEmpty else { return false }
        return true
    }

    private var followUpSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                TextField("继续追问…", text: $followUpText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { submitFollowUp() }
                Button("发送") { submitFollowUp() }
                    .helpMeGlassButton(prominent: true)
                    .disabled(followUpText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let followUpError {
                Text(followUpError)
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
        }
    }

    private func submitFollowUp() {
        let text = followUpText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard let next = TaskStore.shared.startFollowUp(recordID: record.id, instruction: text) else {
            followUpError = "无法继续追问：后端不可用或会话已失效。"
            return
        }
        HistoryStore.shared.append(
            instruction: text,
            cwd: next.payload.cwd,
            fileCount: next.payload.files.count
        )
        followUpText = ""
        followUpError = nil
        onShowRecord?(next.id)
    }

    private var answerSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("结果")
                .font(.caption2)
                .foregroundStyle(.tertiary)
            Text(answer)
                .font(.callout)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func failureSection(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("错误信息")
                .font(.caption2)
                .foregroundStyle(.orange)
            Text(message)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.22), lineWidth: 0.6)
        )
    }

    private var footer: some View {
        HStack {
            Text(record.payload.cwd)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.head)
            Spacer()
            if state == .running && record.capabilities.supportsCancel {
                Button("停止", role: .destructive) { TaskStore.shared.stop(record.id) }
                    .helpMeGlassButton()
            } else if state != .running {
                Button("关闭") { onClose() }
                    .helpMeGlassButton()
            }
        }
    }

    // MARK: - 私有

    private func syncFromRecord() {
        reasoning = record.reasoning
        answer = record.answer
        tools = record.tools
        state = record.state
        sessionID = record.sessionID
    }
}
