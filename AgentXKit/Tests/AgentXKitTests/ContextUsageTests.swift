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
