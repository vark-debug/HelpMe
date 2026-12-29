import Darwin
import Foundation

/// 通用子进程执行器：stdin 输入、stdout/stderr 按字节行缓冲输出、超时与 SIGTERM→SIGKILL。
/// 约定所有回调（onStdoutLine/onStderrLine/onFinish）都在主队列触发，且行回调先于 onFinish。
final class ProcessStreamRunner {

    struct Configuration {
        let executableURL: URL
        let arguments: [String]
        let workingDirectory: URL
        let environment: [String: String]
        let stdinText: String?
        let timeout: TimeInterval
    }

    struct Completion: Equatable {
        let status: Int32
        let timedOut: Bool
        let cancelled: Bool
        let launchError: String?
    }

    private var process: Process?
    private let callbackQueue = DispatchQueue.main
    private var stopRequested = false
    private var timedOut = false
    private var timeoutWorkItem: DispatchWorkItem?

    var isRunning: Bool { process?.isRunning ?? false }

    func start(
        _ configuration: Configuration,
        onStdoutLine: @escaping (String) -> Void,
        onStderrLine: @escaping (String) -> Void,
        onFinish: @escaping (Completion) -> Void
    ) {
        precondition(process == nil, "ProcessStreamRunner 不可复用，请新建实例")

        let p = Process()
        p.executableURL = configuration.executableURL
        p.currentDirectoryURL = configuration.workingDirectory
        p.arguments = configuration.arguments
        p.environment = configuration.environment

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        p.standardInput = stdinPipe
        p.standardOutput = stdoutPipe
        p.standardError = stderrPipe

        let stdoutHandle = stdoutPipe.fileHandleForReading
        let stderrHandle = stderrPipe.fileHandleForReading
        let stdoutBuffer = UTF8LineBuffer()
        let stderrBuffer = UTF8LineBuffer()
        let readers = DispatchGroup()
        readers.enter()
        readers.enter()

        p.terminationHandler = { [weak self] proc in
            let status = proc.terminationStatus
            // 等读取线程把管道输出处理完（最多 2 秒，避免后代进程占用管道导致卡死）
            _ = readers.wait(timeout: .now() + 2)
            self?.callbackQueue.async { [weak self] in
                guard let self else { return }
                self.timeoutWorkItem?.cancel()
                self.timeoutWorkItem = nil
                onFinish(
                    Completion(
                        status: status,
                        timedOut: self.timedOut,
                        cancelled: self.stopRequested,
                        launchError: nil
                    )
                )
            }
        }

        let emitStdout: (String) -> Void = { line in
            DispatchQueue.main.async { onStdoutLine(line) }
        }
        let emitStderr: (String) -> Void = { line in
            DispatchQueue.main.async { onStderrLine(line) }
        }

        do {
            try p.run()
            process = p
        } catch {
            readers.leave()
            readers.leave()
            callbackQueue.async {
                onFinish(
                    Completion(
                        status: -1,
                        timedOut: false,
                        cancelled: false,
                        launchError: error.localizedDescription
                    )
                )
            }
            return
        }

        DispatchQueue.global(qos: .userInitiated).async {
            while true {
                let data = stdoutHandle.availableData
                if data.isEmpty { break }
                for line in stdoutBuffer.append(data) { emitStdout(line) }
            }
            if let tail = stdoutBuffer.flush() { emitStdout(tail) }
            readers.leave()
        }
        DispatchQueue.global(qos: .userInitiated).async {
            while true {
                let data = stderrHandle.availableData
                if data.isEmpty { break }
                for line in stderrBuffer.append(data) { emitStderr(line) }
            }
            if let tail = stderrBuffer.flush() { emitStderr(tail) }
            readers.leave()
        }

        if let text = configuration.stdinText {
            let data = Data(text.utf8)
            DispatchQueue.global(qos: .userInitiated).async {
                let handle = stdinPipe.fileHandleForWriting
                try? handle.write(contentsOf: data)
                try? handle.close()
            }
        } else {
            try? stdinPipe.fileHandleForWriting.close()
        }

        let timeoutWork = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.timedOut = true
            self.stopOnMain()
        }
        timeoutWorkItem = timeoutWork
        callbackQueue.asyncAfter(deadline: .now() + configuration.timeout, execute: timeoutWork)
    }

    /// 取消：先 SIGTERM，3 秒后仍未退出则 SIGKILL。
    func cancel() {
        if Thread.isMainThread {
            stopOnMain()
        } else {
            callbackQueue.async { [weak self] in self?.stopOnMain() }
        }
    }

    private func stopOnMain() {
        guard let p = process, p.isRunning else { return }
        stopRequested = true
        p.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { [weak p] in
            if let p, p.isRunning {
                kill(p.processIdentifier, SIGKILL)
            }
        }
    }
}

/// 字节级行缓冲：只在遇到换行后解码，保证 UTF-8 多字节字符不会被 Pipe 分块切断。
private final class UTF8LineBuffer {
    private var buffer = Data()

    func append(_ data: Data) -> [String] {
        buffer.append(data)
        var lines: [String] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            var lineData = buffer.subdata(in: buffer.startIndex..<newline)
            if lineData.last == 0x0D { lineData.removeLast() }
            buffer.removeSubrange(buffer.startIndex...newline)
            if let line = String(data: lineData, encoding: .utf8), !line.isEmpty {
                lines.append(line)
            }
        }
        return lines
    }

    func flush() -> String? {
        guard !buffer.isEmpty else { return nil }
        var lineData = buffer
        buffer.removeAll(keepingCapacity: false)
        if lineData.last == 0x0D { lineData.removeLast() }
        guard let line = String(data: lineData, encoding: .utf8), !line.isEmpty else { return nil }
        return line
    }
}
