import assert from "node:assert/strict";
import { test } from "node:test";
import { contextReport } from "../src/context.ts";

test("what fills a chat comes in a few groups, without the free space", () => {
  // As Claude Code 2.1.355 answered on 2026-12-22, with a plugin's row added.
  const c = {
    model: "claude-opus-5-6", totalTokens: 18000, rawMaxTokens: 1000000, autoCompactThreshold: 967000, isAutoCompactEnabled: true,
    categories: [
      { id: "system_prompt", kind: "used", tokens: 140 }, { id: "system_tools", kind: "used", tokens: 8983 }, { id: "mcp_tools", kind: "used", tokens: 877 },
      { id: "system_tools_deferred", kind: "deferred", tokens: 16313 }, { id: "skills", kind: "used", tokens: 6512 }, { id: "messages", kind: "used", tokens: 1177 },
      { kind: "used", tokens: 311 }, { id: "autocompact_buffer", kind: "buffer", tokens: 33000 }, { id: "free_space", kind: "free", tokens: 949000 },
    ] as const,
  };
  assert.deepEqual(contextReport({ ...c, categories: [...c.categories] }), {
    model: "claude-opus-5-6", used: 18000, max: 1000000, compactsAt: 967000,
    parts: [{ id: "messages", tokens: 1177 }, { id: "tools", tokens: 10000 }, { id: "skills", tokens: 6512 }, { id: "other", tokens: 311 }],
  });
  assert.equal(contextReport({ ...c, categories: [], isAutoCompactEnabled: false }).compactsAt, undefined);
});
