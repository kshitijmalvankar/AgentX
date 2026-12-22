import Foundation
import Testing
@testable import AgentXKit

/// The limits on time are far from what's normal and far from what a fault would take, because a busy
/// or slow Mac (GitHub's) can need seconds just to start a program.
@Suite("Running command-line programs")
struct ProcessRunnerTests {
    @Test func returnsOutputErrorsAndStatus() async throws {
        let result = try await ProcessRunner.run("/bin/sh", ["-c", "echo out; echo err >&2; exit 3"])
        #expect(result.stdout == "out\n")
        #expect(result.stderr == "err\n")
        #expect(result.status == 3)
    }

    @Test func stopsAProgramThatTakesTooLong() async throws {
        let start = Date()
        await #expect(throws: ToolError.self) {
            _ = try await ProcessRunner.run("/bin/sleep", ["30"], timeout: 0.5)
        }
        #expect(Date().timeIntervalSince(start) < 20)
    }

    @Test func readsLargeOutput() async throws {
        let result = try await ProcessRunner.run("/bin/sh", ["-c", "head -c 300000 /dev/zero | tr '\\\\0' a"])
        #expect(result.stdout.count == 300_000)
    }

    @Test func aProgramLeftRunningInTheBackgroundDoesntHoldItUp() async throws {
        let start = Date()
        let result = try await ProcessRunner.run("/bin/sh", ["-c", "sleep 30 & echo started"])
        #expect(result.stdout == "started\n")
        #expect(Date().timeIntervalSince(start) < 20)
    }

    @Test func manyAtOnceAllFinish() async throws {
        let outputs = try await withThrowingTaskGroup(of: String.self) { group in
            for i in 0..<40 {
                group.addTask { try await ProcessRunner.run("/bin/sh", ["-c", "sleep 0.2; echo \(i)"]).stdout }
            }
            var all: [String] = []
            for try await output in group { all.append(output) }
            return all
        }
        #expect(Set(outputs) == Set((0..<40).map { "\($0)\n" }))
    }

    @Test func aProgramThatIgnoresBeingAskedIsEnded() async throws {
        let start = Date()
        await #expect(throws: ToolError.self) {
            _ = try await ProcessRunner.run("/bin/sh", ["-c", "trap '' TERM; for i in $(seq 300); do sleep 0.1; done"], timeout: 0.3)
        }
        #expect(Date().timeIntervalSince(start) < 20)
    }

    @Test func aCrashIsntCalledSlow() async throws {
        let error = await #expect(throws: ToolError.self) { _ = try await ProcessRunner.run("/bin/sh", ["-c", "kill -SEGV $$"]) }
        #expect(error?.localizedDescription.contains("stopped unexpectedly") == true, "\(error?.localizedDescription ?? "")")
    }

    @Test func stoppingTheTaskStopsTheProgram() async throws {
        let start = Date()
        let task = Task { try await ProcessRunner.run("/bin/sleep", ["30"]) }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(Date().timeIntervalSince(start) < 20)
    }

    @Test func aMissingProgramThrows() async {
        await #expect(throws: (any Error).self) {
            _ = try await ProcessRunner.run("/no/such/program", [])
        }
    }
}
