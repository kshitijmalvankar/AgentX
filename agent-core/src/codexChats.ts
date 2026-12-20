// ChatGPT chats on this Mac, one file each: <home>/chats/<id>.jsonl.
//
// The lines have the same shape as Claude's history, so the app shows both with
// the same code, and opening an old chat doesn't need Codex or a sign-in. Codex
// keeps its own copy (<home>/sessions) to go on from.

import { appendFile, mkdir, readFile, readdir, stat } from "node:fs/promises";
import { join } from "node:path";
import { randomUUID } from "node:crypto";
import { lastMessageTime } from "./lastActivity.ts";

export type ChatEntry = {
  type: "user" | "assistant" | "system" | "result" | "chat";
  uuid?: string;
  timestamp?: string;
  engine?: "chatgpt";
  [key: string]: unknown;
};

const idPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export const chatsFolder = (home: string) => join(home, "chats");

/** The file for a chat. Only real ids: an id from outside must not become a path. */
export function chatFile(home: string, id: string): string {
  if (!idPattern.test(id)) throw new Error("That isn't a ChatGPT chat.");
  return join(chatsFolder(home), `${id}.jsonl`);
}

/** Give a message an id and a time. */
export function stamped(entry: ChatEntry): ChatEntry {
  return { ...entry, uuid: entry.uuid ?? randomUUID(), timestamp: entry.timestamp ?? new Date().toISOString(), engine: "chatgpt" };
}

export async function appendToChat(home: string, id: string, entries: ChatEntry[]): Promise<void> {
  const file = chatFile(home, id);
  await mkdir(chatsFolder(home), { recursive: true, mode: 0o700 });
  await appendFile(file, entries.map((e) => JSON.stringify(e) + "\n").join(""), { mode: 0o600 });
}

function parse(text: string): ChatEntry[] {
  const entries: ChatEntry[] = [];
  for (const line of text.split("\n")) {
    if (!line.trim()) continue;
    try {
      entries.push(JSON.parse(line));
    } catch {
      // A line cut short by a crash: keep the rest of the chat.
    }
  }
  return entries;
}

export async function readChat(home: string, id: string, offset = 0): Promise<ChatEntry[]> {
  const text = await readFile(chatFile(home, id), "utf8").catch(() => "");
  return parse(text).filter((e) => e.type !== "chat").slice(offset);
}

/** What the user's first message says, for the list. */
function firstPrompt(entries: ChatEntry[]): string {
  const first = entries.find((e) => e.type === "user") as { message?: { content?: unknown } } | undefined;
  const content = first?.message?.content;
  return typeof content === "string" ? content.replace(/\s+/g, " ").trim() : "";
}

type Listed = { sessionId: string; summary: string; firstPrompt: string; lastModified: number; cwd: string; engine: "chatgpt" };
const cache = new Map<string, { mtimeMs: number; size: number; chat: Listed | undefined }>();

/** Every ChatGPT chat, newest first, in the form of Claude's session list. */
export async function listChats(home: string): Promise<Listed[]> {
  const folder = chatsFolder(home);
  const names = (await readdir(folder).catch(() => [] as string[])).filter((n) => n.endsWith(".jsonl") && idPattern.test(n.slice(0, -6)));
  const chats: Listed[] = [];
  for (const name of names) {
    const path = join(folder, name);
    const info = await stat(path).catch(() => undefined);
    if (!info) continue;
    let hit = cache.get(path);
    if (!hit || hit.mtimeMs !== info.mtimeMs || hit.size !== info.size) {
      const text = await readFile(path, "utf8").catch(() => "");
      const prompt = firstPrompt(parse(text));
      const id = name.slice(0, -6);
      hit = {
        mtimeMs: info.mtimeMs, size: info.size,
        chat: prompt ? { sessionId: id, summary: prompt.slice(0, 120), firstPrompt: prompt.slice(0, 400), lastModified: lastMessageTime(text) ?? info.mtimeMs, cwd: folder, engine: "chatgpt" } : undefined,
      };
      cache.set(path, hit);
    }
    if (hit.chat) chats.push(hit.chat);
  }
  return chats.sort((a, b) => b.lastModified - a.lastModified);
}
