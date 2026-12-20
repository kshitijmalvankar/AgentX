import Foundation
import Testing
@testable import AgentXKit

/// Claude's limit runs out in the middle of a chat, and ChatGPT takes the question over.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ChatFallbackTests {
    private let claudeId = "11111111-0000-4000-8000-000000000001"
    private let chatId = "01a29410-a024-7672-8441-3e355c26ba07"
    private let refusal = "You've hit your 5-hour limit · resets 5:40pm (Europe/Dublin)"

    private func said(_ text: String, by who: String, _ engine: ChatEngine = .claude, model: String = "m") -> JSONValue {
        var m: [String: JSONValue] = ["type": .string(who), "uuid": .string(UUID().uuidString), "message": ["model": .string(model), "content": .string(text)]]
        if engine == .chatgpt { m["engine"] = "chatgpt" }
        return .object(m)
    }

    /// An app whose engine only writes down what it's asked to start.
    private final class App {
        let model: AppModel
        var started: [JSONValue] = []
        let scratch = ScratchDefaults("agentx-fallback")

        @MainActor init(topic: ChatRouter.Topic?) {
            let defaults = scratch.defaults, dir = scratch.folder
            model = AppModel(activity: ActivityLog(fileURL: dir.appendingPathComponent("activity.jsonl")),
                             automations: AutomationCenter(directory: dir, defaults: defaults), tasks: TaskStore(directory: dir), defaults: defaults)
            model.topicOf = { _ in topic }
            model.chatGPT.setup = .ready
            model.chatGPT.apply(status: ["signedIn": true, "plan": "go"])
            model.client.standIn = { [weak self] method, params in
                if method == "session.start" { self?.started.append(params); return ["handle": "chatgpt-1"] }
                return [:]
            }
        }
        deinit { scratch.remove() }
    }

    /// A chat both have been in, up to date, and Claude's next.
    private func chat(in app: App) -> Conversation {
        let c = Conversation(id: "c", kind: .assistant, sessionId: claudeId, chatGPTId: chatId, cwd: AssistantWorkspace.path, title: "Pasta")
        app.model.sessions.insert(c)
        c.loadHistory([said("a pasta recipe", by: "user"), said("Aglio e olio.", by: "assistant"),
                       said("white sauce", by: "user", .chatgpt), said("Béchamel.", by: "assistant", .chatgpt)])
        c.liveHandle = "claude-1"
        return c
    }

    /// What Claude Code sends when the plan is used up.
    private func refuse(_ c: Conversation, in app: App) {
        c.liveState = .running
        func event(_ message: JSONValue) { app.model.sessions.handleNotification("session.event", params: ["handle": "claude-1", "message": message]) }
        event(["type": "rate_limit_event", "rate_limit_info": ["status": "rejected", "rateLimitType": "five_hour",
                                                              "resetsAt": .number(Date().timeIntervalSince1970 + 3600)]])
        event(["type": "assistant", "uuid": "r1", "error": "rate_limit", "message": ["model": "<synthetic>", "content": [["type": "text", "text": .string(refusal)]]]])
        event(["type": "result", "uuid": "r2", "subtype": "success", "is_error": true, "result": .string(refusal)])
        app.model.sessions.handleNotification("session.state", params: ["handle": "claude-1", "state": "idle"])
    }

    private func wait(_ done: () -> Bool) async { for _ in 0..<400 where !done() { try? await Task.sleep(for: .milliseconds(5)) } }

    @Test func chatGPTAnswersWhenClaudeIsOut() async throws {
        let app = App(topic: .everyday), c = chat(in: app)
        c.addLocalPrompt("another recipe\n\n(Shared this chat so far: 2 messages)")
        refuse(c, in: app)
        #expect(app.model.chatSituation.claudeIsOut, "known at once, not at the next reading")
        await wait { !app.started.isEmpty }
        let start = try #require(app.started.first)
        #expect(start["engine"]?.string == "chatgpt" && start["resume"]?.string == chatId)
        #expect(start["prompt"]?.string == "another recipe", "the question, and nothing else of the chat")
        await wait { c.engine == .chatgpt && c.liveHandle == "chatgpt-1" }
        #expect(c.engine == .chatgpt)
        #expect(c.items.count { $0.isYours } == 3, "the question isn't shown twice")
        #expect(c.items.contains { $0.kind == .notice(refusal, isError: true) }, "and you see why")
        await wait { app.model.activity.recent.first?.action == "asked ChatGPT" }
        #expect(app.model.activity.recent.first?.detail.contains("recipe") == false)

        app.model.sessions.handleNotification("session.event", params: ["handle": "chatgpt-1", "message": ["type": "assistant", "engine": "chatgpt", "uuid": "g1", "message": ["content": "Pesto."]]])
        #expect(c.unanswered == nil)
        #expect(c.unseen(by: .claude)?.text == "ChatGPT: Pesto.", "Claude has the question already")
    }

    @Test(arguments: [ChatRouter.Topic.personal, nil]) func whatCouldBePersonalWaitsForYou(_ topic: ChatRouter.Topic?) async throws {
        let app = App(topic: topic), c = chat(in: app)
        c.addLocalPrompt("is the rash normal")
        refuse(c, in: app)
        try await Task.sleep(for: .milliseconds(100))
        #expect(app.started.isEmpty && c.engine == .claude && c.unanswered == "is the rash normal")
        #expect(ChatSwitch.suggestion(for: "", talkingTo: .claude, in: app.model.chatSituation, chatGPTIsOut: false) == .limit(.claude), "offered right away")
    }

    @Test func aBusyMomentIsNotALimit() {
        let app = App(topic: .everyday), c = chat(in: app)
        c.addLocalPrompt("another recipe")
        c.apply(["type": "assistant", "error": "rate_limit", "message": ["model": "<synthetic>", "content": "API Error: the server is busy"]])
        #expect(c.refusal != nil && !app.model.sessions.isOutOfLimit(c))
        c.addLocalPrompt("again")
        #expect(c.refusal == nil)
    }

    @Test func onlyWhenNothingElseHasToGoAlong() {
        func question(_ history: [JSONValue], _ prompt: String, chatGPT: String? = nil, _ change: (Conversation) -> Void = { _ in }) -> String? {
            let c = Conversation(id: "c", kind: .assistant, sessionId: claudeId, chatGPTId: chatGPT, cwd: "/", title: "t")
            c.loadHistory(history)
            c.addLocalPrompt(prompt)
            c.apply(["type": "assistant", "error": "rate_limit", "message": ["model": "<synthetic>", "content": .string(refusal)]])
            change(c)
            return c.questionForChatGPT
        }
        let before = [said("hi", by: "user"), said("Hello.", by: "assistant")]
        #expect(question([], "a soup recipe") == "a soup recipe", "a new chat")
        #expect(question(before, "a soup recipe") == nil, "ChatGPT hasn't seen the start of this one")
        #expect(question([], "what's this?\n\n(Shared from Safari: the tab “Foxes”)") == nil, "something on your screen")
        #expect(question([], "x\n\n(with a picture of the window)") == nil)
        #expect(question([], "x") { $0.taint = "a web page" } == nil)
        #expect(question([], "x") { $0.taskGoal = "x" } == nil)
        #expect(question([], "x") { $0.automationRunID = UUID() } == nil)
        #expect(question([], "x") { $0.nextEngine = .chatgpt } == nil, "you're already switching")
        #expect(question([], "x") { $0.apply(["type": "assistant", "message": ["content": "Half an answer"]]) } == nil)
        let coding = Conversation(id: "k", sessionId: claudeId, cwd: "/tmp", title: "t")
        coding.addLocalPrompt("x")
        #expect(coding.questionForChatGPT == nil)
    }

    @Test func itReadsTheSameAfterARestart() {
        let c = Conversation(id: "c", kind: .assistant, sessionId: claudeId, chatGPTId: chatId, cwd: "/", title: "t")
        let asked = [said("another recipe", by: "user"), said(refusal, by: "assistant", model: "<synthetic>")]
        c.loadHistory(asked)
        #expect(c.unanswered == "another recipe" && c.lastProblem == refusal)
        #expect(c.unseen(by: .chatgpt, asking: "x") == nil || c.unseen(by: .chatgpt)?.text.contains("limit") != true, "the refusal isn't something Claude said")
        c.replaceHistory(asked + [said("another recipe", by: "user", .chatgpt), said("Pesto.", by: "assistant", .chatgpt)])
        #expect(c.items.map(\.kind) == [.user("another recipe"), .notice(refusal, isError: true), .assistant("Pesto.")])
        #expect(c.unanswered == nil && c.lastProblem == nil)
        // Asked again after a real answer, it's a new question.
        c.replaceHistory([said("a joke", by: "user"), said("Knock knock.", by: "assistant"), said("a joke", by: "user", .chatgpt)])
        #expect(c.items.count { $0.isYours } == 2)
    }

    @Test func aReachedLimitShowsAtOnce() {
        let usage = UsageStore(client: AgentClient())
        let reset = Date(timeIntervalSinceNow: 3600)
        usage.apply(["rate_limits_available": true, "rate_limits": ["five_hour": ["utilization": 96], "seven_day": ["utilization": 40]]])
        usage.reached(RateLimitInfo(status: "allowed", limitType: "five_hour"))
        #expect(usage.usage?.session?.fraction == 0.96)
        usage.reached(RateLimitInfo(status: "rejected", limitType: "five_hour", resetsAt: reset))
        #expect(usage.usage?.session?.fraction == 1 && usage.usage?.session?.resetsAt == reset)
        #expect(usage.usage?.weekly?.fraction == 0.4 && usage.usage?.windows.count == 2)
    }
}
