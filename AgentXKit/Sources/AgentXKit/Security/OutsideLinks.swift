import AppKit
import MarkdownUI
import SwiftUI

/// Links and pictures in text other people may have written: Claude's and ChatGPT's answers (which can
/// quote a web page or an email) and pages inside claude.ai.
enum OutsideLink {
    enum Action: Equatable {
        /// A web page or an email: opens as usual.
        case open
        /// A file on this Mac: shown in Finder, never opened (it could be an app or a script).
        case reveal(String)
        /// Another app's link (shortcuts://, …) can do things there: you decide.
        case ask
        case ignore
    }

    static func action(for url: URL) -> Action {
        switch url.scheme?.lowercased() {
        case "http", "https", "mailto": return .open
        case "file":
            guard ["", "localhost"].contains(url.host ?? ""), !url.path.isEmpty else { return .ignore }   // file://server/… mounts it
            return .reveal(url.path)
        case nil: return .ignore
        default: return .ask
        }
    }

    @MainActor static func open(_ url: URL) {
        switch action(for: url) {
        case .open: NSWorkspace.shared.open(url)
        case .reveal(let path): NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        case .ignore: break
        case .ask:
            let app = NSWorkspace.shared.urlForApplication(toOpen: url)?.deletingPathExtension().lastPathComponent
            let alert = NSAlert()
            alert.messageText = "Open this link in \(app ?? "another app")?"
            alert.informativeText = "It isn't a web page, so it may do something in that app:\n\n\(url.absoluteString.prefix(400))"
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Open")
            if alert.runModal() == .alertSecondButtonReturn { NSWorkspace.shared.open(url) }
        }
    }
}

/// Pictures in answers aren't loaded. Showing one fetches its address, and that address can carry your data
/// out ("![](https://example.com/?q=…)") with nothing for you to approve. You see where it is, and can open it.
struct WebPicturePlaceholder: ImageProvider {
    func makeImage(url: URL?) -> some View {
        Button { if let url { OutsideLink.open(url) } } label: {
            Label(Self.label(for: url), systemImage: "photo")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.secondary.opacity(0.1), in: .rect(cornerRadius: Radius.inset))
        }
        .buttonStyle(.plain)
        .help("AgentX doesn't load pictures from the web by itself. Click to open it: \(url?.absoluteString.prefix(200) ?? "")")
    }

    static func label(for url: URL?) -> String {
        guard let host = url?.host, !host.isEmpty else { return "Picture" }
        return "Picture on \(host)"
    }
}

/// The same inside a line of text.
struct WebPictureIcon: InlineImageProvider {
    func image(with url: URL, label: String) async throws -> Image { Image(systemName: "photo") }
}

extension View {
    /// For text other people may have written: nothing loads by itself, and links only open what's safe to open.
    func outsideContent() -> some View {
        markdownImageProvider(WebPicturePlaceholder())
            .markdownInlineImageProvider(WebPictureIcon())
            .environment(\.openURL, OpenURLAction { url in
                OutsideLink.open(url)
                return .handled
            })
    }
}
