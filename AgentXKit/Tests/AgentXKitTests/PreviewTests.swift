import AppKit
import Foundation
import Network
import Testing
@testable import AgentXKit

@Suite("What the preview may show")
struct PreviewTargetTests {
    private func project() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "preview-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder.appending(path: "site"), withIntermediateDirectories: true)
        for file in ["index.html", "site/index.html", "a page.html", ".env"] { try Data("<p>hi</p>".utf8).write(to: folder.appending(path: file)) }
        try FileManager.default.createSymbolicLink(at: folder.appending(path: "out.html"), withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        try Data("x".utf8).write(to: folder.appending(path: "main.swift"))
        return folder
    }

    @Test @MainActor func aPageGetsOnlyWhatPagesAreMadeOf() throws {
        let folder = try project(), files = PreviewFiles()
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(files.contents(at: URL(string: "project://files/index.html")!) == nil, "nothing before a page is open")
        files.root = folder
        for name in ["index.html", "a page.html", "site/index.html"] {
            let address = try #require(files.address(of: folder.appending(path: name)))
            #expect(files.contents(at: address)?.type == "text/html" && files.file(at: address).lastPathComponent == (name as NSString).lastPathComponent, "\(address)")
        }
        #expect(files.contents(at: URL(string: "project://files/site/")!) != nil)
        for name in ["main.swift", ".env", "out.html", "../index.html", "%2e%2e/%2e%2e/etc/hosts", "nothing.html", "site"] {
            #expect(files.contents(at: URL(string: "project://files/\(name)")!) == nil, "\(name)")
        }
        #expect(files.address(of: URL(fileURLWithPath: "/etc/hosts")) == nil)
        #expect(PreviewFiles.range("bytes=0-1", of: 10) == 0..<2 && PreviewFiles.range("bytes=4-", of: 10) == 4..<10 && PreviewFiles.range("bytes=4-99", of: 10) == 4..<10)
        #expect(PreviewFiles.range("bytes=10-", of: 10) == nil && PreviewFiles.range("bytes=-5", of: 10) == nil && PreviewFiles.range("bytes=5-2", of: 10) == 5..<6)
    }

    @Test(arguments: [
        ("3000", "http://localhost:3000"), (":8080", "http://localhost:8080"), ("localhost:5173/about?x=1", "http://localhost:5173/about?x=1"),
        ("http://0.0.0.0:8000/", "http://localhost:8000/"), ("https://127.0.0.1:8443", "https://127.0.0.1:8443"), ("[::1]:3000", "http://[::1]:3000"),
        ("app.localhost:3000", "http://app.localhost:3000"), ("HTTP://LOCALHOST:3000", "HTTP://LOCALHOST:3000"),
    ])
    func sitesOnThisMac(_ typed: String, _ address: String) throws {
        #expect(try PreviewTarget.parse(typed, folder: "/tmp") == .site(#require(URL(string: address))))
    }

    @Test(arguments: ["https://example.com", "http://localhost.example.com", "http://localhost@example.com", "http://127.0.0.1.example.com:80", "example.com:3000",
                      "javascript:alert(1)", "data:text/html,hi", "ftp://localhost/x", "file://server/x.html", "", "http://", "nothing.html", "/etc/hosts", "../", "out.html", ".env", "main.swift"])
    func nothingElse(_ typed: String) throws {
        let folder = try project()
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(throws: ToolError.self) { try PreviewTarget.parse(typed, folder: folder.path) }
    }

    @Test func filesInTheProject() throws {
        let folder = try project()
        defer { try? FileManager.default.removeItem(at: folder) }
        for (typed, file) in [("index.html", "index.html"), ("site", "site/index.html"), ("./site/", "site/index.html"), ("a page.html", "a page.html"),
                              (folder.path + "/index.html", "index.html"), (folder.appending(path: "a page.html").absoluteString, "a page.html")] {
            let target = try PreviewTarget.parse(typed, folder: folder.path)
            #expect(target.name(in: folder.path) == file, "\(typed)")
        }
        #expect(PreviewTarget.readable(for: folder.appending(path: "site/index.html"), folder: folder.path).lastPathComponent == folder.lastPathComponent)
        let home = URL(fileURLWithPath: NSHomeDirectory())
        #expect(PreviewTarget.readable(for: home.appending(path: "x/a.html"), folder: home.path).lastPathComponent == "x", "not your whole home folder")
        #expect(PreviewTarget.readable(for: home.appending(path: "x/a.html"), folder: "/").lastPathComponent == "x")
    }

    @Test func whereThePageMayGo() throws {
        func step(_ url: String, isPage: Bool = true, youClicked: Bool = false) throws -> PreviewTarget.Step {
            PreviewTarget.step(to: try #require(URL(string: url)), isPage: isPage, youClicked: youClicked)
        }
        #expect(try step("http://localhost:3000/next") == .show)
        #expect(try step("https://example.com") == .block && step("https://example.com", youClicked: true) == .openOutside)
        #expect(try step("https://maps.example.com", isPage: false) == .show)
        #expect(try step("file:///etc/hosts", youClicked: true) == .block && step("file:///etc/hosts", isPage: false) == .block)
        #expect(try step("project://files/b.html") == .show)
        #expect(try step("shortcuts://run-shortcut?name=x", youClicked: true) == .block)
        #expect(try step("data:text/html,x") == .block)
    }

    @Test func findsTheAddressAServerPrints() {
        let vite = "  \u{1B}[32m➜\u{1B}[39m  Local:   \u{1B}[36mhttp://localhost:\u{1B}[1m5173\u{1B}[22m/\u{1B}[39m\n  Network: use --host to expose"
        #expect(PreviewTarget.sites(in: vite) == ["http://localhost:5173"])
        #expect(PreviewTarget.sites(in: "Serving HTTP on 0.0.0.0 port 8000 (http://0.0.0.0:8000/) ...") == ["http://localhost:8000"])
        #expect(PreviewTarget.sites(in: "It's at **http://localhost:3000/about**, and `http://127.0.0.1:4000`.") == ["http://localhost:3000/about", "http://127.0.0.1:4000"])
        #expect(PreviewTarget.sites(in: "See https://example.com:3000/ and http://localhost").isEmpty)
        #expect(PreviewTarget.pages(in: ["src/", "docs/index.html", "about.html", "index.html", "a/node_modules/x/index.html", "readme.md"]) == ["index.html", "docs/index.html", "about.html"])
    }
}

@MainActor
@Suite("The preview page", .serialized, .timeLimit(.minutes(1)))
struct PreviewPageTests {
    private final class Project {
        let folder = FileManager.default.temporaryDirectory.appending(path: "preview-\(UUID().uuidString)", directoryHint: .isDirectory)
        init(_ files: [String: String]) throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for (name, text) in files { try Data(text.utf8).write(to: folder.appending(path: name)) }
        }
        deinit { try? FileManager.default.removeItem(at: folder) }
    }

    private static let shop = """
    <!doctype html><meta charset=utf-8><title>Shop</title><style>body{background:#c00;margin:0}</style>
    <h1>Welcome</h1><label>Name <input id=name></label><input type=password placeholder=Secret value=hunter2>
    <select aria-label=Size><option>Small<option>Large</select><label><input type=checkbox checked> Gift</label>
    <button onclick="document.querySelector('h1').innerText = 'Hello ' + document.querySelector('#name').value">Greet</button>
    <button disabled>Pay</button><button onclick="if (confirm('Sure?')) document.title = 'Gone'">Delete</button>
    <button onclick="missingFunction()">Break</button><button style="display:none">Hidden</button>
    <a href="https://example.com/away">Away</a><a href="next.html">Next</a>
    <form onsubmit="event.preventDefault(); document.title = 'Sent ' + this.q.value"><input name=q placeholder=Search></form>
    <script type=module src=more.js></script><script>console.log('ready', { a: 1 }); window.find = () => { throw 'mine' }; Promise.reject(new Error('later'))</script>
    """

    @Test func claudeCanOpenReadAndUseAPage() async throws {
        let project = try Project(["index.html": Self.shop, "next.html": "<title>Next</title><p>Second page</p>", "more.js": "console.info('module')"])
        let page = PreviewPage(folder: project.folder.path)
        await #expect(throws: ToolError.self) { _ = try await page.run(PreviewScripts.read) }
        try await page.open("index.html")
        #expect(page.title == "Shop" && page.problem == nil)
        #expect(page.console.contains { $0.text == #"ready {"a":1}"# } && page.console.contains { $0.text == "module" } && page.errorCount == 1)
        #expect(page.summary().contains("later") && page.summary().hasPrefix("Showing index.html, “Shop”."))

        let read = try await page.run(PreviewScripts.read), controls = try #require(read["controls"] as? [String])
        #expect((read["text"] as? String)?.contains("Welcome") == true)
        #expect(controls.contains("text field “Name”") && controls.contains("menu “Size” = Small") && controls.contains("checkbox “Gift” (on)") && controls.contains("button “Pay” (disabled)"))
        #expect(!controls.joined().contains("hunter2") && !controls.joined().contains("Hidden"))

        _ = try await page.act(PreviewScripts.type, ["target": "Name", "text": "Ada", "enter": false])
        let clicked = try await page.act(PreviewScripts.click, ["target": "greet"])
        #expect(clicked["found"] as? String == "button “Greet”")
        let greeted = try await page.run(PreviewScripts.read)["text"] as? String
        #expect(greeted?.contains("Hello Ada") == true)
        _ = try await page.act(PreviewScripts.type, ["target": "Search", "text": "tea", "enter": true])
        #expect(page.title == "Sent tea")
        _ = try await page.act(PreviewScripts.type, ["target": "Size", "text": "large", "enter": false])
        _ = try await page.act(PreviewScripts.click, ["target": "Delete"])
        #expect(page.title == "Gone" && page.console.last?.text.contains("Sure?") == true)

        let before = page.lastLine
        _ = try await page.act(PreviewScripts.click, ["target": "Break"])
        #expect(page.summary(since: before).contains("missingFunction") && !page.summary(since: before).contains("later"))
        for target in ["Pay", "Nowhere", "#nothing"] {
            await #expect(throws: ToolError.self, "\(target)") { _ = try await page.act(PreviewScripts.click, ["target": target]) }
        }
        await #expect(throws: ToolError.self) { _ = try await page.act(PreviewScripts.type, ["target": "Greet", "text": "x", "enter": false]) }

        _ = try await page.act(PreviewScripts.click, ["target": "Away"])
        #expect(page.blocked?.host() == "example.com" && page.title == "Gone", "Claude's clicks never open your browser")
        _ = try await page.act(PreviewScripts.click, ["target": "Next"])
        #expect(page.title == "Next" && page.canGoBack && page.errorCount == 0)
        #expect(page.target?.name(in: project.folder.path) == "next.html")
    }

    @Test("A page stuck in a script that never ends doesn't keep Claude waiting, and another page opens after it")
    func aStuckPage() async throws {
        let project = try Project(["index.html": "<title>Stuck</title><button onclick='while (true) {}'>Loop</button>", "fine.html": "<title>Fine</title><p>Hello</p>"])
        let page = PreviewPage(folder: project.folder.path)
        try await page.open("index.html")
        page.patience = .seconds(1)
        _ = try? await page.act(PreviewScripts.click, ["target": "Loop"])
        await #expect(throws: ToolError.self) { _ = try await page.run(PreviewScripts.read) }
        await #expect(throws: ToolError.self) { try await page.picture() }
        page.patience = .seconds(15)
        try await page.open("fine.html")
        #expect(page.title == "Fine")
        let read = try await page.run(PreviewScripts.read)["text"] as? String
        #expect(read?.contains("Hello") == true && page.problem == nil)
    }

    @Test func claudeCanSeeIt() async throws {
        let project = try Project(["index.html": Self.shop])
        let page = PreviewPage(folder: project.folder.path)
        await #expect(throws: ToolError.self) { try await page.picture() }
        try await page.open("index.html")
        for width in [CGFloat?.none, 390] {
            page.width = width
            let picture = try #require(NSBitmapImageRep(data: try await page.picture()))
            #expect(page.webView.bounds.width == width ?? 1280)
            let color = try #require(picture.colorAt(x: picture.pixelsWide - 10, y: picture.pixelsHigh - 10)?.usingColorSpace(.sRGB))
            #expect(color.redComponent > 0.6 && color.greenComponent < 0.3, "the page's red, not an empty picture: \(color)")
        }
    }

    @Test func aFileCannotReadOutsideTheProject() async throws {
        let outside = try Project(["secret.html": "<title>secret</title>"])
        let project = try Project(["index.html": """
        <title>Page</title><iframe src="\(outside.folder.appending(path: "secret.html").absoluteString)"></iframe>
        <script>fetch('\(outside.folder.appending(path: "secret.html").absoluteString)').then(r => r.text()).then(t => document.title = t).catch(() => {});
        setTimeout(() => location = '\(outside.folder.appending(path: "secret.html").absoluteString)', 50)</script>
        """])
        let page = PreviewPage(folder: project.folder.path)
        try await page.open("index.html")
        #expect(page.title == "Page")
        #expect(page.target?.name(in: project.folder.path) == "index.html")
    }

    @Test func waitsForAServerThatIsStillStarting() async throws {
        let port = testListenerPort(), page = PreviewPage(folder: "/tmp")
        await #expect(throws: ToolError.self) { try await page.open("\(port)", patience: .zero) }
        #expect(page.problem == "Nothing is running at localhost:\(port)." && !page.needsItsServer)
        let starting = Task {
            try await Task.sleep(for: .milliseconds(700))
            return try TinySite(port: port, status: "404 Not Found", body: "<title>Late</title><p>Not here</p>")
        }
        try await page.open("localhost:\(port)/missing")
        let server = try await starting.value
        #expect(page.title == "Late" && page.problem == nil)
        #expect(page.summary().contains("the server answered 404"))
        #expect(!page.needsItsServer, "nobody has looked at it yet")
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 400))
        page.appear(in: view)
        #expect(page.webView.superview === view && page.webView.frame == view.bounds && page.needsItsServer)
        page.disappear(from: view)
        #expect(page.webView.superview !== view && page.needsItsServer, "for a while after you looked")
        withExtendedLifetime(server) {}
    }

    @Test func theChatLetsGoOfIt() async throws {
        let chat = Conversation(id: "a", sessionId: "a", cwd: "/tmp", title: "a")
        weak var page = chat.previewPage()
        #expect(page != nil && chat.preview === page)
        chat.unload()
        for _ in 0..<50 where page != nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(page == nil)
    }
}

/// Answers every request the same way.
private final class TinySite: @unchecked Sendable {
    private let listener: NWListener

    init(port: UInt16, status: String, body: String) throws {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: try #require(NWEndpoint.Port(rawValue: port)))
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { _, _, _, _ in
                let answer = "HTTP/1.1 \(status)\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                connection.send(content: Data(answer.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        listener.start(queue: .global())
    }

    deinit { listener.cancel() }
}
