import AppKit
import Observation
import WebKit

/// The page a coding session shows in its Preview tab. You and Claude use the same one.
///
/// It has its own cookies, which are gone when it closes, and none of claude.ai's. It stays on this Mac's sites
/// and the project's files: other links open in your browser.
@MainActor
@Observable
final class PreviewPage: NSObject {
    struct Line: Identifiable, Equatable {
        let id: Int
        let level: String
        let text: String
    }

    let folder: String
    private(set) var target: PreviewTarget?
    private(set) var title = ""
    private(set) var isLoading = false
    private(set) var canGoBack = false
    /// Why there's nothing to see, or what the page tried that isn't shown here.
    private(set) var problem: String?
    /// Where the page wanted to go. You can open it in your browser.
    private(set) var blocked: URL?
    private(set) var console: [Line] = []
    private(set) var errorCount = 0
    /// As wide as a phone, say. Nil fills the pane.
    var width: CGFloat?
    /// Claude opened it, and you haven't looked yet.
    var isNews = false

    @ObservationIgnored let webView: WKWebView
    @ObservationIgnored private let files = PreviewFiles()
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var lines = 0
    @ObservationIgnored private var failure: Error?
    @ObservationIgnored private var status: Int?
    /// Claude is clicking or typing, so nothing it does opens your browser or asks you.
    @ObservationIgnored private var claudeActs = false
    @ObservationIgnored private var lastShown = Date.distantPast
    /// Where the page lives while its tab isn't in front, so it still has a size.
    @ObservationIgnored private let backstage = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800), styleMask: .borderless, backing: .buffered, defer: true)

    init(folder: String) {
        self.folder = folder
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(files, forURLScheme: PreviewFiles.scheme)
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.userContentController.addUserScript(WKUserScript(source: PreviewScripts.console, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800), configuration: config)
        super.init()
        // The controller keeps what it's given, and this page keeps the controller: not a circle.
        config.userContentController.add(ConsoleReceiver(page: self), name: "agentxConsole")
        backstage.isReleasedWhenClosed = false
        backstage.isExcludedFromWindowsMenu = true
        webView.isInspectable = true
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        webView.navigationDelegate = self
        webView.uiDelegate = self
        leave()
        observations = [
            webView.observe(\.canGoBack) { [weak self] web, _ in MainActor.assumeIsolated { self?.canGoBack = web.canGoBack } },
            webView.observe(\.isLoading) { [weak self] web, _ in MainActor.assumeIsolated { self?.isLoading = web.isLoading } },
            webView.observe(\.title) { [weak self] web, _ in MainActor.assumeIsolated { self?.title = web.title ?? "" } },
            webView.observe(\.url) { [weak self] web, _ in
                MainActor.assumeIsolated {
                    guard let self, let url = web.url, url.scheme != "about" else { return }
                    self.target = url.scheme == PreviewFiles.scheme ? .file(self.files.file(at: url)) : .site(url)
                }
            },
        ]
    }

    // MARK: Going somewhere

    /// Open an address or a file, and wait until it's there. A server that's still starting gets a few seconds.
    func open(_ text: String, patience: Duration = .seconds(10)) async throws {
        let target = try PreviewTarget.parse(text, folder: folder)
        self.target = target
        endStuckPage()
        let deadline = ContinuousClock.now + patience
        while true {
            forget()
            switch target {
            // Always the page as it is now.
            case .site(let url): webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
            case .file(let url):
                files.root = PreviewTarget.readable(for: url, folder: folder)
                if let address = files.address(of: url) { webView.load(URLRequest(url: address)) }
            }
            await settle()
            guard let failure else { return }
            guard (failure as? URLError)?.code == .cannotConnectToHost, ContinuousClock.now < deadline, !Task.isCancelled else {
                self.target = target
                throw ToolError(problem ?? failure.localizedDescription)
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    func reload() {
        guard let target else { return }
        let didFail = failure != nil
        forget()
        // After a failure there's no page to load again.
        if didFail || isStuck { Task { try? await open(target.url.absoluteString) } } else { webView.reloadFromOrigin() }
    }

    func goBack() { webView.goBack() }
    func dismissBlocked() { blocked = nil }
    /// Why what you typed can't be shown.
    func note(_ problem: String) { self.problem = problem }

    private func forget() {
        failure = nil
        problem = nil
        blocked = nil
        status = nil
        clearConsole()
    }

    /// Until it has loaded and its first scripts have run (up to 20 seconds).
    private func settle() async {
        try? await Task.sleep(for: .milliseconds(60))
        for _ in 0..<200 where webView.isLoading && failure == nil { try? await Task.sleep(for: .milliseconds(100)) }
        if failure == nil { try? await Task.sleep(for: .milliseconds(300)) }
    }

    // MARK: On screen

    /// The Preview tab came to the front.
    func appear(in view: NSView) {
        isNews = false
        lastShown = Date()
        guard webView.superview !== view else { return }
        webView.removeFromSuperview()
        webView.frame = view.bounds
        webView.autoresizingMask = [.width, .height]
        view.addSubview(webView)
    }

    func disappear(from view: NSView) {
        guard webView.superview === view else { return }
        lastShown = Date()
        leave()
    }

    private func leave() {
        webView.removeFromSuperview()
        backstage.setContentSize(NSSize(width: width ?? 1280, height: 800))
        webView.frame = NSRect(origin: .zero, size: backstage.frame.size)
        backstage.contentView?.addSubview(webView)
    }

    var isOnScreen: Bool { webView.window != nil && webView.window !== backstage }

    /// Claude Code runs the site's server: ending its process would take the site down while you look at it.
    var needsItsServer: Bool {
        guard case .site = target, failure == nil else { return false }
        return isOnScreen || lastShown.timeIntervalSinceNow > -30 * 60
    }

    // MARK: Console

    fileprivate func add(level: String, _ text: String) {
        lines += 1
        console.append(Line(id: lines, level: level, text: String(text.prefix(2_000))))
        if console.count > 300 { console.removeFirst(console.count - 300) }
        if level == "error" { errorCount += 1 }
    }

    func clearConsole() {
        console = []
        errorCount = 0
    }

    // MARK: For Claude

    /// One line about what's shown, and anything that went wrong.
    func summary(since line: Int = 0) -> String {
        guard let target else { return "Nothing is open in the preview yet." }
        var text = "Showing \(target.name(in: folder))"
        if !title.isEmpty { text += ", “\(title.prefix(200))”" }
        if let status, status >= 400 { text += " (the server answered \(status))" }
        if let blocked { text += ". The page tried to go to \(blocked.absoluteString.prefix(300)), which the preview doesn't show" }
        text += "."
        let errors = console.filter { $0.level == "error" && $0.id > line }
        if !errors.isEmpty { text += "\nErrors in its console:\n" + errors.suffix(8).map { "- \($0.text.prefix(500))" }.joined(separator: "\n") }
        return text
    }

    var lastLine: Int { lines }

    /// Run one of AgentX's scripts apart from the page's own, which can't see or change it.
    func run(_ script: String, _ arguments: [String: Any] = [:]) async throws -> [String: Any] {
        guard target != nil else { throw ToolError("Nothing is open in the preview yet. Open a page with preview_open first.") }
        let result: Any?
        do {
            result = try await answer { done in
                webView.callAsyncJavaScript(PreviewScripts.shared + script, arguments: arguments, in: nil, in: .defaultClient) { done($0.map { $0 as Any? }) }
            }
        } catch let stuck as ToolError {
            throw stuck
        } catch {
            let reason = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String
            throw ToolError(reason ?? "The page didn't answer.")
        }
        guard let result = result as? [String: Any] else { throw ToolError("The page didn't answer.") }
        if let problem = result["problem"] as? String { throw ToolError(problem) }
        return result
    }

    /// How long a page may take to answer. Changed by tests.
    @ObservationIgnored var patience: Duration = .seconds(15)

    /// WebKit says nothing at all while a page is stuck, in a script that never ends for example,
    /// and Claude would wait with it. So stop waiting at some point.
    private func answer<Answer>(_ ask: (@escaping @MainActor (Result<Answer, any Error>) -> Void) -> Void) async throws -> Answer {
        try await withCheckedThrowingContinuation { done in
            let first = FirstAnswer(done)
            ask { [weak self] in
                self?.isStuck = false
                first.take($0)
            }
            Task { [weak self, patience] in
                try? await Task.sleep(for: patience)
                guard first.isAwaited else { return }
                self?.isStuck = true
                first.take(.failure(ToolError("The page is stuck and doesn't answer. Something in it may never end. Opening it again ends it.")))
            }
        }
    }

    /// The last question got no answer in time.
    @ObservationIgnored private var isStuck = false

    /// A stuck page also holds up the next one, since they share a process. WebKit has no public way to end it.
    private func endStuckPage() {
        guard isStuck else { return }
        isStuck = false
        let end = NSSelectorFromString("_killWebContentProcessAndResetState")
        if webView.responds(to: end) { webView.perform(end) }
    }

    /// Do something on the page as Claude, then give it a moment to react.
    func act(_ script: String, _ arguments: [String: Any]) async throws -> [String: Any] {
        claudeActs = true
        defer { claudeActs = false }
        blocked = nil
        let result = try await run(script, arguments)
        try? await Task.sleep(for: .milliseconds(400))
        if webView.isLoading { await settle() }
        return result
    }

    /// What it looks like right now.
    func picture() async throws -> Data {
        guard target != nil, failure == nil else { throw ToolError(problem ?? "Nothing is open in the preview yet. Open a page with preview_open first.") }
        if !isOnScreen { leave() }   // takes on a new width
        let config = WKSnapshotConfiguration()
        config.snapshotWidth = NSNumber(value: Double(min(webView.bounds.width, 1280)))
        let image: NSImage = try await answer { done in
            webView.takeSnapshot(with: config) { image, error in done(image.map(Result.success) ?? .failure(error ?? ToolError("Couldn't take a picture of the page."))) }
        }
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else { throw ToolError("Couldn't take a picture of the page.") }
        return jpeg
    }
}

/// Passes on the first answer, and drops what comes after it.
@MainActor private final class FirstAnswer<Answer> {
    private var done: CheckedContinuation<Answer, any Error>?
    init(_ done: CheckedContinuation<Answer, any Error>) { self.done = done }
    var isAwaited: Bool { done != nil }
    func take(_ answer: Result<Answer, any Error>) {
        nonisolated(unsafe) let answer = answer
        done?.resume(with: answer)
        done = nil
    }
}

/// Hears the page's console without keeping the page alive.
private final class ConsoleReceiver: NSObject, WKScriptMessageHandler {
    weak var page: PreviewPage?
    init(page: PreviewPage) { self.page = page }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let level = body["level"] as? String, let text = body["text"] as? String else { return }
        page?.add(level: ["log", "info", "warn", "error", "debug"].contains(level) ? level : "log", text)
    }
}

// MARK: - Where it may go

extension PreviewPage: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url, !action.shouldPerformDownload else { return .cancel }
        switch PreviewTarget.step(to: url, isPage: action.targetFrame?.isMainFrame ?? true,
                                  youClicked: action.navigationType == .linkActivated && !claudeActs) {
        case .show:
            // A link meant for a new window opens here.
            if action.targetFrame == nil {
                webView.load(action.request)
                return .cancel
            }
            return .allow
        case .openOutside:
            OutsideLink.open(url)
            return .cancel
        case .block:
            if action.targetFrame?.isMainFrame ?? true, ["http", "https"].contains(url.scheme?.lowercased()) { blocked = url }
            return .cancel
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if response.isForMainFrame { status = (response.response as? HTTPURLResponse)?.statusCode }
        guard !response.canShowMIMEType else { return .allow }
        if response.isForMainFrame { problem = "That's a download, not a page." }
        return .cancel
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        failure = nil
        problem = nil
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { clearConsoleOfLastPage() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(error) }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        problem = "The page stopped working. Reload it to try again."
        failure = URLError(.unknown)
    }

    /// A site on this Mac can use a certificate it made itself.
    func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust, PreviewTarget.isLocal(space.host), let trust = space.serverTrust else {
            return (.performDefaultHandling, nil)
        }
        return (.useCredential, URLCredential(trust: trust))
    }

    private func clearConsoleOfLastPage() { if !console.isEmpty { clearConsole() } }

    private func failed(_ error: Error) {
        let code = (error as NSError).code
        // Cancelled by a newer page, or by the rules above.
        guard code != NSURLErrorCancelled, code != 102 else { return }
        failure = URLError(URLError.Code(rawValue: code))
        problem = switch (code, target) {
        case (NSURLErrorCannotConnectToHost, .site(let url)?): "Nothing is running at \(url.host() ?? "localhost")\(url.port.map { ":\($0)" } ?? "")."
        case (NSURLErrorTimedOut, _): "The site took too long to answer."
        default: error.localizedDescription
        }
    }
}

// MARK: - The page's own questions

extension PreviewPage: WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // decidePolicyFor has already dealt with links; this is window.open.
        if let url = action.request.url, action.navigationType != .linkActivated,
           PreviewTarget.step(to: url, isPage: true, youClicked: false) == .show { webView.load(action.request) }
        return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        _ = await ask(message, buttons: ["OK"])
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await ask(message, buttons: ["OK", "Cancel"])
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
        let field = NSTextField(string: defaultText ?? "")
        field.frame = NSRect(x: 0, y: 0, width: 240, height: 22)
        return await ask(prompt, buttons: ["OK", "Cancel"], field: field) ? field.stringValue : nil
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        guard !claudeActs, isOnScreen, let window = webView.window else { return nil }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        return await panel.beginSheetModal(for: window) == .OK ? panel.urls : nil
    }

    /// You answer, if you're looking. While Claude tests the page it's answered with OK, and noted for Claude.
    private func ask(_ message: String, buttons: [String], field: NSView? = nil) async -> Bool {
        guard !claudeActs, isOnScreen, let window = webView.window else {
            let isOK = claudeActs || buttons.count == 1
            add(level: "info", "The page asked “\(message.prefix(300))”, answered with \(isOK ? "OK" : "Cancel").")
            return isOK
        }
        let alert = NSAlert()
        alert.messageText = "The page says"
        alert.informativeText = String(message.prefix(1_000))
        alert.accessoryView = field
        for button in buttons { alert.addButton(withTitle: button) }
        return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn
    }
}
