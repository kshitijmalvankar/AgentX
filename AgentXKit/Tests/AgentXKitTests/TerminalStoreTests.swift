import Foundation
import Testing
@testable import AgentXKit

@Suite("TerminalStore")
@MainActor
struct TerminalStoreTests {
    @Test func tracksExitAndPhoneSync() async throws {
        let store = TerminalStore()
        let session = store.start(id: "t1", executable: "/bin/sh", arguments: ["-c", "exit 3"],
                                  directory: NSTemporaryDirectory(), environment: ToolLocator.baseEnvironment(),
                                  remoteControl: true)
        #expect(store.remoteControlled.map(\.id) == ["t1"])
        for _ in 0..<50 where session.isRunning { try await Task.sleep(for: .milliseconds(100)) }
        #expect(session.exitCode == .some(3))
        #expect(store.remoteControlled.isEmpty)
        store.stop("t1")
        #expect(store.session(for: "t1") == nil)
    }

    @Test func seesAQuestionWaitingForYou() async throws {
        let store = TerminalStore()
        defer { store.stopAll() }
        func run(_ id: String, _ text: String) -> TerminalSession {
            store.start(id: id, executable: "/bin/sh", arguments: ["-c", "printf '\(text)'; sleep 20"], directory: NSTemporaryDirectory(), environment: ["PATH": "/usr/bin:/bin"])
        }
        let trust = run("a", "Trust this folder? [y/N] "), enable = run("b", "Enable Remote Control? (y/n) "), waiting = run("c", "Trust it? [y/N] y\\nReady, waiting")
        for _ in 0..<100 where !(trust.isAsking && enable.isAsking) { try await Task.sleep(for: .milliseconds(30)) }
        #expect(trust.isAsking && enable.isAsking && !waiting.isAsking)
    }
}

/// What a program's output may do to the terminal that shows it.
@Suite("Terminal output")
@MainActor
struct TerminalOutputTests {
    /// Output can ask the terminal for the clipboard (OSC 52), and the answer is typed into
    /// the program. Text a program only repeats can ask too, and you may have just copied a password.
    @Test func outputCannotReadTheClipboard() async throws {
        let place = FileManager.default.temporaryDirectory.appendingPathComponent("agentx-terminal-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: place) }
        // Asks for the clipboard, then for the cursor's place (which every terminal answers), and
        // notes only whether the clipboard came back, not what was in it.
        let script = #"""
            stty raw -echo; printf '\033]52;c;?\007'; sleep 0.3; printf '\033[6n'
            reply=""; while :; do c=$(dd bs=1 count=1 2>/dev/null); reply="$reply$c"; [ "$c" = R ] && break; done
            case "$reply" in *"52;"*) echo gave > "$0";; *) echo kept > "$0";; esac
            """#
        let store = TerminalStore()
        let session = store.start(id: "clipboard", executable: "/bin/sh", arguments: ["-c", script, place.path],
                                  directory: NSTemporaryDirectory(), environment: ["PATH": "/usr/bin:/bin"])
        defer { store.stopAll() }
        for _ in 0..<100 where session.isRunning { try await Task.sleep(for: .milliseconds(50)) }
        #expect(!session.isRunning)
        let answer = try String(contentsOf: place, encoding: .utf8)
        #expect(answer == "kept\n")
        // Only yes or no, so a failure never prints your clipboard.
        let gave = session.view.terminalDelegate?.clipboardRead(source: session.view) != nil
        #expect(!gave)
    }
}
