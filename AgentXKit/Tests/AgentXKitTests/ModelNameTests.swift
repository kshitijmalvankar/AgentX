import Testing
@testable import AgentXKit

@Suite struct ModelNameTests {
    /// The list as Claude Code gave it on 2026-12-20.
    private let models = [("default", "Default (recommended)"), ("opus", "Opus 5.5"), ("sonnet", "Sonnet 5.5"), ("haiku", "Haiku 5.5"),
                          ("claude-haiku-4-5-20251001", "Haiku 4.5"), ("claude-opus-5", "Opus 5"), ("claude-opus-4-8", "Opus 4.8")]
        .map { ModelInfo(value: $0.0, displayName: $0.1) }

    @Test(arguments: [
        ("claude-opus-5-5", "Opus 5.5"), ("claude-opus-5-5-20260901", "Opus 5.5"), ("claude-opus-5-5[1m]", "Opus 5.5"), ("opus", "Opus 5.5"),
        ("claude-opus-5", "Opus 5"), ("claude-opus-5-20260401", "Opus 5"), ("claude-haiku-4-5", "Haiku 4.5"), ("claude-haiku-4-5-20251001", "Haiku 4.5"),
        ("default", "Default (recommended)"),
    ])
    func theModelThatAnsweredIsNamed(id: String, name: String) {
        #expect(models.model(id)?.displayName == name)
    }

    @Test func anUnknownModelKeepsItsId() {
        #expect(models.model("claude-opus-5-6") == nil && models.model("claude") == nil)
    }
}
