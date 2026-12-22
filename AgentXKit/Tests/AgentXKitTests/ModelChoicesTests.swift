import Testing
@testable import AgentXKit

@Suite struct ModelChoicesTests {
    private func model(_ value: String, _ resolved: String?, _ name: String) -> ModelInfo {
        ModelInfo(value: value, resolvedModel: resolved, displayName: name)
    }

    /// The start of the list as Claude Code 2.1.355 gave it on 2026-12-22.
    private var models: [ModelInfo] {
        [model("default", "claude-opus-5-6", "Default (recommended)"), model("opus", "claude-opus-5-6", "Opus 5.6"),
         model("sonnet", "claude-sonnet-5-6", "Sonnet 5.6"), model("fable", "claude-fable-5-2", "Fable 5.2"),
         model("haiku", "claude-haiku-4-5-20251001", "Haiku 5.5"), model("claude-opus-5-5", "claude-opus-5-5", "Opus 5.5"),
         model("claude-sonnet-5", "claude-sonnet-5", "Sonnet 5")]
    }

    @Test func theDefaultIsThereOnceUnderItsOwnName() {
        let choices = ModelChoices(models)
        #expect(choices.usual?.displayName == "Opus 5.6")
        #expect(choices.newest.map(choices.title) == ["Opus 5.6 (default)", "Sonnet 5.6", "Fable 5.2", "Haiku 5.5"])
        #expect(choices.older.map(choices.title) == ["Opus 5.5", "Sonnet 5"])
    }

    @Test func pickingTheDefaultIsNoChoice() throws {
        let choices = ModelChoices(models), opus = choices.newest[0], sonnet = choices.newest[1]
        #expect(choices.value(for: opus) == nil && choices.value(for: sonnet) == "sonnet")
        #expect(choices.isChosen(opus, nil) && choices.isChosen(opus, "opus"), "one checkmark, however it was chosen")
        #expect(choices.isChosen(opus, "claude-opus-5-6") && !choices.isChosen(choices.older[0], "claude-opus-5-6"), "as a running chat reports it")
        #expect(!choices.isChosen(sonnet, nil) && choices.isChosen(sonnet, "sonnet") && !choices.isChosen(opus, "sonnet"))
    }

    @Test func anOlderDefaultStaysInSight() {
        var list = models
        list[0].resolvedModel = "claude-opus-5-5[1m]"
        let choices = ModelChoices(list)
        #expect(choices.newest.map(choices.title).contains("Opus 5.5 (default)") && !choices.older.contains { $0.displayName == "Opus 5.5" })
    }

    @Test func withoutADefaultInTheListThereIsNone() {
        let gpt = ModelChoices([model("gpt-6-luna", nil, "GPT 6 Luna"), model("gpt-6-sol", nil, "GPT 6 Sol")])
        #expect(gpt.usual == nil && gpt.newest.count == 2 && gpt.older.isEmpty)
        #expect(ModelChoices([]).usual == nil)
    }
}
