import Foundation
import Testing
@testable import AgentXKit

private final class MemoryTrust: NodeTrustStore {
    var saved: [String: String] = [:]
    func fingerprint(for file: String) -> String? { saved[file] }
    func save(_ fingerprint: String, for file: String) throws { saved[file] = fingerprint }
    func remove(_ file: String) { saved[file] = nil }
}

@Suite("Trusting the engine's Node.js")
struct NodeTrustTests {
    let cache = UserDefaults(suiteName: "agentx-node-trust-\(UUID().uuidString)")!

    @Test func nodeFromTheNodeJSProjectIsSigned() throws {
        let nvm = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".nvm/versions/node")
        let versions = (try? FileManager.default.contentsOfDirectory(atPath: nvm.path)) ?? []
        guard let version = versions.first else { return }   // no nvm on this Mac
        let node = nvm.appendingPathComponent("\(version)/bin/node").path
        #expect(NodeTrust.check(node, trusted: MemoryTrust(), cache: cache) == .signed)
    }

    @Test func aSystemProgramCantBeSwappedSoItCounts() {
        #expect(NodeTrust.check("/bin/ls", trusted: MemoryTrust(), cache: cache) == .systemOwned)
    }

    @Test func aCopyIsRefusedUntilYouTrustItAndAgainOnceItChanges() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("node-trust-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let copy = dir.appendingPathComponent("node").path
        try FileManager.default.copyItem(atPath: "/bin/ls", toPath: copy)
        let store = MemoryTrust()

        #expect(NodeTrust.check(copy, trusted: store, cache: cache) == .untrusted("it isn't signed by the Node.js project"))
        try NodeTrust.trust(copy, store: store)
        #expect(NodeTrust.check(copy, trusted: store, cache: cache) == .trustedByYou)

        let handle = try #require(FileHandle(forWritingAtPath: copy))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data([0]))
        try handle.close()
        #expect(!NodeTrust.check(copy, trusted: store, cache: cache).isTrusted, "a changed file isn't the one you trusted")
    }

    @Test func aSymlinkIsCheckedAndRunAsTheRealFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("node-link-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let link = dir.appendingPathComponent("node").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "/bin/ls")
        #expect(NodeTrust.resolve(link) == "/bin/ls")
        #expect(NodeTrust.check(link, trusted: MemoryTrust(), cache: cache) == .systemOwned)
    }

    @Test func aMissingFileIsntTrusted() {
        #expect(!NodeTrust.check("/no/such/node", trusted: MemoryTrust(), cache: cache).isTrusted)
    }
}
