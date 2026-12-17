import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdtemp, mkdir, rm, utimes, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { datedByLastMessage, lastMessageTime } from "../src/lastActivity.ts";

const line = (entry: object) => JSON.stringify(entry);

test("a session's time is its last message, not bookkeeping appended after it", () => {
  const text = [
    `cut off: "type":"user","timestamp":"2026-12-17T10:00:00Z"}`,
    line({ type: "user", timestamp: "2026-08-05T13:10:43.000Z", message: { content: "hi" } }),
    line({ type: "assistant", timestamp: "2026-08-05T13:11:01.626Z", message: { content: [{ type: "text", text: "hello" }] } }),
    line({ type: "last-prompt", lastPrompt: "hi" }),
    line({ type: "mode", mode: "default" }),
    line({ type: "api-request", timestamp: "2026-12-17T10:30:00Z" }),
    "",
  ].join("\n");
  assert.equal(lastMessageTime(text), Date.parse("2026-08-05T13:11:01.626Z"));
  assert.equal(lastMessageTime(line({ type: "mode" })), undefined);
});

test("the list is dated by last message and sorted by it", async () => {
  const root = await mkdtemp(join(tmpdir(), "agentx-sessions-"));
  try {
    await mkdir(join(root, "-Users-me-old"));
    await mkdir(join(root, "-Users-me-new"));
    // Old conversation, opened just now (its file was touched); newer conversation, last used an hour ago.
    const oldFile = join(root, "-Users-me-old", "old.jsonl");
    const newFile = join(root, "-Users-me-new", "new.jsonl");
    await writeFile(oldFile, [line({ type: "user", timestamp: "2026-08-05T13:11:01Z" }), line({ type: "cost-state" })].join("\n"));
    await writeFile(newFile, line({ type: "assistant", timestamp: "2026-12-17T09:30:00Z" }));
    const now = Date.parse("2026-12-17T10:30:00Z");
    await utimes(newFile, now / 1000 - 3600, now / 1000 - 3600);
    const listed = [
      { sessionId: "old", lastModified: now },             // the SDK's file time
      { sessionId: "new", lastModified: now - 3_600_000 },
      { sessionId: "missing", lastModified: now - 60_000 }, // no file found: left as it was
    ];
    const dated = await datedByLastMessage(listed, root);
    assert.deepEqual(dated.map((s) => s.sessionId), ["missing", "new", "old"]);
    assert.equal(dated.find((s) => s.sessionId === "old")?.lastModified, Date.parse("2026-08-05T13:11:01Z"));
    assert.equal(dated.find((s) => s.sessionId === "new")?.lastModified, Date.parse("2026-12-17T09:30:00Z"));
  } finally {
    await rm(root, { recursive: true, force: true });
  }
});
