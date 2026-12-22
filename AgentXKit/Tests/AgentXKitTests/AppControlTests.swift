import Foundation
import Testing
@testable import AgentXKit

@Suite("Using other apps: the rules")
struct AppRulesTests {
    @Test func someAppsAreNeverUsed() {
        func isNever(_ id: String?) -> Bool { if case .never = AppRules.access(to: id, named: "X") { true } else { false } }
        for id in ["com.apple.Terminal", "com.googlecode.iterm2", "com.apple.ScriptEditor2", "com.microsoft.VSCode", "com.jetbrains.intellij", "com.apple.systempreferences", "com.apple.Passwords",
                   "com.1password.1password", "com.anthropic.claudefordesktop", "dev.agentx.AgentX", "dev.agentx.AgentX.dev", "com.apple.finder", "com.apple.SecurityAgent", "com.apple.shortcuts", "", nil] {
            #expect(isNever(id), "\(id ?? "nil")")
        }
        for id in ["com.google.Chrome", "com.apple.Safari", "org.mozilla.firefox", "company.thebrowser.Browser"] { #expect(AppRules.access(to: id, named: "X") == .readOnly, "\(id)") }
        for id in ["com.apple.Notes", "com.tinyspeck.slackmacgap", "com.apple.iCal"] { #expect(AppRules.access(to: id, named: "X") == .full, "\(id)") }
    }

    private func asks(_ verdict: AppRules.Verdict) -> Bool { if case .ask = verdict { true } else { false } }

    @Test func buttonsThatMatterAsk() {
        func click(_ label: String?, _ role: String = "AXButton", inDialog: Bool = false) -> AppRules.Verdict { AppRules.click(role: role, label: label, inDialog: inDialog, app: "X") }
        for label in ["Send", "Delete note", "Pay now", "Move to Bin", "Sign In", "Don’t Save", "Reply All", "Allow", nil, "", "Senden 你好", "送信"] { #expect(asks(click(label)), "\(label ?? "nil")") }
        for label in ["New Note", "Bold", "Show Sidebar", "7", "+", "Next"] { #expect(click(label) == .fine, "\(label)") }
        #expect(click("Send invoice to Sam", "AXRow") == .fine && click("Order number", "AXTextField") == .fine, "choosing a row or a field does nothing by itself")
        #expect(asks(click("OK", inDialog: true)) && asks(click("Save", inDialog: true)))
        #expect(click("Cancel", inDialog: true) == .fine && click("Not Now", inDialog: true) == .fine)
        #expect(click(nil, "AXSecureTextField") == .never(AppRules.passwords))
        #expect(!AppRules.canJudge("Close", languages: ["de-DE"]) && AppRules.canJudge("12", languages: ["de-DE"]) && AppRules.canJudge("Close", languages: ["en-IN"]))
    }

    @Test func menusAndKeysAsk() {
        #expect(AppRules.menu(["File", "New Note"], app: "X") == .fine && AppRules.menu(["Send", "New Note"], app: "X") == .fine)
        for path in [["Edit", "Delete"], ["File", "Share", "Mail"], ["Edit", "Paste"], ["Edit", "Paste and Match Style"], ["X", "Quit X"], ["File", "Empty Trash…"]] { #expect(asks(AppRules.menu(path, app: "X")), "\(path)") }
        #expect(AppRules.menu(["Notes", "Services", "Run Script"], app: "X") == .never("Services belong to other apps."))

        func key(_ key: AppRules.Key, _ role: String?, search: Bool = false, button: String? = nil, dialog: Bool = false, app: String = "com.tinyspeck.slackmacgap") -> AppRules.Verdict {
            AppRules.key(key, focusedRole: role, isSearch: search, defaultButton: button, inDialog: dialog, bundleID: app, app: "X")
        }
        #expect(asks(key(.return, "AXTextArea")) && key(.return, "AXTextArea", app: "com.apple.Notes") == .fine, "Return sends in a chat app, and starts a line in Notes")
        #expect(key(.return, "AXTextField", search: true) == .fine && asks(key(.return, "AXTextField")) && asks(key(.return, nil)))
        #expect(asks(key(.return, "AXTextField", button: "Delete")) && key(.return, "AXTextField", button: "Next") == .fine && asks(key(.return, nil, button: "OK", dialog: true)))
        #expect(key(.return, "AXSecureTextField") == .never(AppRules.passwords))
        #expect(key(.delete, "AXTextArea") == .fine && asks(key(.delete, "AXTable")) && key(.escape, nil) == .fine && key(.down, "AXTable") == .fine)
    }

    @Test func whatAppsShowIsTidiedAndSecretsStayOut() {
        #expect(AppWindow.shown("  a\n\n b ") == "a b")
        #expect(AppWindow.shown("password: hunter22").hasPrefix("(not shown"))
        #expect(AppWindow.shown(String(repeating: "x", count: 500)).count == 401)
    }
}

@MainActor
@Suite("Using other apps: permission")
struct AppControlTests {
    private func args(_ values: JSONValue) -> ToolArguments { ToolArguments(values: values) }

    @Test func nothingHappensInAnAppYouHaventAllowed() async {
        let control = AppControl()
        control.isTrusted = { true }
        guard case .deny(let reason) = await control.check("app_read", args(["app": "Notes"]), chat: "a") else { Issue.record("not denied"); return }
        #expect(reason.contains("app_use"))
        await #expect(throws: ToolError.self) { _ = try await control.run("app_click", args(["app": "Notes", "item": 1, "name": "Send"]), chat: "a") }
        // Even the first step runs only after you were asked.
        await #expect(throws: ToolError.self) { _ = try await control.run("app_use", args(["app": "TextEdit"]), chat: "a") }
        #expect(control.apps(in: "a").isEmpty)
    }

    @Test func usingAnAppAsksAndSomeAreRefused() async {
        let control = AppControl()
        control.isTrusted = { true }
        for app in ["TextEdit", "com.apple.TextEdit"] {
            guard case .ask = await control.check("app_use", args(["app": .string(app)]), chat: "a") else { Issue.record("\(app) didn't ask"); continue }
        }
        for app in ["Terminal", "System Settings", "Finder", "No Such App 123", "../../tmp/x", ""] {
            guard case .deny = await control.check("app_use", args(["app": .string(app)]), chat: "a") else { Issue.record("\(app) wasn't refused"); continue }
        }
        control.isTrusted = { false }
        guard case .deny(let reason) = await control.check("app_use", args(["app": "TextEdit"]), chat: "a") else { Issue.record("not denied"); return }
        #expect(reason.contains("Accessibility"))
    }

    @Test func onlyMacChatsGetThere() async {
        #expect(await AppTools.check(name: "app_read", arguments: ["app": "Notes"], handle: nil)["decision"]?.string == "deny")
        #expect(await AppTools.check(name: "mail_send", arguments: [:], handle: nil)["decision"]?.string == "deny")
        #expect(MacToolbox.tools.filter(\.isChecked).map(\.name) == ["app_use", "app_read", "app_look", "app_click", "app_type", "app_key", "app_menu"])
        #expect(MacToolbox.tools.filter(\.isChecked).allSatisfy { $0.attendedOnly && $0.untrustedSource != nil && !$0.forCoding })
    }

    @Test func cardsSayWhatHappens() {
        func said(_ tool: String, _ input: JSONValue) -> String {
            let request = ToolPresentation.request(name: "mcp__agentx__\(tool)", input: input, cwd: nil)
            #expect(!ToolPresentation.leavesOut(name: "mcp__agentx__\(tool)", input: input, cwd: nil), "\(tool)")
            return [request.title, request.detail].compactMap { $0 }.joined(separator: " ")
        }
        #expect(said("app_use", ["app": "Notes"]) == "Use Notes")
        #expect(said("app_click", ["app": "Mail", "item": 4, "name": "Send"]) == "Click “Send” in Mail")
        #expect(said("app_key", ["app": "Slack", "key": "return"]) == "Press Return in Slack")
        #expect(said("app_menu", ["app": "Notes", "command": "Edit > Delete"]) == "Choose Edit > Delete in Notes")
    }
}
