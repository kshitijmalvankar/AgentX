import { test } from "node:test";
import assert from "node:assert/strict";
import { LineReader, encodeLine } from "../src/rpc.ts";

test("a message with line separators inside stays one line", () => {
  // Emails can contain U+2028/U+2029; JSON allows them raw, Node's readline split on them.
  const line = encodeLine({ id: 1, result: { text: "Dear Kshitij, see below Enda" } });
  assert.equal(line.split("\n").length, 2, "one line plus the final newline");
  assert.ok(!line.includes(" ") && !line.includes(" "));
  assert.equal(JSON.parse(line).result.text, "Dear Kshitij, see below Enda", "escaped, not changed");
});

test("lines end at newlines only, and partial lines wait for the rest", () => {
  const raw = '{"a":"x y"}\n{"b":1}\r\n{"c":';
  const reader = new LineReader(), lines = reader.push(raw);
  assert.deepEqual(lines, ['{"a":"x\u2028y"}', '{"b":1}']);
  assert.deepEqual(JSON.parse(lines[0]), { a: "x\u2028y" });
  assert.deepEqual(reader.push(""), []);
  assert.deepEqual(reader.push("3"), []);
  assert.deepEqual(reader.push("}\n\n"), ['{"c":3}', ""]);
  assert.deepEqual(reader.push("next\n"), ["next"]);
});

test("a message of many MB is read without going over it again and again", () => {
  const text = JSON.stringify({ d: "x".repeat(96_000_000) }) + "\n";
  const reader = new LineReader(), start = performance.now();
  let got: string[] = [];
  for (let i = 0; i < text.length; i += 65_536) got = got.concat(reader.push(text.slice(i, i + 65_536)));
  assert.equal(got.length, 1);
  assert.equal(got[0].length, text.length - 1);
  assert.ok(performance.now() - start < 4_000, `${performance.now() - start} ms`); // going over it again takes about 10 s
});
