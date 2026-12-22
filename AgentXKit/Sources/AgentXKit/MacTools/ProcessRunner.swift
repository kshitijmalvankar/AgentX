import Foundation

/// Runs a command-line program with a clean environment and a timeout, and
/// returns its output. Nothing blocks a thread while it waits: the program's
/// exit and its output arrive through callbacks. (Process.waitUntilExit()
/// after an `await` can wait forever on a thread that never hears the exit.)
enum ProcessRunner {
    struct Output: Sendable {
        let status: Int32
        let stdout: String
        let stderr: String
    }

    /// `path` overrides PATH for programs that launch others (e.g. gh calling git).
    static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval = 30, path: String? = nil) async throws -> Output {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        var env = ToolLocator.baseEnvironment()
        env["PATH"] = path ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        process.environment = env
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        let stdout = PipeReader(out.fileHandleForReading), stderr = PipeReader(err.fileHandleForReading)
        let exited = OneShot()
        process.terminationHandler = { _ in exited.fire() }
        do {
            try process.run()
        } catch {
            stdout.close(); stderr.close()
            throw error
        }
        let timedOut = OneShot()
        let watchdog = Task.detached {
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled else { return }
            timedOut.fire()
            await stop(process)
        }
        // Stopping the chat or the task that asked stops the program too.
        await withTaskCancellationHandler { await exited.wait() } onCancel: { Task.detached { await stop(process) } }
        watchdog.cancel()
        // A program it started can keep the pipe open: take what has arrived within 2 seconds.
        async let outData = stdout.finish(within: .seconds(2))
        async let errData = stderr.finish(within: .seconds(2))
        let (o, e) = await (outData, errData)
        try Task.checkCancellation()
        if process.terminationReason == .uncaughtSignal {
            let name = (executable as NSString).lastPathComponent
            throw ToolError(timedOut.hasFired ? "\(name) took longer than \(Int(timeout)) seconds and was stopped." : "\(name) stopped unexpectedly (signal \(process.terminationStatus)).")
        }
        return Output(status: process.terminationStatus,
                      stdout: String(decoding: o, as: UTF8.self),
                      stderr: String(decoding: e, as: UTF8.self))
    }

    /// Ask a program to quit, and end it if it hasn't after 2 seconds.
    private static func stop(_ process: Process) async {
        guard process.isRunning else { return }
        process.terminate()
        try? await Task.sleep(for: .seconds(2))
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }
}

/// Something that happens once. Waiting after it happened returns at once.
final class OneShot: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    var hasFired: Bool { lock.withLock { fired } }

    func fire() {
        let toResume: [CheckedContinuation<Void, Never>] = lock.withLock {
            guard !fired else { return [] }
            fired = true
            defer { waiters = [] }
            return waiters
        }
        toResume.forEach { $0.resume() }
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            let now: Bool = lock.withLock {
                if fired { return true }
                waiters.append(continuation)
                return false
            }
            if now { continuation.resume() }
        }
    }
}

/// Collects a pipe's output as it arrives, without a thread blocked on reading.
final class PipeReader: @unchecked Sendable {
    private let handle: FileHandle
    private let lock = NSLock()
    private var data = Data()
    private let ended = OneShot()

    init(_ handle: FileHandle) {
        self.handle = handle
        handle.readabilityHandler = { [weak self] h in
            let chunk = h.availableData
            if chunk.isEmpty { self?.close() } else { self?.lock.withLock { self?.data.append(chunk) } }
        }
    }

    /// Stop reading.
    func close() {
        handle.readabilityHandler = nil
        ended.fire()
    }

    /// The same as `finish`, for a thread that may wait.
    func wait(atMost seconds: TimeInterval) -> Data {
        let end = Date().addingTimeInterval(seconds)
        while !ended.hasFired, Date() < end { Thread.sleep(forTimeInterval: 0.005) }
        close()
        return lock.withLock { data }
    }

    /// Everything read once the pipe ends, or after `limit`, whichever is first.
    func finish(within limit: Duration) async -> Data {
        let deadline = Task.detached { [weak self] in
            try? await Task.sleep(for: limit)
            self?.close()
        }
        await ended.wait()
        deadline.cancel()
        return lock.withLock { data }
    }
}

/// Runs AppleScript through osascript. Values are passed as `argv`, never
/// pasted into the script text, so nothing Claude writes can change the script.
enum AppleScript {
    static func run(_ source: String, arguments: [String] = [], timeout: TimeInterval = 45) async throws -> String {
        // Get (or ask for) Automation permission from AgentX itself first.
        if let target = AutomationTarget.of(script: source) { try await AutomationAccess.ensure(target) }
        let result = try await ProcessRunner.run("/usr/bin/osascript", command(source, arguments), timeout: timeout)
        guard result.status == 0 else { throw ToolError(explain(result.stderr)) }
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// osascript's own arguments. Everything after `--` is a value for the script: without it, a value of
    /// "-e" (a note's title, say) made osascript run the next one as more script, shell commands included.
    static func command(_ source: String, _ arguments: [String]) -> [String] { ["-e", source, "--"] + arguments }

    /// Turn osascript errors into something actionable.
    static func explain(_ stderr: String) -> String {
        let text = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.contains("-1743") || text.localizedCaseInsensitiveContains("not authorized") {
            let app = text.range(of: #"(?<=application ")[^"]+"#, options: .regularExpression).map { String(text[$0]) } ?? "that app"
            return "AgentX isn't allowed to control \(app). Fix it in AgentX Settings → Assistant → Permissions, or in System Settings › Privacy & Security › Automation › AgentX."
        }
        if text.contains("-600") { return "The app isn't running and couldn't be started." }
        if text.contains("-1728") { return "Couldn't find that item (\(text))." }
        return text.isEmpty ? "The script failed." : text
    }
}
