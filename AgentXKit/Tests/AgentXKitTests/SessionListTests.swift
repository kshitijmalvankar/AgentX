import Foundation
import Testing
@testable import AgentXKit

@Suite("The session list")
@MainActor
struct SessionListTests {
    private struct Refused: LocalizedError { var errorDescription: String? { "no" } }

    private func store(_ rows: [JSONValue], calls: @escaping (String, JSONValue) throws -> JSONValue = { _, _ in [:] }) async -> SessionStore {
        let client = AgentClient(), store = SessionStore(client: client)
        client.standIn = { method, params in method == "sessions.list" ? .array(rows) : try calls(method, params) }
        await store.refresh()
        return store
    }
    private func row(_ id: String, cwd: String = "/p", archived: Bool? = nil, engine: String? = nil) -> JSONValue {
        ["sessionId": .string(id), "summary": .string("About \(id)"), "lastModified": 1000, "cwd": .string(cwd),
         "archived": archived.map(JSONValue.bool) ?? .null, "engine": .optional(engine)]
    }

    @Test func onlySessionsInYourProjectsAreListed() async {
        let store = await store([row("a"), row("b", archived: true), row("c", archived: false), row("mac", cwd: AssistantWorkspace.path),
                                 row("otherMac", cwd: AssistantWorkspace.otherPath), row("gpt", engine: "chatgpt")])
        #expect(store.codingSessions.map(\.sessionId) == ["a", "c"])
        #expect(store.archivedSessions.map(\.sessionId) == ["b"])
        #expect(AssistantWorkspace.path != AssistantWorkspace.otherPath)
    }

    @Test func renamingShowsAtOnceAndIsUndoneWhenRefused() async {
        var sent: [String] = [], refuse = false
        let store = await store([row("a")]) { method, params in
            guard method == "sessions.rename" else { return [:] }
            sent.append(params["title"]?.string ?? "")
            if refuse { throw Refused() }
            return [:]
        }
        let c = store.open(store.codingSessions[0])
        await store.rename("a", to: "  Fix the map \n")
        #expect(sent == ["Fix the map"] && c.title == "Fix the map" && store.codingSessions[0].title == "Fix the map")
        await store.rename("a", to: "   ")
        #expect(sent.count == 1)
        refuse = true
        await store.rename("a", to: "Other")
        #expect(c.title == "Fix the map" && store.codingSessions[0].title == "Fix the map" && c.error?.contains("Couldn't rename") == true)
    }

    @Test func archivingPutsASessionAwayAndBack() async {
        var sent: [Bool] = []
        let store = await store([row("a"), row("b")]) { method, params in
            if method == "sessions.archive" { sent.append(params["archived"]?.bool ?? false) }
            return [:]
        }
        store.select("a")
        await store.setArchived(true, "a")
        #expect(store.codingSessions.map(\.sessionId) == ["b"] && store.archivedSessions.map(\.sessionId) == ["a"] && store.selectedKey == nil)
        await store.setArchived(false, "a")
        #expect(store.codingSessions.count == 2 && sent == [true, false])

        // Not while Claude is working in it.
        let c = store.open(store.codingSessions[0])
        c.liveHandle = "h"
        c.liveState = .running
        await store.setArchived(true, "a")
        #expect(sent.count == 2 && store.archivedSessions.isEmpty)
    }

    @Test func aContinuedSessionKeepsItsMode() async {
        let store = await store([row("auto"), row("bypass"), row("chosen")]) { method, params in
            guard method == "sessions.mode" else { return [] }
            return ["permissionMode": .string(params["sessionId"]?.string == "bypass" ? "bypassPermissions" : "auto")]
        }
        var modes: [PermissionModeOption] = []
        for s in store.codingSessions {
            let c = store.open(s)
            if s.sessionId == "chosen" { await store.setPermissionMode(.plan, for: c) }
            for _ in 0..<200 where !c.historyLoaded || c.isLoadingHistory { try? await Task.sleep(for: .milliseconds(5)) }
            modes.append(c.permissionMode)
        }
        #expect(modes == [.auto, .default, .plan], "a mode where nothing is checked becomes Ask, and your own choice stays")
    }

    @Test func newSessionsStartInAutoWhereItWorks() {
        let scratch = ScratchDefaults()
        defer { scratch.remove() }
        #expect(PermissionModeOption.start(scratch.defaults) == .auto)
        scratch.defaults.set("plan", forKey: PermissionModeOption.startKey)
        #expect(PermissionModeOption.start(scratch.defaults) == .plan)

        let old = ModelInfo(value: "haiku", displayName: "Haiku 4.5"), new = ModelInfo(value: "opus", displayName: "Opus 5.6", supportsAutoMode: true)
        #expect(!PermissionModeOption.available(for: old, in: [old, new]).contains(.auto))
        #expect(PermissionModeOption.available(for: new, in: [old, new]).contains(.auto))
        #expect(PermissionModeOption.available(for: nil, in: [old, new]).contains(.auto))
        #expect(PermissionModeOption.available(for: old, in: [old]).contains(.auto), "an engine that doesn't say")
    }
}
