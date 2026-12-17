import CryptoKit
import Foundation
import Security

/// Whether AgentX may run its engine with a given Node.js. Node runs the engine
/// with AgentX's permissions (Calendar, Contacts, Automation…) and its Mac tools,
/// and it usually lives in a folder any program you run can write to (~/.nvm), so
/// a swapped binary must not slip in.
public enum NodeTrust {
    /// The OpenJS Foundation's Apple Developer team, which signs Node.js releases.
    static let nodeTeam = "HX7739G8FX"

    public enum Verdict: Equatable, Sendable {
        /// Signed by the Node.js project.
        case signed
        /// Owned by the system and not writable by you, so ordinary programs can't swap it.
        case systemOwned
        /// You chose to trust this exact file (Homebrew's Node isn't signed).
        case trustedByYou
        case untrusted(String)

        public var isTrusted: Bool { if case .untrusted = self { false } else { true } }

        public var label: String {
            switch self {
            case .signed: "Signed by the Node.js project"
            case .systemOwned: "Installed by the system"
            case .trustedByYou: "Trusted by you"
            case .untrusted: "Not trusted"
            }
        }
    }

    /// The real file behind `path` (Homebrew's node is a symlink). AgentX runs this
    /// file, so what it checked is what it runs.
    static func resolve(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    static func check(_ path: String, trusted: NodeTrustStore = KeychainNodeTrust(), cache: UserDefaults = .standard) -> Verdict {
        let file = resolve(path)
        guard FileManager.default.isExecutableFile(atPath: file) else { return .untrusted("it isn't there or can't run") }
        let signature = CodeSignature.verify(path: file, team: nodeTeam, cache: cache)
        if signature.isVerified { return .signed }
        if isSystemOwned(file) { return .systemOwned }
        if let fingerprint = trusted.fingerprint(for: file), fingerprint == sha256(of: file) { return .trustedByYou }
        return .untrusted("it isn't signed by the Node.js project")
    }

    /// Owned by root, and neither the file nor its folder is writable by you.
    static func isSystemOwned(_ file: String) -> Bool {
        var info = stat()
        guard stat(file, &info) == 0, info.st_uid == 0 else { return false }
        let folder = (file as NSString).deletingLastPathComponent
        return access(file, W_OK) != 0 && access(folder, W_OK) != 0
    }

    static func sha256(of file: String) -> String? {
        guard let handle = FileHandle(forReadingAtPath: file) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Trust the file behind `path` as it is now.
    static func trust(_ path: String, store: NodeTrustStore = KeychainNodeTrust()) throws {
        let file = resolve(path)
        guard let fingerprint = sha256(of: file) else { throw ToolError("Couldn't read \(file).") }
        try store.save(fingerprint, for: file)
    }
}

protocol NodeTrustStore {
    func fingerprint(for file: String) -> String?
    func save(_ fingerprint: String, for file: String) throws
    func remove(_ file: String)
}

/// Fingerprints of Node.js files you trusted, in your login Keychain. Only AgentX can
/// change them without asking you (a preference file could be edited by any program).
struct KeychainNodeTrust: NodeTrustStore {
    let service = "AgentX trusted Node.js" + (AppChannel.current.isDev ? " (Dev)" : "")

    func fingerprint(for file: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: file, kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func save(_ fingerprint: String, for file: String) throws {
        remove(file)
        let attributes: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                         kSecAttrAccount as String: file, kSecAttrLabel as String: service,
                                         kSecValueData as String: Data(fingerprint.utf8),
                                         kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else { throw ToolError("Couldn't save to the Keychain (error \(status)).") }
    }

    func remove(_ file: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: file]
        SecItemDelete(query as CFDictionary)
    }
}
