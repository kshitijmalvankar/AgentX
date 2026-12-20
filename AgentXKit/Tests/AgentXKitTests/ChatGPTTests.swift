import Foundation
import Testing
@testable import AgentXKit

@Suite("ChatGPT: finding Codex")
struct CodexLocatorTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("codex-\(UUID().uuidString)", isDirectory: true)

    private func file(_ path: String, _ bytes: [UInt8]) throws -> String {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(bytes).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url.resolvingSymlinksInPath().path
    }
    private let program: [UInt8] = [0xCF, 0xFA, 0xED, 0xFE, 0, 0]

    @Test func npmsScriptLeadsToTheProgramItself() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        #if arch(arm64)
        let vendor = "lib/node_modules/@openai/codex/node_modules/@openai/codex-darwin-arm64/vendor/aarch64-apple-darwin/bin"
        #else
        let vendor = "lib/node_modules/@openai/codex/node_modules/@openai/codex-darwin-x64/vendor/x86_64-apple-darwin/bin"
        #endif
        let script = try file("lib/node_modules/@openai/codex/bin/codex.js", Array("#!/usr/bin/env node".utf8))
        let codex = try file("\(vendor)/codex", program)
        let helper = try file("\(vendor)/codex-code-mode-host", program)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("bin/codex").path, withDestinationPath: script)

        var checked: [String] = []
        let found = CodexLocator.find(shellPath: root.appendingPathComponent("bin").path, home: root.path) { checked.append($0); return .verified(team: "x") }
        #expect(found == .ready(path: codex))
        #expect(checked == [codex, helper], "the helper it starts is checked too")

        let bad = CodexLocator.find(shellPath: root.appendingPathComponent("bin").path, home: root.path) {
            $0 == helper ? .failed("not signed by OpenAI") : .verified(team: "x")
        }
        #expect(bad == .untrusted(path: helper, why: "not signed by OpenAI"))
    }

    @Test func aScriptCalledCodexIsNotCodex() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try file("bin/codex", Array("#!/bin/sh\necho hi".utf8))
        #expect(CodexLocator.program(behind: root.appendingPathComponent("bin/codex").path) == nil)
    }
}

@MainActor
@Suite("ChatGPT: account and chats")
struct ChatGPTTests {
    private func store() -> ChatGPTStore {
        ChatGPTStore(client: AgentClient(), defaults: UserDefaults(suiteName: "chatgpt-\(UUID().uuidString)")!)
    }
    private func status(used: Double, allowed: Bool = true) -> JSONValue {
        ["signedIn": true, "plan": "go", "email": "me@example.com",
         "models": [["value": "gpt-x", "displayName": "GPT X", "supportedEffortLevels": ["low", "high"]]],
         "usage": ["allowed": .bool(allowed), "reached": false, "windows": [["minutes": 43200, "usedPercent": .number(used), "resetsAt": 1_800_000_000]]]]
    }

    @Test func readsThePlanModelsAndUsage() {
        let s = store()
        s.apply(status: status(used: 12))
        #expect(s.isSignedIn && s.planLabel == "ChatGPT Go" && s.models.map(\.value) == ["gpt-x"])
        #expect(s.usage?.windows.first?.label == "ChatGPT this month" && s.usage?.windows.first?.fraction == 0.12)
        #expect(!s.isOut)
        s.apply(usage: ["allowed": false, "windows": []])
        #expect(s.isOut)
        s.apply(status: ["signedIn": false])
        #expect(!s.isSignedIn && s.email == nil && s.usage == nil && !s.isOut && s.planLabel == "ChatGPT")
    }

    @Test func windowsAreNamedByTheirLength() {
        #expect([300, 1440, 10080, 43200, 0].map(ChatGPTStore.windowName) == ["this session", "today", "this week", "this month", "limit"])
        let far = UsageWindow(id: "x", label: "x", fraction: 0, resetsAt: Date(timeIntervalSinceNow: 20 * 86_400))
        #expect(far.resetLabel?.contains(":") == false, "a date, not a weekday and time: \(far.resetLabel ?? "")")
    }

    @Test func onlyOpenAIsSignInPageOpens() {
        #expect(ChatGPTStore.signInPage("https://auth.openai.com/oauth/authorize?x=1") != nil)
        for bad in ["http://auth.openai.com/x", "https://auth.openai.com.evil.com/x", "https://evil.com/auth.openai.com", "file:///etc/hosts", "https://auth.openai.com@evil.com/", ""] {
            #expect(ChatGPTStore.signInPage(bad) == nil, "\(bad)")
        }
    }

    @Test func chatGPTGetsTheMessageAndNothingAboutYou() {
        let sessions = SessionStore(client: AgentClient())
        sessions.assistantInstructions = "INSTRUCTIONS"
        sessions.memoryPrompt = { "MEMORIES" }
        let gpt = Conversation(id: "a", kind: .assistant, engine: .chatgpt, sessionId: nil, cwd: AssistantWorkspace.path, title: "t")
        gpt.taint = "a web page"
        let sent = sessions.startParameters(for: gpt, text: "hi")
        #expect(Set(sent.object?.keys.map { $0 } ?? []) == ["engine", "prompt", "images", "resume", "claude", "model", "effort"])
        #expect(!sent.prettyPrinted().contains("MEMORIES") && !sent.prettyPrinted().contains(NSHomeDirectory()))
        let claude = Conversation(id: "b", kind: .assistant, sessionId: nil, cwd: AssistantWorkspace.path, title: "t")
        #expect(sessions.startParameters(for: claude, text: "hi")["appendSystemPrompt"]?.string?.contains("MEMORIES") == true)
    }

    @Test func chatsSitInTheSameListAndKeepTheirEngine() throws {
        let json: JSONValue = ["sessionId": "a", "summary": "A fox", "lastModified": 1, "cwd": "/somewhere", "engine": "chatgpt"]
        let summary = try json.decode(SessionSummary.self)
        #expect(summary.isAssistant && summary.engine == .chatgpt)
        #expect(SessionStore(client: AgentClient()).open(summary).engine == .chatgpt)
        let old = try (["sessionId": "b", "summary": "x", "lastModified": 1, "cwd": "/p"] as JSONValue).decode(SessionSummary.self)
        #expect(!old.isAssistant && old.engine == nil)
    }

    @Test func picturesAndWhoSaidWhatAreShown() {
        var t = TranscriptBuilder()
        t.add(["type": "user", "engine": "chatgpt", "message": ["content": "draw a fox"]])
        t.add(["type": "assistant", "engine": "chatgpt", "uuid": "1", "message": ["content": [["type": "tool_use", "id": "p", "name": "MakePicture", "input": [:]]]]], live: true)
        t.add(["type": "user", "engine": "chatgpt", "uuid": "2", "message": ["content": [["type": "tool_result", "tool_use_id": "p", "content": "ok"]]]], live: true)
        t.add(["type": "assistant", "engine": "chatgpt", "uuid": "3", "message": ["content": [["type": "picture", "path": "/x/fox.png", "description": "A fox"]]]], live: true)
        t.add(["type": "system", "subtype": "notice", "engine": "chatgpt", "text": "You stopped ChatGPT."], live: true)
        #expect(t.items.map(\.kind).contains(.picture(path: "/x/fox.png", description: "A fox")))
        #expect(t.items.last?.kind == .notice("You stopped ChatGPT.", isError: false))
        let marks = t.items.indices.map { TranscriptView.isFirst(t.items[$0], after: $0 == 0 ? nil : t.items[$0 - 1]) }
        #expect(marks == [false, true, false, false], "its name once, above the first thing it did")
        var claude = TranscriptBuilder()
        claude.add(["type": "assistant", "message": ["content": "hi"]])
        #expect(!TranscriptView.isFirst(claude.items[0], after: nil))
    }

    @Test func onlyPicturesChatGPTMadeAreOpened() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("gpt-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let files = ChatGPTFiles(home: home)
        let id = "01a29410-a024-7672-8441-3e355c26ba07"
        let picture = files.pictures.appendingPathComponent("\(id)/fox.png")
        let rollout = home.appendingPathComponent("sessions/2026/12/20/rollout-2026-12-20T14-00-00-\(id).jsonl")
        let other = home.appendingPathComponent("sessions/2026/12/20/rollout-2026-12-20T14-00-00-\(UUID().uuidString.lowercased()).jsonl")
        let chat = files.chats.appendingPathComponent("\(id).jsonl")
        for url in [picture, rollout, other, chat] {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
        }
        let link = files.pictures.appendingPathComponent("\(id)/link.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: chat)
        #expect(files.picture(at: picture.path) != nil)
        for bad in [link.path, chat.path, "/etc/hosts", files.pictures.path + "/../chats/\(id).jsonl", files.pictures.path + "/../../x.png"] {
            #expect(files.picture(at: bad) == nil, "\(bad)")
        }
        let found = Set(files.locate(id).map { $0.resolvingSymlinksInPath().lastPathComponent })
        #expect(found == [chat.lastPathComponent, rollout.lastPathComponent, id], "the chat, Codex's copy and its pictures, not another chat's")
        #expect(files.locate("../..").isEmpty)
        #expect(PictureView.fileName(for: "A small, charming watercolor: a fox / sitting and reading") == "A small charming watercolor a fox sitting")
        #expect(PictureView.fileName(for: "") == "ChatGPT picture")
    }
}
