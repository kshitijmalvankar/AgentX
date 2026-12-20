import AppKit
import Foundation
import Observation

/// Your ChatGPT account in AgentX: whether Codex is here and really OpenAI's, the
/// sign-in, the plan's models and how much of it is used. The sign-in itself stays with
/// Codex, in your Keychain; AgentX only hears whether there is one.
@MainActor
@Observable
public final class ChatGPTStore {
    enum Setup: Equatable {
        case checking, missing
        case untrusted(path: String, why: String)
        case ready
    }

    private(set) var setup: Setup = .checking
    /// Remembered between launches, so AgentX doesn't start Codex just to find out.
    public private(set) var isSignedIn: Bool
    public private(set) var plan: String?
    public private(set) var email: String?
    public private(set) var models: [ModelInfo] = []
    public private(set) var usage: PlanUsage?
    /// The plan's limit is used up.
    public private(set) var isOut = false
    public private(set) var isSigningIn = false
    public private(set) var isLoading = false
    public private(set) var error: String?

    @ObservationIgnored private let client: AgentClient
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var checked: Task<Void, Never>?
    @ObservationIgnored private var loadedAt: Date?
    /// Opens OpenAI's sign-in page.
    @ObservationIgnored var open: (URL) -> Void = { NSWorkspace.shared.open($0) }

    init(client: AgentClient, defaults: UserDefaults = .standard) {
        self.client = client
        self.defaults = defaults
        isSignedIn = defaults.bool(forKey: "chatGPTSignedIn")
        plan = defaults.string(forKey: "chatGPTPlan")
    }

    /// ChatGPT can answer right now.
    public var isReady: Bool { setup == .ready && isSignedIn && !isOut }
    public var planLabel: String { Self.planLabel(plan) }

    static func planLabel(_ plan: String?) -> String {
        guard let plan, !plan.isEmpty, plan != "unknown" else { return "ChatGPT" }
        return "ChatGPT \(plan.replacingOccurrences(of: "_", with: " ").capitalized)"
    }

    // MARK: Setting up

    /// Tell the engine where ChatGPT chats are kept, so they show in the list at once.
    /// Codex itself is looked for and checked in the background.
    func start() async {
        await configure(path: nil)
        check()
    }

    func check() {
        setup = .checking
        checked = Task {
            let shellPath = client.paths?.shellPath ?? ""
            let finding = await Task.detached(priority: .utility) { CodexLocator.find(shellPath: shellPath) }.value
            switch finding {
            case .missing:
                setup = .missing
            case .untrusted(let path, let why):
                setup = .untrusted(path: path, why: why)
            case .ready(let path):
                await configure(path: path)
                setup = .ready
            }
        }
    }

    private func configure(path: String?) async {
        _ = try? await client.call("chatgpt.configure", ["home": .string(ChatGPTFiles.standard.home.path), "path": .optional(path)])
    }

    /// Why a ChatGPT chat can't start, or nil. Waits for the check at launch.
    func blockedReason() async -> String? {
        await checked?.value
        switch setup {
        case .checking, .missing: return "ChatGPT needs OpenAI's Codex on this Mac. Settings → Account shows how to get it."
        case .untrusted(_, let why): return "AgentX won't start Codex: it isn't the program OpenAI signed (\(why))."
        case .ready: return isSignedIn ? nil : "Sign in to ChatGPT first: Settings → Account."
        }
    }

    // MARK: Account

    /// Reads the account, models and usage, unless that happened in the last few minutes.
    /// It starts Codex for a moment, so it's only called where they show.
    public func refreshIfNeeded() async {
        await checked?.value
        guard setup == .ready, isSignedIn || loadedAt == nil else { return }
        if let loadedAt, Date().timeIntervalSince(loadedAt) < 300 { return }
        await refresh()
    }

    public func refresh() async {
        await checked?.value
        guard setup == .ready, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            apply(status: try await client.call("chatgpt.status"))
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    func apply(status: JSONValue, now: Date = Date()) {
        loadedAt = now
        isSignedIn = status["signedIn"]?.bool ?? false
        plan = isSignedIn ? status["plan"]?.string : nil
        email = isSignedIn ? status["email"]?.string : nil
        models = isSignedIn ? (try? status["models"]?.decode([ModelInfo].self)) ?? [] : []
        if let usage = status["usage"], !usage.isNull { apply(usage: usage, now: now) }
        if !isSignedIn { usage = nil; isOut = false }
        defaults.set(isSignedIn, forKey: "chatGPTSignedIn")
        defaults.set(plan, forKey: "chatGPTPlan")
    }

    /// Also comes after every answer.
    func apply(usage json: JSONValue, now: Date = Date()) {
        let windows: [UsageWindow] = (json["windows"]?.array ?? []).compactMap { w in
            guard let percent = w["usedPercent"]?.number else { return nil }
            let minutes = w["minutes"]?.int ?? 0
            return UsageWindow(id: "chatgpt-\(minutes)", label: "ChatGPT \(Self.windowName(minutes: minutes))", fraction: min(1, max(0, percent / 100)),
                               resetsAt: w["resetsAt"]?.number.map { Date(timeIntervalSince1970: $0) })
        }
        usage = PlanUsage(plan: plan, windows: windows, fetchedAt: now)
        isOut = json["allowed"]?.bool == false || json["reached"]?.bool == true || windows.contains { $0.fraction >= 1 }
    }

    static func windowName(minutes: Int) -> String {
        switch minutes {
        case 1...360: "this session"
        case 361...2880: "today"
        case 2881...20_000: "this week"
        case 20_001...: "this month"
        default: "limit"
        }
    }

    /// Opens OpenAI's page in your browser. Codex waits for it to finish and keeps the result.
    public func signIn() async {
        error = nil
        isSigningIn = true
        do {
            let text = try await client.call("chatgpt.login")["authUrl"]?.string ?? ""
            guard let url = Self.signInPage(text) else {
                isSigningIn = false
                _ = try? await client.call("chatgpt.login.cancel")
                error = "Codex gave a sign-in address that isn't OpenAI's, so AgentX didn't open it."
                return
            }
            open(url)
        } catch {
            isSigningIn = false
            self.error = error.localizedDescription
        }
    }

    /// Only OpenAI's own sign-in page is ever opened.
    static func signInPage(_ text: String) -> URL? {
        guard let url = URL(string: text), url.scheme == "https", url.host() == "auth.openai.com", url.user() == nil else { return nil }
        return url
    }

    public func cancelSignIn() async {
        isSigningIn = false
        _ = try? await client.call("chatgpt.login.cancel")
    }

    public func signOut() async {
        do {
            apply(status: try await client.call("chatgpt.logout"))
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    func handleNotification(_ method: String, params: JSONValue) {
        switch method {
        case "chatgpt.usage":
            apply(usage: params)
        case "chatgpt.login":
            guard isSigningIn else { return }
            isSigningIn = false
            if params["success"]?.bool == true {
                Task { await refresh() }
            } else {
                error = params["error"]?.string ?? "The sign-in didn't finish."
            }
        default:
            break
        }
    }
}
