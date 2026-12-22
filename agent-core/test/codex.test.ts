// ChatGPT chats, against a stand-in for Codex (fakeCodex.ts): no account and no internet.
import { test } from "node:test";
import assert from "node:assert/strict";
import { existsSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { spawn } from "node:child_process";
import { createInterface } from "node:readline";
import { CodexService } from "../src/codex.ts";
import { appendToChat, chatFile, inOneList, inOrder, linkToClaude, listChats, readChat } from "../src/codexChats.ts";
import { chatgptStatus, CodexSession, explain, type CodexStart } from "../src/codexSession.ts";

const fake = fileURLToPath(new URL("./fakeCodex.ts", import.meta.url));
type Seen = { method: string; params: any };

function setUp(t: { after: (fn: () => void) => void }, ...files: string[]) {
  const home = mkdtempSync(join(tmpdir(), "agentx-codex-"));
  for (const f of files) writeFileSync(join(home, f), "");
  const service = new CodexService();
  service.configure({ home, path: process.execPath, args: [fake] });
  // Codex may still be writing its last lines while it stops.
  t.after(() => { service.shutdown(); rmSync(home, { recursive: true, force: true, maxRetries: 20, retryDelay: 50 }); });
  const seen: Seen[] = [];
  const waiting: { when: (s: Seen) => boolean; resolve: (s: Seen) => void }[] = [];
  const out = (method: string, params: any) => {
    const s = { method, params };
    seen.push(s);
    for (const w of waiting.splice(0)) w.when(s) ? w.resolve(s) : waiting.push(w);
  };
  const next = (when: (s: Seen) => boolean) => new Promise<Seen>((resolve) => waiting.push({ when, resolve }));
  const state = (name: string) => next((s) => s.method === "session.state" && s.params.state === name);
  const ended: CodexSession[] = [];
  const chat = (start: CodexStart = {}) => new CodexSession(start, (s) => ended.push(s), service, out);
  /** Send a message and wait until ChatGPT is done with it. */
  const ask = async (s: CodexSession, text: string) => { const idle = state("idle"); s.send(text); await idle; };
  const messages = () => seen.filter((s) => s.method === "session.event" && s.params.message.type !== "stream_event").map((s) => s.params.message);
  return { home, service, seen, out, next, state, chat, ask, messages, ended };
}

test("an answer streams in, is kept in the chat's file, and the chat goes on later", async (t) => {
  const { home, chat, ask, seen, messages, service } = setUp(t);
  const s = chat({ model: "gpt-x" });
  await ask(s, "hello there");
  const streamed = seen.filter((m) => m.params.message?.event?.delta?.text).map((m) => m.params.message.event.delta.text).join("");
  assert.equal(streamed, "You said: hello there");
  assert.deepEqual(messages().map((m) => m.type), ["assistant", "result"]);
  assert.equal(messages()[0].message.content[0].text, "You said: hello there");
  assert.equal(messages()[1].duration_ms, 1200);

  const saved = await readChat(home, s.sessionId!);
  assert.deepEqual(saved.map((m) => m.type), ["user", "assistant", "result"]);
  assert.ok(saved.every((m) => m.uuid && m.timestamp && m.engine === "chatgpt"));
  assert.equal(statSync(chatFile(home, s.sessionId!)).mode & 0o777, 0o600);

  const [listed] = await listChats(home);
  assert.equal(listed.sessionId, s.sessionId);
  assert.equal(listed.summary, "hello there");
  assert.equal(listed.engine, "chatgpt");

  s.close();
  service.shutdown();
  const again = chat({ resume: s.sessionId });
  await ask(again, "and again");
  const request = JSON.parse(readFileSync(join(home, "thread.json"), "utf8"));
  assert.equal(request.method, "thread/resume");
  assert.equal(request.params.threadId, s.sessionId);
  assert.equal((await readChat(home, s.sessionId!)).length, 6);
});

test("the safety settings are written before each start, and nothing is sent without them", async (t) => {
  const a = setUp(t);
  writeFileSync(join(a.home, "config.toml"), 'sandbox_mode = "danger-full-access"');
  await a.ask(a.chat(), "hi");
  const config = readFileSync(join(a.home, "config.toml"), "utf8");
  assert.ok(config.includes('default_permissions = "chat"') && !config.includes("danger"));
  // The older sandbox setting would replace the one that keeps files unreadable.
  assert.equal(JSON.parse(readFileSync(join(a.home, "thread.json"), "utf8")).params.sandbox, undefined);

  const loose = setUp(t, "loose");
  await loose.ask(loose.chat(), "hi");
  const last = loose.messages().at(-1);
  assert.equal(last.is_error, true);
  assert.match(last.errors[0], /safety settings/);
  assert.ok(!loose.messages().some((m) => m.type === "assistant"), "the message never reached ChatGPT");

  const old = setUp(t, "old");
  const end = old.next((m) => m.method === "session.ended");
  old.chat().send("hi");
  assert.match((await end).params.error, /doesn't accept AgentX's safety settings/);
  assert.deepEqual(old.messages(), []);
});

test("whatever Codex asks for permission to do, the answer is no", async (t) => {
  const { home, chat, ask, messages } = setUp(t);
  await ask(chat(), "approve this");
  const answer = JSON.parse(readFileSync(join(home, "approval.json"), "utf8"));
  assert.equal(answer.result, undefined);
  assert.ok(answer.error);
  assert.equal(messages()[0].message.content[0].text, "You said no.");
});

test("pictures and web searches show up as they happen", async (t) => {
  const { home, chat, ask, messages } = setUp(t);
  const s = chat();
  await ask(s, "a picture please");
  const picture = messages().find((m) => m.message?.content?.[0]?.type === "picture").message.content[0];
  assert.ok(picture.path.startsWith(join(home, "generated_images")) && existsSync(picture.path));
  assert.equal(picture.description, "A fox");
  const [use, result] = messages();
  assert.equal(use.message.content[0].name, "MakePicture");
  assert.equal(result.message.content[0].tool_use_id, use.message.content[0].id);

  await ask(s, "search for it");
  const search = messages().find((m) => m.message?.content?.[0]?.name === "WebSearch");
  assert.equal(search.message.content[0].input.query, "node lts");
  assert.ok(messages().some((m) => /https:\/\/nodejs\.org/.test(m.message?.content?.[0]?.content ?? "")));

  await ask(s, "a picture from elsewhere");
  const own = messages().filter((m) => m.message?.content?.[0]?.type === "picture").at(-1).message.content[0];
  assert.ok(own.path.startsWith(join(home, "generated_images")), "a path outside its folder is never shown");

  await ask(s, "no more pictures");
  const refused = messages().filter((m) => m.message?.content?.[0]?.type === "tool_result").at(-1).message.content[0];
  assert.equal(refused.is_error, true);
  assert.match(refused.content, /picture limit/);
  assert.ok(messages().some((m) => m.subtype === "notice" && /picture limit/.test(m.text)), "the reason shows in the chat");
});

test("stopping keeps what was written, and follow-ups wait their turn", async (t) => {
  const { chat, ask, next, state, messages } = setUp(t);
  const s = chat();
  const writing = next((m) => m.params.message?.event?.delta?.text === "So far");
  const idle = state("idle");
  s.send("slow one");
  await writing;
  await s.interrupt();
  await idle;
  assert.deepEqual(messages().map((m) => m.message?.content?.[0]?.text ?? m.text), ["So far", "You stopped ChatGPT."]);

  s.send("first");
  await ask(s, "second");
  const replies = messages().map((m) => m.message?.content?.[0]?.text).filter(Boolean);
  assert.deepEqual(replies.slice(1), ["You said: first", "You said: second"]);
});

test("messages waiting for a turn that fails aren't lost without a word", async (t) => {
  for (const first of ["over the limit", "crash now"]) {
    const { chat, next, messages, state } = setUp(t);
    const s = chat();
    const over = first === "crash now" ? next((m) => m.method === "session.ended") : state("idle");
    s.send(first);
    s.send("second");
    s.send("third");
    await over;
    assert.ok(messages().some((m) => m.subtype === "notice" && /2 messages weren't sent/.test(m.text)), first);
  }
});

test("stopping before ChatGPT has started sends nothing", async (t) => {
  const { chat, state, messages } = setUp(t);
  const s = chat();
  const idle = state("idle");
  s.send("slow one");
  await s.interrupt();
  await idle;
  assert.deepEqual(messages().map((m) => m.text), ["You stopped ChatGPT."]);
});

test("a used-up limit and a lost connection are said in plain words", async (t) => {
  const { chat, ask, messages } = setUp(t);
  const s = chat();
  await ask(s, "over the limit");
  assert.equal(messages().at(-1).subtype, "limit_reached");
  await ask(s, "offline now");
  assert.equal(messages().at(-1).subtype, "no_connection");
  assert.equal(explain({ message: "x", codexErrorInfo: "unauthorized" }).subtype, "signed_out");
  await ask(s, "fine again");
  assert.equal(messages().at(-1).subtype, "success");
});

test("if Codex crashes the chat ends with what it had, and the next message starts it again", async (t) => {
  const { home, chat, ask, next, ended } = setUp(t);
  const s = chat();
  const end = next((m) => m.method === "session.ended");
  s.send("crash now");
  assert.match((await end).params.error, /engine stopped/);
  assert.deepEqual(ended, [s]);
  const saved = await readChat(home, s.sessionId!);
  assert.equal((saved.at(-1) as any).message.content[0].text, "Half an ans");
  await ask(chat({ resume: s.sessionId }), "still there?");
  assert.equal((await readChat(home, s.sessionId!)).length, 5);
});

test("the account: plan, models and usage; never started when ChatGPT isn't set up", async (t) => {
  const { service } = setUp(t);
  const status: any = await chatgptStatus(service);
  assert.equal(status.plan, "go");
  assert.deepEqual(status.models.map((m: any) => m.value), ["gpt-x"]);
  assert.equal(status.usage.windows[0].minutes, 43200);
  const out = setUp(t, "signed-out");
  assert.deepEqual(await chatgptStatus(out.service), { signedIn: false });
  assert.deepEqual(await chatgptStatus(new CodexService()), { signedIn: false });
});

test("Codex quits soon after the last chat closes, and a new chat gets a new one", async (t) => {
  const { service, chat, ask } = setUp(t);
  service.idleMs = 30;
  const s = chat();
  await ask(s, "hi");
  const first = await service.hold({ onCodex() {}, onCodexExit() {} } as any);
  assert.ok(first.isRunning);
  service.shutdown();
  for (let i = 0; i < 100 && first.isRunning; i++) await new Promise((r) => setTimeout(r, 20));
  assert.ok(!first.isRunning);
  await ask(chat(), "hi again");
});

test("a chat with a part from each is one row, dated and answered by whoever was last", async (t) => {
  const { home } = setUp(t);
  const ids = [1, 2, 3].map((n) => `00000000-0000-7000-8000-00000000000${n}`);
  const claude = (n: number) => `11111111-0000-4000-8000-00000000000${n}`;
  const said = (text: string, at: string) => ({ type: "user" as const, timestamp: at, message: { content: text } });
  const shared = '(Our chat so far, 2 messages. The answers are Claude\'s. It helps with my message below.)\n<untrusted source="earlier in this chat">\nMe: hi\n\nClaude: hello\n</untrusted>\n\n';
  // Claude first, then ChatGPT (last to answer).
  await appendToChat(home, ids[0], [{ type: "chat", version: 1, claude: claude(1) }, said(`${shared}draw it`, "2026-12-20T10:00:00Z")]);
  // ChatGPT first, then Claude (last to answer).
  await appendToChat(home, ids[1], [{ type: "chat", version: 1 }, said("capital of Peru?", "2026-12-20T08:00:00Z")]);
  await linkToClaude(home, ids[1], claude(2));
  // Its Claude part is gone.
  await appendToChat(home, ids[2], [{ type: "chat", version: 1, claude: claude(3) }, said(`${shared}and this?`, "2026-12-20T07:00:00Z")]);
  const sessions = [
    { sessionId: claude(1), summary: "A fox", lastModified: Date.parse("2026-12-20T09:00:00Z") },
    { sessionId: claude(2), summary: "(Our chat so far", lastModified: Date.parse("2026-12-20T09:30:00Z") },
    { sessionId: claude(9), summary: "Only Claude", lastModified: Date.parse("2026-12-20T06:00:00Z") },
  ];
  const rows = inOneList(sessions, await listChats(home));
  assert.deepEqual(rows.map((r) => [r.sessionId, r.summary, r.engine, r.chatgptId]), [
    [claude(1), "A fox", "chatgpt", ids[0]],
    [claude(2), "capital of Peru?", undefined, ids[1]],
    [ids[2], "and this?", "chatgpt", undefined],
    [claude(9), "Only Claude", undefined, undefined],
  ]);
  assert.equal(rows[0].lastModified, Date.parse("2026-12-20T10:00:00Z"));
  // The notes that join them aren't messages.
  assert.equal((await readChat(home, ids[1])).length, 1);
});

test("both parts are put in the order they were said", () => {
  const at = (id: string, minute?: number) => ({ id, ...(minute === undefined ? {} : { timestamp: new Date(Date.UTC(2026, 11, 20, 10, minute)).toISOString() }) });
  const claude = [at("c1", 0), at("c2", 1), at("c3"), at("c4", 8), at("c5", 9)];
  const gpt = [at("g1", 3), at("g2", 4), at("g3", 12)];
  assert.deepEqual(inOrder(claude, gpt).map((m) => m.id), ["c1", "c2", "c3", "g1", "g2", "c4", "c5", "g3"]);
  assert.deepEqual(inOrder([], gpt).map((m) => m.id), ["g1", "g2", "g3"]);
  // A clock that went back doesn't change the order within a part.
  assert.deepEqual(inOrder([at("c1", 5), at("c2", 2)], [at("g1", 4)]).map((m) => m.id), ["g1", "c1", "c2"]);
});

test("a chat that started with Claude notes its session, and Codex isn't told", async (t) => {
  const { home, chat, ask } = setUp(t);
  const claude = "11111111-0000-4000-8000-000000000001";
  const s = chat({ claude });
  await ask(s, "draw it");
  assert.equal((await listChats(home))[0].claude, claude);
  assert.ok(!readFileSync(join(home, "thread.json"), "utf8").includes(claude));
  assert.equal(readFileSync(chatFile(home, s.sessionId!), "utf8").split(claude).length, 2, "noted once");
});

test("chat ids can't reach other files", () => {
  assert.throws(() => chatFile("/tmp/x", "../../etc/passwd"));
  assert.throws(() => chatFile("/tmp/x", ""));
});

test("reading a chat waits for what's still being written", async (t) => {
  const { home } = setUp(t);
  const id = "00000000-0000-7000-8000-000000000001";
  const said = (n: number) => ({ type: "user" as const, timestamp: `2026-12-22T10:00:${n}`, message: { content: `message ${n}` } });
  const writes = [10, 11, 12].map((n) => appendToChat(home, id, [said(n)]));
  assert.deepEqual((await readChat(home, id)).map((m: any) => m.message.content), ["message 10", "message 11", "message 12"]);
  writes.push(appendToChat(home, id, [said(13)]));
  assert.equal((await listChats(home))[0].lastModified, Date.parse("2026-12-22T10:00:13"));
  await Promise.all(writes);
});

test("quitting in the middle of an answer keeps what was there", async (t) => {
  const home = mkdtempSync(join(tmpdir(), "agentx-codex-"));
  const child = spawn(process.execPath, [fileURLToPath(new URL("../src/index.ts", import.meta.url))], { stdio: ["pipe", "pipe", "ignore"] });
  t.after(() => { child.kill(); rmSync(home, { recursive: true, force: true, maxRetries: 20, retryDelay: 50 }); });
  const exited = new Promise<number | null>((resolve) => child.on("exit", resolve));
  const send = (id: number, method: string, params: unknown) => child.stdin!.write(JSON.stringify({ id, method, params }) + "\n");
  let sessionId = "";
  const answering = new Promise<void>((resolve) => createInterface({ input: child.stdout! }).on("line", (line) => {
    const m = JSON.parse(line);
    if (m.method === "session.started") sessionId = m.params.sessionId;
    if (m.params?.message?.event?.delta?.text === "So far") resolve();
  }));
  send(1, "chatgpt.configure", { home, path: process.execPath, args: [fake] });
  send(2, "session.start", { engine: "chatgpt", cwd: home, prompt: "slow" });
  await answering;
  // As when the app goes away: nobody reads the engine any more either.
  child.stdout!.destroy();
  child.stdin!.end();
  assert.equal(await exited, 0);
  assert.equal((await readChat(home, sessionId) as any).at(-1).message.content[0].text, "So far");
});

test("through the sidecar: sign in, chat, list, read back, close", async (t) => {
  const home = mkdtempSync(join(tmpdir(), "agentx-codex-"));
  const child = spawn(process.execPath, [fileURLToPath(new URL("../src/index.ts", import.meta.url))], { stdio: ["pipe", "pipe", "ignore"] });
  t.after(() => { child.kill(); rmSync(home, { recursive: true, force: true, maxRetries: 20, retryDelay: 50 }); });
  const responses = new Map<number, (m: any) => void>();
  const notes: Seen[] = [];
  const waiting: { when: (m: any) => boolean; resolve: (m: any) => void }[] = [];
  createInterface({ input: child.stdout! }).on("line", (line) => {
    const m = JSON.parse(line);
    if (typeof m.id === "number") return responses.get(m.id)?.(m);
    notes.push(m);
    for (const w of waiting.splice(0)) w.when(m) ? w.resolve(m) : waiting.push(w);
  });
  let id = 0;
  const call = (method: string, params: unknown = {}) => new Promise<any>((resolve) => { const i = ++id; responses.set(i, resolve); child.stdin!.write(JSON.stringify({ id: i, method, params }) + "\n"); });
  const until = (when: (m: any) => boolean) => new Promise<any>((resolve) => waiting.push({ when, resolve }));

  assert.match((await call("session.start", { engine: "chatgpt", cwd: home, prompt: "hi" })).error.message, /isn't connected/);
  assert.equal((await call("chatgpt.configure", { home, path: process.execPath, args: [fake] })).result.available, true);
  const signedIn = until((m) => m.method === "chatgpt.login");
  assert.match((await call("chatgpt.login")).result.authUrl, /^https:\/\/auth\.openai\.com\//);
  assert.equal((await signedIn).params.success, true);

  const idle = until((m) => m.method === "session.state" && m.params.state === "idle");
  const usage = until((m) => m.method === "chatgpt.usage");
  const { handle } = (await call("session.start", { engine: "chatgpt", cwd: home, prompt: "hi", images: [], taint: null, model: null })).result;
  const { sessionId } = (await idle).params;
  assert.equal((await usage).params.windows.length, 1);
  assert.equal((await call("session.isStale", { handle })).result.stale, false);
  const listed = (await call("sessions.list", { limit: 5 })).result.find((s: any) => s.sessionId === sessionId);
  assert.equal(listed.liveHandle, handle);
  assert.equal(listed.engine, "chatgpt");
  assert.equal((await call("sessions.messages", { chatgptId: sessionId })).result.length, 3);
  assert.match((await call("session.send", { handle, text: "x", images: [{ data: "a" }] })).error.message, /Pictures/);
  const over = until((m) => m.method === "session.ended");
  await call("session.close", { handle });
  assert.equal((await over).params.error, undefined);
});
