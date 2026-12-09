import AppKit
import Foundation
import PDFKit

/// Reads the text out of a document, on this Mac, for the Library. PDFs page
/// by page; Word, RTF and OpenDocument through AppKit; text and Markdown as
/// they are. Scanned PDFs (no text in them) and other files are skipped.
enum Extractor {
    static let maxBytes = 25 * 1024 * 1024

    static let plainTypes: Set<String> = ["txt", "text", "md", "markdown", "mdown"]
    static let markdownTypes: Set<String> = ["md", "markdown", "mdown"]
    static let richTypes: [String: NSAttributedString.DocumentType] = [
        "rtf": .rtf, "rtfd": .rtfd, "doc": .docFormat, "docx": .officeOpenXML, "odt": .openDocument,
    ]
    static let htmlTypes: Set<String> = ["html", "htm"]

    static func isSupported(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ext == "pdf" || plainTypes.contains(ext) || richTypes[ext] != nil || htmlTypes.contains(ext)
    }

    struct Content: Sendable {
        var sections: [Chunker.Section]
        var markdown: Bool
    }

    enum Failure: LocalizedError {
        case unsupported, tooBig, unreadable
        var errorDescription: String? {
            switch self {
            case .unsupported: "AgentX can't read this kind of file."
            case .tooBig: "The file is too big to index (over 25 MB)."
            case .unreadable: "The file couldn't be read."
            }
        }
    }

    /// The file's text. Empty sections mean there's nothing to index (a scanned PDF).
    static func content(of url: URL) throws -> Content {
        let ext = url.pathExtension.lowercased()
        guard isSupported(url) else { throw Failure.unsupported }
        if ext != "rtfd" {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard size <= maxBytes else { throw Failure.tooBig }
        }
        if ext == "pdf" { return Content(sections: try pdf(url), markdown: false) }
        if let type = richTypes[ext] {
            let attributed: NSAttributedString
            do {
                attributed = try NSAttributedString(url: url, options: [.documentType: type], documentAttributes: nil)
            } catch { throw Failure.unreadable }
            return Content(sections: [Chunker.Section(text: attributed.string, locator: nil)], markdown: false)
        }
        let text = try plainText(url)
        if htmlTypes.contains(ext) { return Content(sections: [Chunker.Section(text: stripHTML(text), locator: nil)], markdown: false) }
        return Content(sections: [Chunker.Section(text: text, locator: nil)], markdown: markdownTypes.contains(ext))
    }

    static func pdf(_ url: URL) throws -> [Chunker.Section] {
        guard let document = PDFDocument(url: url) else { throw Failure.unreadable }
        // A locked PDF can't be read without its password.
        guard !document.isLocked else { return [] }
        var sections: [Chunker.Section] = []
        for i in 0..<document.pageCount {
            guard let text = document.page(at: i)?.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            sections.append(Chunker.Section(text: text, locator: "page \(i + 1)"))
        }
        return sections
    }

    /// Text in UTF-8 or, failing that, Windows Latin; nil for binary files.
    static func plainText(_ url: URL) throws -> String {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { throw Failure.unreadable }
        // A NUL in the first 8 KB means it isn't text.
        if data.prefix(8_192).contains(0) { throw Failure.unsupported }
        if let text = String(data: data, encoding: .utf8) { return text }
        if let text = String(data: data, encoding: .windowsCP1252) { return text }
        throw Failure.unreadable
    }

    /// The readable text of a web page (no scripts, styles or tags). AppKit's
    /// HTML reader needs the main thread, so this is done by hand.
    static func stripHTML(_ html: String) -> String {
        var t = html.replacingOccurrences(of: #"(?is)<(script|style|head|noscript)[^>]*>.*?</\1>"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?i)<(br|/p|/div|/li|/h[1-6]|/tr)[^>]*>"#, with: "\n", options: .regularExpression)
        t = t.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
        let entities = ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'"]
        for (entity, value) in entities { t = t.replacingOccurrences(of: entity, with: value) }
        return t.replacingOccurrences(of: #"\n[ \t]*\n[ \t\n]*"#, with: "\n\n", options: .regularExpression)
    }
}
