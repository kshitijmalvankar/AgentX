// Which model a chat gets when you haven't chosen one.
//
// An app on the Agent SDK that asks for no model, or for "default", can get an
// older one than Claude Code's own list calls the default (seen with 2.1.355:
// the list said Opus 5.6, the session ran Opus 5.5). Asking for that model by
// its name gets it, so AgentX does. A model in your own settings still wins.

import { readFile } from "node:fs/promises";
import { homedir } from "node:os";
import { join } from "node:path";
import type { ModelInfo } from "@anthropic-ai/claude-agent-sdk";

/** The default in Claude Code's list, by the name that gets it ("opus"). */
export function defaultByName(models: readonly Pick<ModelInfo, "value" | "resolvedModel">[]): string | undefined {
  const wanted = models.find((m) => m.value === "default")?.resolvedModel;
  return wanted ? models.find((m) => m.value !== "default" && m.resolvedModel === wanted)?.value : undefined;
}

/** Whether your settings (or this project's) already name a model: then Claude Code picks that one. */
export async function settingsNameAModel(cwd: string, env = process.env): Promise<boolean> {
  if (env.ANTHROPIC_MODEL) return true;
  const yours = env.CLAUDE_CONFIG_DIR ?? join(homedir(), ".claude");
  const files = [join(yours, "settings.json"), join(cwd, ".claude", "settings.json"), join(cwd, ".claude", "settings.local.json")];
  const named = await Promise.all(files.map(async (file) => {
    try {
      const model: unknown = JSON.parse(await readFile(file, "utf8")).model;
      return typeof model === "string" && model !== "" && model !== "default";
    } catch {
      return false;   // no such file, or not readable: Claude Code says so itself
    }
  }));
  return named.includes(true);
}
