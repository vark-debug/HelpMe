import AVFoundation
import Speech

/// 本机语音转文字（Speech 框架，zh-CN）。
/// 点击开始 → 实时转写进 transcribedText → 再次点击结束。
/// 自动发送：电平安静 + 转写文本停止增长持续 1.5 秒（双信号端点检测）→ 进入 1 秒发送倒计时；
/// 倒计时期间重新说话或按 Esc 可取消（Esc 取消后本次录音不再自动发送）。
/// 权限：语音识别 + 麦克风（首次使用系统弹授权）。
@MainActor
final class VoiceInputController: NSObject, ObservableObject {

    @Published private(set) var isRecording = false
    /// 实时（含中间结果）转写文本
    @Published private(set) var transcribedText = ""
    @Published private(set) var errorMessage: String?
    /// 1 秒自动发送倒计时进行中（UI 据此显示提示条）
    @Published private(set) var silenceCountdownActive = false

    /// 倒计时走完回调（视图层：停止录音 + 发送）
    var onAutoSendTriggered: (() -> Void)?

    private let audioEngine = AVAudioEngine()
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))

    // MARK: 端点检测状态
    private var autoSendEnabled = true          // Esc 取消后本次录音不再自动发送
    private var silenceSince: Date?             // 电平安静 + 文本未增长的起始时刻
    private var countdownTask: Task<Void, Never>?
    private var lastTextLength = 0
    private static let silenceRMSThreshold: Float = 0.012   // 麦克风电平静音阈值（原始 RMS）
    private static let silenceHoldDuration: TimeInterval = 1.5
    private static let autoSendDelay: TimeInterval = 1.0

    func toggle() {
        if isRecording { stop() } else { start() }
    }

    /// Esc：取消本次自动发送（录音继续，说完手动点停止）
    func cancelAutoSend() {
        autoSendEnabled = false
        cancelCountdown()
        silenceSince = nil
    }

    // MARK: - 开始

    private func start() {
        errorMessage = nil
        transcribedText = ""
        autoSendEnabled = true
        silenceSince = nil
        lastTextLength = 0
        cancelCountdown()
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            Task { @MainActor in
                guard let self else { return }
                guard status == .authorized else {
                    self.errorMessage = "语音识别权限被拒绝，请到系统设置 → 隐私与安全性 → 语音识别中开启"
                    return
                }
                self.requestMicAndBegin()
            }
        }
    }

    private func requestMicAndBegin() {
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
            Task { @MainActor in
                guard let self else { return }
                guard granted else {
                    self.errorMessage = "麦克风权限被拒绝，请到系统设置 → 隐私与安全性 → 麦克风中开启"
                    return
                }
                self.beginSession()
            }
        }
    }

    private func beginSession() {
        guard let recognizer, recognizer.isAvailable else {
            errorMessage = "语音识别服务不可用"
            return
        }
        do {
            recognitionTask?.cancel()
            recognitionTask = nil

            let input = audioEngine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0 else {
                errorMessage = "未检测到可用麦克风"
                return
            }

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            // 优先本机识别；系统没有对应语言模型时退回 Apple 服务器识别
            if recognizer.supportsOnDeviceRecognition {
                request.requiresOnDeviceRecognition = true
            }
            recognitionRequest = request

            var lastDispatch: CFAbsoluteTime = 0
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
                request.append(buffer)
                // 音频回调频率较高，按约 120ms 节流再做端点检测
                let now = CFAbsoluteTimeGetCurrent()
                guard now - lastDispatch >= 0.12 else { return }
                lastDispatch = now
                var rms: Float = 0
                if let channel = buffer.floatChannelData?[0] {
                    let n = Int(buffer.frameLength)
                    if n > 0 {
                        var sum: Float = 0
                        for i in 0..<n { let s = channel[i]; sum += s * s }
                        rms = sqrt(sum / Float(n))
                    }
                }
                Task { @MainActor in
                    self?.processAudioFrame(rms: rms)
                }
            }
            audioEngine.prepare()
            try audioEngine.start()

            isRecording = true
            recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
                Task { @MainActor in
                    guard let self else { return }
                    if let result {
                        self.transcribedText = result.bestTranscription.formattedString
                        if result.isFinal {
                            self.stop()
                        }
                    }
                    if error != nil, self.isRecording {
                        self.errorMessage = "识别中断，请重试"
                        self.stop()
                    }
                }
            }
        } catch {
            errorMessage = "无法启动录音：\(error.localizedDescription)"
        }
    }

    // MARK: - 端点检测（双信号：电平安静 + 文本停止增长）

    private func processAudioFrame(rms: Float) {
        guard isRecording else { return }
        let quiet = rms < Self.silenceRMSThreshold
        let textStopped = transcribedText.count == lastTextLength
        lastTextLength = transcribedText.count

        let canAutoSend = autoSendEnabled && !transcribedText.isEmpty
        if canAutoSend, quiet, textStopped {
            if silenceSince == nil { silenceSince = Date() }
            if !silenceCountdownActive,
               Date().timeIntervalSince(silenceSince!) >= Self.silenceHoldDuration {
                beginCountdown()
            }
        } else {
            // 重新说话 / 还没有文字 → 重置静音计时，并取消进行中的倒计时
            silenceSince = nil
            if silenceCountdownActive { cancelCountdown() }
        }
    }

    private func beginCountdown() {
        silenceCountdownActive = true
        countdownTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.autoSendDelay))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.silenceCountdownActive else { return }
                self.silenceCountdownActive = false
                self.onAutoSendTriggered?()
            }
        }
    }

    private func cancelCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        silenceCountdownActive = false
    }

    // MARK: - 结束

    func stop() {
        guard isRecording else { return }
        isRecording = false
        cancelCountdown()
        silenceSince = nil
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
    }
}
