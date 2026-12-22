// Claude Code sessions, driven through the Agent SDK.
//
// - History: listSessions / getSessionMessages read ~/.claude/projects, so
//   sessions started in Terminal, VS Code or the Claude app show up too.
// - Live sessions: one `query()` per open conversation, in streaming-input
//   mode, so follow-up messages go to the same Claude Code process.
// - Approvals: `canUseTool` asks the Swift app, which shows Allow / Deny /
//   Always allow.
// - One main line: resuming always continues the session itself (never a
//   fork). If another app (Terminal, the Claude app) adds messages while
//   AgentX's process is idle, `session.isStale` reports it so the app can
//   restart from the newest message instead of writing a side branch.
// - Security: assistant and unattended sessions run under policy.ts (taint,
//   egress guard, path guard, rate limit) through PreToolUse/PostToolUse hooks.

import { randomUUID } from "node:crypto";
import { homedir } from "node:os";
import { setTimeout } from "node:timers/promises";
import {
  query,
  listSessions,
  getSessionMessages,
  getSessionInfo,
  archiveSession,
  renameSession,
  unarchiveSession,
  type CanUseTool,
  type EffortLevel,
  type PermissionMode,
  type PermissionResult,
  type PermissionUpdate,
  type Query,
  type SDKMessage,
  type SDKUserMessage,
  type McpServerConfig,
  type HookCallbackMatcher,
  type HookEvent,
  type PreToolUseHookInput,
  type PostToolUseHookInput,
  type PostToolUseFailureHookInput,
} from "@anthropic-ai/claude-agent-sdk";
import { AsyncQueue } from "./asyncQueue.ts";
import { readsAttached } from "./attachments.ts";
import { codexService } from "./codex.ts";
import { inOneList, inOrder, linkToClaude, listChats, readChat, type Row } from "./codexChats.ts";
import { CodexSession } from "./codexSession.ts";
import { chatCommands, merged, projectCommands, type ChatCommand } from "./commands.ts";
import { contextReport } from "./context.ts";
import { defaultByName, settingsNameAModel } from "./defaultModel.ts";
import { earlierMessages } from "./earlier.ts";
import { lastEntries, Prompts, remoteState, setRemoteControl, type Prompt } from "./phone.ts";
import { datedByLastMessage, lastMessageId, lastPermissionMode } from "./lastActivity.ts";
import { askTierTools, autoAllowedTools, checkInApp, checkedTools, macToolsServer, toolDefinitions, toolsFor, untrustedToolSources } from "./macTools.ts";
import { isReadOnlyConnectorTool, POLICY_INSTRUCTIONS, SessionPolicy, untrustedReminder } from "./policy.ts";
import { handle, log, notify, request } from "./rpc.ts";
import { TASK_FINISHED_TOOL, taskFinishedTool, taskInstructions, type TaskParams } from "./task.ts";

/** Load the same settings Claude Code uses: ~/.claude, project .claude/, and local overrides. */
const ALL_SETTINGS = ["user", "project", "local"] as const;

export type SessionState = "starting" | "running" | "waiting" | "idle" | "ended";

/** Read-only built-ins the assistant may use without asking (WebFetch asks once the session is tainted). */
const ASSISTANT_READ_TOOLS = ["Read", "Glob", "Grep", "WebSearch", "WebFetch"];

/** Built-ins worth an activity-log line when they run. */
const LOGGED_BUILTINS = new Set(["Write", "Edit", "MultiEdit", "NotebookEdit", "Bash", "WebFetch"]);

/** A picture attached to a message (e.g. a window you chose to share). */
export type ImageInput = { mediaType: string; data: string };

const IMAGE_TYPES = new Set(["image/png", "image/jpeg", "image/gif", "image/webp"]);
/** About 6 MB of picture per image, base64. */
const MAX_IMAGE_BASE64 = 8 * 1024 * 1024;

/** A user message's content: images first, then the text. */
/**
 * The app sends JSON null for options it leaves unset. The SDK fills in its
 * defaults only for missing ones (`allowedTools = []`), so a null reached
 * `allowedTools.filter` and every coding session failed to start. Drop them.
 */
export function withoutNulls<T extends object>(params: T): T {
  return Object.fromEntries(Object.entries(params).filter(([, value]) => value !== null)) as T;
}

export function userContent(text: string, images: ImageInput[] = []): string | unknown[] {
  if (images.length === 0) return text;
  if (images.length > 4) throw new Error("At most 4 images per message.");
  const blocks: unknown[] = images.map((image) => {
    if (!IMAGE_TYPES.has(image.mediaType)) throw new Error(`Unsupported image type ${image.mediaType}.`);
    if (typeof image.data !== "string" || image.data.length === 0 || image.data.length > MAX_IMAGE_BASE64) {
      throw new Error("Image is empty or too large.");
    }
    return { type: "image", source: { type: "base64", media_type: image.mediaType, data: image.data } };
  });
  blocks.push({ type: "text", text });
  return blocks;
}

/** Set by the app (`security.configure`); applies to sessions started afterwards. */
type SecurityConfig = {
  /** Paths the user allowed despite the path guard (Settings → Security). */
  pathExceptions: string[];
  /** Folders whose files don't taint a session (your projects). */
  trustedRoots: string[];
  /** The Claude Code binary AgentX verified (Anthropic's signature); used instead of the SDK's lookup. */
  claudePath?: string;
  /** Read-only connector tools allowed to run after untrusted content. Applies to running sessions too. */
  trustedTools: string[];
  /** All connector tools that only read run without asking. Applies to running sessions too. */
  trustConnectorReads: boolean;
};
/** The Claude Code program to start: only the one the app checked. Without it nothing starts (the SDK would pick one by itself). */
function verifiedClaude(): string {
  if (!security.claudePath) throw new Error("Claude can't start: AgentX hasn't confirmed that the Claude Code engine is Anthropic's.");
  return security.claudePath;
}

const security: SecurityConfig = { pathExceptions: [], trustedRoots: [], trustedTools: [], trustConnectorReads: false };
let trustedToolSet: ReadonlySet<string> = new Set();

type StartParams = {
  /** Who answers: Claude Code, or ChatGPT through Codex (which gets none of the options below but the text, model and effort). */
  engine?: "claude" | "chatgpt";
  /** The ChatGPT chat that a new Claude session is one chat with, or the other way around (see codexChats.ts). */
  chatgpt?: string;
  claude?: string;
  /** "assistant" adds the Mac tools (mcp__agentx__*) and reads across your home folder. */
  kind?: "coding" | "assistant";
  cwd: string;
  prompt?: string;
  resume?: string;
  model?: string;
  permissionMode?: PermissionMode;
  /** Reasoning effort ("low" … "max"); missing: the model's default. */
  effort?: EffortLevel;
  /** Ultracode: Claude Code's dynamic-workflow orchestration for the session. */
  ultracode?: boolean;
  /** Extra system-prompt text (used by the Mac assistant and automations). */
  appendSystemPrompt?: string;
  /** Extra MCP servers (the in-process "agentx" Mac tools server). */
  mcpServers?: Record<string, McpServerConfig>;
  allowedTools?: string[];
  /** Started by a schedule or trigger: starts tainted, no attended-only tools, rate-limited. */
  unattended?: boolean;
  /** Start as having read untrusted content (text carried over from claude.ai, a resumed tainted conversation). */
  taint?: string;
  /** Pictures sent with the first prompt. */
  images?: ImageInput[];
  /** Files and folders you attached to this chat: Claude reads those without asking. */
  attached?: string[];
  /** A long task: Claude works to the end and calls task_finished (the app sends "keep going" between turns). */
  task?: TaskParams;
};

type PermissionAnswer = {
  behavior: "allow" | "allowAlways" | "deny";
  message?: string;
  /** The tool's input with your answers filled in (AskUserQuestion's `answers`). */
  updatedInput?: Record<string, unknown>;
  /** Switch the session to this mode as you allow (approving a plan: edit automatically, or keep asking). */
  mode?: PermissionMode;
};

class LiveSession {
  readonly handle = randomUUID();
  sessionId: string | undefined;
  state: SessionState = "starting";
  private readonly input = new AsyncQueue<SDKUserMessage>();
  private readonly abort = new AbortController();
  private readonly q: Query;
  readonly params: StartParams;
  /** Message ids this process knows about: the newest one when it resumed, plus everything it produced. */
  private readonly known = new Set<string>();
  /** The conversation so far has been read: what this process knows about, and whether it held outside content. */
  private readonly baseline: Promise<void>;
  /** Security policy for assistant and unattended sessions (coding sessions keep Claude Code's own rules). */
  readonly policy: SessionPolicy | undefined;
  /** tool_use_id → why the policy asked, for the approval card. */
  private readonly askReasons = new Map<string, string>();
  private readonly attached: string[] = [];
  /** Shown in the Claude app on your phone, so messages can come from there. */
  private onPhone = false;
  private readonly prompts = new Prompts();
  /** The newest message when this process picked the session up. */
  private resumedAt: string | undefined;

  constructor(params: StartParams) {
    this.params = params;
    this.sessionId = params.resume;
    const claude = verifiedClaude();
    const assistant = params.kind === "assistant";
    const unattended = params.unattended ?? false;
    this.policy = assistant || unattended
      ? new SessionPolicy({
          home: homedir(),
          cwd: params.cwd,
          trustedRoots: security.trustedRoots,
          pathExceptions: security.pathExceptions,
          unattended,
          initialTaint: params.taint,
          untrustedTools: untrustedToolSources(),
          askTierTools: askTierTools(),
          trustedTools: () => trustedToolSet,
          trustConnectorReads: () => security.trustConnectorReads,
        })
      : undefined;
    this.baseline = params.resume ? this.readHistory(params.resume) : Promise.resolve();
    const task = params.task?.goal?.trim() ? params.task : undefined;
    const append = [params.appendSystemPrompt, this.policy ? POLICY_INSTRUCTIONS : undefined, task ? taskInstructions(task.goal) : undefined]
      .filter(Boolean).join("\n\n") || undefined;
    const taskTools = task ? [taskFinishedTool(this.handle, () => this.sessionId)] : [];
    // Mac tools for Mac chats, the preview for coding sessions you're in.
    const coding = { unattended, coding: true };
    const allowedTools = assistant
      ? [...(params.allowedTools ?? []), ...autoAllowedTools({ unattended }), ...ASSISTANT_READ_TOOLS]
      : [...(params.allowedTools ?? []), ...autoAllowedTools(coding)];
    this.q = query({
      prompt: this.input,
      options: {
        cwd: params.cwd,
        resume: params.resume,
        model: params.model,
        effort: params.effort,
        settings: params.ultracode ? { ultracode: true } : undefined,
        permissionMode: params.permissionMode ?? "default",
        settingSources: [...ALL_SETTINGS],
        systemPrompt: { type: "preset", preset: "claude_code", append },
        includePartialMessages: true,
        canUseTool: this.canUseTool,
        hooks: this.policy ? this.policyHooks(this.policy) : undefined,
        pathToClaudeCodeExecutable: claude,
        mcpServers: assistant
          ? { ...params.mcpServers, agentx: macToolsServer(this.handle, { unattended, extra: taskTools }) }
          : task || toolsFor(coding).length > 0
            ? { ...params.mcpServers, agentx: macToolsServer(this.handle, { ...coding, extra: taskTools }) } : params.mcpServers,
        allowedTools: task ? [...allowedTools, TASK_FINISHED_TOOL] : allowedTools,
        additionalDirectories: assistant ? [homedir()] : undefined,
        abortController: this.abort,
        stderr: (data) => log(`[claude ${this.handle.slice(0, 8)}]`, data.trimEnd()),
      },
    });
    void this.pump();
    this.attach(params.attached);
  }

  /** You attached these. Claude may read exactly them; what's in one from outside your projects counts as outside content. */
  attach(paths: string[] = []): void {
    for (const file_path of paths) {
      if (typeof file_path !== "string" || this.attached.includes(file_path)) continue;
      this.attached.push(file_path);
      this.markTainted(this.policy?.untrustedSource("Read", { file_path }) ?? "");
    }
  }

  /**
   * The policy's hooks. PreToolUse runs before Claude Code's own permission
   * rules, so "ask" and "deny" hold even if a settings file allows the tool.
   * It fails closed: if the hook itself breaks, the tool call is blocked.
   */
  private policyHooks(policy: SessionPolicy): Partial<Record<HookEvent, HookCallbackMatcher[]>> {
    return {
      PreToolUse: [{
        onFailure: "block",
        hooks: [async (input) => {
          const i = input as PreToolUseHookInput;
          await this.baseline;   // what a resumed conversation read before counts
          const d = await checkInApp(policy.beforeTool(i.tool_name, i.tool_input), i.tool_name, i.tool_input, this.handle);
          if (d.decision === "allow-default") {
            return d.updatedInput ? { hookSpecificOutput: { hookEventName: "PreToolUse", updatedInput: d.updatedInput } } : {};
          }
          // Trusted connector tool: allow outright, so Claude Code doesn't ask either.
          if (d.decision === "allow") {
            return { hookSpecificOutput: { hookEventName: "PreToolUse", permissionDecision: "allow", permissionDecisionReason: d.reason } };
          }
          this.activity({ kind: "policy", action: d.decision === "deny" ? "blocked" : "asked", tool: i.tool_name, detail: d.reason });
          if (d.decision === "ask") this.askReasons.set(i.tool_use_id, d.reason);
          return { hookSpecificOutput: { hookEventName: "PreToolUse", permissionDecision: d.decision, permissionDecisionReason: d.reason } };
        }],
      }],
      PostToolUse: [{
        hooks: [async (input) => {
          const i = input as PostToolUseHookInput;
          this.logTool(i.tool_name, i.tool_input);
          const source = this.noteResult(policy, i);
          // Mac tool results are framed as untrusted in macTools.ts; remind Claude about built-in ones.
          if (source && !i.tool_name.startsWith("mcp__")) {
            return { hookSpecificOutput: { hookEventName: "PostToolUse", additionalContext: untrustedReminder(source) } };
          }
          return {};
        }],
      }],
      // A tool that failed can still have shown Claude something (a command's output, a server's message).
      PostToolUseFailure: [{
        hooks: [async (input) => {
          const i = input as PostToolUseFailureHookInput;
          const source = this.noteResult(policy, i);
          return source ? { hookSpecificOutput: { hookEventName: "PostToolUseFailure", additionalContext: untrustedReminder(source) } } : {};
        }],
      }],
    };
  }

  /** What makes a tool's result untrusted, if anything does. The first one taints the session. */
  private noteResult(policy: SessionPolicy, i: { tool_name: string; tool_input: unknown }): string | undefined {
    const newTaint = policy.afterTool(i.tool_name, i.tool_input);
    if (newTaint) this.reportTaint(newTaint, i.tool_name);
    return policy.untrustedSource(i.tool_name, i.tool_input);
  }

  private reportTaint(taint: string, tool: string): void {
    notify("session.policy", { handle: this.handle, sessionId: this.sessionId, taint });
    this.activity({ kind: "policy", action: "tainted", tool, detail: taint });
  }

  /** One line for the app's activity log. */
  activity(entry: { kind: "tool" | "policy"; action: string; tool: string; detail?: string }): void {
    notify("activity", { ...entry, handle: this.handle, sessionId: this.sessionId, unattended: this.params.unattended ?? false });
  }

  /** Log tools that change something or reach the network (reads aren't logged). */
  private logTool(name: string, input: unknown): void {
    const mac = name.startsWith("mcp__agentx__") ? toolDefinitions().find((d) => `mcp__agentx__${d.name}` === name) : undefined;
    if (!(LOGGED_BUILTINS.has(name) || (mac && mac.risk !== "read"))) return;
    this.activity({ kind: "tool", action: "ran", tool: name, detail: summarizeInput(input) });
  }

  /** Forward every SDK message to the app and keep our state in sync. */
  private async pump(): Promise<void> {
    let error: string | undefined;
    try {
      for await (const message of this.q) {
        this.observe(message);
        notify("session.event", { handle: this.handle, message });
        this.noteContext(message);
      }
    } catch (err) {
      error = err instanceof Error ? err.message : String(err);
      log(`session ${this.handle.slice(0, 8)} failed:`, error);
    } finally {
      this.setState("ended");
      live.delete(this.handle);
      notify("session.ended", { handle: this.handle, sessionId: this.sessionId, error });
    }
  }

  private observe(message: SDKMessage): void {
    if ((message.type === "assistant" || message.type === "user" || message.type === "system") && "uuid" in message && typeof message.uuid === "string") {
      this.known.add(message.uuid);
    }
    this.watchPhone(message);
    if (message.type === "system" && message.subtype === "init") {
      const { chatgpt, resume } = this.params;
      if (chatgpt && !resume && !this.sessionId && codexService.home) {
        linkToClaude(codexService.home, chatgpt, message.session_id).catch((err) => log("couldn't join the two parts of a chat:", err.message));
      }
      this.sessionId = message.session_id;
      notify("session.started", { handle: this.handle, sessionId: message.session_id, model: message.model, permissionMode: message.permissionMode });
    } else if (message.type === "system" && message.subtype === "status" && message.permissionMode) {
      // The mode changed inside Claude Code (leaving plan mode after you approve a plan, say).
      notify("session.mode", { handle: this.handle, permissionMode: message.permissionMode });
    } else if (message.type === "result") {
      this.setState("idle");
    }
  }

  /**
   * Show this session in the Claude app on your phone, or stop. It's this same process, so everything
   * AgentX checks still holds, and whoever answers an approval first decides.
   */
  async setPhone(on: boolean, name?: string): Promise<{ url?: string }> {
    const url = await setRemoteControl(this.q, on, name);
    this.onPhone = on;
    // Opened just for the phone: it waits for a message.
    if (on && this.state === "starting") this.setState("idle");
    return { url };
  }

  private watchPhone(message: SDKMessage): void {
    const connection = remoteState(message);
    if (connection) notify("session.phone", { handle: this.handle, ...connection });
    // A turn nobody here started: from your phone, or a background task that finished.
    const begins = message.type === "system" && message.subtype === "init" && this.state === "idle";
    if (begins) this.setState("running");
    if (!this.onPhone) return;
    if (message.type === "user") {
      const typed = this.prompts.foreign(message);
      if (typed) this.report([typed]);
    }
    if (begins) void this.findPrompts([0, 200, 500, 1500]);
    // Missed until now: its place is before the answer, so the app reads the chat again.
    if (message.type === "result") void this.findPrompts([100], true);
  }

  /** What was written on your phone, from the session's file. */
  private async findPrompts(waits: number[], late = false): Promise<void> {
    await this.baseline;
    for (const wait of waits) {
      await setTimeout(wait);
      if (!this.sessionId) continue;
      const found = this.prompts.newest(await lastEntries(this.sessionId).catch(() => []), this.resumedAt);
      if (found.length) return this.report(found, late);
    }
  }

  private report(prompts: Prompt[], late = false): void {
    for (const p of prompts) this.known.add(p.uuid);
    notify("session.prompt", { handle: this.handle, prompts, late });
  }

  /** Say how full the chat is when it starts, after each turn, and now and then while Claude works. */
  private noteContext(message: SDKMessage): void {
    const settled = message.type === "result" || (message.type === "system" && (message.subtype === "init" || message.subtype === "compact_boundary"));
    if (!settled && (message.type !== "assistant" || message.parent_tool_use_id || Date.now() - this.contextAt < 5000)) return;
    this.contextAt = Date.now();
    // The quick count: Claude Code answers it from what it knows, without asking the model.
    this.q.getContextUsage({ detail: "summary" })
      .then((c) => notify("session.context", { handle: this.handle, ...contextReport(c) }))
      .catch(() => {});   // the session is closing
  }
  private contextAt = 0;

  private setState(state: SessionState): void {
    if (this.state === state) return;
    this.state = state;
    notify("session.state", { handle: this.handle, sessionId: this.sessionId, state });
  }

  private async newestMessageId(sessionId: string): Promise<string | undefined> {
    const messages = await getSessionMessages(sessionId, { dir: this.params.cwd });
    return messages.at(-1)?.uuid;
  }

  private async readHistory(sessionId: string): Promise<void> {
    let taint: string | undefined;
    try {
      const messages = await getSessionMessages(sessionId, { dir: this.params.cwd });
      const newest = messages.at(-1)?.uuid;
      if (newest) this.known.add(newest);
      this.resumedAt = newest;
      taint = this.policy?.taintIn(messages);
    } catch {
      // Unreadable: staleness checks will simply report "not stale", and it counts as having read outside content.
      taint = "an earlier part of this conversation";
    }
    if (taint) this.markTainted(taint);
  }

  /**
   * True when the session's newest message came from somewhere else (another
   * app continued it while this process sat idle). Only checked between turns.
   */
  async isStale(): Promise<boolean> {
    if (!this.sessionId || this.state !== "idle") return false;
    await this.baseline;
    if (this.known.size === 0) return false;
    // Usually the end of the file is this process's own last message: no need to read all of a long one.
    const last = await lastMessageId(this.sessionId);
    if (last && this.known.has(last)) return false;
    const newest = await this.newestMessageId(this.sessionId);
    const stale = !!newest && !this.known.has(newest);
    if (stale) log(`session ${this.handle.slice(0, 8)}: newest message ${newest!.slice(0, 8)} came from another app`);
    return stale;
  }

  send(text: string, images: ImageInput[] = []): void {
    const content = userContent(text, images), uuid = randomUUID();
    this.prompts.sent(uuid, text);
    this.input.push({
      type: "user",
      uuid,
      message: { role: "user", content },
      parent_tool_use_id: null,
      origin: { kind: "human" },
    } as SDKUserMessage);
    this.setState("running");
  }

  /** The app attached something untrusted mid-conversation (what's on screen): guard egress from now on. */
  markTainted(reason: string): void {
    if (!this.policy || this.policy.taint || !reason.trim()) return;
    this.policy.taint = reason.trim();
    this.reportTaint(this.policy.taint, "context");
  }

  /** What "/" can start in this session: with its project's skills, and any found while it works. */
  async commands(): Promise<ChatCommand[]> {
    return chatCommands(await this.q.supportedCommands());
  }

  /** Plan usage through this session's own process (no extra process needed). */
  usage() {
    return this.q.usage_EXPERIMENTAL_MAY_CHANGE_DO_NOT_RELY_ON_THIS_API_YET({ skipBehaviors: true });
  }

  async interrupt(): Promise<void> {
    await this.q.interrupt();
  }

  async setModel(model?: string): Promise<void> {
    await this.q.setModel(isDefault(model) ? await usualModel(this.params.cwd) : model);
  }

  /**
   * Effort and ultracode for the next turns. Both keys go together: an effort
   * change sent alone would turn ultracode off. A null effort is the model's default.
   */
  async setEffort(effort: EffortLevel | null, ultracode: boolean): Promise<void> {
    await this.q.applyFlagSettings({ effortLevel: effort, ultracode });
  }

  async setPermissionMode(mode: PermissionMode): Promise<void> {
    await this.q.setPermissionMode(mode);
  }

  close(): void {
    this.input.close();
    this.q.close();
  }

  /** Called by Claude Code only when a tool call needs the user's OK. */
  private canUseTool: CanUseTool = async (toolName, input, opts) => {
    const policyReason = this.askReasons.get(opts.toolUseID);
    this.askReasons.delete(opts.toolUseID);
    if (!policyReason && this.policy?.isTrusted(toolName)) {
      return { behavior: "allow", decisionClassification: "user_permanent" };
    }
    if (!policyReason && readsAttached(toolName, input, this.attached)) return { behavior: "allow", updatedInput: input };
    let recentRiskyActions = 0;
    if (this.policy) {
      const over = this.policy.noteRiskyAction();
      recentRiskyActions = this.policy.recentRiskyActions();
      if (over && this.params.unattended) {
        notify("session.policy", { handle: this.handle, sessionId: this.sessionId, rateLimited: true });
        this.activity({ kind: "policy", action: "rateLimited", tool: toolName, detail: `${recentRiskyActions} risky actions in 10 minutes` });
        return {
          behavior: "deny",
          message: "AgentX stopped this run: it asked for too many risky actions in a short time. The user will review it.",
          interrupt: true,
        };
      }
    }
    this.setState("waiting");
    try {
      const answer = await request<PermissionAnswer>(
        "permission.request",
        {
          handle: this.handle,
          sessionId: this.sessionId,
          cwd: this.params.cwd,
          toolName,
          input,
          toolUseID: opts.toolUseID,
          title: opts.title,
          displayName: opts.displayName,
          description: opts.description,
          decisionReason: opts.decisionReason,
          blockedPath: opts.blockedPath,
          defaultToNo: opts.defaultToNo ?? false,
          canAlwaysAllow: (opts.suggestions?.length ?? 0) > 0 && !opts.suppressAlwaysAllowRule && !policyReason
            && (this.policy?.mayAlwaysAllow(toolName) ?? true) && !checkedTools().has(toolName),
          // What "Always Allow" would allow, in words (all edits this session, `npm test` commands…).
          alwaysAllow: describeAlwaysAllow(opts.suggestions),
          // A read-only connector tool the policy asked about: the app can trust it from now on.
          canTrustTool: policyReason !== undefined && (this.policy?.mayTrust(toolName) ?? false),
          policyReason,
          taint: this.policy?.taint,
          recentRiskyActions,
          unattended: this.params.unattended ?? false,
        },
        opts.signal,
      );
      return toPermissionResult(answer, opts.suggestions);
    } catch {
      return { behavior: "deny", message: "The permission prompt was cancelled." };
    } finally {
      // Either way Claude carries on with the turn (running the tool or reacting to the denial).
      if (this.state === "waiting") this.setState("running");
    }
  };
}

/** A short, single-line version of a tool's input for the activity log. */
function summarizeInput(input: unknown): string {
  if (!input || typeof input !== "object") return "";
  const r = input as Record<string, unknown>;
  const main = r.command ?? r.file_path ?? r.url ?? r.path ?? r.notebook_path;
  const text = typeof main === "string" ? main : JSON.stringify(input);
  return text.replace(/\s+/g, " ").slice(0, 300);
}

/** "Always Allow" in words: what Claude Code's suggestion would stop asking about. */
export function describeAlwaysAllow(suggestions: PermissionUpdate[] | undefined): { label: string; detail: string } | undefined {
  if (!suggestions?.length) return undefined;
  if (suggestions.some((s) => s.type === "setMode" && s.mode === "acceptEdits")) {
    return { label: "Allow All Edits", detail: "Stop asking about file edits in this session (Accept edits mode)" };
  }
  const rules = suggestions.flatMap((s) => (s.type === "addRules" && s.behavior === "allow" ? s.rules : []));
  if (rules.length) {
    const names = rules.map((r) => (r.ruleContent ? `${r.toolName}(${r.ruleContent})` : r.toolName));
    const where = suggestions.some((s) => s.type === "addRules" && (s.destination === "projectSettings" || s.destination === "localSettings"))
      ? "in this project" : "in this session";
    return { label: "Always Allow", detail: `Don't ask again ${where} for ${names.join(", ")}` };
  }
  const dirs = suggestions.flatMap((s) => (s.type === "addDirectories" ? s.directories : []));
  if (dirs.length) return { label: "Always Allow", detail: `Let Claude work in ${dirs.join(", ")} from now on` };
  return { label: "Always Allow", detail: "Don't ask again for this kind of action" };
}

export function toPermissionResult(answer: PermissionAnswer, suggestions: Parameters<CanUseTool>[2]["suggestions"]): PermissionResult {
  switch (answer.behavior) {
    case "allow":
      return {
        behavior: "allow",
        updatedInput: answer.updatedInput ?? undefined,
        updatedPermissions: answer.mode ? [{ type: "setMode", mode: answer.mode, destination: "session" }] : undefined,
        decisionClassification: "user_temporary",
      };
    case "allowAlways":
      return { behavior: "allow", updatedPermissions: suggestions, decisionClassification: "user_permanent" };
    default:
      return {
        behavior: "deny",
        message: answer.message?.trim() || "The user declined this action.",
        decisionClassification: "user_reject",
      };
  }
}

const live = new Map<string, LiveSession>();
/** Your skills and Claude Code's commands, as the last short-lived process gave them. */
let yourCommands: Promise<ChatCommand[]> | undefined;
/** The name of the model Claude Code's list calls the default. */
let listedDefault: Promise<string | undefined> | undefined;

const isDefault = (model?: string | null): boolean => !model || model === "default";

/** The model for a chat you chose none for; undefined leaves it to Claude Code. */
async function usualModel(cwd: string): Promise<string | undefined> {
  if (await settingsNameAModel(cwd)) return undefined;
  listedDefault ??= withProbe(async (q) => defaultByName((await q.initializationResult()).models));
  const asked = listedDefault;
  // A chat never waits long for this: it starts anyway, on Claude Code's pick.
  return Promise.race([asked, setTimeout(5000, undefined, { ref: false })]).catch((err) => {
    if (listedDefault === asked) listedDefault = undefined;
    log("default model unknown:", err instanceof Error ? err.message : String(err));
    return undefined;
  });
}
/** ChatGPT chats that are open (see codexSession.ts). */
const liveChatGPT = new Map<string, CodexSession>();

function getLive(handleId: string): LiveSession {
  const s = live.get(handleId);
  if (!s) throw new Error("That session is no longer running.");
  return s;
}

/** Either kind, for what both can do. */
function getAny(handleId: string): LiveSession | CodexSession {
  return liveChatGPT.get(handleId) ?? getLive(handleId);
}

export function closeAllSessions(): void {
  for (const s of live.values()) s.close();
  live.clear();
  for (const s of [...liveChatGPT.values()]) s.close();
  codexService.shutdown();
}

/**
 * Start a throwaway Claude Code process just long enough to read account and
 * model info. No prompt is sent, so this uses no plan quota.
 */
async function withProbe<T>(fn: (q: Query) => Promise<T>): Promise<T> {
  const input = new AsyncQueue<SDKUserMessage>();
  const q = query({
    prompt: input,
    options: { cwd: homedir(), settingSources: [...ALL_SETTINGS], persistSession: false, pathToClaudeCodeExecutable: verifiedClaude() },
  });
  try {
    return await fn(q);
  } finally {
    input.close();
    q.close();
  }
}

export function registerSessionHandlers(): void {
  // Security settings from the app (path exceptions, trusted folders, the verified Claude Code binary).
  handle("security.configure", (p: Partial<SecurityConfig>) => {
    if (Array.isArray(p.pathExceptions)) security.pathExceptions = p.pathExceptions.filter((x) => typeof x === "string");
    if (Array.isArray(p.trustedRoots)) security.trustedRoots = p.trustedRoots.filter((x) => typeof x === "string");
    if (typeof p.claudePath === "string" || p.claudePath === null) security.claudePath = p.claudePath ?? undefined;
    if (Array.isArray(p.trustedTools)) {
      security.trustedTools = p.trustedTools.filter((x) => typeof x === "string" && isReadOnlyConnectorTool(x));
      trustedToolSet = new Set(security.trustedTools);
    }
    if (typeof p.trustConnectorReads === "boolean") security.trustConnectorReads = p.trustConnectorReads;
    return { ...security };
  });

  handle("account.info", () =>
    withProbe(async (q) => {
      const init = await q.initializationResult();
      return { account: init.account, models: init.models };
    }),
  );

  // What "/" offers in a chat: from its own Claude Code when that runs, otherwise yours plus the project's files.
  handle("commands.list", async (p: { cwd: string; handle?: string | null }) => {
    const running = p.handle ? live.get(p.handle) : undefined;
    if (running) return { commands: await running.commands() };
    yourCommands ??= withProbe(async (q) => chatCommands((await q.initializationResult()).commands));
    yourCommands.catch(() => { yourCommands = undefined; });
    return { commands: merged(await projectCommands(p.cwd), await yourCommands) };
  });

  // Account and plan usage from one short-lived Claude Code process (startup).
  handle("account.snapshot", () => {
    // A chat started meanwhile waits for this answer instead of asking again.
    const model = Promise.withResolvers<string | undefined>();
    model.promise.catch(() => {});
    listedDefault = model.promise;
    return withProbe(async (q) => {
      const init = await q.initializationResult();
      model.resolve(defaultByName(init.models));
      yourCommands = Promise.resolve(chatCommands(init.commands));
      let usage: unknown = null;
      try {
        usage = await q.usage_EXPERIMENTAL_MAY_CHANGE_DO_NOT_RELY_ON_THIS_API_YET({ skipBehaviors: true });
      } catch (err) {
        log("usage unavailable:", err instanceof Error ? err.message : String(err));
      }
      return { account: init.account, models: init.models, usage };
    }).catch((err) => {
      model.reject(err);
      throw err;
    });
  });

  // Plan usage: ask a running session if there is one, otherwise start a short probe.
  handle("account.usage", () => {
    const running = [...live.values()].find((s) => s.state === "idle" || s.state === "running" || s.state === "waiting");
    return running ? running.usage() : withProbe((q) => q.usage_EXPERIMENTAL_MAY_CHANGE_DO_NOT_RELY_ON_THIS_API_YET({ skipBehaviors: true }));
  });

  handle("sessions.list", async (p: { dir?: string; limit?: number; offset?: number }) => {
    // Dated by their last message, not the file's time (Claude Code appends bookkeeping to old sessions).
    const sessions = await datedByLastMessage(await listSessions({ dir: p.dir, limit: p.limit, offset: p.offset }));
    const running = new Map([...live.values(), ...liveChatGPT.values()].filter((s) => s.sessionId).map((s) => [s.sessionId!, s]));
    const chats = p.dir || !codexService.home ? [] : await listChats(codexService.home);
    // A chat's Claude part can be older than the sessions asked for.
    const known = new Set(sessions.map((s) => s.sessionId));
    const older = sessions.length < (p.limit ?? Infinity) ? [] : chats.flatMap((c) => (c.claude && !known.has(c.claude) ? [c.claude] : []));
    const found = (await Promise.all(older.map((id) => getSessionInfo(id).catch(() => undefined)))).filter((s) => s !== undefined);
    const all: Row[] = chats.length ? inOneList([...sessions, ...(await datedByLastMessage(found))], chats) : sessions;
    return all.map((s) => {
      const live = running.get(s.sessionId) ?? (s.chatgptId ? running.get(s.chatgptId) : undefined);
      return { ...s, liveHandle: live?.handle, liveState: live?.state };
    });
  });

  handle("sessions.info", async (p: { sessionId: string; dir?: string }) => {
    const info = await getSessionInfo(p.sessionId, { dir: p.dir });
    return info ? (await datedByLastMessage([info]))[0] : info;
  });

  // `sessionId` is Claude's part and `chatgptId` is ChatGPT's. A chat with both comes back as one.
  handle("sessions.messages", async (p: { sessionId?: string | null; chatgptId?: string | null; dir?: string; limit?: number; offset?: number }) => {
    if (!p.chatgptId) return getSessionMessages(p.sessionId!, { dir: p.dir, limit: p.limit, offset: p.offset });
    const chatgpt = await readChat(codexService.home ?? "", p.chatgptId);
    const claude = p.sessionId ? await getSessionMessages(p.sessionId, { dir: p.dir }) : [];
    return inOrder(claude, chatgpt).slice(p.offset ?? 0);
  });

  // The same title and archive as in Claude Code and the Claude app.
  handle("sessions.rename", (p: { sessionId: string; title: string; dir?: string }) => renameSession(p.sessionId, p.title, { dir: p.dir }));
  handle("sessions.archive", (p: { sessionId: string; archived: boolean; dir?: string }) => (p.archived ? archiveSession : unarchiveSession)(p.sessionId, { dir: p.dir }));
  handle("sessions.mode", async (p: { sessionId: string }) => ({ permissionMode: await lastPermissionMode(p.sessionId) }));

  // From before Claude summed up the chat.
  handle("sessions.earlier", (p: { sessionId: string; before: string; shown: string[]; limit: number }) => earlierMessages(p));

  handle("session.start", async (raw: StartParams) => {
    const p = withoutNulls(raw);
    if (p.engine === "chatgpt") {
      if (p.images?.length) throw new Error("Pictures can't be sent to ChatGPT from AgentX yet.");
      if (!codexService.isAvailable) throw new Error("ChatGPT isn't connected. Open Settings → Account.");
      const chat = new CodexSession({ resume: p.resume, model: p.model, effort: p.effort, claude: p.claude }, (s) => liveChatGPT.delete(s.handle));
      liveChatGPT.set(chat.handle, chat);
      if (p.prompt?.trim()) chat.send(p.prompt);
      return { handle: chat.handle, sessionId: chat.sessionId };
    }
    if (!p.cwd) throw new Error("A working folder is required.");
    // A chat that's continued keeps the model it had, unless you ask for another.
    if (p.resume ? p.model === "default" : isDefault(p.model)) p.model = await usualModel(p.cwd) ?? p.model;
    const s = new LiveSession(p);
    live.set(s.handle, s);
    if (p.prompt?.trim()) s.send(p.prompt, p.images ?? []);
    return { handle: s.handle, sessionId: s.sessionId };
  });

  handle("session.send", (p: { handle: string; text: string; images?: ImageInput[]; attached?: string[] | null; taint?: string }) => {
    const s = getAny(p.handle);
    if (s instanceof CodexSession) {
      if (p.images?.length) throw new Error("Pictures can't be sent to ChatGPT from AgentX yet.");
      return s.send(p.text);
    }
    if (p.taint) s.markTainted(p.taint);
    s.attach(p.attached ?? []);
    s.send(p.text, p.images ?? []);
  });
  handle("session.isStale", async (p: { handle: string }) => ({ stale: liveChatGPT.has(p.handle) ? false : await getLive(p.handle).isStale() }));
  handle("session.interrupt", (p: { handle: string }) => getAny(p.handle).interrupt());
  handle("session.setModel", (p: { handle: string; model?: string }) => getAny(p.handle).setModel(p.model));
  handle("session.setPermissionMode", (p: { handle: string; mode: PermissionMode }) => getLive(p.handle).setPermissionMode(p.mode));
  handle("session.setEffort", (p: { handle: string; effort?: EffortLevel | null; ultracode?: boolean }) =>
    getAny(p.handle).setEffort(p.effort ?? null, p.ultracode ?? false));
  handle("session.phone", (p: { handle: string; on: boolean; name?: string }) => getLive(p.handle).setPhone(p.on, p.name));
  handle("session.close", (p: { handle: string }) => {
    (live.get(p.handle) ?? liveChatGPT.get(p.handle))?.close();
  });
  handle("session.live", () => [...live.values()].map((s) => ({ handle: s.handle, sessionId: s.sessionId, state: s.state, cwd: s.params.cwd })));
}
