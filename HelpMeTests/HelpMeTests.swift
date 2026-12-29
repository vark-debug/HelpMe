import Foundation
import XCTest

final class ProcessStreamRunnerTests: XCTestCase {

    private let runnerWorkDir = FileManager.default.temporaryDirectory

    func testStdoutStderrStdinAndCompletion() {
        let runner = ProcessStreamRunner()
        var stdout: [String] = []
        var stderr: [String] = []
        var completion: ProcessStreamRunner.Completion?
        var callbacksOnMain = true

        let configuration = ProcessStreamRunner.Configuration(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "cat; printf '错误\\n' >&2; printf '你好\\n世界\\n'"],
            workingDirectory: runnerWorkDir,
            environment: SubprocessEnvironment.make(),
            stdinText: "第一行\n第二行\n",
            timeout: 5
        )
        runner.start(
            configuration,
            onStdoutLine: {
                callbacksOnMain = callbacksOnMain && Thread.isMainThread
                stdout.append($0)
            },
            onStderrLine: {
                callbacksOnMain = callbacksOnMain && Thread.isMainThread
                stderr.append($0)
            },
            onFinish: {
                callbacksOnMain = callbacksOnMain && Thread.isMainThread
                completion = $0
            }
        )

        XCTAssertTrue(waitUntil { completion != nil })
        XCTAssertEqual(stdout, ["第一行", "第二行", "你好", "世界"])
        XCTAssertEqual(stderr, ["错误"])
        XCTAssertTrue(callbacksOnMain)
        XCTAssertEqual(completion?.status, 0)
        XCTAssertEqual(completion?.timedOut, false)
        XCTAssertEqual(completion?.cancelled, false)
        XCTAssertNil(completion?.launchError)
    }

    func testTimeoutTerminatesProcess() {
        let runner = ProcessStreamRunner()
        var completion: ProcessStreamRunner.Completion?
        let configuration = ProcessStreamRunner.Configuration(
            executableURL: URL(fileURLWithPath: "/bin/sleep"),
            arguments: ["5"],
            workingDirectory: runnerWorkDir,
            environment: SubprocessEnvironment.make(),
            stdinText: nil,
            timeout: 0.3
        )
        runner.start(
            configuration,
            onStdoutLine: { _ in },
            onStderrLine: { _ in },
            onFinish: { completion = $0 }
        )
        XCTAssertTrue(waitUntil(timeout: 4) { completion != nil })
        XCTAssertEqual(completion?.timedOut, true)
        XCTAssertNotEqual(completion?.status, 0)
        XCTAssertNil(completion?.launchError)
    }

    func testCancelTerminatesProcess() {
        let runner = ProcessStreamRunner()
        var completion: ProcessStreamRunner.Completion?
        let configuration = ProcessStreamRunner.Configuration(
            executableURL: URL(fileURLWithPath: "/bin/sleep"),
            arguments: ["5"],
            workingDirectory: runnerWorkDir,
            environment: SubprocessEnvironment.make(),
            stdinText: nil,
            timeout: 5
        )
        runner.start(
            configuration,
            onStdoutLine: { _ in },
            onStderrLine: { _ in },
            onFinish: { completion = $0 }
        )
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            runner.cancel()
        }
        XCTAssertTrue(waitUntil(timeout: 4) { completion != nil })
        XCTAssertEqual(completion?.cancelled, true)
        XCTAssertEqual(completion?.timedOut, false)
        XCTAssertNotEqual(completion?.status, 0)
    }

    func testLaunchFailureReportsError() {
        let runner = ProcessStreamRunner()
        var completion: ProcessStreamRunner.Completion?
        let configuration = ProcessStreamRunner.Configuration(
            executableURL: URL(fileURLWithPath: "/nonexistent/helpme-dsh"),
            arguments: [],
            workingDirectory: runnerWorkDir,
            environment: SubprocessEnvironment.make(),
            stdinText: nil,
            timeout: 1
        )
        runner.start(
            configuration,
            onStdoutLine: { _ in },
            onStderrLine: { _ in },
            onFinish: { completion = $0 }
        )
        XCTAssertTrue(waitUntil { completion != nil })
        XCTAssertEqual(completion?.status, -1)
        XCTAssertNotNil(completion?.launchError)
    }
}

final class EventDecodingTests: XCTestCase {

    func testDshJSONEventDecoding() throws {
        let decoder = JSONDecoder()

        let session = try decoder.decode(
            DshJSONEvent.self,
            from: Data(#"{"type":"session","sessionId":"session-123","cwd":"/tmp/x"}"#.utf8)
        )
        XCTAssertEqual(session.type, "session")
        XCTAssertEqual(session.sessionId, "session-123")

        let thinking = try decoder.decode(
            DshJSONEvent.self,
            from: Data(#"{"type":"thinking","text":"分析中"}"#.utf8)
        )
        XCTAssertEqual(thinking.type, "thinking")
        XCTAssertEqual(thinking.text, "分析中")

        let error = try decoder.decode(
            DshJSONEvent.self,
            from: Data(#"{"type":"error","message":"boom"}"#.utf8)
        )
        XCTAssertEqual(error.message, "boom")
    }

    func testOpenCodeJSONEventDecoding() throws {
        let decoder = JSONDecoder()

        let tool = try decoder.decode(
            OpenCodeJSONEvent.self,
            from: Data(#"{"type":"tool_use","sessionID":"ses_123","part":{"id":"p1","type":"tool","tool":"bash","callID":"c1","state":{"status":"completed","title":"ls"}}}"#.utf8)
        )
        XCTAssertEqual(tool.sessionID, "ses_123")
        XCTAssertEqual(tool.part?.tool, "bash")
        XCTAssertEqual(tool.part?.callID, "c1")
        XCTAssertEqual(tool.part?.state?.status, "completed")
        XCTAssertEqual(tool.part?.state?.title, "ls")

        let text = try decoder.decode(
            OpenCodeJSONEvent.self,
            from: Data(#"{"type":"text","sessionID":"ses_123","part":{"id":"p2","type":"text","text":"hello"}}"#.utf8)
        )
        XCTAssertEqual(text.part?.text, "hello")

        let error = try decoder.decode(
            OpenCodeJSONEvent.self,
            from: Data(#"{"type":"error","error":{"name":"APIError","message":"Unexpected server error","data":{"message":"unknown model"}}}"#.utf8)
        )
        XCTAssertEqual(error.error?.name, "APIError")
        XCTAssertEqual(error.error?.data?.message, "unknown model")
    }
}

final class TaskPayloadStoreTests: XCTestCase {

    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HelpMePayloadTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testConsumeAllReturnsSortedPayloadsAndDeletesFiles() throws {
        let dir = tempDir.appendingPathComponent("pending", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let newer = TaskPayload(taskId: "newer", timestamp: 200, cwd: "/tmp/newer", files: ["/tmp/newer/a"])
        let older = TaskPayload(taskId: "older", timestamp: 100, cwd: "/tmp/older", files: [])
        try JSONEncoder().encode(newer).write(to: dir.appendingPathComponent("newer.json"))
        try JSONEncoder().encode(older).write(to: dir.appendingPathComponent("older.json"))
        try Data("not-json".utf8).write(to: dir.appendingPathComponent("broken.json"))
        try Data("keep".utf8).write(to: dir.appendingPathComponent("notes.txt"))

        let consumed = TaskPayloadStore.consumeAll(from: dir)
        XCTAssertEqual(consumed.map(\.taskId), ["older", "newer"])
        XCTAssertEqual(consumed.first?.cwd, "/tmp/older")
        XCTAssertEqual(consumed.last?.files, ["/tmp/newer/a"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("older.json").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("newer.json").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("broken.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("notes.txt").path))
    }

    func testConsumeAllOnMissingDirectoryReturnsEmpty() {
        let missing = tempDir.appendingPathComponent("missing", isDirectory: true)
        XCTAssertTrue(TaskPayloadStore.consumeAll(from: missing).isEmpty)
    }
}

final class TaskStoreTests: XCTestCase {

    private var tempDir: URL!
    private var recordsURL: URL!
    private var defaultsSuiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HelpMeTaskStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        recordsURL = tempDir.appendingPathComponent("records.json")
        defaultsSuiteName = "HelpMeTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsSuiteName)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: defaultsSuiteName)
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func makeStore(
        backends: [AgentBackend],
        maxRecords: Int = 20
    ) -> TaskStore {
        let registry = AgentBackendRegistry(backends: backends, defaults: defaults)
        return TaskStore(
            recordsURL: recordsURL,
            backendRegistry: registry,
            notificationsEnabled: false,
            maxRecords: maxRecords
        )
    }

    private func payload(_ cwd: String = "/tmp/helpme-workspace", files: [String] = []) -> TaskPayload {
        TaskPayload(taskId: UUID().uuidString, timestamp: Date().timeIntervalSince1970, cwd: cwd, files: files)
    }

    func testStartEmitsStreamAndPersistsCompletedRecord() throws {
        let backend = FakeBackend()
        let store = makeStore(backends: [backend])

        let record = try XCTUnwrap(store.start(payload: payload(), instruction: "整理文件"))
        XCTAssertEqual(record.state, .running)
        XCTAssertEqual(backend.requests.count, 1)

        XCTAssertTrue(waitUntil { record.state == .completed })
        XCTAssertEqual(record.answer, "结果：整理文件")
        XCTAssertTrue(record.reasoning.contains("推理"))
        XCTAssertEqual(record.tools.first?.name, "fake_tool")
        XCTAssertEqual(record.sessionID, "fake-session-1")
        XCTAssertEqual(store.historyRecords.count, 1)
        XCTAssertEqual(store.historyRecords.first?.id, record.id)
        XCTAssertFalse(store.hasRunningTasks)

        let snapshots = try JSONDecoder().decode(
            [TaskRecordSnapshot].self,
            from: Data(contentsOf: recordsURL)
        )
        XCTAssertEqual(snapshots.count, 1)
        XCTAssertEqual(snapshots.first?.answer, "结果：整理文件")
        XCTAssertEqual(snapshots.first?.sessionID, "fake-session-1")

        // 重启后加载恢复
        let reloaded = makeStore(backends: [FakeBackend()])
        XCTAssertEqual(reloaded.historyRecords.count, 1)
        let restored = try XCTUnwrap(reloaded.historyRecords.first)
        XCTAssertEqual(restored.id, record.id)
        XCTAssertEqual(restored.instruction, "整理文件")
        XCTAssertEqual(restored.backendName, backend.displayName)
        XCTAssertEqual(restored.payload.cwd, "/tmp/helpme-workspace")
        XCTAssertEqual(restored.answer, "结果：整理文件")
        XCTAssertEqual(restored.reasoning, record.reasoning)
        XCTAssertEqual(restored.tools, record.tools)
        XCTAssertEqual(restored.state, .completed)
        XCTAssertEqual(restored.sessionID, "fake-session-1")
    }

    func testFollowUpReusesSessionBackendAndPayload() throws {
        let backend = FakeBackend()
        let store = makeStore(backends: [backend])
        let originalPayload = payload(files: ["/tmp/helpme-workspace/a.txt"])

        let parent = try XCTUnwrap(store.start(payload: originalPayload, instruction: "第一问"))
        XCTAssertTrue(waitUntil { parent.state == .completed })
        XCTAssertEqual(parent.sessionID, "fake-session-1")

        let followUp = try XCTUnwrap(store.startFollowUp(recordID: parent.id, instruction: "继续追问"))
        XCTAssertTrue(waitUntil { followUp.state == .completed })

        XCTAssertEqual(backend.requests.count, 2)
        XCTAssertEqual(backend.requests.last?.sessionID, "fake-session-1")
        XCTAssertEqual(backend.requests.last?.workspace, originalPayload.cwd)
        XCTAssertEqual(backend.requests.last?.files, originalPayload.files)
        XCTAssertEqual(followUp.instruction, "继续追问")
        XCTAssertEqual(followUp.backendID, parent.backendID)
        XCTAssertEqual(followUp.sessionID, "fake-session-1")
        XCTAssertEqual(store.historyRecords.count, 2)
        XCTAssertEqual(store.historyRecords.first?.id, followUp.id)
    }

    func testFollowUpRejectedWhenResumeUnsupportedOrSessionMissing() throws {
        let backend = FakeBackend(capabilities: AgentCapabilities(
            supportsSessionResume: false,
            supportsCancel: true,
            requiresWorkspace: true
        ))
        let store = makeStore(backends: [backend])
        let parent = try XCTUnwrap(store.start(payload: payload(), instruction: "一次任务"))
        XCTAssertTrue(waitUntil { parent.state == .completed })
        XCTAssertNil(store.startFollowUp(recordID: parent.id, instruction: "再来"))
        XCTAssertNil(store.startFollowUp(recordID: "missing", instruction: "再来"))
        XCTAssertNil(store.startFollowUp(recordID: parent.id, instruction: "   "))
    }

    func testTrimRemovesOldestAndPersistsWithinLimit() throws {
        let backend = FakeBackend(delay: 0.01)
        let store = makeStore(backends: [backend], maxRecords: 2)

        for index in 1...3 {
            let record = try XCTUnwrap(store.start(payload: payload(), instruction: "任务\(index)"))
            XCTAssertTrue(waitUntil { record.state == .completed })
        }

        XCTAssertEqual(store.records.count, 2)
        XCTAssertEqual(store.historyRecords.map(\.instruction), ["任务3", "任务2"])
        XCTAssertNil(store.records.values.first(where: { $0.instruction == "任务1" }))

        let snapshots = try JSONDecoder().decode(
            [TaskRecordSnapshot].self,
            from: Data(contentsOf: recordsURL)
        )
        XCTAssertEqual(snapshots.map(\.instruction), ["任务3", "任务2"])
    }

    func testReloadDropsRunningSnapshotAndRestoresFailed() throws {
        let backend = FakeBackend(delay: 0.01)
        let store = makeStore(backends: [backend])
        let record = try XCTUnwrap(store.start(payload: payload(), instruction: "会失败"))
        XCTAssertTrue(waitUntil { record.state == .completed })
        XCTAssertEqual(store.historyRecords.count, 1)

        // 手工写入一条 running 快照与一条 failed 快照，验证加载过滤与恢复
        var snapshots = try JSONDecoder().decode([TaskRecordSnapshot].self, from: Data(contentsOf: recordsURL))
        let failed = RunRecord(
            payload: payload(),
            instruction: "失败任务",
            backendID: "fake",
            backendName: backend.displayName,
            capabilities: backend.capabilities,
            state: .failed("网络错误")
        )
        snapshots.append(TaskRecordSnapshot(record: failed))
        let running = RunRecord(
            payload: payload(),
            instruction: "运行中任务",
            backendID: "fake",
            backendName: backend.displayName,
            capabilities: backend.capabilities,
            state: .running
        )
        snapshots.append(TaskRecordSnapshot(record: running))
        try JSONEncoder().encode(snapshots).write(to: recordsURL)

        let reloaded = makeStore(backends: [FakeBackend()])
        XCTAssertEqual(reloaded.historyRecords.count, 2)
        XCTAssertEqual(reloaded.historyRecords.first?.instruction, "失败任务")
        XCTAssertEqual(reloaded.historyRecords.first?.state, .failed("网络错误"))
    }

    func testMockBackendEndToEndWithoutNetwork() throws {
        let store = makeStore(backends: [MockBackend()])
        let record = try XCTUnwrap(store.start(payload: payload(), instruction: "测试指令"))
        XCTAssertEqual(record.state, .running)

        XCTAssertTrue(waitUntil(timeout: 4) { record.state == .completed })
        XCTAssertTrue(record.reasoning.contains("模拟推理"))
        XCTAssertEqual(record.tools.count, 1)
        XCTAssertEqual(record.tools.first?.id, "mock-tool-1")
        XCTAssertTrue(record.answer.contains("这是模拟回复"))
        XCTAssertTrue(record.answer.contains("测试指令"))
        XCTAssertEqual(record.sessionID, "mock-session")

        XCTAssertTrue(FileManager.default.fileExists(atPath: recordsURL.path))
        let reloaded = makeStore(backends: [MockBackend()])
        XCTAssertEqual(reloaded.historyRecords.first?.answer, record.answer)
    }
}

final class DshBackendAdapterTests: XCTestCase {

    func testSessionEventCapturedAndSessionIDForwarded() throws {
        guard DshEnvironment.hasHeadlessAccountProfile else {
            throw XCTSkip("当前环境未初始化 \(DshEnvironment.profileName) profile")
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HelpMeDshAdapterTests-\(UUID().uuidString)", isDirectory: true)
        let workspace = tempDir.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fakeDsh = tempDir.appendingPathComponent("dsh")
        let argsLog = tempDir.appendingPathComponent("args.txt")
        let script = """
        #!/bin/sh
        for a in "$@"; do printf '%s\\n' "$a"; done > "\(argsLog.path)"
        cat > /dev/null
        printf '%s\\n' '{"type":"session","sessionId":"session-fake-9","cwd":"/tmp/fake"}'
        printf '%s\\n' '{"type":"thinking","text":"想"}'
        printf '%s\\n' '{"type":"text","text":"回"}'
        printf '%s\\n' '{"type":"final","text":"回"}'
        """
        try script.write(to: fakeDsh, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeDsh.path)

        let oldPath = ProcessInfo.processInfo.environment["PATH"]
        setenv("PATH", "\(tempDir.path):\(oldPath ?? "/usr/bin:/bin")", 1)
        defer {
            if let oldPath {
                setenv("PATH", oldPath, 1)
            } else {
                unsetenv("PATH")
            }
        }

        let backend = DshBackend()
        XCTAssertTrue(backend.capabilities.supportsSessionResume)

        let request = AgentTaskRequest(
            instruction: "继续任务",
            workspace: workspace.path,
            files: [],
            sessionID: "parent-session-1",
            timeout: 5
        )
        var answer = ""
        var outcome: AgentOutcome?
        let handle = backend.start(request) { event in
            switch event {
            case .answerDelta(let chunk): answer += chunk
            case .finished(let result): outcome = result
            default: break
            }
        }

        XCTAssertTrue(waitUntil(timeout: 5) { outcome != nil })
        XCTAssertEqual(outcome, .completed)
        XCTAssertEqual(answer, "回")
        XCTAssertEqual(handle.sessionID, "session-fake-9")

        let args = try String(contentsOf: argsLog, encoding: .utf8)
            .split(separator: "\n").map(String.init)
        XCTAssertEqual(args.prefix(3), ["--profile", "headless-acct", "--json"])
        let sessionIndex = try XCTUnwrap(args.firstIndex(of: "--session-id"))
        XCTAssertEqual(args[sessionIndex + 1], "parent-session-1")
        XCTAssertEqual(args.last, "-")
    }
}

// MARK: - 测试辅助

/// 驱动主 RunLoop 等待异步回调（ProcessStreamRunner/TaskStore 均在主队列回调）。
@discardableResult
private func waitUntil(timeout: TimeInterval = 3, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        if Date() >= deadline { return false }
        RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }
    return true
}

private final class FakeBackend: AgentBackend {
    let id: String
    let displayName = "Fake 后端"
    let capabilities: AgentCapabilities
    private let delay: TimeInterval
    private var nextSessionIndex = 0
    private(set) var requests: [AgentTaskRequest] = []

    init(
        id: String = "fake",
        capabilities: AgentCapabilities = AgentCapabilities(
            supportsStreaming: true,
            supportsReasoning: true,
            supportsToolEvents: true,
            supportsSessionResume: true,
            supportsCancel: true,
            requiresWorkspace: true
        ),
        delay: TimeInterval = 0.05
    ) {
        self.id = id
        self.capabilities = capabilities
        self.delay = delay
    }

    func probe() -> BackendAvailability {
        .available(version: "fake-1.0")
    }

    func start(_ request: AgentTaskRequest, onEvent: @escaping (AgentEvent) -> Void) -> AgentRunHandle {
        requests.append(request)
        let session: String
        if let existing = request.sessionID, !existing.isEmpty {
            session = existing
        } else {
            nextSessionIndex += 1
            session = "fake-session-\(nextSessionIndex)"
        }
        return FakeHandle(
            sessionID: session,
            instruction: request.instruction,
            delay: delay,
            onEvent: onEvent
        )
    }
}

private final class FakeHandle: AgentRunHandle {
    let sessionID: String?
    private let instruction: String
    private let onEvent: (AgentEvent) -> Void
    private var workItem: DispatchWorkItem?
    private var finished = false

    init(
        sessionID: String?,
        instruction: String,
        delay: TimeInterval,
        onEvent: @escaping (AgentEvent) -> Void
    ) {
        self.sessionID = sessionID
        self.instruction = instruction
        self.onEvent = onEvent
        let item = DispatchWorkItem { [weak self] in self?.emitSuccess() }
        workItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func emitSuccess() {
        guard !finished else { return }
        onEvent(.reasoningDelta("推理：\(instruction)"))
        onEvent(.toolActivity(ToolActivity(
            id: "tool-1",
            name: "fake_tool",
            summary: "模拟",
            isFinished: true,
            isError: false
        )))
        onEvent(.answerDelta("结果：\(instruction)"))
        finished = true
        onEvent(.finished(.completed))
    }

    func cancel() {
        guard !finished else { return }
        finished = true
        workItem?.cancel()
        onEvent(.finished(.cancelled))
    }
}
