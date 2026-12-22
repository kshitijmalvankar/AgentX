import AppKit
import SwiftUI

/// What's attached to the message you're writing, over the message field.
struct AttachmentRow: View {
    @Binding var attachments: [Attachment]
    let problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !attachments.isEmpty {
                FlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(attachments) { a in
                        Chip(attachment: a) { withAnimation(Motion.quick) { attachments.removeAll { $0.id == a.id } } }
                            .transition(.opacity.combined(with: .scale(scale: 0.94)))
                    }
                }
            }
            if let problem { Text(problem).font(.caption).foregroundStyle(.orange) }
        }
    }

    private struct Chip: View {
        let attachment: Attachment
        let remove: () -> Void

        var body: some View {
            HStack(spacing: 7) {
                if let preview = attachment.picture.flatMap({ NSImage(data: $0.preview) }) {
                    Image(nsImage: preview).resizable().scaledToFill().frame(width: 26, height: 26).clipShape(.rect(cornerRadius: 5))
                } else {
                    Image(systemName: attachment.isFolder ? "folder" : "doc.text").foregroundStyle(.secondary).frame(width: 18, height: 26)
                }
                Text(attachment.name).lineLimit(1).truncationMode(.middle).frame(maxWidth: 180).fixedSize(horizontal: true, vertical: false)
                Button("Remove \(attachment.name)", systemImage: "xmark", action: remove)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
            .padding(.leading, 6)
            .padding(.trailing, 9)
            .padding(.vertical, 4)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
            .help(attachment.path?.abbreviatingHome ?? "A pasted picture")
        }
    }
}

/// Adds files and pictures by paste and drop to the view it's on.
struct TakesAttachments: ViewModifier {
    @Binding var attachments: [Attachment]
    @Binding var problem: String?
    var isOn = true
    /// The field you're typing in is this view's, so ⌘V is meant for it.
    var isFocused: Bool
    @State private var isTarget = false
    @State private var paste = PasteWatcher()

    func body(content: Content) -> some View {
        content
            .overlay {
                if isOn {
                    ZStack {
                        if isTarget {
                            RoundedRectangle(cornerRadius: Radius.field)
                                .fill(Color.accentColor.opacity(0.08))
                                .strokeBorder(Color.accentColor, style: .init(lineWidth: 1.5, dash: [6, 4]))
                                .overlay { Label("Drop to attach", systemImage: "paperclip").font(.callout.weight(.medium)).foregroundStyle(Color.accentColor) }
                                .allowsHitTesting(false)
                        }
                        DropArea(isTarget: $isTarget, drop: take)
                    }
                }
            }
            .onAppear { paste.start { take($0) } }
            .onDisappear { paste.stop() }
            .onChange(of: isFocused && isOn, initial: true) { _, on in paste.isOn = on }
    }

    /// Takes the files or the picture on a pasteboard; false when there's nothing to attach.
    private func take(_ board: NSPasteboard) -> Bool {
        let urls = Attachment.files(on: board)
        if !urls.isEmpty {
            Task { add(await Attachment.load(urls), asked: urls.count) }
            return true
        }
        guard let data = Attachment.pasted(board) else { return false }
        Task { add([await Attachment.load(picture: data)].compactMap { $0 }, asked: 1) }
        return true
    }

    private func add(_ more: [Attachment], asked: Int) {
        withAnimation(Motion.quick) { problem = attachments.add(more, asked: asked) }
    }
}

/// ⌘V with a file or picture on the clipboard. The text field would paste a file as its name, and ignore a picture.
@MainActor
private final class PasteWatcher {
    var isOn = false
    private var monitor: Any?

    func start(_ take: @escaping (NSPasteboard) -> Bool) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard self?.isOn == true, event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock) == .command,
                  event.charactersIgnoringModifiers?.lowercased() == "v", take(.general) else { return event }
            return nil
        }
    }

    func stop() {
        monitor.map(NSEvent.removeMonitor)
        monitor = nil
    }
}

/// Lies over a view and takes only drags, so a file also lands well on the text field (which would type its path). Clicks go through.
struct DropArea: NSViewRepresentable {
    @Binding var isTarget: Bool
    var types: [NSPasteboard.PasteboardType] = [.fileURL, .png, .tiff]
    /// Whether to take something from this source (nil: another app).
    var accepts: (Any?) -> Bool = { _ in true }
    let drop: (NSPasteboard) -> Bool

    func makeNSView(context: Context) -> Area {
        let view = Area()
        view.registerForDraggedTypes(types)
        return view
    }

    func updateNSView(_ view: Area, context: Context) {
        view.target = { isTarget = $0 }
        view.accepts = accepts
        view.drop = drop
    }

    final class Area: NSView {
        var target: (Bool) -> Void = { _ in }
        var drop: (NSPasteboard) -> Bool = { _ in false }
        var accepts: (Any?) -> Bool = { _ in true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
            guard accepts(sender.draggingSource) else { return [] }
            target(true)
            return .copy
        }
        override func draggingExited(_ sender: (any NSDraggingInfo)?) { target(false) }
        override func draggingEnded(_ sender: any NSDraggingInfo) { target(false) }
        override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool { drop(sender.draggingPasteboard) }
    }
}

/// The paperclip under a message field.
struct AttachButton: View {
    @Binding var attachments: [Attachment]
    @Binding var problem: String?

    var body: some View {
        Button("Attach", systemImage: "paperclip", action: choose)
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help("Attach files, folders or pictures. You can also drop or paste them.")
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Attach"
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        Task { problem = attachments.add(await Attachment.load(urls), asked: urls.count) }
    }
}
