import Foundation
import Observation

/// Your long tasks: saved in tasks.json (only you can read it), newest first.
/// TaskRunner.swift drives them between Claude's turns.
@MainActor
@Observable
public final class TaskStore {
    /// Tasks kept, newest first; older finished ones are dropped.
    static let keep = 50

    public private(set) var tasks: [LongTask] = []
    public private(set) var storageError: String?

    @ObservationIgnored private let file: URL
    /// Called after every save (widgets, menu bar, phone).
    @ObservationIgnored var onChange: (() -> Void)?

    public init(directory: URL = AppChannel.current.dataDirectory) {
        file = directory.appendingPathComponent("tasks.json")
        load()
    }

    // MARK: Looking up

    public var active: [LongTask] { tasks.filter(\.isActive) }
    public var anyWorking: Bool { tasks.contains(where: \.isWorking) }
    /// Tasks to list: those not over, and those that ended in the last 12 hours. Newest first.
    public func shown(now: Date = Date()) -> [LongTask] {
        tasks.filter { !$0.isOver || now.timeIntervalSince($0.updatedAt) < 12 * 3600 }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    public func task(id: UUID) -> LongTask? { tasks.first { $0.id == id } }

    /// The newest task that isn't over, for a conversation (by its key or session id).
    public func task(forConversation key: String, sessionId: String? = nil) -> LongTask? {
        tasks.first { !$0.isOver && ($0.conversationID == key || (sessionId != nil && $0.sessionId == sessionId)) }
    }

    /// The newest task of any kind for a conversation, finished ones included (for its banner).
    public func latestTask(forConversation key: String, sessionId: String? = nil) -> LongTask? {
        tasks.first { $0.conversationID == key || (sessionId != nil && $0.sessionId == sessionId) }
    }

    // MARK: Changing

    func add(_ task: LongTask) {
        tasks.insert(task, at: 0)
        trim()
        save()
    }

    /// Change a task and save. Returns the changed task.
    @discardableResult
    func update(_ id: UUID, now: Date = Date(), _ change: (inout LongTask) -> Void) -> LongTask? {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return nil }
        var task = tasks[index]
        change(&task)
        task.updatedAt = now
        guard task != tasks[index] else { return task }
        tasks[index] = task
        save()
        return task
    }

    /// Progress changes often while Claude works: keep it in memory and save it with the next change.
    func setProgress(_ id: UUID, _ progress: TaskProgress) {
        guard let index = tasks.firstIndex(where: { $0.id == id }), tasks[index].progress != progress else { return }
        tasks[index].progress = progress
    }

    public func remove(_ id: UUID) {
        tasks.removeAll { $0.id == id }
        save()
    }

    /// Forget finished and stopped tasks.
    public func clearFinished() {
        tasks.removeAll(where: \.isOver)
        save()
    }

    private func trim() {
        guard tasks.count > Self.keep else { return }
        var extra = tasks.count - Self.keep
        // Drop the oldest finished ones first; never drop a task that isn't over.
        for index in tasks.indices.reversed() where extra > 0 && tasks[index].isOver {
            tasks.remove(at: index)
            extra -= 1
        }
    }

    // MARK: Storage

    private func load() {
        guard let data = try? Data(contentsOf: file) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do { tasks = try decoder.decode([LongTask].self, from: data) }
        catch { storageError = "Couldn't read tasks.json: \(error.localizedDescription)" }
    }

    func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try SecureFile.write(encoder.encode(tasks), to: file)
            storageError = nil
            onChange?()
        } catch {
            storageError = "Couldn't save tasks: \(error.localizedDescription)"
        }
    }
}
