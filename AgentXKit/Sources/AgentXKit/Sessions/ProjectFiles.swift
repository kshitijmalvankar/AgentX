import Foundation

/// The files "@" finds in a session's project.
enum ProjectFiles {
    /// What you've typed after "@" at the end of the message; nil when you're not naming a file.
    static func query(in text: String) -> String? {
        guard let at = text.lastIndex(of: "@"), at == text.startIndex || text[text.index(before: at)].isWhitespace else { return nil }
        let typed = text[text.index(after: at)...]
        return typed.contains { $0.isWhitespace || $0 == "\"" } ? nil : String(typed)
    }

    /// The message with that file named in place of what you typed.
    static func naming(_ path: String, in text: String) -> String {
        guard query(in: text) != nil, let at = text.lastIndex(of: "@") else { return text }
        return text[..<at] + (path.contains { $0.isWhitespace } ? "@\"\(path)\" " : "@\(path) ")
    }

    /// Paths from `folder`, with a "/" after a folder's. Git's own list where there is one: it leaves out what the project ignores.
    static func list(in folder: String) async -> [String] {
        // A project's settings can name a program for git to run (fsmonitor): not for this.
        let git = try? await ProcessRunner.run("/usr/bin/git", ["-C", folder, "--no-optional-locks", "-c", "core.fsmonitor=false", "ls-files", "-c", "-o", "-z", "--exclude-standard", "--deduplicate"], timeout: 10)
        let files = if let git, git.status == 0 { git.stdout.split(separator: "\0").prefix(limit).map(String.init) } else { await walk(folder) }
        return withFolders(files.filter { !$0.contains { $0 == "\"" || $0.isNewline } })
    }

    static let limit = 50_000

    static func withFolders(_ files: [String]) -> [String] {
        var folders = Set<String>()
        for file in files {
            var path = file[...]
            while let slash = path.dropLast(path.hasSuffix("/") ? 1 : 0).lastIndex(of: "/") {
                path = path[...slash]
                guard folders.insert(String(path)).inserted else { break }
            }
        }
        return Array(folders.union(files)).sorted()
    }

    /// A folder without git: what's in it, a few levels down. In your home folder only what's at the top,
    /// so macOS doesn't ask about Documents and Desktop.
    private static func walk(_ folder: String) async -> [String] {
        await Task.detached(priority: .userInitiated) {
            let root = URL(fileURLWithPath: folder).resolvingSymlinksInPath(), deep = root.path != URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path
            var options: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles, .skipsPackageDescendants]
            if !deep { options.insert(.skipsSubdirectoryDescendants) }
            guard let all = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: options) else { return [] }
            var found: [String] = []
            while let url = all.nextObject() as? URL, found.count < 5_000 {
                let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if isFolder, all.level >= 6 || ["node_modules", "build", "dist", "Pods", "venv"].contains(url.lastPathComponent) { all.skipDescendants() }
                let path = url.resolvingSymlinksInPath().path
                guard path.hasPrefix(root.path + "/") else { continue }
                found.append(path.dropFirst(root.path.count + 1) + (isFolder ? "/" : ""))
            }
            return found
        }.value
    }

    /// The ones that fit, best first: by name, then by where they are, shorter paths first.
    static func matching(_ query: String, in paths: [String], limit: Int = 60) -> [String] {
        let q = query.lowercased()
        guard !q.isEmpty else {   // what's at the top of the project
            return Array(paths.filter { !$0.dropLast().contains("/") }.prefix(limit))
        }
        func rank(_ path: String) -> Int? {
            let lower = path.lowercased(), name = lower.dropLast(lower.hasSuffix("/") ? 1 : 0).split(separator: "/").last ?? ""
            if name == q || name.split(separator: ".").first.map({ $0 == q }) == true { return 0 }
            if name.hasPrefix(q) || lower.hasPrefix(q) { return 1 }
            if name.contains(q) { return 2 }
            if lower.contains(q) { return 3 }
            // The letters in order: "convw" finds ConversationView.swift.
            var rest = q[...]
            for c in name where c == rest.first { rest = rest.dropFirst() }
            return rest.isEmpty ? 4 : nil
        }
        return paths.compactMap { p in rank(p).map { (p, $0) } }
            .sorted { ($0.1, $0.0.count, $0.0) < ($1.1, $1.0.count, $1.0) }.prefix(limit).map(\.0)
    }
}

/// Each project's files, read again when you type "@".
@MainActor @Observable
final class ProjectFileStore {
    private(set) var byFolder: [String: [String]] = [:]
    private(set) var isLoading = false
    @ObservationIgnored private var readAt: [String: Date] = [:]

    func refresh(_ folder: String) async {
        if let at = readAt[folder], -at.timeIntervalSinceNow < 5 { return }
        isLoading = true
        defer { isLoading = false }
        let files = await ProjectFiles.list(in: folder)
        readAt[folder] = Date()
        byFolder[folder] = files
    }
}
