import Foundation

/// Finds Codex, the OpenAI program ChatGPT answers through, and checks it's OpenAI's.
enum CodexLocator {
    /// OpenAI OpCo, LLC's Apple Developer team.
    static let openAITeam = "2DC432GLL2"

    enum Finding: Equatable, Sendable {
        case missing
        /// It's there, but it isn't the program OpenAI signed.
        case untrusted(path: String, why: String)
        case ready(path: String)
    }

    /// Looks in your shell's folders and the usual places, then checks OpenAI's signature
    /// on the program and on the helpers it starts. Runs off the main thread: the first
    /// check reads about 360 MB (it's remembered until the files change).
    static func find(shellPath: String, home: String = NSHomeDirectory(),
                     verify: (String) -> CodeSignature.Status = { CodeSignature.verify(path: $0, team: openAITeam, slot: ($0 as NSString).lastPathComponent) }) -> Finding {
        let folders = shellPath.split(separator: ":").map(String.init) + ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
        var refused: Finding?
        var seen = Set<String>()
        for folder in folders where seen.insert(folder).inserted {
            guard let program = program(behind: "\(folder)/codex") else { continue }
            var bad: Finding?
            for file in programs(with: program) where bad == nil {
                switch verify(file) {
                case .verified: break
                case .failed(let why): bad = .untrusted(path: file, why: why)
                case .missing: bad = .untrusted(path: file, why: "it isn't there any more")
                }
            }
            guard let bad else { return .ready(path: program) }
            refused = refused ?? bad
        }
        return refused ?? .missing
    }

    /// The program itself. npm's `codex` is a script that starts it, and AgentX runs
    /// exactly the file it checked, not the script.
    static func program(behind path: String) -> String? {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: path) else { return nil }
        let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        guard real.hasSuffix("/bin/codex.js") else { return isProgram(real) ? real : nil }
        let package = ((real as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
        #if arch(arm64)
        let (name, triple) = ("codex-darwin-arm64", "aarch64-apple-darwin")
        #else
        let (name, triple) = ("codex-darwin-x64", "x86_64-apple-darwin")
        #endif
        let scope = (package as NSString).deletingLastPathComponent
        return ["\(package)/node_modules/@openai/\(name)", "\(scope)/\(name)"]
            .map { "\($0)/vendor/\(triple)/bin/codex" }
            .first { fm.isExecutableFile(atPath: $0) && isProgram($0) }
    }

    /// The program and the ones shipped next to it, which it starts itself.
    static func programs(with program: String) -> [String] {
        let folder = (program as NSString).deletingLastPathComponent
        let helpers = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [])
            .filter { $0.hasPrefix("codex-") }.sorted().map { "\(folder)/\($0)" }
            .filter { FileManager.default.isExecutableFile(atPath: $0) }
        return [program] + helpers
    }

    /// A Mac program (Mach-O), not a script.
    private static func isProgram(_ path: String) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        guard let magic = try? handle.read(upToCount: 4), magic.count == 4 else { return false }
        return [[0xCF, 0xFA, 0xED, 0xFE], [0xCA, 0xFE, 0xBA, 0xBE]].contains(Array(magic))
    }
}

/// Where ChatGPT chats are kept on this Mac: AgentX's own folder for Codex.
struct ChatGPTFiles: Sendable {
    static let standard = ChatGPTFiles(home: AppChannel.current.dataDirectory.appendingPathComponent("ChatGPT", isDirectory: true))

    let home: URL

    var chats: URL { home.appendingPathComponent("chats", isDirectory: true) }
    var pictures: URL { home.appendingPathComponent("generated_images", isDirectory: true) }

    /// Everything that belongs to a chat: AgentX's copy, Codex's own, and its pictures.
    func locate(_ id: String) -> [URL] {
        guard UUID(uuidString: id) != nil else { return [] }
        let fm = FileManager.default
        let id = id.lowercased()
        var found = [chats.appendingPathComponent("\(id).jsonl"), pictures.appendingPathComponent(id, isDirectory: true)]
            .filter { fm.fileExists(atPath: $0.path) }
        // sessions/2026/12/20/rollout-<time>-<id>.jsonl
        let sessions = fm.enumerator(at: home.appendingPathComponent("sessions", isDirectory: true), includingPropertiesForKeys: nil)
        while let url = sessions?.nextObject() as? URL {
            if url.lastPathComponent.hasPrefix("rollout-"), url.lastPathComponent.contains(id) { found.append(url) }
        }
        return found
    }

    /// A picture ChatGPT made, and nothing else: a path from a chat's file isn't opened unless it's in the pictures folder.
    func picture(at path: String) -> URL? {
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
        let folder = pictures.resolvingSymlinksInPath().standardizedFileURL.path
        guard url.path.hasPrefix(folder + "/"), ["png", "jpg", "jpeg", "webp"].contains(url.pathExtension.lowercased()) else { return nil }
        return url
    }
}
