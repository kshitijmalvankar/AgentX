import { test } from "node:test";
import assert from "node:assert/strict";
import { z } from "zod";
import { SessionPolicy, isForeignMcpTool } from "../src/policy.ts";
import { TASK_FINISHED_TOOL, finishTask, taskFinishedTool, taskInstructions } from "../src/task.ts";

test("the instructions carry the goal and say how to finish", () => {
  const text = taskInstructions("  Fix the failing tests in MyNetwork  ");
  assert.match(text, /The task, in the user's words: Fix the failing tests in MyNetwork\n/);
  assert.match(text, /call task_finished once/);
  assert.match(text, /to-do list/);
  assert.match(text, /Ask the user only when you truly can't go on/);
});

test("a very long goal is cut short in the system prompt", () => {
  const text = taskInstructions("x".repeat(5_000));
  assert.ok(text.length < 4_000);
  assert.match(text, /x…\n/);
});

test("finishing tells the app, with the summary trimmed", () => {
  const sent: { method: string; params: unknown }[] = [];
  const result = finishTask("h1", "s1", { summary: "  Added the CLI and its tests.  ", outcome: "done" },
    (method, params) => sent.push({ method, params }));
  assert.deepEqual(sent, [{ method: "task.finished", params: { handle: "h1", sessionId: "s1", summary: "Added the CLI and its tests.", outcome: "done" } }]);
  assert.equal(result.isError, false);
  assert.match(result.content[0].text, /marked the task as done/);

  const blocked = finishTask("h1", "s1", { summary: "Needs a GitHub token.", outcome: "blocked" }, () => {});
  assert.match(blocked.content[0].text, /blocked/);
});

test("the tool wants a summary and a known outcome", () => {
  const def = taskFinishedTool("h1", () => "s1");
  assert.equal(def.name, "task_finished");
  const schema = z.object(def.inputSchema);
  assert.equal(schema.safeParse({ summary: "Done.", outcome: "done" }).success, true);
  assert.equal(schema.safeParse({ summary: "", outcome: "done" }).success, false);
  assert.equal(schema.safeParse({ summary: "Done.", outcome: "finished" }).success, false);
  assert.equal(schema.safeParse({ summary: "Done." }).success, false);
});

test("task_finished is AgentX's own tool, so the policy never asks about it", () => {
  assert.equal(TASK_FINISHED_TOOL, "mcp__agentx__task_finished");
  assert.equal(isForeignMcpTool(TASK_FINISHED_TOOL), false);
  const policy = new SessionPolicy({ home: "/Users/alex", cwd: "/Users/alex/Projects/App", initialTaint: "a web page" });
  assert.equal(policy.beforeTool(TASK_FINISHED_TOOL, { summary: "Done.", outcome: "done" }).decision, "allow-default");
});
