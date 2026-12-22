import Foundation

/// What Claude can do with a coding session's preview: the page you see in the Preview tab. It only ever shows
/// this Mac's sites and the project's files, so none of it asks first.
enum PreviewTools {
    static let source = "a page in the preview"

    static var all: [MacTool] {[
        MacTool("preview_open", area: "Preview (coding sessions)", summary: "Open a site or page of the project", risk: .create,
                description: "Show a page in AgentX's Preview tab, where the user sees it too: a site running on this Mac (\"localhost:5173\") or an HTML file in the project (\"index.html\"). Start the dev server in the background first; a server that's still starting gets 10 seconds. Call it again to load the newest version. Says what went wrong, with errors from the console.",
                parameters: [.init("address", .string, "localhost address, port, or a file's path in the project.")],
                untrustedSource: source, attendedOnly: true, forCoding: true) { args in
            try await use(args) { page in
                try await page.open(try args.string("address"))
                if !page.isOnScreen { page.isNews = true }
                return ToolOutput(text: page.summary())
            }
        },
        MacTool("preview_look", area: "Preview (coding sessions)", summary: "See what the page looks like", risk: .read,
                description: "A picture of the page in the preview, to check how it really looks. Pass `width` to see it as wide as a phone (390), a tablet (820) or a desktop (1280), and `show` to scroll to something first.",
                parameters: [
                    .init("width", .integer, "Page width in points, 320 to 1920. Stays until you change it; 0 goes back to normal.", required: false),
                    .init("show", .string, "Words on the page or a CSS selector to scroll to.", required: false),
                ],
                untrustedSource: source, attendedOnly: true, forCoding: true) { args in
            try await use(args) { page in
                if let width = args.values["width"]?.int {
                    page.width = width <= 0 ? nil : CGFloat(min(1920, max(320, width)))
                    _ = try? await page.picture()   // lays it out at the new width
                    try? await Task.sleep(for: .milliseconds(250))
                }
                if let show = args.optionalString("show") {
                    _ = try await page.run(PreviewScripts.show, ["target": show])
                    try? await Task.sleep(for: .milliseconds(150))
                }
                let picture = try await page.picture()
                return ToolOutput(text: page.summary() + "\nThe picture is of a page \(Int(page.webView.bounds.width)) points wide.",
                                  image: ToolImage(data: picture, mediaType: "image/jpeg"))
            }
        },
        MacTool("preview_read", area: "Preview (coding sessions)", summary: "Read the page and its console", risk: .read,
                description: "The text on the page in the preview, everything that can be clicked or filled in, and its console. Cheaper than a picture for checking what's there.",
                untrustedSource: source, attendedOnly: true, forCoding: true) { args in
            try await use(args) { page in
                let result = try await page.run(PreviewScripts.read)
                var parts = [page.summary(since: .max)]
                let text = result["text"] as? String ?? "", more = (result["more"] as? NSNumber)?.intValue ?? 0
                parts.append(text.isEmpty ? "There's no text on the page." : "Text:\n" + text + (more > 0 ? "\n… (\(more) more characters)" : ""))
                let controls = result["controls"] as? [String] ?? []
                if !controls.isEmpty { parts.append("Can be used:\n" + controls.map { "- \($0)" }.joined(separator: "\n")) }
                let console = page.console.suffix(40).map { "[\($0.level)] \($0.text.prefix(600))" }
                parts.append(console.isEmpty ? "The console is empty." : "Console:\n" + console.joined(separator: "\n"))
                return ToolOutput(text: parts.joined(separator: "\n\n"))
            }
        },
        MacTool("preview_click", area: "Preview (coding sessions)", summary: "Click something on the page", risk: .create,
                description: "Click a button, link or anything else on the page in the preview, to test it.",
                parameters: [.init("target", .string, "The words on it, or a CSS selector.")],
                untrustedSource: source, attendedOnly: true, forCoding: true) { args in
            try await use(args) { page in
                let line = page.lastLine
                let result = try await page.act(PreviewScripts.click, ["target": try args.string("target")])
                return ToolOutput(text: "Clicked the \(result["found"] as? String ?? "item"). \(page.summary(since: line))")
            }
        },
        MacTool("preview_type", area: "Preview (coding sessions)", summary: "Fill in a field on the page", risk: .create,
                description: "Fill in a field on the page in the preview (replacing what's in it), or choose from a menu, to test it.",
                parameters: [
                    .init("target", .string, "The field's label or placeholder, or a CSS selector."),
                    .init("text", .string, "What to put in."),
                    .init("enter", .boolean, "Press Return afterwards.", required: false),
                ],
                untrustedSource: source, attendedOnly: true, forCoding: true) { args in
            try await use(args) { page in
                let line = page.lastLine
                let result = try await page.act(PreviewScripts.type, ["target": try args.string("target"), "text": args.values["text"]?.string ?? "",
                                                                       "enter": args.bool("enter", default: false)])
                return ToolOutput(text: "Filled in the \(result["found"] as? String ?? "field"). \(page.summary(since: line))")
            }
        },
    ]}

    /// The page of the session that called.
    @MainActor private static func use(_ args: ToolArguments, _ work: @MainActor (PreviewPage) async throws -> ToolOutput) async throws -> ToolOutput {
        guard let handle = args.handle, let chat = AppModel.shared.sessions.conversation(forHandle: handle), chat.kind == .coding else {
            throw ToolError("The preview is only for coding sessions.")
        }
        return try await work(chat.previewPage())
    }
}
