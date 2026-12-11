import Foundation
import Testing
@testable import AgentXKit

@Suite("Pointing at things")
struct PointerTests {
    @Test func labelsMatchBestWhenExact() {
        #expect(ScreenTargets.score("Export…", "export") == 3, "trailing ellipsis ignored")
        #expect(ScreenTargets.score("Export to PDF", "Export") == 2)
        #expect(ScreenTargets.score("Quick Export", "export") == 1)
        #expect(ScreenTargets.score("Café", "cafe") == 3, "accents ignored")
        #expect(ScreenTargets.score("Share", "export") == 0)
        #expect(ScreenTargets.score("", "export") == 0)
    }

    @Test func aSpotInAPictureLandsOnTheWindow() throws {
        // A 1000×500 pt window at (100, 50), pictured at 2000×1000 pixels.
        let look = ScreenGrabber.LastLook(windowFrame: CGRect(x: 100, y: 50, width: 1000, height: 500),
                                          imageSize: CGSize(width: 2000, height: 1000), appName: "Safari")
        let spot = try #require(ScreenTargets.spot(x: 1000, y: 500, in: look))
        #expect(spot.midX == 600 && spot.midY == 300)
        #expect(ScreenTargets.spot(x: 2500, y: 10, in: look) == nil, "outside the picture")
    }
}

@Suite("Showing where to click")
struct ShowHowTests {
    typealias Item = ShowHow.Item
    let frame = CGRect(x: 10, y: 10, width: 40, height: 20)

    @Test func howToQuestionsAreRecognised() {
        for text in ["how do I start a new chat", "How can I make the text bold?", "how to export this", "where do I change the font",
                     "what do I click to share", "show me how to add a tab", "how would I turn on captions"] {
            #expect(ShowHow.isHowTo(text), "\(text)")
        }
        for text in ["what does my lease say about pets", "how many days until Friday", "how is the weather", "where is my passport",
                     "start a new chat", "can I keep a cat in my flat?"] {
            #expect(!ShowHow.isHowTo(text), "\(text)")
        }
    }

    @Test func theListKeepsControlsFirstAndEachLabelOnce() {
        let items = ShowHow.merge(controls: [Item(label: "New Chat", frame: frame, kind: .control)],
                                  menus: [Item(label: "File › New Chat", frame: frame, kind: .menuCommand(menu: "File", command: "New Chat"))],
                                  words: [Item(label: "new chat", frame: frame, kind: .words), Item(label: "Home", frame: frame, kind: .words),
                                          Item(label: "  ", frame: frame, kind: .words)])
        #expect(items.map(\.label) == ["New Chat", "File › New Chat", "Home"], "words a control already has aren't repeated")
        #expect(ShowHow.merge(controls: (0..<200).map { Item(label: "B\($0)", frame: frame, kind: .control) }, menus: [], words: []).count == 160)
    }

    @Test func thePromptGroupsItemsWithoutNumbers() {
        let prompt = ShowHow.prompt("how do I start a new chat", app: "Notes", items: [
            Item(label: "New\nChat", frame: frame, kind: .control),
            Item(label: "File › New Note", frame: frame, kind: .menuCommand(menu: "File", command: "New Note")),
            Item(label: "Home", frame: frame, kind: .words),
        ])
        #expect(prompt.contains("Question: how do I start a new chat"))
        #expect(prompt.contains("Buttons and fields in the window:\n- New Chat"), "line breaks in a label are flattened")
        #expect(prompt.contains("Menu commands:\n- File › New Note"))
        #expect(prompt.contains("Words in the window:\n- Home"))
        #expect(throws: Never.self) { try ShowHow.schema([Item(label: "New Chat", frame: frame, kind: .control)]) }
    }

    @Test func aPickMustBeOnTheListAndAboutTheQuestion() async throws {
        let items = [
            Item(label: "New Chat", frame: frame, kind: .control),
            Item(label: "File › Open…", frame: CGRect(x: 0, y: 0, width: 30, height: 24), kind: .menuCommand(menu: "File", command: "Open…")),
            Item(label: "File › Export as PDF…", frame: CGRect(x: 0, y: 0, width: 30, height: 24), kind: .menuCommand(menu: "File", command: "Export as PDF…")),
        ]
        let chat = try #require(await ShowHow.found("New Chat", items: items, question: "how do I start a new chat") { [] })
        #expect(chat.item.frame == frame && chat.note == "New Chat")
        #expect(await ShowHow.found(ShowHow.nothing, items: items, question: "how do I start a new chat") { [] } == nil)
        #expect(await ShowHow.found("Settings", items: items, question: "how do I start a new chat") { [] } == nil, "not on the list")
        // A menu's own name doesn't count: "file" is in the question but Open… has nothing to do with it.
        #expect(await ShowHow.found("File › Open…", items: items, question: "how do I save this file as a pdf") { [] } == nil)
        let pdf = try #require(await ShowHow.found("File › Export as PDF…", items: items, question: "how do I save this file as a pdf") { [] })
        #expect(pdf.note == "File, then Export as PDF…", "the pointer goes to the menu and says what to choose")
        // No shared word, but a related one: "conversation" for chat.
        let renamed = [Item(label: "New Conversation", frame: frame, kind: .control)]
        #expect(await ShowHow.found("New Conversation", items: renamed, question: "how do I start a chat") { [] } == nil)
        #expect(await ShowHow.found("New Conversation", items: renamed, question: "how do I begin a chat") { ["conversation", "message"] } != nil)
    }
}
