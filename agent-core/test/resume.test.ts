import { test } from "node:test";
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { createInterface } from "node:readline";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { lastMessageId, lastPermissionMode } from "../src/lastActivity.ts";
import { SessionPolicy } from "../src/policy.ts";

const policy = () => new SessionPolicy({ home: "/Users/alex", cwd: "/Users/alex/Work", untrustedTools: { mcp__agentx__mail_recent: "your email" } });
const said = (type: string, content: unknown) => ({ type, message: { role: type, content } });
const used = (name: string, input: unknown = {}) => said("assistant", [{ type: "text", text: "ok" }, { type: "tool_use", id: "1", name, input }]);

test("a resumed conversation remembers that it read outside content", () => {
  const p = policy();
  assert.equal(p.taintIn([said("user", "hi"), used("mcp__agentx__mail_recent")]), "your email");
  assert.equal(p.taintIn([used("WebFetch", { url: "https://example.com" })]), "a web page");
  assert.equal(p.taintIn([used("Bash", { command: "ls" })]), "a shell command's output");
  assert.match(p.taintIn([used("mcp__slack__read_channel")]) ?? "", /slack/);
  assert.match(p.taintIn([used("Read", { file_path: "/Users/alex/Downloads/a.md" })]) ?? "", /outside your projects/);
  assert.equal(p.taintIn([used("Agent", { prompt: "look it up" })]), "what a helper agent read");
  assert.equal(p.taintIn([said("user", [{ type: "text", text: "(What was on my screen…)\n<untrusted source=\"what's on the user's screen\">\nx\n</untrusted>\nhi" }])]), "what's on the user's screen");
  assert.equal(p.taintIn([said("user", "This session is being continued from a previous conversation that ran out of context.")]), "an earlier part of this conversation");
  assert.equal(p.tainted, false, "looking doesn't change anything by itself");
});

test("a conversation that read nothing from outside stays as it was, whatever its messages look like", () => {
  const plain = [said("user", "what's in <untrusted> tags?"), used("Read", { file_path: "/Users/alex/Work/a.md" }), used("TodoWrite"), said("assistant", "fine"),
    said("user", null), said("user", [null, 5, {}, { type: "tool_use" }]), { type: "user", message: undefined }, { type: "system", message: "x" }];
  assert.equal(policy().taintIn(plain), undefined);
  assert.equal(policy().taintIn([]), undefined);
});

test("the last message of a session is found at the end of its file", async () => {
  const root = mkdtempSync(join(tmpdir(), "agentx-last-")), dir = join(root, "-Users-me");
  try {
    mkdirSync(dir);
    const line = (o: object) => JSON.stringify(o);
    writeFileSync(join(dir, "a.jsonl"), [
      line({ type: "user", uuid: "u1", message: { content: "x".repeat(400_000) } }), line({ type: "assistant", uuid: "a1" }),
      line({ type: "assistant", uuid: "helper", isSidechain: true }), line({ type: "mode", mode: "default" }), "{cut",
    ].join("\n"));
    writeFileSync(join(dir, "b.jsonl"), "");
    assert.equal(await lastMessageId("a", root), "a1");
    assert.equal(await lastMessageId("b", root), undefined);
    assert.equal(await lastMessageId("missing", root), undefined);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("Claude doesn't start before the app has checked its program", async (t) => {
  const child = spawn(process.execPath, [fileURLToPath(new URL("../src/index.ts", import.meta.url))], { stdio: ["pipe", "pipe", "ignore"] });
  t.after(() => child.kill());
  const waiting = new Map<number, (m: any) => void>();
  createInterface({ input: child.stdout! }).on("line", (l) => { const m = JSON.parse(l); waiting.get(m.id)?.(m); });
  let id = 0;
  const call = (method: string, params: unknown = {}) => new Promise<any>((resolve) => { waiting.set(++id, resolve); child.stdin!.write(JSON.stringify({ id, method, params }) + "\n"); });
  for (const [method, params] of [["session.start", { cwd: tmpdir(), prompt: "hi" }], ["account.snapshot", {}], ["account.info", {}], ["account.usage", {}]] as const) {
    assert.match((await call(method, params)).error?.message ?? "", /isn't|hasn't confirmed/, method);
  }
  await call("security.configure", { claudePath: null });
  assert.match((await call("session.start", { cwd: tmpdir(), prompt: "hi" })).error?.message ?? "", /hasn't confirmed/);
  assert.deepEqual((await call("session.live")).result, []);
});

test("a session's last permission mode is found at the end of its file", async () => {
  const root = mkdtempSync(join(tmpdir(), "agentx-mode-")), dir = join(root, "-Users-me");
  try {
    mkdirSync(dir);
    const write = (name: string, ...entries: object[]) => writeFileSync(join(dir, `${name}.jsonl`), entries.map((e) => JSON.stringify(e)).join("\n") + "\n{cut");
    write("a", { type: "user", permissionMode: "default" }, { type: "permission-mode", permissionMode: "auto" }, { type: "user", isSidechain: true, permissionMode: "plan" }, { type: "mode", mode: "normal" });
    write("b", { type: "user", text: 'says "permissionMode"' });
    assert.equal(await lastPermissionMode("a", root), "auto");
    assert.equal(await lastPermissionMode("b", root), undefined);
    assert.equal(await lastPermissionMode("missing", root), undefined);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});
