import SwiftUI
import WebKit

/// The Preview tab: the site or page the session is working on.
struct PreviewPane: View {
    let conversation: Conversation
    @State private var address = ""
    @State private var showConsole = false
    @FocusState private var isTyping: Bool

    private var page: PreviewPage? { conversation.preview }

    var body: some View {
        VStack(spacing: 0) {
            bar
            Divider()
            if let page, page.target != nil || page.problem != nil {
                if let blocked = page.blocked { blockedNote(blocked, on: page) }
                site(page)
            } else {
                PreviewStart(conversation: conversation, open: open)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: page?.target, initial: true) { if !isTyping { address = shownAddress } }
        // A file doesn't reload itself when Claude changes it, the way a dev server's page does.
        .onChange(of: conversation.isWorking) { _, isWorking in
            if !isWorking, let page, case .file = page.target { page.reload() }
        }
    }

    private var shownAddress: String { page?.target?.name(in: conversation.cwd) ?? "" }

    private func open(_ text: String) {
        isTyping = false
        let page = conversation.previewPage()
        Task {
            // What went wrong shows where the page would be.
            do { try await page.open(text) } catch { page.note(error.localizedDescription) }
        }
    }

    private var bar: some View {
        HStack(spacing: 10) {
            Button("Back", systemImage: "chevron.left") { page?.goBack() }
                .disabled(page?.canGoBack != true)
            Button("Reload", systemImage: "arrow.clockwise") { page?.reload() }
                .disabled(page?.target == nil)
            TextField("Address", text: $address, prompt: Text("localhost:3000 or index.html"))
                .textFieldStyle(.plain)
                .focused($isTyping)
                .onSubmit { open(address) }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(.quaternary.opacity(0.5), in: .capsule)
                .overlay(alignment: .trailing) { if page?.isLoading == true { ProgressView().controlSize(.mini).padding(.trailing, 8) } }
            if let page, let target = page.target {
                Menu {
                    Picker("Width", selection: Bindable(page).width) {
                        Text("Fill").tag(CGFloat?.none)
                        Text("Tablet").tag(CGFloat?.some(820))
                        Text("Phone").tag(CGFloat?.some(390))
                        if let width = page.width, ![820, 390].contains(width) { Text("\(Int(width)) wide").tag(CGFloat?.some(width)) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Image(systemName: page.width == nil ? "macwindow" : page.width! < 600 ? "iphone" : "ipad")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("How wide the page is")
                .accessibilityLabel("Page width")
                Button { showConsole.toggle() } label: {
                    Label("Console", systemImage: page.errorCount > 0 ? "exclamationmark.triangle.fill" : "text.alignleft")
                        .foregroundStyle(page.errorCount > 0 ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary))
                }
                .help(page.errorCount > 0 ? "\(page.errorCount) error\(page.errorCount == 1 ? "" : "s") in the console" : "Console")
                .popover(isPresented: $showConsole, arrowEdge: .bottom) { ConsoleList(page: page) }
                Button("Open in Your Browser", systemImage: "safari") { NSWorkspace.shared.open(target.url) }
                    .help("Open in your browser")
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
    }

    @ViewBuilder private func site(_ page: PreviewPage) -> some View {
        if let problem = page.problem {
            ContentUnavailableView {
                Label("Nothing to show", systemImage: "network.slash")
            } description: {
                Text(problem)
            } actions: {
                Button("Try Again") { open(address.isEmpty ? shownAddress : address) }.secondaryButton()
            }
        } else if let width = page.width {
            ScrollView(.horizontal) {
                PreviewWeb(page: page)
                    .frame(width: width)
                    .overlay { Rectangle().stroke(.separator) }
                    .containerRelativeFrame(.horizontal) { available, _ in max(available, width) }
            }
            .background(.quaternary.opacity(0.3))
        } else {
            PreviewWeb(page: page)
        }
    }

    private func blockedNote(_ url: URL, on page: PreviewPage) -> some View {
        HStack(spacing: 8) {
            Text("The page tried to go to \(url.host() ?? "another site"), which opens in your browser instead.").lineLimit(2)
            Spacer()
            Button("Open") { NSWorkspace.shared.open(url); page.dismissBlocked() }
            Button("Dismiss") { page.dismissBlocked() }
        }
        .controlSize(.small)
        .font(.caption)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.5))
    }
}

/// Nothing open yet: what there is to show.
private struct PreviewStart: View {
    let conversation: Conversation
    let open: (String) -> Void
    @State private var pages: [String] = []

    private var sites: [String] { PreviewTarget.sites(in: conversation.items) }

    var body: some View {
        ContentUnavailableView {
            Label("Preview", systemImage: "macwindow")
        } description: {
            Text(sites.isEmpty && pages.isEmpty
                 ? "See the website you're working on. Ask Claude to run it, or type its address above."
                 : "See the website you're working on.")
        } actions: {
            VStack(spacing: 8) {
                ForEach(sites, id: \.self) { site in
                    Button(site.replacing(#/^https?:\/\//#, with: "")) { open(site) }
                }
                ForEach(pages, id: \.self) { page in Button(page) { open(page) } }
            }
            .secondaryButton()
        }
        .task(id: conversation.cwd) { pages = PreviewTarget.pages(in: await ProjectFiles.list(in: conversation.cwd)) }
    }
}

private struct ConsoleList: View {
    let page: PreviewPage

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Console").font(.headline)
                Spacer()
                Button("Clear") { page.clearConsole() }.controlSize(.small).disabled(page.console.isEmpty)
            }
            .padding(12)
            Divider()
            if page.console.isEmpty {
                Text("Nothing yet.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(page.console) { line in
                            Text(line.text)
                                .font(.caption.monospaced())
                                .foregroundStyle(line.level == "error" ? AnyShapeStyle(.red) : line.level == "warn" ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(12)
                }
                .defaultScrollAnchor(.bottom)
            }
        }
        .frame(width: 460, height: 280)
    }
}

/// The page itself. It moves here while the tab is in front, and keeps running when it isn't.
private struct PreviewWeb: NSViewRepresentable {
    let page: PreviewPage

    func makeNSView(context: Context) -> Host { Host() }
    func updateNSView(_ host: Host, context: Context) {
        guard host.page !== page else { return }
        host.page?.disappear(from: host)
        host.page = page
        page.appear(in: host)
    }
    static func dismantleNSView(_ host: Host, coordinator: ()) { host.page?.disappear(from: host) }

    final class Host: NSView {
        var page: PreviewPage?
    }
}

/// "Claude opened localhost:5173 in the preview", over the message box until you look.
struct PreviewNote: View {
    let page: PreviewPage
    let show: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "macwindow").foregroundStyle(.secondary)
            Text(page.title.isEmpty ? "Claude opened a page in the preview." : "Claude opened “\(page.title)” in the preview.").lineLimit(1)
            Spacer(minLength: 8)
            Button("Show", action: show).primaryButton()
            Button("Dismiss", systemImage: "xmark") { page.isNews = false }.labelStyle(.iconOnly).buttonStyle(.borderless)
        }
        .controlSize(.small)
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .cardSurface()
        .readingColumn()
        .padding(.horizontal, 28)
        .padding(.top, 8)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}
