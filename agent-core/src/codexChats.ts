// ChatGPT chats on this Mac, one file each: <home>/chats/<id>.jsonl.
//
// The lines have the same shape as Claude's history, so the app shows both with
// the same code, and opening an old chat doesn't need Codex or a sign-in. Codex
// keeps its own copy (<home>/sessions) to go on from.
//
// A chat can go back and forth between Claude and ChatGPT. Each has its own part
// (a Claude Code session, and a file here), and the file names the session it
// belongs with. The app sees them as one chat, in the order things were said.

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

/** What's still being written, by file: one thing at a time, and reading waits for it. */
const writing = new Map<string, Promise<void>>();

export async function appendToChat(home: string, id: string, entries: ChatEntry[]): Promise<void> {
  const file = chatFile(home, id);
  const write = (writing.get(file) ?? Promise.resolve()).then(async () => {
    await mkdir(chatsFolder(home), { recursive: true, mode: 0o700 });
    await appendFile(file, entries.map((e) => JSON.stringify(e) + "\n").join(""), { mode: 0o600 });
  });
  const over: Promise<void> = write.catch(() => {}).then(() => { if (writing.get(file) === over) writing.delete(file); });
  writing.set(file, over);
  return write;
}

/** Everything said so far is on disk. */
export async function chatsWritten(): Promise<void> {
  await Promise.all(writing.values());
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

/** Remember that this chat and a Claude session are one chat. */
export const linkToClaude = (home: string, id: string, claude: string) => appendToChat(home, id, [{ type: "chat", claude }]);

export async function readChat(home: string, id: string): Promise<ChatEntry[]> {
  const file = chatFile(home, id);
  await writing.get(file);
  const text = await readFile(file, "utf8").catch(() => "");
  return parse(text).filter((e) => e.type !== "chat");
}

/** What was shared from Claude's part, in front of a message (SharedChat.swift writes it). */
const sharedPart = /^\(Our chat so far, [^\n]*\n<untrusted source="earlier in this chat">\n[\s\S]*?\n<\/untrusted>/;

/** What the user's first message says, for the list. */
function firstPrompt(entries: ChatEntry[]): string {
  const first = entries.find((e) => e.type === "user") as { message?: { content?: unknown } } | undefined;
  const content = first?.message?.content;
  return typeof content === "string" ? content.replace(sharedPart, "").replace(/\s+/g, " ").trim() : "";
}

type Listed = {
  sessionId: string; summary: string; firstPrompt: string; lastModified: number; cwd: string; engine: "chatgpt";
  /** The Claude session it's one chat with, and whether ChatGPT's part came first. */
  claude?: string; cameFirst?: boolean;
};
const cache = new Map<string, { mtimeMs: number; size: number; chat: Listed | undefined }>();

function listed(id: string, text: string, folder: string, modified: number): Listed | undefined {
  const entries = parse(text);
  const prompt = firstPrompt(entries);
  if (!prompt) return undefined;
  const notes = entries.filter((e) => e.type === "chat");
  const claude = notes.map((e) => e.claude).filter((c): c is string => typeof c === "string" && idPattern.test(c)).at(-1);
  return {
    sessionId: id, summary: prompt.slice(0, 120), firstPrompt: prompt.slice(0, 400), lastModified: lastMessageTime(text) ?? modified,
    cwd: folder, engine: "chatgpt", claude, cameFirst: claude ? !notes[0].claude : undefined,
  };
}

/** Every ChatGPT chat, newest first, in the form of Claude's session list. */
export async function listChats(home: string): Promise<Listed[]> {
  const folder = chatsFolder(home);
  await chatsWritten();
  const names = (await readdir(folder).catch(() => [] as string[])).filter((n) => n.endsWith(".jsonl") && idPattern.test(n.slice(0, -6)));
  const chats: Listed[] = [];
  for (const name of names) {
    const path = join(folder, name);
    const info = await stat(path).catch(() => undefined);
    if (!info) continue;
    let hit = cache.get(path);
    if (!hit || hit.mtimeMs !== info.mtimeMs || hit.size !== info.size) {
      const text = await readFile(path, "utf8").catch(() => "");
      hit = { mtimeMs: info.mtimeMs, size: info.size, chat: listed(name.slice(0, -6), text, folder, info.mtimeMs) };
      cache.set(path, hit);
    }
    if (hit.chat) chats.push(hit.chat);
  }
  return chats.sort((a, b) => b.lastModified - a.lastModified);
}

// MARK: One chat, two parts

type Session = { sessionId: string; summary: string; firstPrompt?: string; lastModified: number };
/** A row in the app's list. `chatgptId`: the chat also has a part with ChatGPT; `engine`: who answered last. */
export type Row = { sessionId: string; summary: string; lastModified: number; engine?: "chatgpt"; chatgptId?: string };

/** Claude's sessions and ChatGPT's chats in one list, newest first. Two parts of one chat are one row, under Claude's id. */
export function inOneList(sessions: Session[], chats: Listed[]): Row[] {
  const parts = new Map<string, Listed>();
  // Newest first: if two claim the same session, the one used last has it.
  for (const c of chats) if (c.claude && !parts.has(c.claude)) parts.set(c.claude, c);
  const joined = new Set<Listed>();
  const rows: Row[] = sessions.map((s) => {
    const chat = parts.get(s.sessionId);
    if (!chat) return s;
    joined.add(chat);
    return {
      ...s, ...(chat.cameFirst ? { summary: chat.summary, firstPrompt: chat.firstPrompt } : {}),
      lastModified: Math.max(s.lastModified, chat.lastModified), engine: chat.lastModified > s.lastModified ? "chatgpt" : undefined, chatgptId: chat.sessionId,
    };
  });
  for (const c of chats) {
    if (joined.has(c)) continue;
    const { claude: _claude, cameFirst: _cameFirst, ...alone } = c;
    rows.push(alone);
  }
  return rows.sort((a, b) => b.lastModified - a.lastModified);
}

/** Both parts' messages in the order they were said. Each part is already in order and stays so. */
export function inOrder<A extends object, B extends object>(claude: A[], chatgpt: B[]): (A | B)[] {
  /** When each was said; one without a time goes with the one before it. */
  const times = (messages: object[]) => {
    let latest = 0;
    return messages.map((m) => (latest = Math.max(latest, Date.parse(String((m as { timestamp?: unknown }).timestamp)) || 0)));
  };
  const [a, b] = [times(claude), times(chatgpt)];
  const all: (A | B)[] = [];
  let i = 0, j = 0;
  while (i < claude.length || j < chatgpt.length) {
    if (j >= chatgpt.length || (i < claude.length && a[i] <= b[j])) all.push(claude[i++]);
    else all.push(chatgpt[j++]);
  }
  return all;
}
