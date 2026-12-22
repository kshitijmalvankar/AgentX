import AppKit
import Observation
import UniformTypeIdentifiers

/// Files you put down on the island for a while, on their way somewhere else.
/// It only remembers where they are: they stay in their folder until you drop them somewhere.
@MainActor
@Observable
final class Shelf {
    struct Item: Identifiable, Equatable {
        let id: UUID
        var url: URL
        var isFolder: Bool
        /// Finds it again when it's moved or renamed.
        fileprivate(set) var bookmark: Data?
        /// It was there when we last looked.
        var isThere = true

        var name: String { url.lastPathComponent }
    }

    private(set) var items: [Item] = []
    /// Why something couldn't be put on it.
    var problem: String?

    static let most = 40

    @ObservationIgnored private let defaults: UserDefaults
    /// Pictures and attachments that weren't files yet are written here.
    @ObservationIgnored let folder: URL
    @ObservationIgnored private var isLoaded = false

    private static let key = "islandShelf"
    private struct Saved: Codable { var id: UUID; var path: String; var bookmark: Data? }

    init(defaults: UserDefaults = .standard, folder: URL = AppChannel.current.dataFile("Shelf")) {
        self.defaults = defaults
        self.folder = folder
    }

    // MARK: Keeping

    /// Brings back what was on it, the first time it's needed.
    func load() {
        guard !isLoaded else { return }
        isLoaded = true
        let saved = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([Saved].self, from: $0) } ?? []
        items = saved.map { Item(id: $0.id, url: URL(fileURLWithPath: $0.path), isFolder: false, bookmark: $0.bookmark) }
        refresh()
        tidy()
    }

    /// Follows files that were moved or renamed, and notices the ones that are gone.
    func refresh() {
        let before = items
        for n in items.indices {
            var isStale = false
            if let bookmark = items[n].bookmark,
               let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &isStale) {
                items[n].url = url.standardizedFileURL
                if isStale { items[n].bookmark = try? url.bookmarkData() }
            }
            var isFolder: ObjCBool = false
            items[n].isThere = FileManager.default.fileExists(atPath: items[n].url.path, isDirectory: &isFolder)
            if items[n].isThere { items[n].isFolder = isFolder.boolValue }
        }
        if items != before { save() }
    }

    private func save() {
        let saved = items.map { Saved(id: $0.id, path: $0.url.path, bookmark: $0.bookmark) }
        if let data = try? JSONEncoder().encode(saved) { defaults.set(data, forKey: Self.key) }
    }

    /// Puts files on it. False when they were all there already.
    @discardableResult
    func add(_ urls: [URL]) -> Bool {
        load()
        problem = nil
        var added = false
        for url in urls.map(\.standardizedFileURL) where url.isFileURL && !items.contains(where: { $0.url.path == url.path }) {
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { continue }
            guard items.count < Self.most else { problem = "The shelf holds \(Self.most) files. Drag some out first."; break }
            items.append(Item(id: UUID(), url: url, isFolder: isFolder.boolValue, bookmark: try? url.bookmarkData()))
            added = true
        }
        if added { save() }
        return added
    }

    /// Takes them off the shelf. The files themselves stay where they are.
    func remove(_ ids: Set<UUID>) {
        items.removeAll { ids.contains($0.id) }
        problem = nil
        save()
    }

    // MARK: Taking what's dropped

    /// Files, and what can become one: a picture from a web page, an attachment from Mail.
    nonisolated static let types: [NSPasteboard.PasteboardType] =
        [.fileURL, .png, .tiff, .init("public.jpeg")] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }

    static func canTake(_ board: NSPasteboard) -> Bool { board.availableType(from: types) != nil }

    /// What a drop holds. Read right when it lands, because the pasteboard is only yours then.
    struct Dropped {
        var files: [URL] = []
        var promises: [NSFilePromiseReceiver] = []
        var picture: (data: Data, ending: String)?
        var isEmpty: Bool { files.isEmpty && promises.isEmpty && picture == nil }
    }

    static func read(_ board: NSPasteboard) -> Dropped {
        let files = Attachment.files(on: board)
        if !files.isEmpty { return Dropped(files: files) }
        return Dropped(promises: board.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver] ?? [], picture: picture(on: board))
    }

    /// The same as files that stay. Empty, with `problem` set, when that didn't work.
    func files(of dropped: Dropped) async -> [URL] {
        problem = nil
        let isPassing = dropped.files.contains(where: Self.isTemporary)
        if !dropped.files.isEmpty, !isPassing { return dropped.files }
        guard let place = try? ownFolder() else { problem = "AgentX couldn't make its Shelf folder."; return [] }
        if isPassing {
            // A screenshot's little preview, for example: its file is gone as soon as you let go.
            return dropped.files.compactMap { file in
                guard Self.isTemporary(file) else { return file }
                let copy = place.appending(path: file.lastPathComponent)
                return (try? FileManager.default.copyItem(at: file, to: copy)) == nil ? nil : copy
            }
        }
        if !dropped.promises.isEmpty {
            let kept = await Self.receive(dropped.promises, at: place)
            if !kept.isEmpty { return kept }
        }
        if let (data, ending) = dropped.picture {
            let url = place.appending(path: "Picture \(Self.stamp.string(from: .now)).\(ending)")
            if (try? data.write(to: url)) != nil { return [url] }
        }
        problem = "That couldn't be kept as a file."
        return []
    }

    static func isTemporary(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return path.hasPrefix("/var/folders/") || path.hasPrefix("/private/var/folders/")
    }

    private static let stamp: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return format
    }()

    private static func picture(on board: NSPasteboard) -> (data: Data, ending: String)? {
        if let png = board.data(forType: .png) { return (png, "png") }
        if let jpeg = board.data(forType: .init("public.jpeg")) { return (jpeg, "jpg") }
        guard let tiff = board.data(forType: .tiff), let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return nil }
        return (png, "png")
    }

    /// A folder of its own for each drop, so nothing with the same name gets in the way.
    private func ownFolder() throws -> URL {
        try SecureFile.prepareDirectory(folder)
        let place = folder.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try SecureFile.prepareDirectory(place)
        return place
    }

    /// The app you dragged from writes them.
    private static func receive(_ promises: [NSFilePromiseReceiver], at place: URL) async -> [URL] {
        let expected = promises.reduce(0) { $0 + max(1, $1.fileTypes.count) }
        let (answers, continuation) = AsyncStream.makeStream(of: URL?.self)
        let queue = OperationQueue()
        for promise in promises {
            promise.receivePromisedFiles(atDestination: place, options: [:], operationQueue: queue, reader: answer(to: continuation))
        }
        // An app that never answers doesn't keep the shelf waiting.
        let limit = Task {
            try? await Task.sleep(for: .seconds(60))
            continuation.finish()
        }
        defer { limit.cancel() }
        var kept: [URL] = [], count = 0
        for await url in answers {
            if let url { kept.append(url) }
            count += 1
            if count == expected { break }
        }
        return kept
    }

    /// Called on another thread, so it's made outside the main actor (Swift stops the app otherwise).
    private nonisolated static func answer(to continuation: AsyncStream<URL?>.Continuation) -> @Sendable (URL, (any Error)?) -> Void {
        { url, error in continuation.yield(error == nil ? url : nil) }
    }

    /// What AgentX wrote for the shelf and isn't on it anymore goes to the Trash, a day later:
    /// the app you dropped it on may still be reading it.
    private func tidy() {
        let keep = Set(items.map(\.url.path)), folder = folder
        Task.detached(priority: .background) {
            let places = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for place in places where UUID(uuidString: place.lastPathComponent) != nil {
                let modified = (try? place.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .now
                let path = place.standardizedFileURL.path + "/"
                guard modified.timeIntervalSinceNow < -86_400, !keep.contains(where: { $0.hasPrefix(path) }) else { continue }
                try? FileManager.default.trashItem(at: place, resultingItemURL: nil)
            }
        }
    }
}
