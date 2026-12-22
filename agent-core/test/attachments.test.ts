import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { homedir, tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { attachedIn, readsAttached } from "../src/attachments.ts";
import { SessionPolicy } from "../src/policy.ts";

test("a message says what was attached to it, only on its last line", () => {
  assert.deepEqual(attachedIn('Read this\n\nAttached: @"/a/my notes.txt" @"/b" picture "/c/logo.png" picture'), { files: ["/a/my notes.txt", "/b"], pictures: 2 });
  assert.deepEqual(attachedIn('Attached: picture "/c/a picture of me.png"'), { files: [], pictures: 1 });
  assert.deepEqual(attachedIn('Attached: @"/a" and more'), { files: [], pictures: 0 });
  assert.deepEqual(attachedIn('Attached: @"/a"\nThanks'), { files: [], pictures: 0 });
});

test("Claude may read what you attached, and nothing next to it", () => {
  const dir = mkdtempSync(join(tmpdir(), "agentx-attached-"));
  try {
    mkdirSync(join(dir, "folder"));
    for (const f of ["one.pdf", "two.pdf", "folder/in.txt", "folder2.txt"]) writeFileSync(join(dir, f), "x");
    symlinkSync(join(dir, "two.pdf"), join(dir, "folder", "link.pdf"));
    const attached = [join(dir, "one.pdf"), join(dir, "folder")];
    const reads = (tool: string, path: string) => readsAttached(tool, tool === "Read" ? { file_path: join(dir, path) } : { path: join(dir, path) }, attached);
    assert.equal(reads("Read", "one.pdf"), true);
    assert.equal(reads("Read", "folder/in.txt"), true);
    assert.equal(reads("Grep", "folder"), true);
    assert.equal(reads("Read", "two.pdf"), false);
    assert.equal(reads("Read", "folder2.txt"), false);
    assert.equal(reads("Read", "folder/../two.pdf"), false);
    assert.equal(reads("Read", "folder/link.pdf"), false);
    assert.equal(reads("Edit", "one.pdf"), false);
    assert.equal(readsAttached("Read", { file_path: "one.pdf" }, attached), false);
    assert.equal(readsAttached("Read", { file_path: join(dir, "one.pdf") }, []), false);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("a chat that had a file from Downloads or a picture attached stays guarded when it's continued", () => {
  const home = homedir(), policy = () => new SessionPolicy({ home, cwd: join(home, "Projects/app"), trustedRoots: [join(home, "Projects/app")], unattended: false });
  const said = (text: string) => [{ type: "user", message: { role: "user", content: [{ type: "text", text }] } }];
  assert.match(policy().taintIn(said(`Sum this up\n\nAttached: @"${home}/Downloads/offer.pdf"`)) ?? "", /outside your projects/);
  assert.equal(policy().taintIn(said("What's this?\n\nAttached: picture")), "a picture you attached");
  assert.equal(policy().taintIn(said(`Look\n\nAttached: @"${home}/Projects/app/readme.md"`)), undefined);
});
