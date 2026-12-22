import AppKit
import ImageIO
import UniformTypeIdentifiers

/// A file, folder or picture you add to a message.
struct Attachment: Identifiable, Equatable, Sendable {
    let id = UUID()
    var name: String
    /// Where it is on this Mac; nil for a pasted picture.
    var path: String?
    /// The picture as it's sent; nil for other files, which Claude Code reads from `path`.
    var picture: Picture?
    var isFolder = false

    struct Picture: Equatable, Sendable {
        var mediaType: String
        var data: Data
        /// Small, for the message box.
        var preview: Data
    }

    /// Claude takes this many pictures with a message.
    static let maxPictures = 4

    // MARK: The message

    /// Files as Claude Code's own mentions (it reads them right away), and where the pictures come from, on a last line.
    static func prompt(_ text: String, with attachments: [Attachment]) -> String {
        guard !attachments.isEmpty else { return text }
        let items = attachments.map { a in
            switch (a.picture, a.path) {
            case (nil, let path): "@\"\(path ?? a.name)\""
            case (_, let path?): "picture \"\(path)\""
            case (_, nil): "picture"
            }
        }
        return (text.isEmpty ? "" : text + "\n\n") + "Attached: " + items.joined(separator: " ")
    }

    /// A sent message split into what you wrote and what you attached ("Attached notes.txt", "Attached a picture").
    static func split(_ prompt: String) -> (text: String, notes: [String]) {
        guard let match = prompt.firstMatch(of: line) else { return (prompt, []) }
        let notes = match.output.1.matches(of: item).map { m in
            switch (m.output.1, m.output.2) {
            case (let path?, _): "Attached \((String(path) as NSString).lastPathComponent)"
            case (_, let path?): "Attached picture \((String(path) as NSString).lastPathComponent)"
            default: "Attached picture"
            }
        }
        return (String(prompt[..<match.range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines), notes)
    }

    // Same as attachments.ts.
    nonisolated(unsafe) private static let line = #/(?:^|\n)Attached:((?: (?:@"[^"\n]+"|picture(?: "[^"\n]+")?))+)\s*$/#
    nonisolated(unsafe) private static let item = #/@"([^"\n]+)"|picture(?: "([^"\n]+)")?/#

    // MARK: Adding

    /// What's at these places. Pictures are made small enough to send.
    static func load(_ urls: [URL]) async -> [Attachment] {
        await Task.detached(priority: .userInitiated) { urls.compactMap(load) }.value
    }

    private static func load(_ url: URL) -> Attachment? {
        let path = url.standardizedFileURL.path
        var isFolder: ObjCBool = false
        // A quote or a line break in the name would end the mention early.
        guard url.isFileURL, !path.contains(where: { $0 == "\"" || $0.isNewline }), FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) else { return nil }
        var attachment = Attachment(name: url.lastPathComponent, path: path, isFolder: isFolder.boolValue)
        if !isFolder.boolValue, UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true, let data = try? Data(contentsOf: url) {
            attachment.picture = picture(data)
        }
        return attachment
    }

    /// A copied picture, or nil when there's none, or text to paste instead (Word copies both).
    @MainActor static func pasted(_ board: NSPasteboard) -> Data? {
        guard board.string(forType: .string) == nil else { return nil }
        return [NSPasteboard.PasteboardType.png, .init("public.jpeg"), .tiff].lazy.compactMap { board.data(forType: $0) }.first
    }

    @MainActor static func files(on board: NSPasteboard) -> [URL] {
        board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    static func load(picture data: Data) async -> Attachment? {
        await Task.detached(priority: .userInitiated) { picture(data).map { Attachment(name: "Picture", picture: $0) } }.value
    }

    private static let sendable = ["public.png": "image/png", "public.jpeg": "image/jpeg", "com.compuserve.gif": "image/gif", "org.webmproject.webp": "image/webp"]
    private static let longestEdge = 2_000
    private static let largest = 3_500_000

    /// As it is when it's small enough and a kind Claude takes, otherwise made smaller.
    static func picture(_ data: Data) -> Picture? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let small = scaled(source, to: 120),
              let preview = encoded(small, as: .png),
              let size = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = size[kCGImagePropertyPixelWidth] as? Int, let height = size[kCGImagePropertyPixelHeight] as? Int else { return nil }
        if let type = CGImageSourceGetType(source) as String?, let media = sendable[type], max(width, height) <= longestEdge, data.count <= largest {
            return Picture(mediaType: media, data: data, preview: preview)
        }
        guard let image = scaled(source, to: longestEdge) else { return nil }
        let opaque = [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        if !opaque, let png = encoded(image, as: .png), png.count <= largest { return Picture(mediaType: "image/png", data: png, preview: preview) }
        guard let jpeg = encoded(image, as: .jpeg), jpeg.count <= largest else { return nil }
        return Picture(mediaType: "image/jpeg", data: jpeg, preview: preview)
    }

    private static func scaled(_ source: CGImageSource, to edge: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: edge,
        ] as CFDictionary)
    }

    private static func encoded(_ image: CGImage, as type: UTType) -> Data? {
        let data = NSMutableData()
        guard let out = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(out) ? data as Data : nil
    }
}

extension [Attachment] {
    /// The pictures, as agent-core takes them.
    var images: [JSONValue] {
        compactMap(\.picture).map { ["mediaType": .string($0.mediaType), "data": .string($0.data.base64EncodedString())] }
    }

    var paths: [String] { compactMap(\.path) }

    /// Adds what isn't there yet. Returns what to tell you when something was left out.
    mutating func add(_ more: [Attachment], asked: Int) -> String? {
        var tooMany = false
        for a in more where a.path == nil || !contains(where: { $0.path == a.path }) {
            if a.picture != nil, count(where: { $0.picture != nil }) >= Attachment.maxPictures { tooMany = true } else { append(a) }
        }
        if tooMany { return "A message can have \(Attachment.maxPictures) pictures." }
        return more.count < asked ? "Some of these couldn't be attached." : nil
    }
}
