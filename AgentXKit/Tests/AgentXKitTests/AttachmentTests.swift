import AppKit
import Foundation
import ImageIO
import SwiftUI
import Testing
@testable import AgentXKit

/// Swift Testing has one of its own.
private typealias Attachment = AgentXKit.Attachment

@Suite("Attachments")
struct AttachmentTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("agentx-attach-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func png(_ width: Int, _ height: Int, opaque: Bool = true) throws -> Data {
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: opaque ? 3 : 4,
                                                hasAlpha: !opaque, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try #require(rep.representation(using: .png, properties: [:]))
    }

    @Test func theMessageNamesWhatIsAttachedAndShowsItApart() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let notes = dir.appendingPathComponent("meeting notes.txt"), logo = dir.appendingPathComponent("logo.png")
        try Data("Thursday".utf8).write(to: notes)
        try png(40, 40).write(to: logo)
        var all = await Attachment.load([notes, logo, dir])
        all.append(try #require(await Attachment.load(picture: try png(10, 10))))
        #expect(all.map(\.isFolder) == [false, false, true, false])
        #expect(all.images.count == 2)
        #expect(all.paths.count == 3)

        let prompt = Attachment.prompt("What's this?", with: all)
        #expect(prompt.hasSuffix("Attached: @\"\(all[0].path!)\" picture \"\(all[1].path!)\" @\"\(all[2].path!)\" picture"))
        let shown = ScreenContext.notes(in: ScreenContext.displayText(prompt))
        #expect(shown.text == "What's this?")
        #expect(shown.notes == ["Attached meeting notes.txt", "Attached picture logo.png", "Attached \(dir.lastPathComponent)", "Attached picture"])
        // Titles and the Library get your words only.
        #expect(ScreenContext.split(prompt).typed == "What's this?")
        // Without words too.
        #expect(ScreenContext.notes(in: ScreenContext.displayText(Attachment.prompt("", with: [all[0]]))).notes == ["Attached meeting notes.txt"])
    }

    @Test func aMessageThatOnlyMentionsTheWordIsLeftAlone() {
        for text in ["Attached: see below", "Attached: @\"/a\"\nand thanks", "Is it attached: @\"/a\""] {
            #expect(Attachment.split(text).text == text)
            #expect(Attachment.split(text).notes.isEmpty)
        }
    }

    @Test func aStoredMessageShowsItsPicturesOnce() throws {
        let message = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
        {"type":"user","uuid":"u","message":{"role":"user","content":[{"type":"image","source":{}},{"type":"text","text":"Which font?\n\nAttached: picture \"/x/logo.png\""}]}}
        """#.utf8))
        var transcript = TranscriptBuilder()
        transcript.add(message)
        #expect(transcript.items.map(\.kind) == [.user("Which font?\n\n(Attached picture logo.png)")])
    }

    @Test func bigPicturesAreMadeSmaller() throws {
        let big = try #require(Attachment.picture(png(5_000, 1_000)))
        let source = try #require(CGImageSourceCreateWithData(big.data as CFData, nil))
        let size = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        #expect(size?[kCGImagePropertyPixelWidth] as? Int == 2_000)
        #expect(big.mediaType == "image/jpeg")
        // See-through ones stay see-through, small ones stay as they are.
        #expect(try Attachment.picture(png(3_000, 100, opaque: false))?.mediaType == "image/png")
        let small = try png(50, 50)
        #expect(Attachment.picture(small)?.data == small)
        #expect(Attachment.picture(Data("not a picture".utf8)) == nil)
    }

    @Test func atMostFourPicturesAndNothingTwice() throws {
        let picture = try #require(Attachment.picture(png(10, 10)))
        var all: [Attachment] = []
        #expect(all.add((1...3).map { Attachment(name: "\($0)", path: "/\($0).png", picture: picture) }, asked: 3) == nil)
        #expect(all.add([Attachment(name: "1", path: "/1.png", picture: picture), Attachment(name: "a", path: "/a.txt")], asked: 2) == nil)
        #expect(all.count == 4)
        #expect(all.add([Attachment(name: "p", picture: picture), Attachment(name: "q", picture: picture)], asked: 2)?.contains("4 pictures") == true)
        #expect(all.images.count == 4)
        #expect(all.add([], asked: 1) != nil)
    }

    @Test @MainActor func copiedTextIsPastedAsText() throws {
        let board = NSPasteboard(name: .init("agentx-test-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.declareTypes([.png, .string], owner: nil)
        board.setData(try png(5, 5), forType: .png)
        board.setString("words", forType: .string)
        #expect(Attachment.pasted(board) == nil)
        board.clearContents()
        board.setData(try png(5, 5), forType: .png)
        #expect(Attachment.pasted(board) != nil)
        #expect(Attachment.files(on: board).isEmpty)
        board.clearContents()
        board.writeObjects([URL(fileURLWithPath: "/tmp") as NSURL])
        #expect(Attachment.files(on: board).map(\.path) == ["/tmp"])
    }
}

@Suite("Naming a file with @")
struct ProjectFilesTests {
    @Test func theLastWordStartsASearch() {
        #expect(ProjectFiles.query(in: "@") == "")
        #expect(ProjectFiles.query(in: "look at @Conv") == "Conv")
        #expect(ProjectFiles.query(in: "@src/words.ts ") == nil)
        #expect(ProjectFiles.query(in: "mail kim@example") == nil)
        #expect(ProjectFiles.naming("src/words.ts", in: "look at @wor") == "look at @src/words.ts ")
        #expect(ProjectFiles.naming("My Docs/a b.txt", in: "@a") == "@\"My Docs/a b.txt\" ")
    }

    @Test func namesComeBeforeFoldersAndShortPathsFirst() {
        let files = ["README.md", "src/", "src/words.ts", "src/deep/words.test.ts", "words/other.ts", "Views/ConversationView.swift"]
        #expect(ProjectFiles.matching("words", in: files) == ["src/words.ts", "src/deep/words.test.ts", "words/other.ts"])
        #expect(ProjectFiles.matching("convw", in: files) == ["Views/ConversationView.swift"])
        #expect(ProjectFiles.matching("", in: files) == ["README.md", "src/"])
        #expect(ProjectFiles.matching("zzz", in: files).isEmpty)
    }

    @Test func gitDecidesWhatBelongsToTheProject() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agentx-files-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("src/déjà vu"), withIntermediateDirectories: true)
        for (name, text) in [("src/a.ts", "x"), ("src/déjà vu/b.ts", "x"), ("secret.log", "x"), (".gitignore", "*.log\n")] {
            try Data(text.utf8).write(to: dir.appendingPathComponent(name))
        }
        // Not a git project yet: hidden files stay out.
        #expect(await ProjectFiles.list(in: dir.path).map { $0.precomposedStringWithCanonicalMapping } == ["secret.log", "src/", "src/a.ts", "src/déjà vu/", "src/déjà vu/b.ts"])
        _ = try await ProcessRunner.run("/usr/bin/git", ["-C", dir.path, "init", "-q"])
        #expect(await ProjectFiles.list(in: dir.path).map { $0.precomposedStringWithCanonicalMapping } == [".gitignore", "src/", "src/a.ts", "src/déjà vu/", "src/déjà vu/b.ts"])
    }
}

@Suite("Dropping on a message box", .serialized)
@MainActor
struct DropTests {
    @Observable fileprivate final class Box { var attachments: [Attachment] = []; var problem: String?; var text = "" }

    private struct Field: View {
        @Bindable var box: Box
        var body: some View {
            VStack {
                AttachmentRow(attachments: $box.attachments, problem: box.problem)
                TextField("Message", text: $box.text)
            }
            .padding()
            .frame(width: 520, height: 140)
            .modifier(TakesAttachments(attachments: $box.attachments, problem: $box.problem, isFocused: true))
        }
    }

    @Test func aFileDroppedAnywhereOnTheBoxIsAttached() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agentx-drop-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("plan.txt")
        try Data("x".utf8).write(to: file)

        let box = Box(), host = NSHostingView(rootView: Field(box: box))
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 520, height: 140), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        // The drop area covers the whole box and lets clicks through to the field.
        let areas = Self.all(in: host).filter { $0.registeredDraggedTypes.contains(.fileURL) && $0 !== host }
        let area = try #require(areas.first { $0.frame.width >= 500 })
        #expect(area.hitTest(.init(x: 20, y: 20)) == nil)

        let board = NSPasteboard(name: .init("agentx-drop-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.writeObjects([file as NSURL])
        let drag = Drag(board)
        #expect(area.draggingEntered(drag) == .copy)
        #expect(area.performDragOperation(drag))
        for _ in 0..<100 where box.attachments.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(box.attachments.map(\.name) == ["plan.txt"])
        window.close()
    }

    private static func all(in view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }

    @MainActor private final class Drag: NSObject, @MainActor NSDraggingInfo {
        let draggingPasteboard: NSPasteboard
        @MainActor init(_ board: NSPasteboard) { draggingPasteboard = board; super.init() }
        var draggingDestinationWindow: NSWindow? { nil }
        var draggingSourceOperationMask: NSDragOperation { .copy }
        var draggingLocation: NSPoint { .zero }
        var draggedImageLocation: NSPoint { .zero }
        var draggedImage: NSImage? { nil }
        var draggingSource: Any? { nil }
        var draggingSequenceNumber: Int { 1 }
        var draggingFormation: NSDraggingFormation = .default
        var animatesToDestination = false
        var numberOfValidItemsForDrop = 1
        var springLoadingHighlight: NSSpringLoadingHighlight { .none }
        func slideDraggedImage(to screenPoint: NSPoint) {}
        func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
        func resetSpringLoading() {}
    }
}
