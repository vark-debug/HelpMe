import AppKit
import SwiftUI

/// 浮窗主视图（M1）：工作区/文件摘要 + 指令输入 + 最近指令。
/// M1 验收点：发送的指令文本写入 history.json，验证 IPC 全链路。
struct TaskInputView: View {
    let payload: TaskPayload
    let onStart: (String) -> Void
    let onClose: () -> Void

    @State private var instruction = ""
    @FocusState private var inputFocused: Bool
    @State private var showFileList = false
    @State private var history: [HistoryEntry] = []
    @StateObject private var voice = VoiceInputController()
    /// 设置里的启动方式：voice=浮窗打开即自动开始录音
    @AppStorage("launchMode") private var launchMode = LaunchMode.dialogue.rawValue

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            fileListSummary
            inputField
            if !history.isEmpty {
                historyList
            }
        }
        .padding(16)
        .frame(width: 460)
        .helpMeGlassSurface(cornerRadius: HelpMeGlassStyle.panelRadius)
        .background(voice.isRecording
            // 录音中 Esc = 取消自动发送（不关浮窗）
            ? AnyView(Button("取消自动发送") { voice.cancelAutoSend() }
                .keyboardShortcut(.escape, modifiers: []).opacity(0))
            : AnyView(Button("关闭") { onClose() }
                .keyboardShortcut(.escape, modifiers: []).opacity(0)))
        .onAppear {
            history = HistoryStore.shared.load().prefix(5).map { $0 }
            // 自动发送回调：停止录音并立即发送（weak 避免控制器与闭包循环引用）
            voice.onAutoSendTriggered = { [weak voice] in
                voice?.stop()
                send()
            }
            // 「语音启动」模式下，浮窗打开即自动开始录音
            if launchMode == LaunchMode.voice.rawValue {
                voice.toggle()
            }
            // 浮窗唤起后自动聚焦输入框，无需再点击
            DispatchQueue.main.async { inputFocused = true }
        }
        .onDisappear {
            voice.onAutoSendTriggered = nil
            voice.stop()
        }
        // 转写结果实时填入输入框（录制中同步，结束后保留供编辑/发送）
        .onChange(of: voice.transcribedText) { text in
            instruction = text
        }
        .onChange(of: voice.isRecording) { recording in
            if !recording, let error = voice.errorMessage, !error.isEmpty {
                instruction = ""
            }
        }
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
            Spacer()
            Text("\(payload.files.count) 个文件")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var fileListSummary: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                showFileList.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "folder")
                        .font(.caption)
                    Text(payload.cwd)
                        .lineLimit(1)
                        .truncationMode(.head)
                    Image(systemName: showFileList ? "chevron.up" : "chevron.down")
                        .font(.caption2)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)

            if showFileList {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(payload.files, id: \.self) { file in
                        Text(file)
                            .font(.caption)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .helpMeGlassInset(cornerRadius: 12)
            }
        }
    }

    private var inputField: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                TextField("要做点什么？", text: $instruction)
                    .textFieldStyle(.plain)
                    .focused($inputFocused)
                    .onSubmit(send)
                Button {
                    voice.toggle()
                } label: {
                    Image(systemName: voice.isRecording ? "stop.circle.fill" : "mic")
                        .foregroundStyle(voice.isRecording ? .red : .secondary)
                }
                .helpMeGlassButton()
                .help(voice.isRecording ? "结束录音" : "语音输入")
                Button("发送") { send() }
                    .helpMeGlassButton(prominent: true)
                    .disabled(instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if voice.isRecording {
                Text("录音中…说完自动发送")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if voice.silenceCountdownActive {
                Text("1 秒后自动发送，按 Esc 取消")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
            if let error = voice.errorMessage {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.red)
            }
        }
        .padding(10)
        .helpMeGlassInset(cornerRadius: 16)
    }

    private var historyList: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("最近指令")
                .font(.caption2)
                .foregroundStyle(.tertiary)
            ForEach(history) { entry in
                Button {
                    instruction = entry.instruction
                } label: {
                    Text(entry.instruction)
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .helpMeGlassInset(cornerRadius: 12)
    }

    // MARK: - 动作

    private func send() {
        let text = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        HistoryStore.shared.append(instruction: text, cwd: payload.cwd, fileCount: payload.files.count)
        instruction = ""
        onStart(text) // M2：交给浮窗切换到 RunningView，由 DshRunner 执行
    }
}
