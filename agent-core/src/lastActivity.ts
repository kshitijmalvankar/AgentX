// When a session last had a message.
//
// listSessions dates each session by its file's modified time. But Claude Code
// also appends bookkeeping lines to old sessions (mode, cost state, last prompt,
// title), for example when one is opened, so a conversation from August showed
// as "3 min ago" and jumped to the top of the list. Here each session is dated
// by its last message from the user or Claude instead, read from the end of its
// file, and the list is sorted by that.

import { open, readdir, stat } from "node:fs/promises";
import { homedir } from "node:os";
import { join } from "node:path";

const messageKinds = new Set(["user", "assistant"]);
const looksLikeMessage = /"type":"(user|assistant)"/;

/** The time (ms since 1970) of the last user or assistant entry in JSONL text, or undefined. */
export function lastMessageTime(text: string): number | undefined {
  const lines = text.split("\n");
  for (let i = lines.length - 1; i >= 0; i--) {
    const line = lines[i].trim();
    if (!line.startsWith("{") || !looksLikeMessage.test(line)) continue;
    let entry: { type?: unknown; timestamp?: unknown };
    try {
      entry = JSON.parse(line);
    } catch {
      continue; // the first line of a tail is usually cut off
    }
    if (typeof entry.type !== "string" || !messageKinds.has(entry.type) || typeof entry.timestamp !== "string") continue;
    const time = Date.parse(entry.timestamp);
    if (!Number.isNaN(time)) return time;
  }
  return undefined;
}

/** The id of the last user or assistant message in a session's own line (not a helper agent's), from the end of its file. */
export async function lastMessageId(sessionId: string, root?: string): Promise<string | undefined> {
  const path = (await sessionFiles(root)).get(sessionId);
  const file = path ? await open(path, "r").catch(() => undefined) : undefined;
  if (!file) return undefined;
  try {
    const { size } = await file.stat();
    const length = Math.min(256 * 1024, size), buffer = Buffer.alloc(length);
    await file.read(buffer, 0, length, size - length);
    for (const line of buffer.toString("utf8").split("\n").reverse()) {
      if (!looksLikeMessage.test(line)) continue;
      try {
        const entry = JSON.parse(line);
        if (messageKinds.has(entry.type) && !entry.isSidechain && typeof entry.uuid === "string") return entry.uuid;
      } catch { /* the first line of a tail is usually cut off */ }
    }
    return undefined;
  } finally {
    await file.close();
  }
}

/** The permission mode a session was last in, from the end of its file: Claude Code notes each change, and the mode of each message. */
export async function lastPermissionMode(sessionId: string, root?: string): Promise<string | undefined> {
  const path = (await sessionFiles(root)).get(sessionId);
  const file = path ? await open(path, "r").catch(() => undefined) : undefined;
  if (!file) return undefined;
  try {
    const { size } = await file.stat();
    const length = Math.min(1024 * 1024, size), buffer = Buffer.alloc(length);
    await file.read(buffer, 0, length, size - length);
    for (const line of buffer.toString("utf8").split("\n").reverse()) {
      if (!line.includes('"permissionMode"')) continue;
      try {
        const entry = JSON.parse(line);
        if (typeof entry.permissionMode === "string" && !entry.isSidechain) return entry.permissionMode;
      } catch { /* the first line of a tail is usually cut off */ }
    }
    return undefined;
  } finally {
    await file.close();
  }
}

type Cached = { mtimeMs: number; size: number; time?: number };
const cache = new Map<string, Cached>();

/** The last message's time in a session file: its last 64 KB, or 1 MB if that has none. Kept until the file changes. */
export async function lastMessageAt(path: string): Promise<number | undefined> {
  const info = await stat(path).catch(() => undefined);
  if (!info) return undefined;
  const hit = cache.get(path);
  if (hit && hit.mtimeMs === info.mtimeMs && hit.size === info.size) return hit.time;
  let time: number | undefined;
  const file = await open(path, "r");
  try {
    for (const span of [64 * 1024, 1024 * 1024]) {
      const length = Math.min(span, info.size);
      const buffer = Buffer.alloc(length);
      await file.read(buffer, 0, length, info.size - length);
      time = lastMessageTime(buffer.toString("utf8"));
      if (time !== undefined || length === info.size) break;
    }
  } finally {
    await file.close();
  }
  cache.set(path, { mtimeMs: info.mtimeMs, size: info.size, time });
  return time;
}

/** Claude Code's folder of session files (projects/<folder>/<sessionId>.jsonl). */
export function projectsRoot(): string {
  return join(process.env.CLAUDE_CONFIG_DIR ?? join(homedir(), ".claude"), "projects");
}

/** Each session's file, by session id. */
export async function sessionFiles(root = projectsRoot()): Promise<Map<string, string>> {
  const files = new Map<string, string>();
  const folders = await readdir(root, { withFileTypes: true }).catch(() => []);
  for (const folder of folders) {
    if (!folder.isDirectory()) continue;
    const names = await readdir(join(root, folder.name)).catch(() => [] as string[]);
    for (const name of names) if (name.endsWith(".jsonl")) files.set(name.slice(0, -".jsonl".length), join(root, folder.name, name));
  }
  return files;
}

/** Sessions dated by their last message (never later than the file's own time), newest first. */
export async function datedByLastMessage<T extends { sessionId: string; lastModified: number }>(sessions: T[], root?: string): Promise<T[]> {
  const files = await sessionFiles(root);
  const dated: T[] = [];
  // A few files at a time: a list can hold hundreds, and an app gets few open files.
  for (let start = 0; start < sessions.length; start += 32) {
    dated.push(...(await Promise.all(sessions.slice(start, start + 32).map(async (s) => {
      const path = files.get(s.sessionId);
      const time = path ? await lastMessageAt(path) : undefined;
      return time === undefined ? s : { ...s, lastModified: Math.min(s.lastModified, time) };
    }))));
  }
  return dated.sort((a, b) => b.lastModified - a.lastModified);
}
