import Foundation
import Testing
@testable import AgentXKit

/// The model matches the question: smaller for quick ones, more thinking for hard ones.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ChatWorkTests {
    private let all = ["low", "medium", "high", "xhigh", "max"]
    private func model(_ value: String, _ resolved: String, _ name: String, _ efforts: [String]? = nil) -> ModelInfo {
        ModelInfo(value: value, resolvedModel: resolved, displayName: name, supportedEffortLevels: efforts ?? all)
    }
    private func models(default usual: String = "claude-opus-5-5") -> [ModelInfo] {
        [model("default", usual, "Default (recommended)"), model("opus", "claude-opus-5-5", "Opus 5.5"), model("sonnet", "claude-sonnet-5-5", "Sonnet 5.5"),
         model("fable", "claude-fable-5-2", "Fable 5.2"), model("haiku", "claude-haiku-5-5", "Haiku 5.5")]
    }

    @Test func onlyGeneralQuestionsChangeTheModel() {
        #expect(ChatLevel.matching(.init(topic: .everyday, work: .quick)) == .light)
        #expect(ChatLevel.matching(.init(topic: .careful, work: .normal)) == .usual)
        #expect(ChatLevel.matching(.init(topic: .careful, work: .hard)) == .strong)
        for topic in [ChatRouter.Topic.personal, .picture, nil] {
            #expect(ChatLevel.matching(.init(topic: topic, work: .quick), shift: -1) == .usual, "your Mac and your life keep the usual model")
        }
        #expect(ChatLevel.matching(.init(topic: .everyday)) == .usual, "Apple's model couldn't say")
        #expect(ChatLevel.matching(.init(topic: .everyday, work: .quick), shift: 1) == .usual)
        #expect(ChatLevel.matching(.init(topic: .everyday, work: .hard), shift: 1) == .strong)
    }

    @Test func eachLevelUsesWhatYourPlanHas() {
        #expect(ChatLevel.light.setup(.claude, models: models()) == .init(model: "haiku", label: "Haiku 5.5"))
        #expect(ChatLevel.usual.setup(.claude, models: models()) == .init())
        #expect(ChatLevel.strong.setup(.claude, models: models()) == .init(effort: .high, label: "Opus 5.5, high effort"), "Opus is the default already")
        #expect(ChatLevel.strong.setup(.claude, models: models(default: "claude-sonnet-5-5")) == .init(model: "opus", effort: .high, label: "Opus 5.5, high effort"))
        #expect(ChatLevel.strong.setup(.claude, models: models(default: "claude-fable-5-2")).label == "Fable 5.2, high effort", "never smaller than your own default")
        #expect(ChatLevel.light.setup(.claude, models: models(default: "claude-haiku-5-5")) == .init())
        for level in [ChatLevel.light, .usual, .strong] { #expect(level.setup(.claude, models: []) == .init(), "the account isn't loaded yet") }
        let luna = [ModelInfo(value: "gpt-6-luna", displayName: "GPT 6 Luna", supportedEffortLevels: all)]
        #expect(ChatLevel.strong.setup(.chatgpt, models: luna) == .init(effort: .high, label: "high effort"))
        #expect(ChatLevel.light.setup(.chatgpt, models: luna) == .init())
    }

    @Test func itSaysWhatItPickedAndWhy() {
        let idle = ChatRouter.Situation(chatGPTReady: true, claudeUsed: 0.1), low = ChatRouter.Situation(chatGPTReady: true, claudeUsed: 0.9)
        func why(_ topic: ChatRouter.Topic?, _ work: ChatWork.Amount?, _ s: ChatRouter.Situation) -> String? {
            let plan = ChatPlan(.init(topic: topic, work: work), in: s)
            return plan.why(plan.level.setup(plan.engine, models: models()))
        }
        #expect(why(.everyday, .quick, idle) == "Quick question: Haiku 5.5")
        #expect(why(.everyday, .hard, idle) == "Hard question: Opus 5.5, high effort")
        #expect(why(.careful, .hard, idle) == "Best for careful work · Opus 5.5, high effort")
        #expect(why(.everyday, .normal, idle) == nil && why(nil, nil, idle) == nil)
        #expect(why(.personal, nil, idle) == "About you or your Mac")
        #expect(why(.everyday, .quick, low) == "Saves Claude's limit")
        var off = idle
        off.matchesModel = false
        #expect(why(.everyday, .quick, off) == nil)
        #expect(ChatPlan(.init(topic: .everyday, work: .hard), pick: .claude, in: low).level == .strong, "also when you pick who answers")
    }

    @Test func aSmallModelMakesWayWhenTheChatGetsHarder() async {
        let scratch = ScratchDefaults("agentx-work")
        defer { scratch.remove() }
        let app = AppModel(activity: ActivityLog(fileURL: scratch.folder.appendingPathComponent("activity.jsonl")),
                           automations: AutomationCenter(directory: scratch.folder, defaults: scratch.defaults), tasks: TaskStore(directory: scratch.folder),
                           defaults: scratch.defaults)
        var calls: [(String, JSONValue)] = []
        app.client.standIn = { method, params in
            calls.append((method, params))
            return method == "session.start" ? ["handle": "h"] : [:]
        }
        func changes() -> Int { calls.count { $0.0 == "session.setModel" } }
        var plan = ChatPlan(.init(topic: .everyday, work: .quick), in: .init())
        #expect(plan.level == .light)
        plan.level = .light
        func start() async -> Conversation {
            calls = []
            return await app.sessions.startAssistant(prompt: "capital of Peru?", plan: plan, setup: plan.level.setup(.claude, models: models()))
        }
        app.amountOf = { $0.count < 20 ? .quick : .hard }

        let c = await start()
        #expect(calls.first { $0.0 == "session.start" }?.1["model"]?.string == "haiku")
        await app.sessions.send("and of Chile?", in: c)
        #expect(changes() == 0 && c.model == "haiku", "another quick one stays")
        await app.sessions.send("compare how both cities grew over four centuries", in: c)
        #expect(changes() == 1 && c.currentModel == nil)
        #expect(calls.first { $0.0 == "session.setModel" }?.1["model"]?.string == "default", "said out loud, or a chat that ran before would stay on the small one")
        await app.sessions.send("compare how both cities grew over five centuries", in: c)
        #expect(changes() == 1, "it moves up once")

        let mine = await start()
        await app.sessions.send("what's on my calendar", in: mine)
        #expect(changes() == 1, "short, but it's about your Mac")
    }
}
