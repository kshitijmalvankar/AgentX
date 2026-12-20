import Foundation
import Testing
@testable import AgentXKit

/// AgentX learns from the choices you change, and only from those.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ChatHabitsTests {
    private let idle = ChatRouter.Situation(chatGPTReady: true, claudeUsed: 0.1)
    private let efforts = ["low", "medium", "high", "xhigh", "max"]

    @Test func twoChangesTheSameWayAreEnough() {
        let scratch = ScratchDefaults("agentx-habits")
        defer { scratch.remove() }
        let habits = ChatHabits(directory: scratch.folder, defaults: scratch.defaults)
        func who(_ subject: ChatWork.Subject, _ topic: ChatRouter.Topic? = .everyday) -> ChatEngine {
            ChatPlan(.init(topic: topic, work: .normal, subject: subject), habits: habits, in: idle).engine
        }
        habits.picked(.chatgpt, for: .cooking)
        #expect(who(.cooking) == .claude && !habits.hasLearned && habits.learned.isEmpty, "once could be chance")
        habits.picked(.chatgpt, for: .cooking)
        #expect(who(.cooking) == .chatgpt && who(.cooking, .careful) == .chatgpt)
        #expect(who(.science) == .claude, "only for that subject")
        #expect(habits.learned.map(\.what) == ["ChatGPT"])
        #expect(ChatPlan(.init(topic: .everyday, subject: .cooking), habits: habits, in: idle).choice.why == "your usual pick for cooking")

        // However sure it was, two or three changes the other way undo it.
        for _ in 0..<9 { habits.picked(.chatgpt, for: .cooking) }
        for _ in 0..<2 { habits.picked(.claude, for: .cooking) }
        #expect(who(.cooking) == .claude && !habits.hasLearned)
        for _ in 0..<3 { habits.picked(.claude, for: .cooking) }
        #expect(habits.engine(for: .cooking) == .claude)
        let busy = ChatRouter.Situation(chatGPTReady: true, claudeUsed: 0.9)
        #expect(ChatPlan(.init(topic: .everyday, subject: .cooking), habits: habits, in: busy).engine == .claude, "you prefer Claude here, so it isn't saved")
    }

    @Test func nothingLearnedMovesWhatsPersonal() {
        let scratch = ScratchDefaults("agentx-habits")
        defer { scratch.remove() }
        let habits = ChatHabits(directory: scratch.folder, defaults: scratch.defaults)
        for subject in ChatWork.Subject.allCases {
            for _ in 0..<3 { habits.picked(.chatgpt, for: subject); habits.wanted(stronger: false, for: subject) }
            for topic in [ChatRouter.Topic.personal, nil] {
                let plan = ChatPlan(.init(topic: topic, work: .quick, subject: subject), habits: habits, in: idle)
                #expect(plan.engine == .claude && plan.level == .usual)
            }
            #expect(ChatPlan(.init(topic: .picture, subject: subject), habits: habits, in: idle).engine == .chatgpt)
        }
        #expect(habits.counts[.other] == nil, "too mixed to learn from")
        #expect(ChatPlan(.init(topic: .everyday, subject: .cooking), habits: habits, in: .init(chatGPTReady: false)).engine == .claude)
    }

    @Test func aStrongerModelNextTime() {
        let scratch = ScratchDefaults("agentx-habits")
        defer { scratch.remove() }
        let habits = ChatHabits(directory: scratch.folder, defaults: scratch.defaults)
        func level(_ work: ChatWork.Amount) -> ChatLevel { ChatPlan(.init(topic: .careful, work: work, subject: .code), habits: habits, in: idle).level }
        habits.wanted(stronger: true, for: .code)
        #expect(level(.quick) == .light)
        habits.wanted(stronger: true, for: .code)
        #expect(level(.quick) == .usual && level(.normal) == .strong && level(.hard) == .strong)
        #expect(habits.learned.map(\.what) == ["a stronger model"])
        let plan = ChatPlan(.init(topic: .everyday, work: .normal, subject: .code), habits: habits, in: idle)
        #expect(plan.why(.init(label: "Opus 5.5, high effort")) == "Opus 5.5, high effort", "it isn't a hard question, so it doesn't say so")
    }

    @Test func itKeepsCountsAndForgets() throws {
        let scratch = ScratchDefaults("agentx-habits")
        defer { scratch.remove() }
        let defaults = scratch.defaults, file = scratch.folder.appendingPathComponent("chat-habits.json")
        let habits = ChatHabits(directory: scratch.folder, defaults: defaults)
        for _ in 0..<2 { habits.picked(.chatgpt, for: .cooking); habits.wanted(stronger: true, for: .code) }
        let saved = try JSONDecoder().decode([String: [String: Int]].self, from: Data(contentsOf: file))
        #expect(saved == ["cooking": ["engine": 2, "level": 0], "code": ["engine": 0, "level": 2]], "counts, and nothing else")
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
        #expect(ChatHabits(directory: scratch.folder, defaults: defaults).counts == habits.counts, "after a restart")

        defaults.set(false, forKey: ChatChoiceSettings.learnKey)
        habits.picked(.claude, for: .cooking)
        #expect(habits.counts[.cooking]?.engine == 2 && habits.engine(for: .cooking) == nil && habits.shift(for: .code) == 0 && !habits.hasLearned, "off: it neither learns nor uses it")
        defaults.set(true, forKey: ChatChoiceSettings.learnKey)
        habits.forget(.cooking)
        #expect(habits.learned.map(\.subject) == [.code])
        habits.forgetAll()
        #expect(ChatHabits(directory: scratch.folder, defaults: defaults).counts.isEmpty)
    }

    /// The app around it: what counts as a change of yours.
    private func app(_ scratch: ScratchDefaults, _ topic: ChatRouter.Topic?) -> AppModel {
        let dir = scratch.folder, defaults = scratch.defaults
        let app = AppModel(activity: ActivityLog(fileURL: dir.appendingPathComponent("activity.jsonl")), automations: AutomationCenter(directory: dir, defaults: defaults),
                           tasks: TaskStore(directory: dir), habits: ChatHabits(directory: dir, defaults: defaults), defaults: defaults)
        app.topicOf = { _ in topic }
        app.subjectOf = { _ in .cooking }
        app.client.standIn = { method, _ in method == "session.start" ? ["handle": "h"] : [:] }
        app.chatGPT.setup = .ready
        app.chatGPT.apply(status: ["signedIn": true, "plan": "go"])
        return app
    }

    @Test(arguments: [ChatRouter.Topic.everyday, .careful, .personal, .picture, nil]) func onlyMattersOfTasteCount(_ topic: ChatRouter.Topic?) async {
        let scratch = ScratchDefaults("agentx-habits")
        defer { scratch.remove() }
        let app = app(scratch, topic)
        await app.learnPick(.chatgpt, for: "x")
        #expect(app.chatHabits.counts[.cooking]?.engine == (topic == .everyday || topic == .careful ? 1 : nil))
    }

    @Test func changingTheModelCountsOncePerChat() async {
        let scratch = ScratchDefaults("agentx-habits")
        defer { scratch.remove() }
        let app = app(scratch, .everyday)
        func start(_ question: SortedQuestion) async -> Conversation {
            let plan = ChatPlan(question, in: idle)
            return await app.sessions.startAssistant(prompt: "a question", plan: plan, setup: plan.level == .light ? .init(model: "haiku") : .init())
        }
        let c = await start(.init(topic: .everyday, work: .quick))
        await app.change(c, model: "opus", effort: nil)
        #expect(c.model == "opus" && app.chatHabits.counts[.cooking]?.level == 1)
        await app.change(c, model: "opus", effort: .max)
        #expect(c.effort == .max && app.chatHabits.counts[.cooking]?.level == 1, "one chat, one hint")

        let lighter = await start(.init(topic: .everyday, work: .normal))
        await app.change(lighter, model: nil, effort: .low)
        #expect(app.chatHabits.counts[.cooking] == nil, "and one the other way takes it back")
        let mine = await start(.init(topic: .personal))
        await app.change(mine, model: "haiku", effort: nil)
        #expect(mine.model == "haiku" && app.chatHabits.counts.isEmpty, "it works, but teaches nothing")
    }

    @Test func aPickInANewChatIsThatChatsHint() async {
        let scratch = ScratchDefaults("agentx-habits")
        defer { scratch.remove() }
        let app = app(scratch, .everyday)
        let question = SortedQuestion(topic: .everyday, work: .normal)
        let same = await app.sessions.startAssistant(prompt: "x", plan: ChatPlan(question, pick: .claude, in: idle))
        let other = await app.sessions.startAssistant(prompt: "x", engine: .chatgpt, plan: ChatPlan(question, pick: .chatgpt, in: idle))
        #expect(!same.hasTaughtPick && other.hasTaughtPick)
        // Taking up a suggestion isn't a click on the switch, and the mark goes with the switch.
        same.nextEngine = .chatgpt
        #expect(!same.isYourSwitch)
        same.isYourSwitch = true
        same.nextEngine = nil
        #expect(!same.isYourSwitch)
    }
}
