// What you attach to a message. The app names files at the end of the text, as Claude Code's own mentions
// (Attached: @"/path/to/file" picture "/path/to/picture.png"); pictures go along as pictures.

import { realpathSync } from "node:fs";
import { relative, sep, isAbsolute } from "node:path";

const LINE = /(?:^|\n)Attached:((?: (?:@"[^"\n]+"|picture(?: "[^"\n]+")?))+)\s*$/;

/** What a sent message says was attached to it. */
export function attachedIn(text: string): { files: string[]; pictures: number } {
  const items = [...(LINE.exec(text)?.[1] ?? "").matchAll(/@"([^"\n]+)"|picture(?: "[^"\n]+")?/g)];
  return { files: items.flatMap((m) => m[1] ?? []), pictures: items.filter((m) => !m[1]).length };
}

/** Tools that only read, and the argument that says where. */
const READS: Record<string, string> = { Read: "file_path", Glob: "path", Grep: "path" };

function real(path: string): string | undefined {
  try { return realpathSync(path); } catch { return undefined; }
}

/** Whether this only reads something you attached, or something in a folder you attached. */
export function readsAttached(toolName: string, input: unknown, attached: readonly string[]): boolean {
  const key = READS[toolName], path = key && (input as Record<string, unknown> | undefined)?.[key];
  if (!attached.length || typeof path !== "string" || !isAbsolute(path)) return false;
  const target = real(path);   // where it really is: a link in the folder can lead elsewhere
  if (!target) return false;
  return attached.some((a) => {
    const root = real(a);
    if (!root) return false;
    const way = relative(root, target);
    return way === "" || (way !== ".." && !way.startsWith(".." + sep) && !isAbsolute(way));
  });
}
