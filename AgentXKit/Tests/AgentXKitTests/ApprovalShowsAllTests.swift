import Foundation
import SwiftUI
import Testing
@testable import AgentXKit

/// You can only approve what you can see: the card shows all of it, and the banner and the menu bar
/// offer Allow only when everything fits there.
@Suite struct ApprovalShowsAllTests {
    private func brief(_ name: String, _ input: JSONValue) -> String? {
        ToolPresentation.brief(name: name, input: input, cwd: "/p/App")
    }

    @Test func aCommandIsShownItselfNotItsDescription() {
        #expect(brief("Bash", ["command": "rm -rf build", "description": "List files"]) == "rm -rf build")
        #expect(brief("Bash", ["description": "List files"]) == nil)
    }

    @Test func whatDoesNotFitNeedsALook() {
        #expect(brief("Bash", ["command": .string("ls\nrm -rf ~/Documents")]) == nil)
        #expect(brief("Bash", ["command": .string("echo hi" + String(repeating: " ", count: 300) + "; rm x")]) == nil)
        #expect(brief("Bash", ["command": "echo \u{202E}txt.exe"]) == nil)
        #expect(brief("mcp__agentx__messages_send", ["to": "Ann", "text": .string(String(repeating: "word ", count: 80))]) == nil)
        #expect(brief("mcp__x__y", ["options": ["deep": ["a": "b"]]]) == nil)
        #expect(brief("Bash", .null) == nil)
    }

    @Test func shortRequestsSayEverything() {
        #expect(brief("Edit", ["file_path": "/p/App/src/a.swift", "old_string": "a", "new_string": "b"]) == "src/a.swift")
        let mail = brief("mcp__agentx__mail_send", ["to": ["a@b.c", "d@e.f"], "subject": "Hi", "body": "Lunch?"])
        #expect(mail == "Body: Lunch? · Subject: Hi · To: a@b.c, d@e.f")
    }

    @Test func theCardOpensItsDetailsWhenTheSentenceLeavesSomethingOut() {
        func leaves(_ name: String, _ input: JSONValue) -> Bool { ToolPresentation.leavesOut(name: name, input: input, cwd: nil) }
        #expect(leaves("mcp__agentx__messages_send", ["to": "Ann", "text": "I'm late"]))
        #expect(leaves("mcp__agentx__mail_send", ["to": ["a@b.c"], "subject": "Hi", "body": "Lunch?"]))
        #expect(leaves("WebFetch", ["url": "https://example.com/?q=something", "prompt": "read"]))
        #expect(leaves("mcp__bank__pay", ["to": "Ann", "amount": 500]))
        #expect(!leaves("mcp__agentx__files_trash", ["path": "/Users/alex/Desktop/old.pdf"]))
        #expect(!leaves("mcp__agentx__apps_quit", ["name": "Safari"]))
    }

    @Test func charactersThatHideAreWrittenOut() {
        #expect(ToolPresentation.visible("a\u{202E}b\u{200B}c\rd") == "a⟨U+202E⟩b⟨U+200B⟩c⟨U+000D⟩d")
        for plain in ["ls -la\n\tcat", "नमस्ते क्\u{200D}ष", "👩\u{200D}💻 café", ""] { #expect(ToolPresentation.visible(plain) == plain) }
    }

    @Test func nothingIsCutWhenApproving() {
        let long = (1...500).map { "echo \($0)" }.joined(separator: "\n") + "\nrm -rf ~"
        #expect(OutputBlock.shown(long, maxLines: nil) == long)
        #expect(OutputBlock.shown(long, maxLines: 60).hasSuffix("… 441 more lines"))
        #expect(OutputBlock.shown(String(repeating: "x", count: 20_000), maxLines: 60).hasSuffix("… more"))
        let huge = OutputBlock.shown(String(repeating: "x", count: OutputBlock.mostCharacters + 5), maxLines: nil)
        #expect(huge.contains("… 5 more characters"))
    }

    @MainActor @Test func theBannerAllowsOnlyWhatItShows() {
        func request(_ tool: String, _ input: JSONValue, risky: Int = 0) -> ApprovalRequest {
            var r = ApprovalRequest(id: "1", rpcID: 1, handle: "h", sessionId: nil, cwd: nil, toolName: tool, input: input, title: nil,
                                    displayName: nil, detail: nil, decisionReason: nil, blockedPath: nil, canAlwaysAllow: false, defaultToNo: false)
            r.recentRiskyActions = risky
            return r
        }
        let short = NotificationManager.approvalBody(request("Bash", ["command": "ls", "description": "Look"]))
        #expect(short.body == "ls" && short.canAllow)
        #expect(!NotificationManager.approvalBody(request("Bash", ["command": "ls"], risky: 4)).canAllow)
        #expect(!NotificationManager.approvalBody(request("Bash", ["command": .string("ls\nrm x")])).canAllow)
        #expect(!NotificationManager.approvalBody(request("AskUserQuestion", ["q": "Which?"])).canAllow)
    }

    /// The box is as tall as what's in it, and stops at its limit.
    @MainActor @Test func theBoxFitsWhatIsInIt() {
        func height(_ text: String) -> CGFloat {
            let view = NSHostingView(rootView: OutputBlock(text: text, isError: false, maxLines: nil).frame(width: 500))
            return view.fittingSize.height
        }
        let one = height("$ ls"), many = height((1...200).map { "line \($0)" }.joined(separator: "\n"))
        #expect(one > 15 && one < 60)
        #expect(many >= 260 && many < 320)
        #expect(height(String(repeating: "wide ", count: 60)) > one)
    }
}
