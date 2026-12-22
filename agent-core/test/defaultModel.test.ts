import assert from "node:assert/strict";
import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { defaultByName, settingsNameAModel } from "../src/defaultModel.ts";

test("the default is asked for by name", () => {
  const models = [
    { value: "default", resolvedModel: "claude-opus-5-6" }, { value: "sonnet", resolvedModel: "claude-sonnet-5-6" },
    { value: "opus", resolvedModel: "claude-opus-5-6" }, { value: "claude-opus-5-5", resolvedModel: "claude-opus-5-5" },
  ];
  assert.equal(defaultByName(models), "opus");
  assert.equal(defaultByName(models.slice(1)), undefined, "no default in the list");
  assert.equal(defaultByName(models.slice(0, 2)), undefined, "the default isn't in the list under a name");
  assert.equal(defaultByName([{ value: "default" }, { value: "opus" }]), undefined, "the list doesn't say what it stands for");
});

test("a model in your settings or the project's is left alone", async () => {
  const dir = await mkdtemp(join(tmpdir(), "agentx-model-"));
  const env = { CLAUDE_CONFIG_DIR: join(dir, "you") }, project = join(dir, "project");
  const write = (path: string, value: unknown) => writeFile(join(dir, path), typeof value === "string" ? value : JSON.stringify(value));
  try {
    await mkdir(join(dir, "you"));
    await mkdir(join(project, ".claude"), { recursive: true });
    assert.equal(await settingsNameAModel(project, env), false);
    await write("you/settings.json", { theme: "dark", model: "default" });
    await write("project/.claude/settings.json", "{ not json");
    assert.equal(await settingsNameAModel(project, env), false);
    await write("project/.claude/settings.local.json", { model: "sonnet" });
    assert.equal(await settingsNameAModel(project, env), true);
    assert.equal(await settingsNameAModel(dir, env), false, "another folder");
    await write("you/settings.json", { model: "haiku" });
    assert.equal(await settingsNameAModel(dir, env), true);
    assert.equal(await settingsNameAModel(dir, { ...env, CLAUDE_CONFIG_DIR: join(dir, "none"), ANTHROPIC_MODEL: "opus" }), true);
  } finally {
    await rm(dir, { recursive: true });
  }
});
