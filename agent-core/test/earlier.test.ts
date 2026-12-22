import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { earlierMessages } from "../src/earlier.ts";

test("what came before a summary is found, across several summaries", async () => {
  const root = mkdtempSync(join(tmpdir(), "agentx-earlier-"));
  try {
    mkdirSync(join(root, "p"));
    const user = (uuid: string, parentUuid: string | null, content: unknown, more = {}) => ({ type: "user", uuid, parentUuid, message: { role: "user", content }, ...more });
    const says = (uuid: string, parentUuid: string, content: unknown) => ({ type: "assistant", uuid, parentUuid, message: { role: "assistant", content } });
    const lines = [
      user("u1", null, "first"), says("a1", "u1", [{ type: "text", text: "one" }]),
      { type: "system", subtype: "compact_boundary", uuid: "b1", parentUuid: null, logicalParentUuid: "a1" },
      user("s1", "b1", "This session is being continued…", { isCompactSummary: true }),
      user("m1", "s1", "caveat", { isMeta: true }),
      user("u2", "m1", [{ type: "image", source: { data: "x".repeat(50) } }, { type: "text", text: "second" }]),
      // Two tools at once: the second result isn't on the main line.
      says("a2", "u2", [{ type: "tool_use", id: "t1", name: "Read", input: {} }]), says("a3", "a2", [{ type: "tool_use", id: "t2", name: "Read", input: {} }]),
      user("r1", "a2", [{ type: "tool_result", tool_use_id: "t1", content: "y".repeat(30_000) }]), user("r2", "a3", [{ type: "tool_result", tool_use_id: "t2", content: "ok" }]),
      { type: "attachment", uuid: "x1", parentUuid: "r2" },
      // Written while Claude was working.
      { type: "attachment", uuid: "q1", parentUuid: "x1", timestamp: "2026-12-22T10:00:00Z", attachment: { type: "queued_command", source_uuid: "sent1", prompt: "wait", origin: { kind: "human" } } },
      { type: "attachment", uuid: "q2", parentUuid: "q1", attachment: { type: "queued_command", prompt: "a note to itself", isMeta: true } },
      says("k1", "q2", [{ type: "text", text: "kept" }]),
      user("side", "u2", "a helper's", { isSidechain: true }),
      { type: "system", subtype: "compact_boundary", uuid: "b2", parentUuid: null, logicalParentUuid: "k1" },
      user("s2", "b2", "This session is being continued…", { isCompactSummary: true }),
    ];
    writeFileSync(join(root, "p", "chat.jsonl"), lines.map((l) => JSON.stringify(l)).join("\n") + "\nnot json");
    const all = await earlierMessages({ sessionId: "chat", before: "s2", shown: ["s2", "k1"], limit: 100 }, root);
    assert.deepEqual(all.messages.map((m) => m.uuid), ["u1", "a1", "b1", "u2", "a2", "r1", "a3", "r2", "sent1"]);
    assert.deepEqual(all.messages.at(-1), { type: "user", subtype: undefined, uuid: "sent1", message: { role: "user", content: "wait" }, timestamp: "2026-12-22T10:00:00Z", origin: { kind: "human" } });
    assert.equal(all.more, false);
    assert.ok(JSON.stringify(all.messages).length < 25_000);
    const some = await earlierMessages({ sessionId: "chat", before: "s2", shown: ["s2", "k1"], limit: 3 }, root);
    assert.deepEqual(some.messages.map((m) => m.uuid), ["a3", "r2", "sent1"]);
    assert.equal(some.more, true);
    // Kept past the summary, so it's on screen already.
    const kept = await earlierMessages({ sessionId: "chat", before: "s2", shown: ["s2", "sent1", "k1"], limit: 100 }, root);
    assert.equal(kept.messages.at(-1)?.uuid, "r2");
    assert.deepEqual(await earlierMessages({ sessionId: "gone", before: "s2", shown: [], limit: 3 }, root), { messages: [], more: false });
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});
