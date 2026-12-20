// Codex, OpenAI's agent: how ChatGPT answers in AgentX.
//
// AgentX runs `codex app-server`, the interface OpenAI documents for building
// Codex into other apps, and talks to it in JSON lines over its pipes. It runs
// only while a ChatGPT chat or the account page needs it, and it quits by itself
// when its input closes, so it can't outlive AgentX.
//
// Here it's a plain chat, not a coding agent. `lockdown` below is written to its
// config before every start: no commands, no helper agents, no plugins, no skills,
// and a sandbox that can read one empty folder and write nothing. The app checks
// OpenAI's signature on the program first, and Codex keeps the sign-in in your
// Keychain: neither the app nor this file ever sees it.

import { spawn, type ChildProcess } from "node:child_process";
import { chmod, mkdir, writeFile } from "node:fs/promises";
import { homedir, userInfo } from "node:os";
import { join } from "node:path";
import { encodeLine, log, splitLines } from "./rpc.ts";

/** Codex features a chat doesn't need. With these off, the model has no way to run anything. */
const FEATURES_OFF = [
  "shell_tool", "unified_exec", "apps", "plugins", "hooks", "goals", "browser_use", "browser_use_external",
  "computer_use", "in_app_browser", "view_image", "tool_suggest", "skill_mcp_dependency_install", "sleep_tool",
];

/** AgentX's Codex settings. They replace the file each time, so nothing else can loosen them. */
export function lockdown(): string {
  return `# Written by AgentX before each start. Changes here are lost.
cli_auth_credentials_store = "keyring"
check_for_update_on_startup = false
web_search = "live"
project_doc_max_bytes = 0
default_permissions = "chat"
# Otherwise every chat tells OpenAI the chat folder's path (with your account name in it) and your time zone.
include_environment_context = false
include_permissions_instructions = false
include_apps_instructions = false
include_collaboration_mode_instructions = false

[analytics]
enabled = false
[feedback]
enabled = false
[history]
persistence = "none"
[agents]
enabled = false
[skills]
include_instructions = false
[skills.bundled]
enabled = false

[permissions.chat.filesystem]
":minimal" = "read"
[permissions.chat.filesystem.":workspace_roots"]
"." = "read"
[permissions.chat.network]
enabled = false

[features]
${FEATURES_OFF.map((f) => `${f} = false`).join("\n")}
`;
}

export type CodexSetup = {
  /** The Codex program whose signature AgentX checked (missing: not installed, or not OpenAI's). */
  path?: string;
  /** AgentX's own Codex folder: settings, chats and pictures. Never ~/.codex. */
  home: string;
  /** Only for tests: arguments before Codex's own. */
  args?: string[];
};

/** Where a ChatGPT chat "works": an empty folder, the only one it can read. */
export const emptyFolder = (home: string) => join(home, "empty");

type Pending = { resolve: (v: any) => void; reject: (e: Error) => void; timer: ReturnType<typeof setTimeout> };
type Listener = (method: string, params: any) => void;

/** One running `codex app-server`. */
export class Codex {
  private child: ChildProcess | undefined;
  private readonly pending = new Map<number, Pending>();
  private nextId = 1;
  private lastError = "";
  private readonly setup: CodexSetup & { path: string };
  private readonly listener: Listener;
  private readonly onExit: (why: string) => void;

  constructor(setup: CodexSetup & { path: string }, listener: Listener, onExit: (why: string) => void) {
    this.setup = setup;
    this.listener = listener;
    this.onExit = onExit;
  }

  async start(): Promise<void> {
    const { home, path, args = [] } = this.setup;
    await mkdir(emptyFolder(home), { recursive: true, mode: 0o700 });
    await chmod(home, 0o700);
    await writeFile(join(home, "config.toml"), lockdown(), { mode: 0o600 });
    // Strict: if Codex doesn't know one of the settings, it must not start without it.
    const child = spawn(path, [...args, "app-server", "--strict-config"], {
      cwd: emptyFolder(home),
      // Codex needs your home folder and name for the Keychain, and nothing else from here.
      env: { PATH: "/usr/bin:/bin:/usr/sbin:/sbin", HOME: homedir(), USER: userInfo().username, CODEX_HOME: home,
             ...(process.env.TMPDIR ? { TMPDIR: process.env.TMPDIR } : {}) },
      stdio: ["pipe", "pipe", "pipe"],
    });
    this.child = child;
    let buffer = "";
    child.stdout!.setEncoding("utf8");
    child.stdout!.on("data", (chunk: string) => {
      const { lines, rest } = splitLines(buffer + chunk);
      buffer = rest;
      for (const line of lines) if (line.trim()) this.receive(line);
    });
    child.stderr!.setEncoding("utf8");
    child.stderr!.on("data", (text: string) => {
      this.lastError = (this.lastError + text).slice(-2000);
      log("[codex]", text.trimEnd().slice(0, 600));
    });
    child.stdin!.on("error", () => {}); // it quit between two writes; "exit" reports it
    child.on("error", (err) => this.ended(`Codex couldn't start: ${err.message}`));
    child.on("exit", (code, signal) => this.ended(this.whyItQuit(code, signal)));
    await this.request("initialize", {
      clientInfo: { name: "agentx", title: "AgentX", version: "1.0" },
      capabilities: { experimentalApi: false, requestAttestation: false },
    }, 20_000);
    this.write({ method: "initialized" });
  }

  private whyItQuit(code: number | null, signal: string | null): string {
    if (/unknown (configuration )?(field|key|variant)|invalid config|failed to (load|parse) .*config|strict/i.test(this.lastError)) {
      return "This version of Codex doesn't accept AgentX's safety settings, so AgentX didn't start it. Updating AgentX or Codex should fix it.";
    }
    return `ChatGPT's engine stopped (${signal ?? `code ${code}`}).`;
  }

  get isRunning(): boolean {
    return this.child !== undefined;
  }

  private write(message: unknown): void {
    this.child?.stdin?.write(encodeLine(message));
  }

  request<T = any>(method: string, params?: unknown, timeoutMs = 60_000): Promise<T> {
    if (!this.child) return Promise.reject(new Error("ChatGPT's engine isn't running."));
    const id = this.nextId++;
    return new Promise<T>((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pending.delete(id);
        reject(new Error(`ChatGPT didn't answer in time (${method}).`));
      }, timeoutMs);
      this.pending.set(id, { resolve, reject, timer });
      this.write({ id, method, params });
    });
  }

  private receive(line: string): void {
    let msg: any;
    try {
      msg = JSON.parse(line);
    } catch {
      log(`[codex] ignoring a line that isn't JSON (${line.length} characters)`);
      return;
    }
    if (msg.method === undefined) {
      const p = this.pending.get(msg.id);
      if (!p) return;
      this.pending.delete(msg.id);
      clearTimeout(p.timer);
      if (msg.error) p.reject(new Error(msg.error.message ?? "ChatGPT refused the request."));
      else p.resolve(msg.result);
    } else if (msg.id !== undefined) {
      // Codex asking for an approval, a form or a tool: a chat has none of them, so the answer is always no.
      log(`[codex] refused ${msg.method}`);
      this.write({ id: msg.id, error: { code: -32601, message: "Not available in this chat." } });
    } else {
      this.listener(msg.method, msg.params ?? {});
    }
  }

  private ended(why: string): void {
    if (!this.child) return;
    this.child = undefined;
    for (const p of this.pending.values()) {
      clearTimeout(p.timer);
      p.reject(new Error(why));
    }
    this.pending.clear();
    this.onExit(why);
  }

  close(): void {
    const child = this.child;
    if (!child) return;
    child.stdin?.end();
    // It quits at once when its input closes; make sure of it.
    const timer = setTimeout(() => child.kill("SIGKILL"), 3_000);
    timer.unref();
    child.once("exit", () => clearTimeout(timer));
  }
}

/** Who wants to hear from Codex: the open chats and the account page. */
export interface CodexListener {
  onCodex(method: string, params: any): void;
  onCodexExit(why: string): void;
}

/**
 * The one Codex process, shared by every ChatGPT chat. It starts with the first
 * `hold` and closes a little after the last `release`.
 */
export class CodexService {
  setup: CodexSetup | undefined;
  /** How long it stays after the last chat closes (opening another is then instant). */
  idleMs = 60_000;
  private readonly holders = new Set<CodexListener>();
  private running: Promise<Codex> | undefined;
  private current: Codex | undefined;
  private idleTimer: ReturnType<typeof setTimeout> | undefined;

  get isAvailable(): boolean {
    return !!this.setup?.path;
  }

  get home(): string | undefined {
    return this.setup?.home;
  }

  configure(setup: CodexSetup): void {
    const changed = this.setup && (this.setup.path !== setup.path || this.setup.home !== setup.home);
    this.setup = setup;
    if (changed) this.shutdown();
  }

  /** Codex, started if needed. Keep it with `release` in mind. */
  async hold(who: CodexListener): Promise<Codex> {
    const setup = this.setup;
    if (!setup?.path) throw new Error("ChatGPT isn't set up. Open Settings → Account to connect it.");
    clearTimeout(this.idleTimer);
    this.holders.add(who);
    if (!this.running) {
      const codex: Codex = new Codex({ ...setup, path: setup.path }, (method, params) => {
        for (const h of [...this.holders]) h.onCodex(method, params);
      }, (why) => {
        if (this.current !== codex) return;
        this.current = undefined;
        this.running = undefined;
        const told = [...this.holders];
        this.holders.clear();
        for (const h of told) h.onCodexExit(why);
      });
      this.current = codex;
      this.running = codex.start().then(() => codex, (err) => {
        if (this.current === codex) {
          this.current = undefined;
          this.running = undefined;
        }
        codex.close();
        throw err;
      });
    }
    try {
      return await this.running;
    } catch (err) {
      this.holders.delete(who);
      throw err;
    }
  }

  release(who: CodexListener): void {
    if (!this.holders.delete(who) || this.holders.size > 0) return;
    clearTimeout(this.idleTimer);
    this.idleTimer = setTimeout(() => { if (this.holders.size === 0) this.shutdown(); }, this.idleMs);
    this.idleTimer.unref();
  }

  /** Stop Codex now. Chats that are open hear about it through `onCodexExit`. */
  shutdown(why = "ChatGPT's engine was closed."): void {
    clearTimeout(this.idleTimer);
    const codex = this.current;
    const told = [...this.holders];
    // Forget it first, so a chat opened while it quits gets a new one.
    this.current = undefined;
    this.running = undefined;
    this.holders.clear();
    codex?.close();
    for (const h of told) h.onCodexExit(why);
  }
}

export const codexService = new CodexService();
