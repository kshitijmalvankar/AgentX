import Foundation

/// Credentials and other secrets on disk that the assistant may never touch.
///
/// agent-core's policy (agent-core/src/pathRules.ts) enforces the same rules on
/// every tool call Claude makes; this copy guards the Mac tools themselves,
/// so a bug in one layer doesn't expose your keys. Keep the two lists in step
/// (PathGuardTests and policy.test.ts check the same examples).
enum PathGuard {
    struct Rule: Sendable {
        let pattern: NSRegularExpression
        let label: String
        /// Known by the file's name, wherever it is. The others are places, matched from the start of the path.
        let byName: Bool

        init(_ pattern: String, _ label: String) {
            self.pattern = try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
            self.label = label
            self.byName = !pattern.hasPrefix("^")
        }
    }

    /// Matched against the absolute path with the home folder written as ~, or just the file's name (`byName`).
    static let rules: [Rule] = [
        Rule(#"^~/\.ssh(/|$)"#, "SSH keys"),
        Rule(#"^~/\.aws(/|$)"#, "AWS credentials"),
        Rule(#"^~/\.gnupg(/|$)"#, "GPG keys"),
        Rule(#"^~/\.config/gh(/|$)"#, "GitHub CLI login"),
        Rule(#"^~/\.config/gcloud(/|$)"#, "Google Cloud credentials"),
        Rule(#"^~/\.config/(op|rclone)(/|$)"#, "saved logins"),
        Rule(#"^~/\.azure(/|$)"#, "Azure credentials"),
        Rule(#"^~/\.(netrc|pgpass|vault-token)$"#, "saved logins"),
        Rule(#"^~/\.docker/config\.json$"#, "Docker login"),
        Rule(#"^~/\.kube(/|$)"#, "Kubernetes credentials"),
        Rule(#"^~/\.npmrc$"#, "npm token"),
        Rule(#"^~/\.pypirc$"#, "PyPI token"),
        Rule(#"^~/\.cargo/credentials(\.toml)?$"#, "Cargo token"),
        Rule(#"^~/\.gem/credentials$"#, "RubyGems token"),
        Rule(#"^~/\.m2/settings(-security)?\.xml$"#, "Maven logins"),
        Rule(#"^~/\.terraform\.d/credentials\.tfrc\.json$"#, "Terraform token"),
        Rule(#"^~/\.cache/huggingface/(token|stored_tokens)$"#, "Hugging Face token"),
        Rule(#"^~/\.git-credentials$"#, "saved Git passwords"),
        Rule(#"^~/\.codex/auth\.json$"#, "ChatGPT's login"),
        Rule(#"^~/\.password-store(/|$)"#, "a password manager"),
        Rule(#"^~/Library/Keychains(/|$)"#, "the Keychain"),
        Rule(#"^~/Library/(Cookies|HTTPStorages)(/|$)"#, "browser cookies"),
        Rule(#"^~/Library/Messages(/|$)"#, "Messages history"),
        Rule(#"^~/Library/Mail(/|$)"#, "Mail's database"),
        Rule(#"^~/Library/Safari(/|$)"#, "Safari's data"),
        Rule(#"^~/Library/Application Support/(Google/Chrome[^/]*|Chromium|BraveSoftware|Microsoft Edge|Arc|Firefox|Vivaldi|com\.operasoftware\.[^/]*)(/|$)"#, "a browser profile"),
        Rule(#"^~/Library/Application Support/(Bitwarden|1Password|KeePassXC)(/|$)"#, "a password manager"),
        Rule(#"^~/Library/Application Support/Claude/(Cookies[^/]*|Local Storage|Session Storage|IndexedDB|config\.json)(/|$)"#, "the Claude app's login"),
        Rule(#"^~/Library/Containers/com\.apple\.Safari(/|$)"#, "Safari's data"),
        Rule(#"^~/Library/Group Containers/[^/]*\.(1password|com\.1password)[^/]*(/|$)"#, "a password manager"),
        Rule(#"^~/Library/Group Containers/group\.com\.apple\.notes(/|$)"#, "Notes' database"),
        Rule(#"^~/\.claude/\.credentials\.json$"#, "Claude Code's login"),
        Rule(#"^~/\.claude\.json$"#, "Claude Code's account file"),
        Rule(#"^~/Library/Application Support/AgentX( Dev)?/(route-token|activity\.jsonl)$"#, "AgentX's security files"),
        // Files by their number instead of their name: there's no telling which file it is.
        Rule(#"^/\.vol(/|$)"#, "files by number"),
        // Not the examples projects share (.env.example).
        Rule(#"(^|/)\.env(\.(?!(example|sample|template|dist|defaults?)$)[^/]*)?$"#, "an .env file"),
        Rule(#"\.(pem|p12|pfx|keystore|jks)$"#, "a private key or certificate"),
        Rule(#"(^|/)[^/]*(private|server|tls|ssl|signing)[^/]*\.key$"#, "a private key"),
        Rule(#"(^|/)id_(rsa|dsa|ecdsa|ed25519)(\.pub)?$"#, "an SSH key"),
    ]

    static let exceptionsKey = "pathExceptions"

    /// Paths you allowed in Settings → Security.
    static var exceptions: [String] { UserDefaults.standard.stringArray(forKey: exceptionsKey) ?? [] }

    static var home: String { FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path }

    /// All the places, and all the names. Nearly every file matches neither, and these find that out in one go each.
    private static let anyPlace = together(rules.filter { !$0.byName }), anyName = together(rules.filter(\.byName))

    private static func together(_ rules: [Rule]) -> NSRegularExpression {
        try! NSRegularExpression(pattern: rules.map { "(?:\($0.pattern.pattern))" }.joined(separator: "|"), options: [.caseInsensitive])
    }

    private static func matches(_ pattern: NSRegularExpression, _ text: String, fromStart: Bool) -> Bool {
        pattern.firstMatch(in: text, options: fromStart ? .anchored : [], range: NSRange(location: 0, length: text.utf16.count)) != nil
    }

    /// Other names macOS has for the same files.
    private static let alias = try! NSRegularExpression(pattern: #"^(/System/Volumes/Data(?=/|$)|/\.nofollow(?=/)|/\.resolve/[^/]+(?=/))"#, options: [.caseInsensitive])

    /// `/Users/you/x` → `~/x`, in any letter case: macOS doesn't tell them apart.
    static func display(_ path: String, home: String = home) -> String {
        var path = path
        while path.hasPrefix("/.") || path.hasPrefix("/S") || path.hasPrefix("/s"),
              let match = alias.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)), let range = Range(match.range, in: path) {
            path.removeSubrange(range)
            if path.isEmpty { path = "/" }
        }
        guard let start = path.range(of: home, options: [.anchored, .caseInsensitive]) else { return path }
        let rest = path[start.upperBound...]
        return rest.isEmpty || rest.hasPrefix("/") ? "~" + rest : path
    }

    /// Why this file is off-limits (checking where symlinks really point), or nil.
    static func reason(for url: URL, home: String = home, exceptions: [String] = exceptions) -> String? {
        let plain = url.standardizedFileURL.path
        if let reason = reason(forPath: plain, home: home, exceptions: exceptions) { return reason }
        let real = LibraryFolders.canonical(plain)
        return real == plain ? nil : reason(forPath: real, home: LibraryFolders.canonical(home), exceptions: exceptions + exceptions.map(LibraryFolders.canonical))
    }

    static func reason(forPath path: String, home: String = home, exceptions: [String] = exceptions) -> String? {
        let shown = display(path, home: home)
        let name = String(shown[(shown.lastIndex(of: "/").map(shown.index(after:)) ?? shown.startIndex)...])
        guard matches(anyPlace, shown, fromStart: true) || matches(anyName, name, fromStart: false) else { return nil }
        for exception in exceptions {
            let e = display((exception as NSString).expandingTildeInPath, home: home).lowercased()
            let s = shown.lowercased()
            if s == e || s.hasPrefix(e.hasSuffix("/") ? e : e + "/") { return nil }
        }
        return rules.first { matches($0.pattern, $0.byName ? name : shown, fromStart: !$0.byName) }?.label
    }
}
