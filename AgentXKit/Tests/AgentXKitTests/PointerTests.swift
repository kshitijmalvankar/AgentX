import AppKit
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
                                  menus: [Item(label: "File › New Chat", frame: frame, kind: .menuCommand(path: ["File", "New Chat"]))],
                                  words: [Item(label: "new chat", frame: frame, kind: .words), Item(label: "Home", frame: frame, kind: .words),
                                          Item(label: "  ", frame: frame, kind: .words)])
        #expect(items.map(\.label) == ["New Chat", "File › New Chat", "Home"], "words a control already has aren't repeated")
        #expect(ShowHow.merge(controls: (0..<200).map { Item(label: "B\($0)", frame: frame, kind: .control) }, menus: [], words: []).count == 170)
    }

    @Test func thePromptGroupsItemsWithoutNumbers() {
        let prompt = ShowHow.prompt("how do I start a new chat", app: "Notes", items: [
            Item(label: "New\nChat", frame: frame, kind: .control),
            Item(label: "File › New Note", frame: frame, kind: .menuCommand(path: ["File", "New Note"])),
            Item(label: "Home", frame: frame, kind: .words),
        ])
        #expect(prompt.contains("Goal: how do I start a new chat\nApp: Notes\nDone so far: nothing yet"))
        #expect(prompt.contains("Buttons and fields in the window:\n- New Chat"), "line breaks in a label are flattened")
        #expect(prompt.contains("Menu commands:\n- File › New Note"))
        #expect(prompt.contains("Words in the window:\n- Home"))
        #expect(throws: Never.self) { try ShowHow.schema([Item(label: "New Chat", frame: frame, kind: .control)]) }
    }

    @Test func aPickMustBeOnTheListAndAboutTheQuestion() async throws {
        let items = [
            Item(label: "New Chat", frame: frame, kind: .control),
            Item(label: "File › Open…", frame: CGRect(x: 0, y: 0, width: 30, height: 24), kind: .menuCommand(path: ["File", "Open…"])),
            Item(label: "File › Export as PDF…", frame: CGRect(x: 0, y: 0, width: 30, height: 24), kind: .menuCommand(path: ["File", "Export as PDF…"])),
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

    @Test func laterStepsKnowWhatWasDoneAndWhatJustAppeared() async throws {
        let items = [
            Item(label: "Format › Font › Show Fonts", frame: frame, kind: .menuCommand(path: ["Format", "Font", "Show Fonts"])),
            Item(label: "Save", frame: frame, kind: .control),
            Item(label: "Cancel", frame: frame, kind: .control),
        ]
        let prompt = ShowHow.prompt("export this as a pdf", app: "TextEdit", done: ["File › Export as PDF…"], items: items, appeared: ["Save", "Cancel"])
        #expect(prompt.contains("Done so far: File › Export as PDF…"))
        #expect(prompt.contains("Just appeared:\n- Save\n- Cancel\n\nMenu commands:\n- Format › Font › Show Fonts"), "what a click opened comes first")
        // Save shares no word with the goal, but the dialog the last click opened is where the next step is.
        let save = await ShowHow.step("Save", items: items, goal: "export this as a pdf", appeared: ["Save", "Cancel"], canFinish: true) { [] }
        #expect(save == .item(ShowHow.Found(item: items[1], note: "Save")))
        #expect(await ShowHow.step("Save", items: items, goal: "export this as a pdf", appeared: [], canFinish: true) { [] } == .nothing)
        #expect(await ShowHow.step(ShowHow.finished, items: items, goal: "export this as a pdf", canFinish: true) { [] } == .done)
        #expect(await ShowHow.step(ShowHow.finished, items: items, goal: "export this as a pdf") { [] } == .nothing, "nothing's done before the first step")
        #expect(ShowHow.note(for: items[0]) == "Format, then Font, then Show Fonts")
        #expect(items[0].words == "Font Show Fonts" && items[0].leaf == "Show Fonts")
        #expect(throws: Never.self) { try ShowHow.schema(items, canFinish: true) }
    }

    @Test func aFreeTextReplyIsMatchedToWhatsOnScreen() {
        let items = [ShowHow.Item(label: "Inbox (845) - Gmail", frame: .zero, kind: .control, role: "AXRadioButton"),
                     ShowHow.Item(label: "New tab", frame: .zero, kind: .control, role: "AXButton"),
                     ShowHow.Item(label: "File › New Tab", frame: .zero, kind: .menuCommand(path: ["File", "New Tab"]))]
        #expect(ShowHow.match("New tab", items: items, canFinish: false) == "New tab", "as listed")
        #expect(ShowHow.match("“new tab”.", items: items, canFinish: false) == "New tab", "quotes and case don't matter")
        #expect(ShowHow.match("Open File › New Tab", items: items, canFinish: false) == "File › New Tab", "the longest one it contains")
        #expect(ShowHow.match("Inbox", items: items, canFinish: false) == "Inbox (845) - Gmail", "the start of a long one")
        #expect(ShowHow.match("Done", items: items, canFinish: false) == ShowHow.nothing, "not done before a step")
        #expect(ShowHow.match("Done", items: items, canFinish: true) == ShowHow.finished)
        #expect(ShowHow.match("Go to YouTube", items: items, canFinish: false) == ShowHow.nothing)
    }

    @Test func tabsAreNamedByTheirPage() {
        #expect(ScreenTargets.tabTitle("The Big Bang Theory S7:E22 - Cinejoy - Inactive tab - 330 MB freed up") == "The Big Bang Theory S7:E22 - Cinejoy")
        #expect(ScreenTargets.tabTitle("(227) I PLAY ROCKY Movie Review - YouTube - Audio playing") == "(227) I PLAY ROCKY Movie Review - YouTube")
        #expect(ScreenTargets.tabTitle("Inbox (844) - Gmail") == "Inbox (844) - Gmail", "nothing to take off")
        #expect(ScreenTargets.isTab("AXRadioButton") && !ScreenTargets.isTab("AXButton"))
    }

    @Test func aSiteOpensInTheBrowserYouUse() {
        let chrome = URL(fileURLWithPath: "/Applications/Google Chrome.app"), safari = URL(fileURLWithPath: "/Applications/Safari.app")
        let youtube = URL(string: "https://www.youtube.com")!
        #expect(WebBrowsers.pick(youtube, last: chrome, browsers: [safari, chrome]) == chrome)
        #expect(WebBrowsers.pick(youtube, last: URL(fileURLWithPath: "/Applications/Microsoft Word.app"), browsers: [safari, chrome]) == nil,
                "not a browser: the default one")
        #expect(WebBrowsers.pick(URL(string: "mailto:a@b.c")!, last: chrome, browsers: [chrome]) == nil, "only web pages")
    }

    @Test func riskyStepsAreLeftToYou() {
        func item(_ label: String, _ kind: Item.Kind = .control, role: String? = nil) -> Item { Item(label: label, frame: frame, kind: kind, role: role) }
        for label in ["Send", "Delete", "Move to Bin", "Don’t Save", "Buy Now", "Place Order", "Sign In", "Allow", "Submit", "Pay £12.00",
                      "Empty Trash…", "Quit TextEdit"] {
            #expect(ScreenActions.isRisky(item(label)), "\(label)")
        }
        for label in ["Save", "Export as PDF…", "New Chat", "Bold", "Show Fonts", "Close", "Sender details", "Payments history page"] {
            #expect(!ScreenActions.isRisky(item(label)), "\(label)")
        }
        // A menu command's own words count, not its menu's ("Edit › Delete" yes, "Share › AirDrop"… by its command).
        #expect(ScreenActions.isRisky(item("Edit › Delete", .menuCommand(path: ["Edit", "Delete"]))))
        #expect(!ScreenActions.isRisky(item("Delete Menu › Undo", .menuCommand(path: ["Delete Menu", "Undo"]))))
        #expect(ScreenActions.isRisky(item("Password", role: "AXSecureTextField")), "never a password field")
        #expect(!ScreenActions.mayAct(in: NSRunningApplication.current), "never in AgentX's own windows (approvals)")
        #expect(ScreenActions.neverActIn.contains("com.apple.systempreferences") && ScreenActions.neverActIn.contains("com.apple.SecurityAgent"))
    }

    @MainActor @Test func theGuideSaysWhatToDo() {
        let menu = ShowHow.Found(item: Item(label: "File › Export as PDF…", frame: frame, kind: .menuCommand(path: ["File", "Export as PDF…"])), note: "")
        let button = ShowHow.Found(item: Item(label: "New Chat", frame: frame, kind: .control), note: "")
        #expect(Guide.describe(menu, doing: false) == "Click File, then Export as PDF…")
        #expect(Guide.describe(menu, doing: true) == "Choosing File › Export as PDF…", "no doubled ellipsis")
        #expect(Guide.describe(button, doing: false) == "Click “New Chat”")
        #expect(Guide.describe(button, doing: true) == "Clicking “New Chat”…")
    }
}
