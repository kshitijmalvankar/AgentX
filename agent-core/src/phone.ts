// A session on your phone: Claude Code's Remote Control, switched on in the process AgentX already runs. It's the same
// session with the same rules, so approvals and the security policy stay as they are. The Claude app shows it under Code.

import { open } from "node:fs/promises";
import type { Query, SDKMessage } from "@anthropic-ai/claude-agent-sdk";
import { sessionFiles } from "./lastActivity.ts";

/** In the SDK, but not in its types yet. */
type WithRemoteControl = Query & { enableRemoteControl?: (on: boolean, name?: string) => Promise<{ session_url?: string } | undefined> };

/** Show a session in the Claude app, or stop. A session that was there before comes back as the same one. */
export async function setRemoteControl(q: Query, on: boolean, name?: string): Promise<string | undefined> {
  const remote = q as WithRemoteControl;
  if (typeof remote.enableRemoteControl !== "function") throw new Error("This version of Claude Code can't be used from your phone.");
  await q.initializationResult();
  const url = (await remote.enableRemoteControl(on, name?.trim().slice(0, 80) || undefined))?.session_url;
  return on && url?.startsWith("https://claude.ai/") ? url : undefined;
}

/** How the connection is doing, when `message` says so. */
export function remoteState(message: SDKMessage): { state: "on" | "connecting" | "lost"; detail?: string } | undefined {
  const m = message as { type: string; subtype?: string; state?: string; detail?: unknown };
  if (m.type !== "system" || m.subtype !== "bridge_state" || !m.state) return undefined;
  const state = m.state === "ready" || m.state === "connected" ? "on" : m.state.includes("connecting") ? "connecting" : "lost";
  return { state, detail: typeof m.detail === "string" ? m.detail : undefined };
}

type Entry = { type?: string; uuid?: string; isMeta?: boolean; isSidechain?: boolean; isSynthetic?: boolean; isCompactSummary?: boolean; parent_tool_use_id?: string | null; origin?: { kind?: string }; message?: { content?: unknown } };
export type Prompt = { uuid: string; text: string };

/** Tells what you wrote in AgentX from what you wrote on your phone. */
export class Prompts {
  private readonly seen = new Set<string>();

  /** Sent from AgentX. */
  sent(uuid: string, text: string): void {
    this.seen.add(uuid).add(text.trim());
  }

  /** The prompt in `entry` when it isn't AgentX's, once. */
  foreign(entry: Entry): Prompt | undefined {
    const p = promptIn(entry);
    if (!p || this.seen.has(p.uuid) || this.seen.has(p.text)) return undefined;
    this.seen.add(p.uuid);
    return p;
  }

  /** The newest ones at the end of a session's file, oldest first: back to one AgentX knows, or to `start`. */
  newest(entries: Entry[], start?: string): Prompt[] {
    const found: Prompt[] = [];
    for (const entry of [...entries].reverse()) {
      if (start && entry.uuid === start) break;
      if (!promptIn(entry)) continue;
      const p = this.foreign(entry);
      if (!p) break;
      found.unshift(p);
    }
    return found;
  }
}

/** What someone typed, as opposed to a tool's result or something Claude Code wrote itself. */
export function promptIn(e: Entry): Prompt | undefined {
  if (e.type !== "user" || !e.uuid || e.isMeta || e.isSidechain || e.isSynthetic || e.isCompactSummary || e.parent_tool_use_id) return undefined;
  if (e.origin?.kind && e.origin.kind !== "human") return undefined;
  const content = e.message?.content;
  if (Array.isArray(content) && content.some((b) => b?.type === "tool_result")) return undefined;
  let text = typeof content === "string" ? content : Array.isArray(content) ? content.filter((b) => b?.type === "text").map((b) => b.text).join("\n") : "";
  const command = /<command-name>(.*?)<\/command-name>/s.exec(text)?.[1];
  if (command) text = `${command} ${/<command-args>(.*?)<\/command-args>/s.exec(text)?.[1] ?? ""}`;
  text = text.trim();
  return !text || /^(<(local-command|system-reminder|task-notification)|\[Request interrupted)/.test(text) ? undefined : { uuid: e.uuid, text };
}

/** The last entries of a session's file. */
export async function lastEntries(sessionId: string, root?: string, bytes = 512 * 1024): Promise<Entry[]> {
  const path = (await sessionFiles(root)).get(sessionId);
  const file = path ? await open(path, "r").catch(() => undefined) : undefined;
  if (!file) return [];
  try {
    const { size } = await file.stat(), length = Math.min(bytes, size), buffer = Buffer.alloc(length);
    await file.read(buffer, 0, length, size - length);
    return buffer.toString("utf8").split("\n").flatMap((line) => {
      try { return [JSON.parse(line) as Entry]; } catch { return []; }   // the first line of a tail is usually cut off
    });
  } finally {
    await file.close();
  }
}
