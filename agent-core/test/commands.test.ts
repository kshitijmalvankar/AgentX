import assert from "node:assert/strict";
import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { chatCommands, merged, projectCommands } from "../src/commands.ts";

test("the list has your skills and useful commands, not what AgentX does itself", () => {
  const list = chatCommands([
    { name: "pdf", description: "Use this  skill\nfor PDFs.", argumentHint: "" },
    { name: "compact", description: "Free up context", argumentHint: "<instructions>", builtin: true },
    { name: "model", description: "Set the model", argumentHint: "<model>", builtin: true },
    { name: "clear", description: "Start over", argumentHint: "", builtin: true },
    { name: "__remote-workflow", description: "Internal", argumentHint: "", builtin: true },
    { name: "simplify", description: "A long text that is meant for Claude", argumentHint: "", builtin: true, menuDescription: "Clean up the change" } as any,
  ]);
  assert.deepEqual(list.map((c) => c.name), ["pdf", "compact", "simplify"]);
  assert.equal(list[0]!.description, "Use this skill for PDFs.");
  assert.equal(list[2]!.description, "Clean up the change");
  assert.deepEqual(list.map((c) => c.builtin), [false, true, true]);
});

test("your own skill stays, even when it's named like a hidden command", () => {
  assert.equal(chatCommands([{ name: "import", description: "Mine", argumentHint: "" }]).length, 1);
});

test("a plugin's name isn't repeated in what its skill does", () => {
  const list = chatCommands([
    { name: "tools:merge", description: "(tools) Merge files", argumentHint: "" },
    { name: "merge", description: "(draft) Merge files", argumentHint: "" },
  ]);
  assert.deepEqual(list.map((c) => c.description), ["Merge files", "(draft) Merge files"]);
});

test("a project's skills and commands are read from its files", async () => {
  const dir = await mkdtemp(join(tmpdir(), "agentx-commands-"));
  try {
    const write = async (path: string, text: string) => {
      await mkdir(join(dir, path, ".."), { recursive: true });
      await writeFile(join(dir, path), text);
    };
    await write(".claude/skills/release/SKILL.md", "---\nname: Release\ndescription: >\n  Build it,\n  then ship it.\nargument-hint: \"[version]\"\n---\nSteps");
    await write(".claude/skills/hidden/SKILL.md", "---\ndescription: Only for Claude\nuser-invocable: false\n---\n");
    await write(".claude/skills/empty/readme.txt", "no skill here");
    await write(".claude/commands/check.md", "Look at the tests.");
    await write(".claude/commands/notes.txt", "not a command");
    assert.deepEqual(await projectCommands(dir), [
      { name: "release", description: "Build it, then ship it.", argumentHint: "[version]", builtin: false },
      { name: "check", description: "", argumentHint: "", builtin: false },
    ]);
    assert.deepEqual(await projectCommands(join(dir, "nowhere")), []);
  } finally {
    await rm(dir, { recursive: true });
  }
});

test("the project's own comes first when two have the same name", () => {
  const a = { name: "run", description: "project", argumentHint: "", builtin: false }, b = { ...a, description: "general", builtin: true };
  assert.deepEqual(merged([a], [b, { ...b, name: "init" }]).map((c) => c.description), ["project", "general"]);
});
