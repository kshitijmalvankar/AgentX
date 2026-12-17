import Foundation

/// Claude's own to-do list for a task: what the progress bar shows.
public struct TaskProgress: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable {
        case pending
        case inProgress = "in_progress"
        case completed
    }

    public struct Item: Codable, Sendable, Equatable {
        public var id: String
        public var title: String
        /// "Running tests": shown while the item is in progress.
        public var activeForm: String?
        public var state: State
    }

    public var items: [Item] = []

    public init(items: [Item] = []) { self.items = items }

    public var done: Int { items.filter { $0.state == .completed }.count }
    public var total: Int { items.count }
    public var fraction: Double { total == 0 ? 0 : Double(done) / Double(total) }

    /// What Claude is doing now ("Running tests"), from the item in progress.
    public var current: String? {
        guard let item = items.first(where: { $0.state == .inProgress }) else { return nil }
        let active = item.activeForm?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return active.isEmpty ? item.title : active
    }

    /// "4 of 9", or nil without a list.
    public var countLabel: String? { total == 0 ? nil : "\(done) of \(total)" }
}

/// Follows Claude's to-do list through a conversation's messages, live or from
/// history. Claude Code keeps it with TodoWrite (the whole list each time) or,
/// in newer versions, TaskCreate and TaskUpdate (one item at a time). Messages
/// from subagents are skipped: their lists aren't the task's.
public struct TaskProgressTracker: Sendable {
    public private(set) var progress = TaskProgress()
    /// TaskCreate calls waiting for their result (which carries the new id).
    private var creating: [String: TaskProgress.Item] = [:]

    public init(progress: TaskProgress = TaskProgress()) { self.progress = progress }

    /// Apply one message. True if the list changed.
    @discardableResult
    public mutating func apply(_ message: JSONValue) -> Bool {
        if let parent = message["parent_tool_use_id"], !parent.isNull { return false }
        guard let blocks = message["message"]?["content"]?.array else { return false }
        let before = progress
        for block in blocks {
            switch block["type"]?.string {
            case "tool_use":
                use(name: block["name"]?.string ?? "", id: block["id"]?.string ?? "", input: block["input"] ?? [:])
            case "tool_result":
                result(block, structured: message["tool_use_result"])
            default:
                break
            }
        }
        return progress != before
    }

    private mutating func use(name: String, id: String, input: JSONValue) {
        switch name {
        case "TodoWrite":
            guard let todos = input["todos"]?.array else { return }
            progress.items = todos.enumerated().compactMap { index, todo in
                guard let title = todo["content"]?.string else { return nil }
                return TaskProgress.Item(id: "todo-\(index)", title: title, activeForm: todo["activeForm"]?.string,
                                         state: TaskProgress.State(rawValue: todo["status"]?.string ?? "") ?? .pending)
            }
        case "TaskCreate":
            guard let subject = input["subject"]?.string, !id.isEmpty else { return }
            creating[id] = TaskProgress.Item(id: "", title: subject, activeForm: input["activeForm"]?.string, state: .pending)
        case "TaskUpdate":
            guard let taskId = input["taskId"]?.string else { return }
            let status = input["status"]?.string
            guard let index = progress.items.firstIndex(where: { $0.id == taskId }) else {
                // Created before the part of the history we read: add it as we learn about it.
                if status != "deleted", let subject = input["subject"]?.string {
                    progress.items.append(.init(id: taskId, title: subject, activeForm: input["activeForm"]?.string,
                                                state: status.flatMap(TaskProgress.State.init) ?? .pending))
                }
                return
            }
            if status == "deleted" { progress.items.remove(at: index); return }
            if let state = status.flatMap(TaskProgress.State.init) { progress.items[index].state = state }
            if let subject = input["subject"]?.string { progress.items[index].title = subject }
            if let active = input["activeForm"]?.string { progress.items[index].activeForm = active }
        default:
            break
        }
    }

    private mutating func result(_ block: JSONValue, structured: JSONValue?) {
        guard let toolID = block["tool_use_id"]?.string, var item = creating.removeValue(forKey: toolID) else { return }
        if block["is_error"]?.bool == true { return }
        // Live messages carry the result as data; history only has the text ("Task #3 created successfully: …").
        let text = block["content"]?.flattenedText ?? ""
        let id = structured?["task"]?["id"]?.string
            ?? text.firstMatch(of: /#(\d+)/).map { String($0.1) }
            ?? String(progress.items.count + 1)
        item.id = id
        progress.items.removeAll { $0.id == id }
        progress.items.append(item)
    }
}
