import Testing
@testable import AgentXKit

@Suite struct ChatCommandTests {
    private func command(_ name: String, _ description: String = "", builtin: Bool = false) -> ChatCommand {
        ChatCommand(name: name, description: description, argumentHint: "", builtin: builtin)
    }

    @Test(arguments: [("/", ""), ("/pdf", "pdf"), ("/anthropic-skills:docs", "anthropic-skills:docs")])
    func aSlashOpensTheList(text: String, query: String) {
        #expect(ChatCommand.query(in: text) == query)
    }

    @Test(arguments: ["", "hello", "/pdf make one", "/pdf ", "/Users/me/notes.txt", " /pdf", "and/or"])
    func ordinaryMessagesDont(text: String) {
        #expect(ChatCommand.query(in: text) == nil)
    }

    @Test func theBestFitIsFirst() {
        let all = [command("compact", "Free up context", builtin: true), command("import-pdf"), command("pdf", "Forms and files"),
                   command("tools:pdf-merge"), command("xlsx", "Spreadsheets"), command("context", builtin: true)]
        #expect(all.matching("pdf").map(\.name) == ["pdf", "tools:pdf-merge", "import-pdf"])
        #expect(all.matching("CO").map(\.name) == ["compact", "context"])
        #expect(all.matching("spread").map(\.name) == ["xlsx"], "found by what it does")
        #expect(all.matching("zzz").isEmpty)
        #expect(all.matching("").map(\.name) == ["import-pdf", "pdf", "tools:pdf-merge", "xlsx", "compact", "context"], "your skills first")
    }

    @Test func toolRowsReadAsWords() {
        func title(_ name: String) -> String { ToolPresentation.activity(name: name, input: [:], cwd: nil).title }
        #expect(title("mcp__claude_ai_Gmail__search_threads") == "Search threads")
        #expect(title("mcp__ccd_turn__update_plan") == "Updated the task list")
        #expect(title("mcp__odd") == "mcp__odd" && title("SomethingNew") == "SomethingNew")
        #expect(ToolPresentation.displayName("mcp__claude_ai_Gmail__search_threads").contains("Gmail"), "a permission card still names the server")
    }
}
