import Foundation
import Testing
@testable import AgentXKit

@Suite("The session list")
@MainActor
struct SessionListTests {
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
