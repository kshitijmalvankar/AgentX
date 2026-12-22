// A ChatGPT chat, through Codex (see codex.ts).
//
// It behaves like a Claude session to the rest of AgentX: the same start, send,
// stop and close, and the same messages. Codex's events are turned into those
// messages here, kept in the chat's file (codexChats.ts) and sent to the app.

import { randomUUID } from "node:crypto";
import { mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { codexService, emptyFolder, type Codex, type CodexListener, type CodexService } from "./codex.ts";
import { appendToChat, stamped, type ChatEntry } from "./codexChats.ts";
import { handle, log, notify } from "./rpc.ts";

const today = (now = new Date()) => now.toLocaleDateString("en", { weekday: "long", month: "long", day: "numeric", year: "numeric" });

/** What ChatGPT is told before a chat. The date is all it learns about you or this Mac. */
export const instructions = (date = today()) => `You are ChatGPT, answering in AgentX, an app on the user's Mac. This is an ordinary chat.
Today is ${date}. What you remember is older than that. For the latest, current, most recent or next of anything, first search the web for how things stand today, without putting a year you remember in the search.
- Answer the question directly, in Markdown, at a length that fits it. No preamble about what you're about to do.
- Link the pages you used.
- Make a picture when the user asks for one. The app shows it, so add at most one short sentence.
- You can't see or change anything on this Mac: no files, apps, calendar, mail, notes or commands. If the user asks for that, say that Claude can do it in AgentX.
- If you need to ask something, ask it in your reply, never with a tool.`;

export type CodexStart = {
  prompt?: string; resume?: string; model?: string; effort?: string;
  /** A new chat that's one with this Claude session. Only noted in the chat's file, never sent. */
  claude?: string;
};

type State = "starting" | "running" | "idle" | "ended";
type Out = (method: string, params: any) => void;

export class CodexSession implements CodexListener {
  readonly handle = randomUUID();
  readonly engine = "chatgpt";
  sessionId: string | undefined;
  state: State = "starting";
  private codex: Codex | undefined;
  private opened: Promise<void> | undefined;
  private turnId: string | undefined;
  /** Follow-ups typed while ChatGPT is answering: they go next. */
  private queue: string[] = [];
  private busy = false;
  private stopAsked = false;
  /** The reply being written: kept if you stop it half way. */
  private partial: { id: string; text: string } | undefined;
  private lastError: any;
  private saving: Promise<void> = Promise.resolve();
  /** The date ChatGPT was last told. */
  private toldDate = "";
  private model: string | undefined;
  private effort: string | undefined;
  private readonly claude: string | undefined;
  private readonly service: CodexService;
  private readonly out: Out;
  private readonly onEnd: (s: CodexSession) => void;

  constructor(params: CodexStart, onEnd: (s: CodexSession) => void, service = codexService, out: Out = notify) {
    this.sessionId = params.resume;
    this.model = params.model;
    this.effort = params.effort;
    this.claude = params.claude;
    this.service = service;
    this.out = out;
    this.onEnd = onEnd;
  }

  private get home(): string {
    return this.service.home!;
  }

  /** Start Codex if needed, and this chat in it (new, or where it left off). */
  private open(): Promise<void> {
    this.opened ??= (async () => {
      const codex = await this.service.hold(this);
      this.codex = codex;
      const settings = { cwd: emptyFolder(this.home), approvalPolicy: "never", baseInstructions: instructions(this.toldDate = today()), model: this.model ?? null };
      const started = this.sessionId
        ? await codex.request("thread/resume", { threadId: this.sessionId, excludeTurns: true, ...settings })
        : await codex.request("thread/start", settings);
      // Nothing is sent before this holds: the chat may only read its empty folder.
      const profile = started.activePermissionProfile?.id;
      if (profile !== "chat" || started.sandbox?.type !== "readOnly" || started.sandbox?.networkAccess) {
        throw new Error("Codex didn't take AgentX's safety settings, so AgentX stopped before sending anything.");
      }
      const isNew = !this.sessionId;
      this.sessionId = started.thread.id as string;
      if (isNew) await appendToChat(this.home, this.sessionId, [{ type: "chat", version: 1, createdAt: new Date().toISOString(), claude: this.claude }]);
      this.out("session.started", { handle: this.handle, sessionId: this.sessionId, model: this.model });
    })();
    return this.opened;
  }

  send(text: string): void {
    if (this.busy) {
      this.queue.push(text);
      return;
    }
    this.busy = true;
    void this.turn(text);
  }

  private async turn(text: string): Promise<void> {
    this.stopAsked = false;
    this.lastError = undefined;
    this.setState("running");
    // Let the app hear back about the start before anything arrives for it.
    await new Promise((resolve) => setImmediate(resolve));
    try {
      await this.open();
      if (this.stopAsked) return this.finish({ status: "interrupted" });
      this.save({ type: "user", message: { role: "user", content: text } });
      const input = [{ type: "text", text, text_elements: [] }];
      // A chat left open past midnight: its instructions can't change any more, so the new date goes along.
      if (this.toldDate !== today()) input.unshift({ type: "text", text: `(Today is now ${this.toldDate = today()}.)`, text_elements: [] });
      await this.codex!.request("turn/start", {
        threadId: this.sessionId, input, model: this.model ?? null, effort: this.effort ?? null,
      });
    } catch (err) {
      const message = err instanceof Error ? err.message : String(err);
      if (this.state === "ended") return;
      log(`chatgpt ${this.handle.slice(0, 8)}:`, message);
      // Opening failed: try again from scratch with the next message.
      if (!this.turnId) this.opened = undefined;
      this.finish({ status: "failed", error: { message } });
    }
  }

  /** Keep a message in the chat's file; with `show`, send it to the app too. */
  private save(entry: ChatEntry, show = false): void {
    const full = stamped(entry);
    if (show) this.out("session.event", { handle: this.handle, message: full });
    const { home, sessionId } = this;
    if (!sessionId) return;
    this.saving = this.saving.then(() => appendToChat(home, sessionId, [full])).catch((err) => log("couldn't save a ChatGPT message:", err.message));
  }

  private show(message: unknown): void {
    this.out("session.event", { handle: this.handle, message });
  }

  private say(content: unknown[]): void {
    this.save({ type: "assistant", message: { role: "assistant", content } }, true);
  }

  private toolUse(id: string, name: string, input: unknown): void {
    this.say([{ type: "tool_use", id, name, input }]);
  }

  private toolResult(id: string, content: string, isError = false): void {
    this.save({ type: "user", message: { role: "user", content: [{ type: "tool_result", tool_use_id: id, content, is_error: isError }] } }, true);
  }

  onCodex(method: string, p: any): void {
    if (!this.sessionId || p.threadId !== this.sessionId) return;
    switch (method) {
      case "turn/started":
        this.turnId = p.turn?.id;
        // Stop was pressed while it was starting.
        if (this.stopAsked) void this.interrupt().catch(() => {});
        break;
      case "item/started":
        this.itemStarted(p.item);
        break;
      case "item/agentMessage/delta":
        if (this.partial?.id !== p.itemId) this.beginReply(p.itemId);
        this.partial!.text += p.delta;
        this.show({ type: "stream_event", event: { type: "content_block_delta", delta: { type: "text_delta", text: p.delta } } });
        break;
      case "item/reasoning/summaryTextDelta":
        this.show({ type: "stream_event", event: { type: "content_block_delta", delta: { type: "thinking_delta", thinking: p.delta } } });
        break;
      case "item/completed":
        this.itemCompleted(p.item);
        break;
      case "error":
        if (!p.willRetry) this.lastError = p.error;
        break;
      case "turn/completed":
        this.finish(p.turn ?? {});
        break;
    }
  }

  private beginReply(id: string): void {
    this.partial = { id, text: "" };
    this.show({ type: "stream_event", event: { type: "message_start" } });
  }

  private itemStarted(item: any): void {
    if (item?.type === "agentMessage") this.beginReply(item.id);
    // A picture takes a while: show that it's being made.
    if (item?.type === "imageGeneration") this.toolUse(item.id, "MakePicture", {});
  }

  private itemCompleted(item: any): void {
    switch (item?.type) {
      case "agentMessage":
        if (this.partial?.id === item.id) this.partial = undefined;
        if (item.text?.trim()) this.say([{ type: "text", text: item.text }]);
        break;
      case "reasoning": {
        const summary = (item.summary ?? []).join("\n\n").trim();
        if (summary) this.say([{ type: "thinking", thinking: summary }]);
        break;
      }
      case "webSearch": {
        const opened = item.action?.type === "open_page" ? item.action.url : undefined;
        this.toolUse(item.id, opened ? "WebFetch" : "WebSearch", opened ? { url: opened } : { query: item.query });
        this.toolResult(item.id, searchResults(item.results));
        break;
      }
      case "imageGeneration": {
        const path = this.pictureFile(item);
        if (!path) {
          const why = pictureFailure(item.failure);
          this.toolResult(item.id, why, true);
          this.save({ type: "system", subtype: "notice", text: why }, true);
          break;
        }
        this.toolResult(item.id, "Made the picture.");
        this.say([{ type: "picture", path, description: item.revisedPrompt ?? "" }]);
        break;
      }
      case "userMessage":
      case "contextCompaction":
      case undefined:
        break;
      default:
        // The settings leave nothing else to use. If Codex finds something anyway, show it.
        this.toolUse(item.id, item.type, {});
        this.toolResult(item.id, item.status ?? "");
    }
  }

  /** The picture's file: where Codex put it, or written here from the data it sent. */
  private pictureFile(item: any): string | undefined {
    const folder = join(this.home, "generated_images");
    if (typeof item.savedPath === "string" && item.savedPath.startsWith(folder + "/") && !item.savedPath.includes("/../")) return item.savedPath;
    if (typeof item.result !== "string" || !item.result) return undefined;
    const own = join(folder, this.sessionId!);
    mkdirSync(own, { recursive: true, mode: 0o700 });
    const path = join(own, `${randomUUID()}.png`);
    writeFileSync(path, Buffer.from(item.result, "base64"), { mode: 0o600 });
    return path;
  }

  private finish(turn: any): void {
    if (this.state === "ended") return;
    this.turnId = undefined;
    const partial = this.partial;
    this.partial = undefined;
    if (partial?.text.trim()) this.say([{ type: "text", text: partial.text }]);
    if (turn.status === "interrupted") {
      this.queue = [];
      this.save({ type: "system", subtype: "notice", text: "You stopped ChatGPT." }, true);
    } else if (turn.status === "completed") {
      this.save({ type: "result", subtype: "success", is_error: false, duration_ms: turn.durationMs ?? undefined }, true);
    } else {
      const { subtype, message } = explain(turn.error ?? this.lastError);
      this.save({ type: "result", subtype, is_error: true, errors: [message] }, true);
      this.dropQueue();
    }
    this.busy = false;
    const next = this.queue.shift();
    if (next !== undefined) return this.send(next);
    this.setState("idle");
    void sendUsage(this.service, this.out);
  }

  /** Messages that were waiting for their turn can't go any more: say so, rather than lose them without a word. */
  private dropQueue(): void {
    const count = this.queue.splice(0).length;
    if (count) this.save({ type: "system", subtype: "notice", text: count === 1 ? "Your next message wasn't sent. Send it again." : `Your next ${count} messages weren't sent. Send them again.` }, true);
  }

  async interrupt(): Promise<void> {
    this.queue = [];
    this.stopAsked = true;
    if (this.codex && this.turnId) await this.codex.request("turn/interrupt", { threadId: this.sessionId, turnId: this.turnId });
  }

  async setModel(model?: string): Promise<void> {
    this.model = model ?? undefined;
  }

  async setEffort(effort: string | null): Promise<void> {
    this.effort = effort ?? undefined;
  }

  onCodexExit(why: string): void {
    this.codex = undefined;
    this.end(why);
  }

  close(): void {
    if (this.turnId) void this.interrupt().catch(() => {});
    this.service.release(this);
    this.end();
  }

  private end(error?: string): void {
    if (this.state === "ended") return;
    const partial = this.partial;
    this.partial = undefined;
    if (partial?.text.trim()) this.say([{ type: "text", text: partial.text }]);
    this.dropQueue();
    this.setState("ended");
    this.onEnd(this);
    this.out("session.ended", { handle: this.handle, sessionId: this.sessionId, error });
  }

  private setState(state: State): void {
    if (this.state === state) return;
    this.state = state;
    this.out("session.state", { handle: this.handle, sessionId: this.sessionId, state });
  }

  /** For tests: everything so far is in the chat's file. */
  async saved(): Promise<void> {
    await this.saving;
  }
}

function searchResults(results: any): string {
  if (!Array.isArray(results)) return "";
  return results.filter((r) => typeof r?.url === "string").slice(0, 10).map((r) => `${r.title ?? r.url}\n${r.url}`).join("\n\n");
}

function pictureFailure(failure: any): string {
  if (failure?.type === "usageLimitExceeded") return `You've used up ChatGPT's picture limit${resetText(failure.resetsAt)}.`;
  return "ChatGPT couldn't make this picture.";
}

function resetText(resetsAt: unknown): string {
  if (typeof resetsAt !== "number") return "";
  return `. It resets ${new Date(resetsAt * 1000).toLocaleString("en", { month: "long", day: "numeric", hour: "numeric", minute: "2-digit" })}`;
}

/** What went wrong, in plain words. */
export function explain(error: any): { subtype: string; message: string } {
  const info = error?.codexErrorInfo;
  const kind = typeof info === "string" ? info : info && typeof info === "object" ? Object.keys(info)[0] : undefined;
  switch (kind) {
    case "usageLimitExceeded":
      return { subtype: "limit_reached", message: "You've used up your ChatGPT limit. Ask Claude, or wait until it resets (Settings → Account shows when)." };
    case "unauthorized":
      return { subtype: "signed_out", message: "ChatGPT needs you to sign in again: Settings → Account." };
    case "contextWindowExceeded":
      return { subtype: "chat_too_long", message: "This chat is too long for ChatGPT. Start a new one." };
    case "rateLimitExceeded":
    case "serverOverloaded":
      return { subtype: "busy", message: "ChatGPT is busy right now. Try again in a minute." };
    case "httpConnectionFailed":
    case "responseStreamConnectionFailed":
    case "responseStreamDisconnected":
    case "responseTooManyFailedAttempts":
      return { subtype: "no_connection", message: "ChatGPT couldn't be reached. Check your internet connection and try again." };
    default:
      return { subtype: "error", message: error?.message || "ChatGPT couldn't answer." };
  }
}

// MARK: Account

/** Used for one-off questions to Codex (who's signed in, how much is used). */
class Visitor implements CodexListener {
  onCodex(_method: string, _params: any): void {}
  onCodexExit(_why: string): void {}
}

/** Waits for a sign-in to finish on OpenAI's page. */
class SignIn implements CodexListener {
  loginId: string | undefined;
  timer: ReturnType<typeof setTimeout> | undefined;
  private readonly done: (success: boolean, error?: string) => void;
  constructor(done: (success: boolean, error?: string) => void) { this.done = done; }
  onCodex(method: string, p: any): void {
    if (method === "account/login/completed" && (!p.loginId || p.loginId === this.loginId)) this.done(!!p.success, p.error ?? undefined);
  }
  onCodexExit(why: string): void { this.done(false, why); }
}

const windowOf = (w: any) => (w ? { minutes: w.windowDurationMins ?? null, usedPercent: w.usedPercent, resetsAt: w.resetsAt ?? null } : undefined);

async function readUsage(codex: Codex): Promise<unknown> {
  const r = await codex.request("account/rateLimits/read");
  return {
    allowed: r.ordinaryUsageAllowed ?? null,
    reached: !!r.rateLimits?.rateLimitReachedType,
    windows: [windowOf(r.rateLimits?.primary), windowOf(r.rateLimits?.secondary)].filter(Boolean),
  };
}

async function visit<T>(service: CodexService, fn: (codex: Codex) => Promise<T>): Promise<T> {
  const visitor = new Visitor();
  try {
    return await fn(await service.hold(visitor));
  } finally {
    service.release(visitor);
  }
}

async function sendUsage(service: CodexService, out: Out): Promise<void> {
  try {
    out("chatgpt.usage", await visit(service, readUsage));
  } catch (err) {
    log("ChatGPT usage unavailable:", err instanceof Error ? err.message : String(err));
  }
}

/** Signed in or not, the plan, the models and how much is used. Never the sign-in itself. */
export async function chatgptStatus(service = codexService): Promise<unknown> {
  if (!service.isAvailable) return { signedIn: false };
  return visit(service, async (codex) => {
    const { account } = await codex.request("account/read", { refreshToken: false });
    if (account?.type !== "chatgpt") return { signedIn: false };
    const [models, usage] = await Promise.all([
      codex.request("model/list", {}).then((r) => r.data, () => []),
      readUsage(codex).catch(() => null),
    ]);
    return {
      signedIn: true, email: account.email ?? null, plan: account.planType ?? null, usage,
      models: models.filter((m: any) => !m.hidden).map((m: any) => ({
        value: m.model, displayName: String(m.displayName).replace(/-/g, " "), description: m.description,
        supportedEffortLevels: (m.supportedReasoningEfforts ?? []).map((e: any) => e.reasoningEffort),
      })),
    };
  });
}

let signIn: SignIn | undefined;

async function startSignIn(service: CodexService, out: Out): Promise<{ authUrl: string }> {
  await cancelSignIn(service);
  const waiting: SignIn = new SignIn((success, error) => {
    if (signIn !== waiting) return;
    signIn = undefined;
    clearTimeout(waiting.timer);
    service.release(waiting);
    out("chatgpt.login", { success, error });
  });
  const codex = await service.hold(waiting);
  signIn = waiting;
  try {
    const login = await codex.request("account/login/start", { type: "chatgpt" });
    waiting.loginId = login.loginId;
    waiting.timer = setTimeout(() => { void cancelSignIn(service).then(() => out("chatgpt.login", { success: false, error: "The sign-in page timed out." })); }, 10 * 60_000);
    waiting.timer.unref();
    return { authUrl: login.authUrl };
  } catch (err) {
    signIn = undefined;
    service.release(waiting);
    throw err;
  }
}

async function cancelSignIn(service: CodexService): Promise<void> {
  const waiting = signIn;
  signIn = undefined;
  if (!waiting) return;
  clearTimeout(waiting.timer);
  try {
    if (waiting.loginId) await (await service.hold(waiting)).request("account/login/cancel", { loginId: waiting.loginId });
  } catch (err) {
    log("couldn't cancel the ChatGPT sign-in:", err instanceof Error ? err.message : String(err));
  } finally {
    service.release(waiting);
  }
}

export function registerChatGPTHandlers(service = codexService): void {
  // From the app: its own folder for Codex, and the program once OpenAI's signature on it checked out.
  handle("chatgpt.configure", (p: { home?: string; path?: string | null; args?: string[] }) => {
    if (typeof p.home !== "string" || !p.home.startsWith("/")) throw new Error("ChatGPT needs a folder.");
    service.configure({ home: p.home, path: p.path ?? undefined, args: Array.isArray(p.args) ? p.args : undefined });
    return { available: service.isAvailable };
  });
  handle("chatgpt.status", () => chatgptStatus(service));
  handle("chatgpt.login", () => startSignIn(service, notify));
  handle("chatgpt.login.cancel", () => cancelSignIn(service));
  handle("chatgpt.logout", () => visit(service, (codex) => codex.request("account/logout")).then(() => ({ signedIn: false })));
}
