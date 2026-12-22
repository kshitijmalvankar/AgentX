// What you can start with "/" in the chat box: your skills, a project's own
// commands, and those of Claude Code that make sense in AgentX.

import { readdir, readFile } from "node:fs/promises";
import { basename, join } from "node:path";
import type { SlashCommand } from "@anthropic-ai/claude-agent-sdk";

export type ChatCommand = {
  name: string;
  description: string;
  argumentHint: string;
  /** Claude Code's own, not a skill of yours. */
  builtin: boolean;
};

/**
 * Left out of the list (typing one still works): AgentX has its own control for
 * it, it's only for Claude Code's terminal or its servers, or it was renamed.
 */
const LEFT_OUT = new Set([
  "clear", "model", "effort", "fast", "rename", "config", "color", "focus", "output-style", "advisor",
  "agents", "auto-mode-setup", "autocompact", "extra-usage", "heapdump", "import", "list-agents", "mcp",
  "reload-plugins", "reload-skills", "run-skill-generator", "skill-doctor", "team-onboarding", "ultrareview",
  "update-config", "usage-credits", "workflow-launch-exec",
]);

export function chatCommands(commands: readonly SlashCommand[]): ChatCommand[] {
  return commands
    .filter((c) => !(c.builtin && LEFT_OUT.has(c.name)) && !c.name.startsWith("__"))
    .map((c) => ({
      name: c.name,
      // Claude Code writes a shorter text for its own menu when the full one is meant for Claude.
      description: withoutPlugin(c.name, oneLine((c as { menuDescription?: string }).menuDescription || c.description || "")),
      argumentHint: c.argumentHint ?? "",
      builtin: c.builtin === true,
    }));
}

/** The skills and commands a project brings, read from its files: Claude Code isn't running there yet. */
export async function projectCommands(cwd: string): Promise<ChatCommand[]> {
  const root = join(cwd, ".claude");
  const skills = (await names(join(root, "skills"))).map((dir) => ({ name: dir, file: join(root, "skills", dir, "SKILL.md") }));
  const commands = (await names(join(root, "commands"))).filter((f) => f.endsWith(".md"))
    .map((f) => ({ name: basename(f, ".md"), file: join(root, "commands", f) }));
  const found = await Promise.all([...skills, ...commands].map(async ({ name, file }) => {
    const text = await readFile(file, "utf8").catch(() => undefined);
    if (text === undefined) return undefined;
    const head = /^---\r?\n([\s\S]*?)\r?\n---/.exec(text)?.[1] ?? "";
    if (field(head, "user-invocable") === "false") return undefined;
    return { name, description: oneLine(field(head, "description") ?? ""), argumentHint: field(head, "argument-hint") ?? "", builtin: false };
  }));
  return found.filter((c) => c !== undefined);
}

/** `first` wins when both have a name. */
export function merged(first: ChatCommand[], second: ChatCommand[]): ChatCommand[] {
  const taken = new Set(first.map((c) => c.name));
  return [...first, ...second.filter((c) => !taken.has(c.name))];
}

/** A plugin's skill says "(plugin) What it does"; the plugin is in its name already. */
function withoutPlugin(name: string, description: string): string {
  const start = `(${name.split(":")[0]}) `;
  return name.includes(":") && description.startsWith(start) ? description.slice(start.length) : description;
}

async function names(dir: string): Promise<string[]> {
  return (await readdir(dir).catch(() => [])).filter((n) => !n.startsWith(".")).sort();
}

/** One line of a file's front matter, or the indented lines under "key: >". */
function field(head: string, key: string): string | undefined {
  const m = new RegExp(`^${key}:[ \\t]*(.*)((?:\\r?\\n[ \\t]+.*)*)`, "m").exec(head);
  if (!m) return undefined;
  const first = m[1]!.trim();
  const text = /^[>|][+-]?$/.test(first) || !first ? m[2]! : first + m[2]!;
  return oneLine(text).replace(/^(["'])(.*)\1$/, "$2");
}

function oneLine(text: string): string {
  return text.replace(/\s+/g, " ").trim();
}
