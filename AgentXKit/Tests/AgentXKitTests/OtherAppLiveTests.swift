import AppKit
import Foundation
import Testing
@testable import AgentXKit

/// Uses a real app through Accessibility. Only scripts/test-other-apps.sh runs it, which builds and opens that app.
@MainActor
@Suite("Using another app for real", .enabled(if: ProcessInfo.processInfo.environment["AGENTX_FIXTURE_APP"] == "1"), .serialized, .timeLimit(.minutes(1)))
struct OtherAppLiveTests {
    private let control = AppControl()

    /// As Claude: checked first, and only run if that's fine or `youSay` yes.
    private func step(_ tool: String, _ values: JSONValue, youSay yes: Bool? = nil) async throws -> String {
        let args = ToolArguments(values: values)
        switch await control.check(tool, args, chat: "c") {
        case .allow: #expect(yes == nil, "\(tool) \(values) should have asked")
        case .ask(let reason):
            guard let yes else { Issue.record("\(tool) \(values) asked: \(reason)"); throw ToolError(reason) }
            guard yes else { throw ToolError("The user declined") }
        case .deny(let reason): throw ToolError(reason)
        }
        return try await control.run(tool, args, chat: "c").text
    }

    private func number(_ name: String, in text: String) throws -> Int {
        let line = try #require(text.split(separator: "\n").first { $0.contains(name) && $0.hasPrefix("[") }, "no \(name) in:\n\(text)")
        return try #require(Int(line.dropFirst().prefix { $0.isNumber }))
    }

    @Test func aWholeJob() async throws {
        let front = NSWorkspace.shared.frontmostApplication
        let window = try await step("app_use", ["app": "Fixture"], youSay: true)
        #expect(window.contains("window “Fixture”") && window.contains("Ready") && window.contains("row “Milk”") && window.contains("checkbox “Pinned” (off)"), "\(window)")
        #expect(!window.contains("hunter2") && window.contains("the user's to fill in"))
        #expect(control.apps(in: "c").map(\.name) == ["Fixture"])

        // Fill in a field and press a harmless button.
        let title = try number("“Title”", in: window), add = try number("“Add”", in: window)
        #expect(try await step("app_type", ["app": "Fixture", "item": .number(Double(title)), "name": "Title", "text": "Bread"]).contains("Bread"))
        let added = try await step("app_click", ["app": "Fixture", "item": .number(Double(add)), "name": "Add"])
        #expect(added.contains("4 notes") && added.contains("row “Bread”"), "\(added)")

        // Long text goes in at the cursor, with line breaks.
        let body = try number("“Body”", in: window)
        for text in ["Hello\n", "there"] { _ = try await step("app_type", ["app": "Fixture", "item": .number(Double(body)), "name": "Body", "text": .string(text)]) }
        #expect(try await step("app_read", ["app": "Fixture", "find": "Hello"]).contains("Hello there"))

        // Sending asks, and nothing is sent without a yes.
        let send = try number("“Send”", in: window), press: JSONValue = ["app": "Fixture", "item": .number(Double(send)), "name": "Send"]
        await #expect(throws: ToolError.self) { _ = try await step("app_click", press, youSay: false) }
        // The card shows what would be sent.
        guard case .ask(let reason) = await control.check("app_click", ToolArguments(values: press), chat: "c") else { Issue.record("Send didn't ask"); return }
        #expect(reason.contains("Hello there"), "\(reason)")
        #expect(!(try await step("app_read", ["app": "Fixture"])).contains("Sent:"))
        #expect(try await step("app_click", press, youSay: true).contains("Sent: Hello there"))
        // The yes was for once.
        await #expect(throws: ToolError.self) { _ = try await control.run("app_click", ToolArguments(values: press), chat: "c") }

        // Its name has to be right: that's what the card shows.
        await #expect(throws: ToolError.self) { _ = try await step("app_click", ["app": "Fixture", "item": .number(Double(send)), "name": "Add"]) }
        #expect(try await step("app_click", ["app": "Fixture", "item": .number(Double(number("button (no name)", in: window))), "name": "no name"], youSay: true).contains("Mystery"))
        let secret = try number("“Passcode”", in: window)
        for tool in ["app_type", "app_click"] {
            await #expect(throws: ToolError.self) { _ = try await step(tool, ["app": "Fixture", "item": .number(Double(secret)), "name": "Passcode", "text": "x"]) }
        }

        // Menus, a question, and answering it.
        #expect(try await step("app_read", ["app": "Fixture", "menus": true]).contains("File > New Note"))
        #expect(try await step("app_menu", ["app": "Fixture", "command": "File > New Note"]).contains("5 notes"))
        let asking = try await step("app_menu", ["app": "Fixture", "command": "File > Delete Note"], youSay: true)
        #expect(asking.contains("Remove this note?") && asking.contains("waits for an answer"), "\(asking)")
        await #expect(throws: ToolError.self) { _ = try await step("app_click", ["app": "Fixture", "item": .number(Double(number("“OK”", in: asking))), "name": "OK"], youSay: false) }
        #expect(try await step("app_key", ["app": "Fixture", "key": "escape"]).contains("Kept"))

        // Choosing a row, and a menu button.
        #expect(try await step("app_click", ["app": "Fixture", "item": .number(Double(number("row “Eggs”", in: window))), "name": "Eggs"]).contains("row “Eggs” (selected)"))
        let opened = try await step("app_click", ["app": "Fixture", "item": .number(Double(number("“Color”", in: window))), "name": "Color"])
        #expect(try await step("app_click", ["app": "Fixture", "item": .number(Double(number("menu item “Green”", in: opened))), "name": "Green"]).contains("Green"))

        #expect(NSWorkspace.shared.frontmostApplication == front, "none of this took the front from what you were using")
        control.stop(chat: "c")
        await #expect(throws: ToolError.self) { _ = try await step("app_read", ["app": "Fixture"]) }
    }
}
