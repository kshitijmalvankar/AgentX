import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { lastEntries, promptIn, Prompts, remoteState, setRemoteControl } from "../src/phone.ts";

const typed = (uuid: string, content: unknown, more = {}) => ({ type: "user", uuid, message: { role: "user", content }, ...more });

test("a prompt is what someone typed, not what Claude Code wrote", () => {
  assert.deepEqual(promptIn(typed("a", "hello ")), { uuid: "a", text: "hello" });
  assert.deepEqual(promptIn(typed("a", [{ type: "image" }, { type: "text", text: "look" }])), { uuid: "a", text: "look" });
  assert.deepEqual(promptIn(typed("a", "<command-name>/compact</command-name>\n<command-args>keep the plan</command-args>")), { uuid: "a", text: "/compact keep the plan" });
  assert.deepEqual(promptIn(typed("a", "hi", { origin: { kind: "human" } })), { uuid: "a", text: "hi" });
  for (const no of [typed("a", [{ type: "tool_result", tool_use_id: "t", content: "x" }]), typed("a", "x", { isMeta: true }), typed("a", "x", { isSidechain: true }), typed("a", "x", { isCompactSummary: true }),
    typed("a", "x", { isSynthetic: true }), typed("a", "x", { parent_tool_use_id: "t" }), typed("a", "x", { origin: { kind: "peer" } }), typed("a", "<local-command-stdout>x</local-command-stdout>"),
    typed("a", "<task-notification>x</task-notification>"), typed("a", "[Request interrupted by user]"), typed("a", "  "), { type: "assistant", uuid: "a", message: { content: "x" } }]) {
    assert.equal(promptIn(no), undefined, JSON.stringify(no));
  }
});

test("messages from the phone are told from AgentX's own, once each", () => {
  const p = new Prompts();
  p.sent("m1", "from the Mac");
  p.sent("m2", "/compact");
  const file = [typed("old", "before"), typed("m1", "from the Mac"), { type: "assistant", uuid: "x" }, typed("p1", "from the phone"), typed("p2", "and more"), { type: "assistant", uuid: "y" }];
  assert.deepEqual(p.newest(file), [{ uuid: "p1", text: "from the phone" }, { uuid: "p2", text: "and more" }]);
  assert.deepEqual(p.newest(file), []);
  assert.equal(p.foreign(typed("p1", "from the phone")), undefined);
  // A command has another id in the file than the one AgentX gave it.
  assert.deepEqual(p.newest([...file, typed("c", "<command-name>/compact</command-name><command-args></command-args>")]), []);
  // Nothing from before AgentX picked the session up.
  assert.deepEqual(new Prompts().newest([typed("a", "one"), { type: "assistant", uuid: "last" }, typed("b", "two")], "last"), [{ uuid: "b", text: "two" }]);
});

test("the connection's state is in words the app knows", () => {
  const say = (state: string, detail?: string) => remoteState({ type: "system", subtype: "bridge_state", state, detail } as never);
  assert.deepEqual(["ready", "connected", "reconnecting", "failed"].map((s) => say(s)?.state), ["on", "on", "connecting", "lost"]);
  assert.equal(say("failed", "why")?.detail, "why");
  assert.equal(remoteState({ type: "system", subtype: "init" } as never), undefined);
});

test("switching it on gives only a claude.ai address, and an engine without it says so", async () => {
  const calls: unknown[] = [];
  const q = (url?: string) => ({ initializationResult: async () => ({}), enableRemoteControl: async (...a: unknown[]) => { calls.push(a); return { session_url: url }; } }) as never;
  assert.equal(await setRemoteControl(q("https://claude.ai/code/session_1"), true, " My chat "), "https://claude.ai/code/session_1");
  assert.equal(await setRemoteControl(q("https://example.com/x"), true, ""), undefined);
  assert.equal(await setRemoteControl(q("https://claude.ai/code/session_1"), false), undefined);
  assert.deepEqual(calls, [[true, "My chat"], [true, undefined], [false, undefined]]);
  await assert.rejects(setRemoteControl({ initializationResult: async () => ({}) } as never, true), /can't be used from your phone/);
});

test("the end of a session's file is read without its cut-off first line", async () => {
  const root = mkdtempSync(join(tmpdir(), "agentx-phone-"));
  try {
    mkdirSync(join(root, "p"));
    writeFileSync(join(root, "p", "s.jsonl"), [typed("a", "x".repeat(2000)), typed("b", "two")].map((l) => JSON.stringify(l)).join("\n") + "\n");
    assert.deepEqual((await lastEntries("s", root, 500)).map((e) => e.uuid), ["b"]);
    assert.deepEqual(await lastEntries("none", root), []);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});
