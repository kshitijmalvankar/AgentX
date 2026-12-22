import SwiftUI

/// A skill or command you start with "/" in the chat box.
struct ChatCommand: Codable, Sendable, Identifiable, Hashable {
    var name: String
    var description: String
    var argumentHint: String
    /// Claude Code's own, not a skill of yours.
    var builtin: Bool
    var id: String { name }
    /// Without the plugin it comes from: "anthropic-skills:docs" → "docs".
    var title: String { name.split(separator: ":").last.map(String.init) ?? name }

    /// What you've typed after "/" while it can still become a command's name; nil for an ordinary message.
    static func query(in text: String) -> String? {
        guard text.hasPrefix("/"), !text.dropFirst().contains(where: { $0.isWhitespace || $0 == "/" }) else { return nil }
        return String(text.dropFirst())
    }
}

extension [ChatCommand] {
    /// The ones that fit, best first: by the start of the name, then of a word in it, then anywhere in it,
    /// then by what they do. With nothing typed, your skills come first, from A to Z, then Claude Code's commands.
    func matching(_ query: String) -> [ChatCommand] {
        let q = query.lowercased()
        guard !q.isEmpty else {
            return filter { !$0.builtin }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending } + filter(\.builtin)
        }
        func rank(_ c: ChatCommand) -> Int? {
            let name = c.name.lowercased(), title = c.title.lowercased()
            if name == q || title == q { return 0 }
            if name.hasPrefix(q) || title.hasPrefix(q) { return 1 }
            let words = name.split { !$0.isLetter && !$0.isNumber }
            if words.contains(where: { $0.hasPrefix(q) }) { return 2 }
            if name.contains(q) { return 3 }
            let says = c.description.lowercased().split { !$0.isLetter && !$0.isNumber }
            return q.count > 2 && says.contains { $0.hasPrefix(q) } ? 4 : nil
        }
        return enumerated().compactMap { index, c in rank(c).map { (c, $0, index) } }
            .sorted { ($0.1, $0.2) < ($1.1, $1.2) }.map(\.0)
    }
}

/// What "/" offers per folder: your own skills, the project's, and Claude Code's commands.
@MainActor @Observable
final class SkillStore {
    private var byFolder: [String: [ChatCommand]] = [:]
    private(set) var isLoading = false
    @ObservationIgnored var load: (String, String?) async throws -> [ChatCommand] = { _, _ in [] }

    /// The list from last time, until the next refresh.
    func commands(in folder: String) -> [ChatCommand] { byFolder[folder] ?? [] }

    /// Read again each time you open the list, so a skill you've just added is there.
    func refresh(_ folder: String, handle: String?) async {
        isLoading = true
        defer { isLoading = false }
        if let found = try? await load(folder, handle) { byFolder[folder] = found }
    }
}

/// Where a chat box finds its skills: its folder, and its Claude Code when that's running.
struct SkillSource: Hashable {
    var folder: String
    var handle: String?
}

/// Something the list over the chat box offers: a skill after "/", a file after "@".
enum ChatSuggestion: Identifiable, Hashable {
    case skill(ChatCommand)
    case file(String)

    var id: String {
        switch self {
        case .skill(let c): "/" + c.name
        case .file(let path): "@" + path
        }
    }

    var symbol: String {
        switch self {
        case .skill(let c): c.builtin ? "terminal" : "wand.and.stars"
        case .file(let path): path.hasSuffix("/") ? "folder" : "doc.text"
        }
    }

    var title: String {
        switch self {
        case .skill(let c): c.title
        case .file(let path): (path as NSString).lastPathComponent
        }
    }

    /// What a skill does, or the folder a file is in.
    var detail: String {
        switch self {
        case .skill(let c): c.description
        case .file(let path): (path as NSString).deletingLastPathComponent
        }
    }

    var help: String {
        switch self {
        case .skill(let c): "/\(c.name)\n\(c.description)"
        case .file(let path): path
        }
    }
}

/// The list over the chat box.
struct SuggestionList: View {
    let suggestions: [ChatSuggestion]
    let selected: Int
    /// What to say while there's nothing to show.
    let empty: String
    let isLoading: Bool
    let pick: (ChatSuggestion) -> Void

    private static let rowHeight: CGFloat = 32

    var body: some View {
        Group {
            if suggestions.isEmpty {
                HStack(spacing: 8) {
                    if isLoading { ProgressView().controlSize(.small) }
                    Text(empty).foregroundStyle(.secondary)
                    Spacer()
                }
                .font(.callout)
                .padding(.horizontal, 10)
                .frame(height: Self.rowHeight)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(suggestions.enumerated()), id: \.element.id) { index, suggestion in
                                Row(suggestion: suggestion, isSelected: index == selected, pick: { pick(suggestion) })
                                    .frame(height: Self.rowHeight)
                            }
                        }
                    }
                    .frame(height: CGFloat(min(suggestions.count, 8)) * Self.rowHeight)
                    .onChange(of: selected) { if suggestions.indices.contains(selected) { proxy.scrollTo(suggestions[selected].id) } }
                }
            }
        }
        .padding(6)
        .background(.background, in: .rect(cornerRadius: Radius.field))
        .overlay { RoundedRectangle(cornerRadius: Radius.field).strokeBorder(.separator, lineWidth: 0.5).allowsHitTesting(false) }
        .shadow(color: .black.opacity(0.14), radius: 14, y: 5)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Suggestions")
    }

    private struct Row: View {
        let suggestion: ChatSuggestion
        let isSelected: Bool
        let pick: () -> Void
        @State private var hovering = false

        var body: some View {
            Button(action: pick) {
                HStack(spacing: 10) {
                    Image(systemName: suggestion.symbol)
                        .font(.system(size: 12))
                        .foregroundStyle(isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                        .frame(width: 16)
                    Text(suggestion.title).fontWeight(.medium).lineLimit(1).fixedSize()
                    Text(suggestion.detail).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .font(.callout)
                .padding(.horizontal, 10)
                .frame(maxHeight: .infinity)
                .background(isSelected ? AnyShapeStyle(Color.accentColor.opacity(0.16)) : AnyShapeStyle(.quaternary.opacity(hovering ? 0.5 : 0)),
                            in: .rect(cornerRadius: Radius.field - 6))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help(suggestion.help)
            .accessibilityLabel(suggestion.title)
            .accessibilityHint(suggestion.detail)
        }
    }
}
