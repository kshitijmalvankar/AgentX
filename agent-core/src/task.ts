// Long tasks (M10): a session AgentX keeps going until the job is done.
//
// The app owns the task (its goal, limits, progress, and the "keep going"
// messages it sends between turns). This file gives Claude the instructions
// for working that way and one tool, task_finished, to say it's done. The
// tool lives under AgentX's own MCP name (mcp__agentx__task_finished), so the
// security policy treats it as AgentX's and never asks about it.

import { tool } from "@anthropic-ai/claude-agent-sdk";
import { z } from "zod";
import { notify } from "./rpc.ts";

export type TaskParams = { goal: string };

export const TASK_FINISHED = "task_finished";
export const TASK_FINISHED_TOOL = `mcp__agentx__${TASK_FINISHED}`;

/** Longest goal that goes into the system prompt (the rest is in the conversation anyway). */
const MAX_GOAL = 2_000;

/** System-prompt text for a long task. */
export function taskInstructions(goal: string): string {
  const trimmed = goal.trim().replace(/\s+\n/g, "\n");
  const shown = trimmed.length > MAX_GOAL ? `${trimmed.slice(0, MAX_GOAL)}…` : trimmed;
  return [
    "This conversation is a long task. AgentX keeps it going until it's done, and the user may be away while you work.",
    `The task, in the user's words: ${shown}`,
    "",
    "How to work on it:",
    "- Work through to the end. Don't stop to report progress or to ask whether to continue; if you end a turn before you're done, AgentX will tell you to keep going.",
    "- Keep a to-do list for the task and keep it current as you go. The user sees it as your progress.",
    "- Ask the user only when you truly can't go on without them (a decision only they can make, or something you're not allowed to do). Otherwise choose sensibly, carry on, and mention the choice in your final summary.",
    `- When the task is complete, or you're blocked and can't continue, call ${TASK_FINISHED} once with a short summary: what you did, the choices you made, and anything left for the user. Don't call it before then.`,
  ].join("\n");
}

export type TaskFinished = { summary: string; outcome: "done" | "blocked" };

/** Tell the app the task is finished, and tell Claude what to do next. */
export function finishTask(
  handle: string,
  sessionId: string | undefined,
  args: TaskFinished,
  send: (method: string, params: unknown) => void = notify,
): { content: { type: "text"; text: string }[]; isError: boolean } {
  const summary = args.summary.trim();
  send("task.finished", { handle, sessionId, summary, outcome: args.outcome });
  const text = args.outcome === "done"
    ? "Noted: AgentX has marked the task as done. End your turn with a brief wrap-up for the user."
    : "Noted: AgentX has marked the task as blocked and will let the user know. End your turn with what you need from them.";
  return { content: [{ type: "text", text }], isError: false };
}

/** The task_finished tool for one session. `sessionId` is read when the tool runs. */
export function taskFinishedTool(handle: string, sessionId: () => string | undefined) {
  return tool(
    TASK_FINISHED,
    "Mark the long task as finished, or as blocked if you can't continue. Call it once, at the very end, with a short summary for the user.",
    {
      summary: z.string().min(1).describe("What you did, the choices you made, and anything left for the user. A few short sentences or bullets."),
      outcome: z.enum(["done", "blocked"]).describe("done: the task is complete. blocked: you can't continue without the user."),
    },
    async (args) => finishTask(handle, sessionId(), args),
    { alwaysLoad: true },
  );
}
