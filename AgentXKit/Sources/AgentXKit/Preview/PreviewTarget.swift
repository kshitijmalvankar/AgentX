import Foundation

/// What a session's preview can show: a site running on this Mac, or a file in the project.
enum PreviewTarget: Equatable, Sendable {
    case site(URL), file(URL)

    var url: URL {
        switch self {
        case .site(let url), .file(let url): url
        }
    }

    /// As you'd type it: an address, or a file's path in the project.
    func name(in folder: String) -> String {
        guard case .file(let url) = self else { return url.absoluteString }
        let path = LibraryFolders.canonical(url.path), root = LibraryFolders.canonical(folder) + "/"
        return path.hasPrefix(root) ? String(path.dropFirst(root.count)) : path
    }

    static let refusal = "The preview shows sites running on this Mac (localhost) and files in the project."

    /// "3000", "localhost:5173/about", "index.html", or a whole address.
    static func parse(_ text: String, folder: String) throws -> PreviewTarget {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ToolError("Type an address like localhost:3000, or a file like index.html.") }
        if let port = text.wholeMatch(of: #/:?(\d{2,5})/#) { return try site("http://localhost:\(port.1)") }
        if text.contains(#/^(?i:localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1\]|[a-z0-9.-]+\.localhost)(?::\d+)?(?:[\/?#]|$)/#) { return try site("http://\(text)") }
        if text.contains(#/^(?i:https?):/#) { return try site(text) }
        let path: String
        if text.lowercased().hasPrefix("file:") {
            guard let url = URL(string: text), ["", "localhost"].contains(url.host() ?? "") else { throw ToolError(refusal) }
            path = url.path(percentEncoded: false)
        } else {
            guard !text.contains(#/^[A-Za-z][A-Za-z0-9+.-]*:/#) else { throw ToolError(refusal) }
            path = (text as NSString).expandingTildeInPath
        }
        return try file(path.hasPrefix("/") ? path : folder + "/" + path, folder: folder)
    }

    private static func site(_ text: String) throws -> PreviewTarget {
        guard var parts = URLComponents(string: text), isLocal(parts.host) else { throw ToolError(refusal) }
        if parts.host == "0.0.0.0" { parts.host = "localhost" }   // how servers say "every address"
        guard let url = parts.url else { throw ToolError(refusal) }
        return .site(url)
    }

    private static func file(_ path: String, folder: String) throws -> PreviewTarget {
        var url = URL(fileURLWithPath: path).standardizedFileURL
        var isFolder: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue {
            url.append(path: "index.html")
        }
        guard isInside(url, folder: folder) else { throw ToolError(refusal) }
        if let reason = PathGuard.reason(for: url) { throw ToolError("AgentX blocks access to \(reason).") }
        guard FileManager.default.fileExists(atPath: url.path) else { throw ToolError("There's no \(url.lastPathComponent) there.") }
        guard PreviewFiles.types.contains(url.pathExtension.lowercased()) else { throw ToolError("The preview can't show this kind of file.") }
        return .file(url)
    }

    /// Only this Mac: these names never leave it.
    static func isLocal(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return ["localhost", "127.0.0.1", "0.0.0.0", "::1", "[::1]"].contains(host) || host.hasSuffix(".localhost")
    }

    /// Where links really point counts.
    static func isInside(_ url: URL, folder: String) -> Bool {
        let root = LibraryFolders.canonical(folder), path = LibraryFolders.canonical(url.standardizedFileURL.path)
        return path.hasPrefix(root == "/" ? "/" : root + "/")
    }

    /// The folder a page may load its own files from. For a session in your home folder (or above it), only the page's own.
    static func readable(for file: URL, folder: String) -> URL {
        let root = LibraryFolders.canonical(folder), home = LibraryFolders.canonical(NSHomeDirectory())
        return home == root || home.hasPrefix(root == "/" ? "/" : root + "/") ? file.deletingLastPathComponent() : URL(fileURLWithPath: folder, isDirectory: true)
    }

    // MARK: Where the page may go

    enum Step: Equatable {
        case show
        /// Your browser is the place for it.
        case openOutside
        case block
    }

    static func step(to url: URL, isPage: Bool, youClicked: Bool) -> Step {
        switch url.scheme?.lowercased() {
        case "about": return .show
        case "http", "https":
            if !isPage || isLocal(url.host()) { return .show }   // a page's own frames can come from anywhere (maps, videos)
            return youClicked ? .openOutside : .block
        case PreviewFiles.scheme: return .show   // PreviewFiles decides about each file
        case "blob", "data": return isPage ? .block : .show
        case "mailto": return youClicked ? .openOutside : .block
        default: return .block
        }
    }

    // MARK: What there is to show

    /// Addresses of sites on this Mac in a program's output or a message, newest last.
    static func sites(in text: String) -> [String] {
        // Dev servers print theirs in color, with codes in the middle of the address.
        let plain = text.suffix(20_000).replacing(#/\u{1B}\[[0-9;]*m/#, with: "")
        return plain.matches(of: #/https?:\/\/(?:localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1\]):\d{2,5}(?:\/[^\s"'<>`)\]*,]*)?/#)
            .map { String($0.0).trimmingCharacters(in: CharacterSet(charactersIn: ".:;")).replacing("//0.0.0.0", with: "//localhost") }
            .map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 }
    }

    @MainActor static func sites(in items: [TranscriptItem]) -> [String] {
        var found: [String] = []
        for item in items.suffix(80).reversed() where found.count < 3 {
            let text: String? = switch item.kind {
            case .tool(let call): call.result
            case .assistant(let text): text
            default: nil
            }
            for site in sites(in: text ?? "").reversed() where !found.contains(site) { found.append(site) }
        }
        return Array(found.prefix(3))
    }

    /// The project's own pages, the likeliest first.
    static func pages(in files: [String]) -> [String] {
        let pages = files.filter { ["html", "htm"].contains(($0 as NSString).pathExtension.lowercased()) && !$0.contains("node_modules/") }
        func rank(_ path: String) -> (Int, Int, String) { ((path as NSString).lastPathComponent.lowercased() == "index.html" ? 0 : 1, path.count { $0 == "/" }, path) }
        return Array(pages.sorted { rank($0) < rank($1) }.prefix(4))
    }
}
