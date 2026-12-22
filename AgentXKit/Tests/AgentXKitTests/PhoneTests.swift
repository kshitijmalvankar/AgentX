import Foundation
import Testing
@testable import AgentXKit

@Suite("Chats on your phone", .timeLimit(.minutes(1)))
@MainActor
struct PhoneTests {
    private struct Refused: LocalizedError { var errorDescription: String? { "not signed in" } }
    private final class Engine { var calls: [String] = []; var refuses = false; var handles = 0 }

    private func setUp(_ sync: PhoneSync = .picked) -> (SessionStore, Engine, ScratchDefaults) {
        let client = AgentClient(), store = SessionStore(client: client), engine = Engine(), scratch = ScratchDefaults()
        scratch.defaults.set(sync.rawValue, forKey: PhoneSync.key)
        store.phoneDefaults = scratch.defaults
        client.standIn = { method, params in
            switch method {
            case "session.start":
                engine.handles += 1
                engine.calls.append("start \(params["prompt"]?.string ?? "")")
                return ["handle": .string("h\(engine.handles)")]
            case "session.phone":
                if engine.refuses { throw Refused() }
                engine.calls.append("phone \(params["on"]?.bool == true ? "on" : "off") \(params["name"]?.string ?? "")")
                return params["on"]?.bool == true ? ["url": "https://claude.ai/code/session_1"] : [:]
            case "session.close":
                engine.calls.append("close \(params["handle"]?.string ?? "")")
                Task { @MainActor in store.handleNotification("session.ended", params: ["handle": params["handle"] ?? .null]) }
                return [:]
            default: return [:]
            }
        }
        return (store, engine, scratch)
    }
    private func chat(_ id: String, _ kind: ConversationKind = .coding, in store: SessionStore, live: Bool = false) -> Conversation {
        let c = Conversation(id: id, kind: kind, sessionId: id, cwd: "/tmp", title: "About \(id)")
        c.historyLoaded = true
        if live { c.liveHandle = "live-\(id)"; c.liveState = .idle }
        store.insert(c)
        return c
    }
    private func settle(_ done: () -> Bool) async { for _ in 0..<200 where !done() { try? await Task.sleep(for: .milliseconds(5)) } }

    @Test func aChatGoesOnYourPhoneWithoutAMessageAndComesOffAgain() async {
        let (store, engine, scratch) = setUp()
        defer { scratch.remove() }
        let c = chat("a", in: store)
        await store.setPhone(true, for: c)
        #expect(engine.calls == ["start ", "phone on About a"], "the same session, with nothing sent")
        #expect(c.phone == .on && c.phoneURL?.host() == "claude.ai" && c.isLive)
        await store.setPhone(true, for: c)
        #expect(engine.calls.count == 2)

        store.handleNotification("session.phone", params: ["handle": "h1", "state": "lost", "detail": "gone"])
        #expect(c.phone == .lost("gone"))
        await store.reconnectPhone(c)
        #expect(c.phone == .on)
        await store.setPhone(false, for: c)
        #expect(c.phone == .off && c.phoneURL == nil && engine.calls.last == "phone off About a")
    }

    @Test func theSettingDecidesUnlessYouDid() async {
        let (store, _, scratch) = setUp(.sessions)
        defer { scratch.remove() }
        let session = chat("s", in: store), mac = chat("m", .assistant, in: store), gpt = Conversation(id: "g", engine: .chatgpt, sessionId: "g", cwd: "/", title: "g")
        #expect(PhoneSync.sessions.wants(session) && !PhoneSync.sessions.wants(mac) && PhoneSync.everything.wants(mac))
        #expect(!PhoneSync.everything.wants(gpt) && !PhoneSync.picked.wants(session))
        mac.automationRunID = UUID()
        #expect(!PhoneSync.everything.wants(mac), "automations run by themselves")
        session.wantsPhone = false
        #expect(!PhoneSync.everything.wants(session))
        mac.automationRunID = nil
        mac.wantsPhone = true
        #expect(PhoneSync.picked.wants(mac))
    }

    @Test func sessionsGoThereAsTheyStartAndFollowTheSetting() async {
        let (store, engine, scratch) = setUp(.sessions)
        defer { scratch.remove() }
        let c = chat("a", in: store, live: true), mac = chat("m", .assistant, in: store, live: true)
        for id in ["a", "m"] { store.handleNotification("session.started", params: ["handle": .string("live-\(id)"), "sessionId": .string(id)]) }
        await settle { c.phone == .on }
        #expect(c.phone == .on && mac.phone == .off)
        scratch.defaults.set(PhoneSync.everything.rawValue, forKey: PhoneSync.key)
        await store.applyPhoneSync()
        #expect(mac.phone == .on)
        scratch.defaults.set(PhoneSync.picked.rawValue, forKey: PhoneSync.key)
        await store.applyPhoneSync()
        #expect(c.phone == .off && mac.phone == .off && engine.calls.count == 4)
    }

    @Test func aRefusalIsSaidOnce() async {
        let (store, engine, scratch) = setUp(.sessions)
        defer { scratch.remove() }
        engine.refuses = true
        let c = chat("a", in: store, live: true)
        await store.applyPhoneSync()
        #expect(c.phone == .off && c.error?.contains("not signed in") == true)
        c.error = nil
        store.handleNotification("session.started", params: ["handle": "live-a", "sessionId": "a"])
        try? await Task.sleep(for: .milliseconds(50))
        #expect(c.error == nil, "not again with every message")
    }

    @Test func messagesFromThePhoneShowInTheChat() async {
        let (store, _, scratch) = setUp()
        defer { scratch.remove() }
        let c = chat("a", in: store, live: true)
        let prompt: JSONValue = ["handle": "live-a", "prompts": [["uuid": "p1", "text": "from the phone"]], "late": false]
        store.handleNotification("session.prompt", params: prompt)
        store.handleNotification("session.prompt", params: prompt)
        #expect(c.items.map(\.kind) == [.user("from the phone")])
    }

    @Test func onlyTheLastFewWaitForYourPhone() async {
        let (store, engine, scratch) = setUp()
        defer { scratch.remove() }
        store.idleProcessTimeout = .milliseconds(20)
        var chats: [Conversation] = []
        for i in 0..<7 {
            let c = chat("c\(i)", in: store, live: true)
            c.phone = .on
            c.liveState = .running
            chats.append(c)
        }
        for c in chats {
            store.handleNotification("session.state", params: ["handle": .string(c.liveHandle!), "state": "idle"])
            c.idleSince = Date(timeIntervalSince1970: Double(chats.firstIndex { $0 === c }!))
        }
        await settle { chats.filter(\.isLive).count == SessionStore.phoneLimit }
        try? await Task.sleep(for: .milliseconds(60))
        #expect(chats.filter(\.isLive).count == SessionStore.phoneLimit, "they outlive the usual time for idle chats")
        #expect(chats[6].isLive && engine.calls.allSatisfy { $0.hasPrefix("close") })
        #expect(chats.filter { !$0.isLive }.allSatisfy { $0.phone == .off })
    }

    @Test func foldersWaitForYourPhone() async throws {
        let scratch = ScratchDefaults(), terminals = TerminalStore(), dir = FileManager.default.temporaryDirectory.path
        defer { scratch.remove(); terminals.stopAll() }
        let phone = PhoneFolders(terminals: terminals, defaults: scratch.defaults)
        phone.add(dir)
        #expect(phone.folders == [dir] && !phone.isRunning(dir), "no claude CLI, nothing to run")
        phone.program = { ("/bin/sleep", ["PATH": "/bin"]) }
        #expect(PhoneFolders.arguments(for: "/a/My App", mode: .auto) == ["remote-control", "--name", "My App", "--spawn", "same-dir", "--no-create-session-in-dir", "--permission-mode", "auto"])
        phone.start(dir)
        #expect(terminals.session(for: PhoneFolders.id(dir)) != nil)
        // `sleep` can't read these arguments and stops: started again only once it had been running for a while.
        for _ in 0..<100 where phone.isRunning(dir) { try await Task.sleep(for: .milliseconds(20)) }
        let stopped = phone.terminal(for: dir)
        phone.restartStopped()
        #expect(phone.terminal(for: dir) === stopped)
        phone.restartStopped(now: Date().addingTimeInterval(600))
        #expect(phone.terminal(for: dir) !== stopped)
        phone.stopAll()
        phone.restartStopped(now: Date().addingTimeInterval(6000))
        #expect(phone.terminal(for: dir) == nil && phone.folders == [dir])
        #expect(PhoneFolders(terminals: terminals, defaults: scratch.defaults).folders == [dir])
        phone.remove(dir)
        #expect(scratch.defaults.stringArray(forKey: PhoneFolders.key) == [])
    }
}
