import Foundation
import UniformTypeIdentifiers
import WebKit

/// Hands the project's files to a previewed page, as a small server would, at `project://files/…`.
///
/// WebKit hides what went wrong in a page opened straight from disk ("Script error."), and won't run its modules.
/// This way it says so, and each file is checked: it has to be in the project, be something a page is made of,
/// and not hold a secret.
@MainActor
final class PreviewFiles: NSObject, WKURLSchemeHandler {
    nonisolated static let scheme = "project"
    /// What a page is made of. A page's script could read anything served here, so not your documents or source code.
    nonisolated static let types: Set<String> = [
        "html", "htm", "xhtml", "css", "js", "mjs", "json", "map", "wasm", "xml", "txt", "webmanifest", "vtt", "glsl",
        "svg", "png", "jpg", "jpeg", "gif", "webp", "avif", "ico", "bmp", "woff", "woff2", "ttf", "otf",
        "mp3", "m4a", "wav", "ogg", "mp4", "m4v", "mov", "webm", "glb", "gltf",
    ]

    /// Where the page's files are: the project, or just the page's own folder.
    var root = URL(fileURLWithPath: "/var/empty", isDirectory: true)

    func address(of file: URL) -> URL? {
        let path = LibraryFolders.canonical(file.path), base = LibraryFolders.canonical(root.path)
        guard path.hasPrefix(base == "/" ? "/" : base + "/") else { return nil }
        var parts = URLComponents()
        parts.scheme = Self.scheme
        parts.host = "files"
        parts.path = base == "/" ? path : String(path.dropFirst(base.count))
        return parts.url
    }

    func file(at address: URL) -> URL {
        let file = root.appending(path: address.path(percentEncoded: false).trimmingCharacters(in: CharacterSet(charactersIn: "/"))).standardizedFileURL
        return address.hasDirectoryPath ? file.appending(path: "index.html") : file
    }

    /// The file, if this page may have it.
    func contents(at address: URL) -> (data: Data, type: String)? {
        let file = file(at: address)
        guard Self.types.contains(file.pathExtension.lowercased()), PreviewTarget.isInside(file, folder: root.path), PathGuard.reason(for: file) == nil,
              let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
        let type = switch file.pathExtension.lowercased() {
        case "js", "mjs": "text/javascript"
        case "wasm": "application/wasm"
        case let ending: UTType(filenameExtension: ending)?.preferredMIMEType ?? "text/plain"
        }
        return (data, type)
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { return task.didFailWithError(URLError(.badURL)) }
        var status = 200, headers = ["Cache-Control": "no-store"], body = Data()
        if let (data, type) = contents(at: url) {
            headers["Content-Type"] = type.hasPrefix("text/") || type.hasSuffix("json") || type.hasSuffix("xml") ? type + "; charset=utf-8" : type
            headers["Accept-Ranges"] = "bytes"
            body = data
            // Sound and video ask for a part at a time.
            if let part = task.request.value(forHTTPHeaderField: "Range").flatMap({ Self.range($0, of: data.count) }) {
                status = 206
                headers["Content-Range"] = "bytes \(part.lowerBound)-\(part.upperBound - 1)/\(data.count)"
                body = data.subdata(in: part)
            }
        } else {
            status = 404
            headers["Content-Type"] = "text/plain; charset=utf-8"
            body = Data("The preview has no \(url.lastPathComponent).".utf8)
        }
        headers["Content-Length"] = String(body.count)
        task.didReceive(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!)
        task.didReceive(body)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}

    /// "bytes=0-1023", within a file this long.
    nonisolated static func range(_ header: String, of count: Int) -> Range<Int>? {
        guard let match = header.wholeMatch(of: #/bytes=(\d+)-(\d*)/#), let start = Int(match.1), start < count else { return nil }
        return start..<max(start + 1, min(count, (Int(match.2) ?? count - 1) + 1))
    }
}
