import AppKit
import QuickLookThumbnailing
import SwiftUI

/// Files on their way somewhere else: drop them here, drag them out again.
struct ShelfPage: View {
    let island: Island
    private var shelf: Shelf { island.shelf }

    var body: some View {
        Group {
            if island.isFileOver {
                HStack(spacing: 12) {
                    DropTile(symbol: "tray.and.arrow.down.fill", title: "Keep here", detail: "Until you drag it out") { island.keep($0) }
                    DropTile(symbol: "sparkle", title: "Ask Claude", detail: "Starts a chat with it") { island.askClaude(about: $0) }
                }
                .frame(height: 132)
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    if shelf.items.isEmpty {
                        EmptyPage(symbol: "tray.full.fill", light: .files, title: "Nothing on the shelf", detail: "Drag files up here to keep them at hand, then drag them out where you need them.")
                    } else {
                        tiles
                        buttons
                    }
                    if let problem = shelf.problem { Text(problem).font(.system(size: 12)).foregroundStyle(IslandLight.claude.first) }
                }
                // A drop anywhere on the page counts, also one that came too fast for the tiles above.
                .overlay { DropArea(isTarget: .constant(false), types: Shelf.types, accepts: { !($0 is ShelfDrag) }) { island.keep($0) } }
            }
        }
        .onAppear {
            shelf.load()
            shelf.refresh()
        }
    }

    private var tiles: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 10) {
                ForEach(shelf.items) { item in
                    ShelfTile(item: item, drag: { drag([item], from: $0, $1) }, open: { open(item) }, remove: { remove([item]) }) {
                        [("Open", { open(item) }),
                         ("Show in Finder", { island.close(); NSWorkspace.shared.activateFileViewerSelecting([item.url]) }),
                         ("Ask Claude About It", { ask([item]) }),
                         ("Take Off the Shelf", { remove([item]) })]
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
        }
        .scrollIndicators(.never)
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: 112)
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            if shelf.items.count > 1 {
                Label("Drag All \(shelf.items.count)", systemImage: "square.stack.3d.up.fill")
                    .font(.system(size: 12.5, weight: .medium))
                    .padding(.horizontal, 13)
                    .frame(height: 32)
                    .frosted(.capsule)
                    .overlay { DragHandle(drag: { drag(shelf.items, from: $0, $1) }, open: {}, menu: { [] }) }
                    .help("Drag this to move or copy all of them at once")
            }
            IslandButton("Ask Claude", symbol: "sparkle") { ask(shelf.items) }
                .overlay { DropArea(isTarget: .constant(false), types: Shelf.types) { island.askClaude(about: $0) } }
            Spacer(minLength: 0)
            IslandButton("Clear", symbol: "xmark") { remove(shelf.items) }
                .help("Take everything off the shelf. The files stay where they are.")
        }
    }

    private func drag(_ items: [Shelf.Item], from view: NSView, _ event: NSEvent) {
        ShelfDrag.begin(items.filter(\.isThere), from: view, event, island: island)
    }

    private func open(_ item: Shelf.Item) {
        guard item.isThere else { return }
        island.close()
        NSWorkspace.shared.open(item.url)
    }

    private func ask(_ items: [Shelf.Item]) { island.askClaude(about: items.filter(\.isThere).map(\.url)) }

    private func remove(_ items: [Shelf.Item]) {
        withAnimation(Motion.quick) { shelf.remove(Set(items.map(\.id))) }
    }
}

/// Half of the page while you hold a file over the island.
private struct DropTile: View {
    let symbol: String
    let title: String
    let detail: String
    let drop: (NSPasteboard) -> Bool
    @State private var isTarget = false

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 26, weight: .semibold)).frame(height: 34)
                .foregroundStyle(isTarget ? AnyShapeStyle(.white) : AnyShapeStyle(IslandLight.files.gradient))
                .scaleEffect(isTarget ? 1.15 : 1)
            Text(title).font(.system(size: 15, weight: .bold))
            Text(detail).font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.68))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(isTarget ? AnyShapeStyle(IslandLight.files.gradient.opacity(0.7)) : AnyShapeStyle(.white.opacity(0.1)), in: .rect(cornerRadius: 24, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(.white.opacity(isTarget ? 0.9 : 0.35), style: .init(lineWidth: 1.5, dash: [7, 6]))
        }
        .overlay { DropArea(isTarget: $isTarget, types: Shelf.types, drop: drop) }
        .animation(Motion.quick, value: isTarget)
    }
}

private struct ShelfTile: View {
    let item: Shelf.Item
    let drag: (NSView, NSEvent) -> Void
    let open: () -> Void
    let remove: () -> Void
    let menu: () -> [(String, () -> Void)]
    @State private var isHovered = false
    @State private var thumbnail: NSImage?

    var body: some View {
        VStack(spacing: 5) {
            Group {
                if let thumbnail {
                    Image(nsImage: thumbnail).resizable().aspectRatio(contentMode: .fit).clipShape(.rect(cornerRadius: 5))
                } else {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: item.url.path)).resizable().aspectRatio(contentMode: .fit)
                }
            }
            .frame(width: 66, height: 60)
            Text(item.isThere ? item.name : "Not found")
                .font(.system(size: 11.5, weight: .medium)).lineLimit(2).truncationMode(.middle).multilineTextAlignment(.center)
                .frame(width: 88, height: 30, alignment: .top)
        }
        .padding(.top, 9)
        .frame(width: 100, height: 112, alignment: .top)
        .opacity(item.isThere ? 1 : 0.4)
        .frosted(.rect(cornerRadius: 20, style: .continuous), isBright: isHovered)
        .overlay { DragHandle(drag: drag, open: open, menu: menu) }
        .overlay(alignment: .topTrailing) {
            if isHovered {
                Button("Take \(item.name) off the shelf", systemImage: "xmark.circle.fill", action: remove)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .font(.system(size: 14))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .black.opacity(0.6))
                    .padding(6)
            }
        }
        .onHover { isHovered = $0 }
        .help(item.url.path.abbreviatingHome)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.name)
        .accessibilityAction(named: "Open", open)
        .accessibilityAction(named: "Take off the shelf", remove)
        .task(id: item.url) {
            guard item.isThere, !item.isFolder else { return }
            thumbnail = await Self.thumbnail(of: item.url)
        }
    }

    private nonisolated static func thumbnail(of url: URL) async -> NSImage? {
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 66, height: 60), scale: 2, representationTypes: .thumbnail)
        return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
    }
}

// MARK: Dragging out

/// Lies over a tile: a drag takes its file along, a double-click opens it, a right-click has a menu.
private struct DragHandle: NSViewRepresentable {
    let drag: (NSView, NSEvent) -> Void
    let open: () -> Void
    let menu: () -> [(String, () -> Void)]

    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) { (view.drag, view.open, view.items) = (drag, open, menu) }

    final class Handle: NSView {
        var drag: (NSView, NSEvent) -> Void = { _, _ in }
        var open: () -> Void = {}
        var items: () -> [(String, () -> Void)] = { [] }
        private var start: NSPoint?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }

        override func mouseDown(with event: NSEvent) {
            start = event.locationInWindow
            if event.clickCount == 2 { open() }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start, hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 3 else { return }
            self.start = nil
            drag(self, event)
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            let items = items()
            guard !items.isEmpty else { return nil }
            let menu = NSMenu()
            for (title, action) in items {
                let item = ActionItem(title: title, action: #selector(ActionItem.run), keyEquivalent: "")
                item.perform = action
                item.target = item
                menu.addItem(item)
            }
            return menu
        }
    }

    private final class ActionItem: NSMenuItem {
        var perform: () -> Void = {}
        @objc func run() { perform() }
    }
}

/// Files leaving the shelf. The app you drop them on decides what happens, as with a drag from Finder:
/// a folder on the same disk moves them, ⌥ copies.
@MainActor
final class ShelfDrag: NSObject, NSDraggingSource {
    /// The drag that's going on. It keeps the view it began in, which goes away when the island closes.
    private static var current: ShelfDrag?
    private let items: [Shelf.Item]
    private let view: NSView
    private weak var island: Island?

    private init(_ items: [Shelf.Item], view: NSView, island: Island) {
        (self.items, self.view, self.island) = (items, view, island)
    }

    static func begin(_ items: [Shelf.Item], from view: NSView, _ event: NSEvent, island: Island) {
        guard !items.isEmpty, current == nil else { return }
        let source = ShelfDrag(items, view: view, island: island)
        let point = view.convert(event.locationInWindow, from: nil)
        let dragged = items.enumerated().map { n, item in
            let drag = NSDraggingItem(pasteboardWriter: item.url as NSURL), offset = CGFloat(min(n, 4)) * 5
            drag.setDraggingFrame(NSRect(x: point.x - 24 + offset, y: point.y - 24 - offset, width: 48, height: 48), contents: NSWorkspace.shared.icon(forFile: item.url.path))
            return drag
        }
        current = source
        island.isDraggingOut = true
        view.beginDraggingSession(with: dragged, event: event, source: source)
    }

    /// Everything but the Trash, which would leave the deleting to AgentX.
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        [.copy, .move, .link, .generic]
    }

    func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) { island?.pointerMoved() }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        island?.draggedOut(items, wasTaken: !operation.isEmpty)
        Self.current = nil
    }
}
