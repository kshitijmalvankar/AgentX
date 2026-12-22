// The part of a chat from before Claude summed it up. Claude Code goes on from the summary, so
// getSessionMessages starts there, but the file still has everything: each summary says what came before it.

import { createReadStream } from "node:fs";
import { createInterface } from "node:readline";
import { sessionFiles } from "./lastActivity.ts";

type Entry = {
  type: string; subtype?: string; uuid: string; parentUuid?: string | null; logicalParentUuid?: string;
  isMeta?: boolean; isSidechain?: boolean; isCompactSummary?: boolean; message?: { role?: string; content?: unknown };
  timestamp?: string; origin?: unknown; shownAs?: string; attachment?: { type?: string; source_uuid?: string; prompt?: unknown; origin?: unknown; isMeta?: boolean };
};
export type EarlierMessage = { type: string; subtype?: string; uuid: string; message?: unknown; timestamp?: string; origin?: unknown };

/** Up to `limit` messages before `before` (the summary), oldest first, without the ones already `shown`. */
export async function earlierMessages(p: { sessionId: string; before: string; shown: string[]; limit: number }, root?: string): Promise<{ messages: EarlierMessage[]; more: boolean }> {
  const path = (await sessionFiles(root)).get(p.sessionId);
  if (!path) return { messages: [], more: false };
  const entries = new Map<string, Entry>(), results = new Map<string, Entry>();
  for await (const line of createInterface({ input: createReadStream(path), crlfDelay: Infinity })) {
    if (!line.includes('"uuid"')) continue;
    let e: Entry;
    try { e = JSON.parse(line); } catch { continue; }
    if (typeof e.uuid !== "string" || e.isSidechain) continue;
    // Written while Claude was working, and given to it along with a tool's result.
    if (e.type === "attachment" && e.attachment?.type === "queued_command") {
      // getSessionMessages gives it the id it was sent with.
      Object.assign(e, { type: "user", shownAs: e.attachment.source_uuid, isMeta: e.attachment.isMeta, origin: e.attachment.origin, message: { role: "user", content: e.attachment.prompt } });
    }
    e.message = light(e.message);
    entries.set(e.uuid, e);
    if (e.type === "user") for (const id of ids(e, "tool_result", "tool_use_id")) results.set(id, e);
  }
  const shown = new Set(p.shown), seen = new Set<string>(), answered = new Set<string>(), found: Entry[] = [];
  let at = entries.get(p.before);
  while (at && !seen.has(at.uuid) && found.length <= p.limit) {
    seen.add(at.uuid);
    const isMessage = (at.type === "user" || at.type === "assistant") && !at.isMeta && !at.isCompactSummary;
    if (isMessage && !shown.has(at.shownAs ?? at.uuid)) {
      for (const id of ids(at, "tool_result", "tool_use_id")) answered.add(id);
      // Tools that ran side by side: only one of their results is on the main line.
      for (const id of ids(at, "tool_use", "id")) {
        const result = answered.has(id) ? undefined : results.get(id);
        if (result && !seen.has(result.uuid) && !shown.has(result.uuid)) { found.push(result); seen.add(result.uuid); }
      }
      found.push(at);
    } else if (at.subtype === "compact_boundary" && found.length) {
      found.push(at);
    }
    at = entries.get(at.parentUuid ?? at.logicalParentUuid ?? "");
  }
  const more = found.length > p.limit;
  return { messages: found.slice(0, p.limit).reverse().map(({ type, subtype, uuid, shownAs, message, timestamp, origin }) => ({ type, subtype, uuid: shownAs ?? uuid, message, timestamp, origin })), more };
}

function ids(e: Entry, type: string, key: string): string[] {
  const content = e.message?.content;
  return Array.isArray(content) ? content.filter((b) => b?.type === type && typeof b[key] === "string").map((b) => b[key]) : [];
}

const LONGEST = 20_000;

/** Without the pictures, and with very long results cut: this goes to the app in one piece. */
function light(message: Entry["message"]): Entry["message"] {
  if (!Array.isArray(message?.content)) return message;
  const cut = (v: unknown): unknown => typeof v === "string" && v.length > LONGEST ? v.slice(0, LONGEST) + "…"
    : Array.isArray(v) ? v.map((b) => b?.type === "image" ? { type: "image" } : typeof b?.text === "string" ? { ...b, text: cut(b.text) } : b) : v;
  return { ...message, content: message.content.map((b) => b?.type === "image" ? { type: "image" } : b?.type === "tool_result" ? { ...b, content: cut(b.content) } : b) };
}
