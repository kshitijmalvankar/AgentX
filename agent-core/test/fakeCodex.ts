// A stand-in for `codex app-server`, with the parts of its protocol AgentX uses.
// What it does depends on the message it's sent, and on files in its home folder
// ("signed-out", "loose": it ignored the safety settings, "old": it doesn't know them).
import { createInterface } from "node:readline";
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { randomUUID } from "node:crypto";
import { join } from "node:path";

const home = process.env.CODEX_HOME!;
const has = (name: string) => existsSync(join(home, name));
const out = (m: unknown) => process.stdout.write(JSON.stringify(m) + "\n");
const note = (method: string, params: unknown) => out({ method, params });
const config = readFileSync(join(home, "config.toml"), "utf8");
if (has("old")) {
  console.error("Error: failed to load config: unknown field `skills`");
  process.exit(1);
}

let stop: (() => void) | undefined;
let used = 10;

async function turn(threadId: string, text: string): Promise<void> {
  const turnId = randomUUID();
  const at = { threadId, turnId };
  const reply = (body: string) => {
    const id = randomUUID();
    note("item/started", { ...at, item: { type: "agentMessage", id, text: "" } });
    for (const delta of body.match(/.{1,6}/gs) ?? []) note("item/agentMessage/delta", { ...at, itemId: id, delta });
    note("item/completed", { ...at, item: { type: "agentMessage", id, text: body } });
  };
  const done = (status: string, error: unknown = null) => note("turn/completed", { threadId, turn: { id: turnId, status, error, durationMs: 1200 } });
  note("turn/started", { threadId, turn: { id: turnId, status: "inProgress" } });

  if (text.includes("crash")) {
    note("item/started", { ...at, item: { type: "agentMessage", id: "half", text: "" } });
    note("item/agentMessage/delta", { ...at, itemId: "half", delta: "Half an ans" });
    setTimeout(() => process.exit(7), 20);
  } else if (text.includes("limit")) {
    done("failed", { message: "You've hit your usage limit.", codexErrorInfo: "usageLimitExceeded" });
  } else if (text.includes("offline")) {
    note("error", { ...at, willRetry: true, error: { message: "Reconnecting", codexErrorInfo: null } });
    note("error", { ...at, willRetry: false, error: { message: "stream lost", codexErrorInfo: { responseStreamDisconnected: { httpStatusCode: null } } } });
    done("failed", null);
  } else if (text.includes("slow")) {
    note("item/started", { ...at, item: { type: "agentMessage", id: "slow", text: "" } });
    note("item/agentMessage/delta", { ...at, itemId: "slow", delta: "So far" });
    stop = () => done("interrupted");
  } else if (text.includes("picture")) {
    const id = randomUUID();
    note("item/started", { ...at, item: { type: "imageGeneration", id, status: "inProgress" } });
    if (text.includes("no more")) {
      note("item/completed", { ...at, item: { type: "imageGeneration", id, status: "failed", failure: { type: "usageLimitExceeded", limitId: "image", resetsAt: 1_800_000_000 } } });
    } else {
      const folder = join(home, "generated_images", threadId);
      mkdirSync(folder, { recursive: true });
      const savedPath = text.includes("elsewhere") ? "/etc/hosts" : join(folder, `${id}.png`);
      if (!text.includes("elsewhere")) writeFileSync(savedPath, "png");
      note("item/completed", { ...at, item: { type: "imageGeneration", id, status: "completed", savedPath, result: Buffer.from("png").toString("base64"), revisedPrompt: "A fox", failure: null } });
    }
    done("completed");
  } else if (text.includes("search")) {
    note("item/completed", { ...at, item: { type: "webSearch", id: randomUUID(), query: "node lts", action: { type: "search" }, results: [{ title: "Node.js", url: "https://nodejs.org" }] } });
    reply("It's version 26.");
    done("completed");
  } else if (text.includes("approve")) {
    out({ id: 900, method: "item/commandExecution/requestApproval", params: { ...at, command: "rm -rf /" } });
    stop = () => { reply("You said no."); done("completed"); };
  } else {
    note("item/completed", { ...at, item: { type: "reasoning", id: randomUUID(), summary: [], content: [] } });
    reply(`You said: ${text}`);
    done("completed");
  }
}

createInterface({ input: process.stdin }).on("line", (line) => {
  const m = JSON.parse(line);
  const answer = (result: unknown) => out({ id: m.id, result });
  const refuse = (message: string) => out({ id: m.id, error: { code: -32600, message } });
  if (m.id === 900 && !m.method) {
    writeFileSync(join(home, "approval.json"), JSON.stringify(m));
    return stop?.();
  }
  switch (m.method) {
    case "initialize": return answer({ userAgent: "fake" });
    case "account/read": return answer({ account: has("signed-out") ? null : { type: "chatgpt", email: "me@example.com", planType: "go" } });
    case "account/rateLimits/read":
      if (has("signed-out")) return refuse("codex account authentication required to read rate limits");
      return answer({ ordinaryUsageAllowed: true, rateLimits: { primary: { usedPercent: used++, windowDurationMins: 43200, resetsAt: 1_800_000_000 }, secondary: null, rateLimitReachedType: null } });
    case "model/list": return answer({ data: [{ model: "gpt-x", displayName: "GPT-X", description: "Fast", hidden: false, supportedReasoningEfforts: [{ reasoningEffort: "low" }] }, { model: "secret", displayName: "Hidden", hidden: true }] });
    case "account/login/start":
      setTimeout(() => note("account/login/completed", { loginId: "login-1", success: true, error: null }), 30);
      return answer({ type: "chatgpt", loginId: "login-1", authUrl: "https://auth.openai.com/oauth/authorize?x=1" });
    case "account/login/cancel": case "account/logout": return answer({});
    case "thread/start": case "thread/resume": {
      writeFileSync(join(home, "thread.json"), JSON.stringify(m));
      const locked = !has("loose") && config.includes('default_permissions = "chat"') && config.includes("shell_tool = false") && m.params.sandbox === undefined;
      return answer({ thread: { id: m.params.threadId ?? randomUUID() }, activePermissionProfile: locked ? { id: "chat" } : null, sandbox: { type: "readOnly", networkAccess: false } });
    }
    case "turn/start":
      answer({ turn: { id: "ignored" } });
      return void turn(m.params.threadId, m.params.input[0].text);
    case "turn/interrupt": answer({}); return stop?.();
  }
}).on("close", () => process.exit(0));
