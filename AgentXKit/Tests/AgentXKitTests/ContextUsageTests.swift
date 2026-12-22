import Foundation
import Testing
@testable import AgentXKit

@Suite("How full a chat is")
struct ContextUsageTests {
    private func json(_ text: String) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) }

    @Test func claudeCodesCountIsShownAndTheModelsSizeRemembered() throws {
        let scratch = ScratchDefaults()
        defer { scratch.remove() }
        let report = try json(#"{"handle":"h","model":"claude-opus-5-6[1m]","used":180000,"max":1000000,"compactsAt":967000,"parts":[{"id":"messages","tokens":170000},{"id":"tools","tokens":10000}]}"#)
        let context = try #require(ContextUsage(report: report, defaults: scratch.defaults))
        #expect(context.fraction == 0.18)
        #expect(context.compactsAt == 967_000)
        #expect(context.parts.map(\.name) == ["Messages", "Instructions and tools"])

        // A stored chat with the same model: the last answer says how much went in.
        let answer = try json(#"{"usage":{"input_tokens":2,"cache_read_input_tokens":240000,"cache_creation_input_tokens":9000,"output_tokens":998}}"#)
        let stored = try #require(ContextUsage(lastAnswer: answer, model: "claude-opus-5-6", defaults: scratch.defaults))
        #expect(stored.used == 250_000)
        #expect(stored.fraction == 0.25)
    }

    @Test func aModelThatHasNotRunHereShowsTheAmountWithoutAPercentage() throws {
        let scratch = ScratchDefaults()
        defer { scratch.remove() }
        let answer = try json(#"{"usage":{"input_tokens":1200,"output_tokens":300}}"#)
        let context = try #require(ContextUsage(lastAnswer: answer, model: "claude-new-1", defaults: scratch.defaults))
        #expect(context.fraction == nil)
        #expect(context.used == 1_500)
        // Nothing to go on: no made-up number.
        #expect(ContextUsage(lastAnswer: try json(#"{"content":[]}"#), model: "claude-new-1", defaults: scratch.defaults) == nil)
        #expect(ContextUsage(report: try json(#"{"used":5,"max":0}"#), defaults: scratch.defaults) == nil)
    }

    @Test func amountsAreShort() {
        #expect(ContextUsage.short(900) == "900")
        #expect(ContextUsage.short(143_200) == "143k")
        #expect(ContextUsage.short(999_600) == "1M")
        #expect(ContextUsage.short(1_000_000) == "1M")
        #expect(ContextUsage.short(1_250_000) == "1.2M")
    }
}

@Suite("A chat Claude summed up")
@MainActor
struct SummedUpChatTests {
    private func message(_ json: String) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)) }

    @Test func theSummaryIsANoteAndTheEarlierPartCanBeShown() throws {
        let c = Conversation(id: "s", sessionId: "s", cwd: "/p", title: "t")
        let summary = try message(#"{"type":"user","uuid":"s1","message":{"role":"user","content":"This session is being continued from a previous conversation that ran out of context. Summary: …"}}"#)
        let rest = [
            try message(#"{"type":"user","uuid":"c1","message":{"role":"user","content":"<command-name>/compact</command-name><command-args></command-args>"}}"#),
            try message(#"{"type":"user","uuid":"c2","message":{"role":"user","content":"<local-command-stdout>Compacted </local-command-stdout>"}}"#),
            try message(#"{"type":"user","uuid":"u9","message":{"role":"user","content":"go on"}}"#),
        ]
        c.loadHistory([summary] + rest)   // how opening a chat reads it
        #expect(c.items.map(\.kind) == [.notice(TranscriptBuilder.summedUp, isError: false), .user("go on")])
        #expect(c.startsWithSummary == "s1")
        #expect(c.loadedIDs == ["s1", "c1", "c2", "u9"])

        c.showEarlier([try message(#"{"type":"user","uuid":"u1","message":{"role":"user","content":"hello"}}"#)], more: false)
        #expect(c.earlier.map(\.kind) == [.user("hello")])
        #expect(c.startsWithSummary == nil)
        // The same chat read again keeps what you opened.
        c.replaceHistory([summary] + rest)
        #expect(c.earlier.count == 1)
        #expect(c.startsWithSummary == nil)
        c.appendHistory([try message(#"{"type":"user","uuid":"u10","message":{"role":"user","content":"more"}}"#)])
        #expect(c.loadedIDs.last == "u10")
        // Closed and opened again: the button is back.
        c.unload()
        #expect(c.earlier.isEmpty && c.startsWithSummary == nil)
        c.loadHistory([summary] + rest)
        #expect(c.startsWithSummary == "s1")
    }
}
