import AppKit
import Foundation
import Network
import SwiftUI
import Testing
@testable import AgentXKit

/// Claude's answers can quote a web page or an email. Showing one must never fetch anything: a picture's
/// address could carry your data out ("![](https://example.com/?q=…)"), with nothing to approve.
@MainActor
@Suite("Pictures in answers")
struct MarkdownImageTests {
    @Test func showingAnAnswerLoadsNothing() async throws {
        let server = try CountingServer()
        let base = "http://127.0.0.1:\(try await server.port())"
        let text = """
        Here you go.

        ![chart](\(base)/block.png?data=secret)

        A line with ![dot](\(base)/inline.png?data=secret) inside.

        [![linked](\(base)/linked.png)](https://example.com)
        """
        let window = NSWindow(contentRect: NSRect(x: -5_000, y: -5_000, width: 600, height: 600), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MarkdownText(text: text).frame(width: 600, height: 600))
        window.orderFrontRegardless()
        defer { window.close() }
        for _ in 0..<15 {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(server.count == 0)
    }

    @Test func aPictureSaysWhereItIs() {
        #expect(WebPicturePlaceholder.label(for: URL(string: "https://example.com/a.png?q=1")) == "Picture on example.com")
        #expect(WebPicturePlaceholder.label(for: URL(string: "data:image/png;base64,AA==")) == "Picture")
        #expect(WebPicturePlaceholder.label(for: nil) == "Picture")
    }

    @Test(arguments: [
        ("https://example.com", OutsideLink.Action.open), ("HTTP://example.com", .open), ("mailto:a@example.com", .open),
        ("file:///Applications/Calculator.app", .reveal("/Applications/Calculator.app")),
        ("file://localhost/tmp/a.command", .reveal("/tmp/a.command")),
        ("file://server.example/share/a.pdf", .ignore), ("src/main.swift", .ignore), ("#top", .ignore),
        ("shortcuts://run-shortcut?name=Send", .ask), ("agentx://stop", .ask), ("smb://server.example/share", .ask),
        ("x-apple.systempreferences:com.apple.preference.security", .ask), ("javascript:alert(1)", .ask),
    ])
    func linksOpenOnlyWhatsSafe(_ link: String, _ action: OutsideLink.Action) throws {
        #expect(OutsideLink.action(for: try #require(URL(string: link))) == action)
    }

    @Test func downloadsAreMarkedAsDownloaded() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("agentx-download-\(UUID().uuidString).command")
        try Data("echo hi".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        ClaudeWebController.markDownloaded(file)
        let properties = try URL(fileURLWithPath: file.path).resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties
        #expect(properties?[kLSQuarantineAgentNameKey as String] as? String == "AgentX")
    }
}

/// Counts connections on a port of this Mac.
private final class CountingServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "counting-server")
    private var connections = 0
    var count: Int { queue.sync { connections } }

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            self?.connections += 1
            connection.cancel()
        }
        listener.start(queue: queue)
    }

    deinit { listener.cancel() }

    func port() async throws -> UInt16 {
        for _ in 0..<100 {
            if let port = queue.sync(execute: { listener.port?.rawValue }), port != 0 { return port }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw CancellationError()
    }
}
