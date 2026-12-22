import AppKit
import Foundation
import Testing
@testable import AgentXKit

@MainActor
@Suite("Island: the file shelf")
struct IslandShelfTests {
    /// Somewhere that isn't a temporary folder in macOS's sense, because those files are copied.
    private final class Place {
        let folder = URL(fileURLWithPath: "/private/tmp/agentx-shelf-\(UUID().uuidString)", isDirectory: true)
        let scratch = ScratchDefaults("agentx-shelf")
        init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        func file(_ name: String, _ text: String = "x") throws -> URL {
            let url = folder.appending(path: name)
            try Data(text.utf8).write(to: url)
            return url.standardizedFileURL
        }
        @MainActor func shelf() -> Shelf { Shelf(defaults: scratch.defaults, folder: folder.appending(path: "Shelf", directoryHint: .isDirectory)) }
        deinit {
            scratch.remove()
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private func board(_ write: (NSPasteboard) -> Void) -> NSPasteboard {
        let board = NSPasteboard(name: .init("agentx-test-\(UUID().uuidString)"))
        board.clearContents()
        write(board)
        return board
    }

    @Test func keepsEachFileOnceAndLeavesItWhereItIs() throws {
        let place = try Place(), shelf = place.shelf(), a = try place.file("a.txt"), b = try place.file("b.txt")
        #expect(shelf.add([a, b]))
        #expect(!shelf.add([a]))
        #expect(shelf.items.map(\.name) == ["a.txt", "b.txt"])
        #expect(!shelf.add([place.folder.appending(path: "missing.txt")]))
        shelf.remove([shelf.items[0].id])
        #expect(shelf.items.map(\.name) == ["b.txt"])
        #expect(FileManager.default.fileExists(atPath: a.path), "off the shelf isn't deleted")
    }

    @Test("It's all still there the next time, also a file that was renamed; one that's gone is marked, not dropped")
    func followsFiles() throws {
        let place = try Place(), a = try place.file("a.txt"), b = try place.file("b.txt")
        try FileManager.default.createDirectory(at: place.folder.appending(path: "Folder"), withIntermediateDirectories: true)
        place.shelf().add([a, b, place.folder.appending(path: "Folder")])
        try FileManager.default.moveItem(at: a, to: place.folder.appending(path: "renamed.txt"))
        try FileManager.default.removeItem(at: b)
        let shelf = place.shelf()
        shelf.load()
        #expect(shelf.items.map(\.name) == ["renamed.txt", "b.txt", "Folder"])
        #expect(shelf.items.map(\.isThere) == [true, false, true])
        #expect(shelf.items.map(\.isFolder) == [false, false, true])
    }

    @Test func hasRoomForSoMany() throws {
        let place = try Place(), shelf = place.shelf()
        shelf.add(try (0...Shelf.most).map { try place.file("\($0).txt") })
        #expect(shelf.items.count == Shelf.most && shelf.problem != nil)
    }

    @Test func takesFilesAndPictures() async throws {
        let place = try Place(), shelf = place.shelf(), a = try place.file("a.txt")
        let files = board { $0.writeObjects([a as NSURL]) }
        #expect(Shelf.canTake(files))
        #expect(await shelf.files(of: Shelf.read(files)) == [a])

        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        let tiff = try #require(image?.tiffRepresentation)
        let picture = board { $0.setData(tiff, forType: .tiff) }
        let kept = try #require(await shelf.files(of: Shelf.read(picture)).first)
        #expect(kept.pathExtension == "png" && kept.path.hasPrefix(shelf.folder.path) && NSImage(contentsOf: kept) != nil)

        let text = board { $0.setString("hello", forType: .string) }
        #expect(!Shelf.canTake(text) && Shelf.read(text).isEmpty)
    }

    @Test("A screenshot's preview is only a passing file: the shelf keeps a copy")
    func copiesPassingFiles() async throws {
        let place = try Place(), shelf = place.shelf()
        let passing = FileManager.default.temporaryDirectory.appending(path: "Screenshot \(UUID().uuidString).png")
        try Data("picture".utf8).write(to: passing)
        #expect(Shelf.isTemporary(passing) && !Shelf.isTemporary(place.folder))
        let kept = try #require(await shelf.files(of: .init(files: [passing])).first)
        try FileManager.default.removeItem(at: passing)
        #expect(kept.lastPathComponent == passing.lastPathComponent)
        #expect(try Data(contentsOf: kept) == Data("picture".utf8))
    }
}
