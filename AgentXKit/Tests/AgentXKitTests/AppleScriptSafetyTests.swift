import Foundation
import Testing
@testable import AgentXKit

/// What Claude passes to a script is always a value, never more script.
@Suite("AppleScript values")
struct AppleScriptSafetyTests {
    private let echo = "on run argv\nset AppleScript's text item delimiters to \"|\"\nreturn argv as text\nend run"

    /// A note called "-e" used to run its text as AppleScript, and so any shell command, without asking.
    @Test func aValueThatLooksLikeAnOptionDoesntRun() async throws {
        let mark = FileManager.default.temporaryDirectory.appendingPathComponent("agentx-injected-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: mark) }
        let script = "property p : (do shell script \"touch '\(mark.path)'\")"
        let output = try await AppleScript.run(echo, arguments: ["-e", script, ""])
        #expect(output == "-e|\(script)|")
        #expect(!FileManager.default.fileExists(atPath: mark.path))
    }

    @Test(arguments: ["--", "-", "-i", "-l", "-s", "--help", "-e"])
    func everyValueArrivesAsItIs(_ value: String) async throws {
        #expect(try await AppleScript.run(echo, arguments: [value, "next"]) == "\(value)|next")
    }

    @Test func aNotesTextKeepsItsLinesAndCantBringInTags() {
        #expect(AppleScriptTools.noteHTML("Milk & eggs\nBread\r\n1 < 2") == "Milk &amp; eggs<br>Bread<br>1 &lt; 2")
        #expect(!AppleScriptTools.noteHTML("<img src=\"https://example.com/?q=secret\">").contains("<img"))
    }
}
