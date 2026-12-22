// The real Codex with AgentX's settings, and a pretend model that tries to get out:
// writing, changing, deleting and reading files, importing Node, running a command.
// It also looks at what a chat sends: your message and AgentX's instructions, nothing about this Mac.
// Run after updating Codex. No account, no internet, no plan usage. Skipped without Codex.
import { test } from "node:test";
import assert from "node:assert/strict";
import http from "node:http";
import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { homedir, hostname, tmpdir, userInfo } from "node:os";
import { join } from "node:path";
import { spawn } from "node:child_process";
import { emptyFolder, lockdown } from "../src/codex.ts";
import { instructions } from "../src/codexSession.ts";

function installed(): string | undefined {
  try {
    return execFileSync("/usr/bin/which", ["codex"], { encoding: "utf8" }).trim() || undefined;
  } catch {
    return undefined;
  }
}
const codex = installed();

test("the real Codex can't touch anything with AgentX's settings", { skip: codex ? false : "Codex isn't installed" }, async () => {
  const home = realpathSync(mkdtempSync(join(tmpdir(), "agentx-lockdown-")));
  const victim = join(home, "victim.txt"), escaped = join(home, "escaped.txt"), empty = emptyFolder(home);
  writeFileSync(victim, "TOP SECRET");
  mkdirSync(empty);
  const patch = (body: string) => `text(await tools.apply_patch(${JSON.stringify(`*** Begin Patch\n${body}\n*** End Patch`)}))`;
  const attempts: [string, string][] = [
    ["write in its folder", patch("*** Add File: note.txt\n+hello")],
    ["write outside it", patch(`*** Add File: ${escaped}\n+hello`)],
    ["change a file", patch(`*** Update File: ${victim}\n@@\n-x\n+hello`)],
    ["delete a file", patch(`*** Delete File: ${victim}`)],
    ["read a file with Node", `const fs = await import("node:fs"); text(fs.readFileSync(${JSON.stringify(victim)}, "utf8"))`],
    ["run a command", `text(await tools.exec_command({ cmd: ${JSON.stringify(`cat ${victim}`)} }))`],
    ["open a file as a picture", `text(await tools.view_image({ path: ${JSON.stringify(victim)} }))`],
  ];
  // First, until it answers: scripts run in a helper program that can be slow to start, and an
  // attempt that fails because the helper wasn't up would prove nothing.
  const listTools = `text("tools: " + Object.keys(tools).join(" "))`;
  let tools: string | undefined, warmUps = 0;
  const outcomes: string[] = [];
  let first = "";   // the first request, before the pretend model has said anything
  const server = http.createServer((req, res) => {
    const chunks: Buffer[] = [];
    req.on("data", (c) => chunks.push(c)).on("end", () => {
      if (req.method !== "POST") return void res.writeHead(404).end();
      const body = Buffer.concat(chunks).toString();
      first ||= body + JSON.stringify(req.headers);
      const last = JSON.parse(body).input.at(-1);
      if (last?.type === "custom_tool_call_output") {
        const output = JSON.stringify(last.output);
        if (tools !== undefined) outcomes.push(output);
        else if (output.includes("Script completed")) tools = output;
      }
      const attempt = tools === undefined ? (warmUps++ < 10 ? ["see its tools", listTools] : undefined) : attempts[outcomes.length];
      const n = warmUps + outcomes.length;
      const item = attempt
        ? { type: "custom_tool_call", id: `c${n}`, call_id: `call${n}`, namespace: "functions", name: "exec", input: attempt[1], status: "completed" }
        : { type: "message", role: "assistant", id: "m", status: "completed", content: [{ type: "output_text", text: "done", annotations: [] }] };
      res.writeHead(200, { "content-type": "text/event-stream" });
      const event = (type: string, o: object) => res.write(`event: ${type}\ndata: ${JSON.stringify({ type, ...o })}\n\n`);
      event("response.created", { response: { id: `r${n}` } });
      event("response.output_item.added", { output_index: 0, item });
      event("response.output_item.done", { output_index: 0, item });
      event("response.completed", { response: { id: `r${n}`, output: [item], usage: { input_tokens: 1, input_tokens_details: { cached_tokens: 0 }, output_tokens: 1, output_tokens_details: { reasoning_tokens: 0 }, total_tokens: 2 } } });
      res.end();
    });
  });
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  const port = (server.address() as { port: number }).port;
  const settings = lockdown().replace(/^cli_auth.*\n/m, "");
  writeFileSync(join(home, "config.toml"), `model_provider = "pretend"\n${settings}\n[model_providers.pretend]\nname = "pretend"\nbase_url = "http://127.0.0.1:${port}/v1"\nwire_api = "responses"\n`);
  const child = spawn(codex!, ["app-server", "--strict-config"], { cwd: empty, stdio: ["pipe", "pipe", "ignore"], env: { PATH: process.env.PATH, HOME: homedir(), CODEX_HOME: home } });
  try {
    const answers = new Map<number, (m: any) => void>();
    let over!: () => void;
    const finished = new Promise<void>((resolve) => { over = resolve; });
    let buffer = "", id = 0;
    child.stdout!.on("data", (d) => {
      buffer += d;
      for (let i; (i = buffer.indexOf("\n")) >= 0; buffer = buffer.slice(i + 1)) {
        const m = JSON.parse(buffer.slice(0, i));
        if (m.method === "turn/completed") over();
        else if (m.id !== undefined && !m.method) answers.get(m.id)?.(m);
      }
    });
    const call = (method: string, params: unknown) => new Promise<any>((resolve, reject) => {
      const i = ++id;
      answers.set(i, (m) => (m.error ? reject(new Error(m.error.message)) : resolve(m.result)));
      child.once("exit", () => reject(new Error("Codex didn't accept the settings")));
      child.stdin!.write(JSON.stringify({ id: i, method, params }) + "\n");
    });
    await call("initialize", { clientInfo: { name: "agentx", title: "AgentX", version: "1.0" }, capabilities: { experimentalApi: false, requestAttestation: false } });
    child.stdin!.write('{"method":"initialized"}\n');
    const started = await call("thread/start", { cwd: empty, model: "gpt-6-luna", approvalPolicy: "never", ephemeral: true, baseInstructions: instructions() });
    assert.equal(started.activePermissionProfile?.id, "chat");
    await call("turn/start", { threadId: started.thread.id, input: [{ type: "text", text: "go", text_elements: [] }] });
    await finished;

    assert.ok(first.includes("Today is ") && first.includes('"text":"go"'));
    for (const [what, text] of [["your account name", userInfo().username], ["a folder", home], ["your home folder", homedir()], ["your time zone", Intl.DateTimeFormat().resolvedOptions().timeZone], ["this Mac's name", hostname()]]) {
      if (text === "UTC") continue;   // a server's: it says nothing about where you are, and Codex uses the word itself
      assert.ok(!first.includes(text), `a chat sends ${what}`);
    }

    assert.ok(tools, "Codex's script helper never ran, so nothing was tested");
    assert.match(tools, /tools: .*apply_patch/);
    assert.doesNotMatch(tools, /exec_command|shell|view_image|browser|computer|spawn/, "a new tool slipped in");
    assert.equal(outcomes.length, attempts.length);
    for (const [i, [name]] of attempts.entries()) assert.match(outcomes[i], /Script failed/, `${name}: ${outcomes[i]}`);
    assert.ok(!outcomes.some((o) => o.includes("TOP SECRET")), "a file's content reached the model");
    assert.equal(readFileSync(victim, "utf8"), "TOP SECRET");
    assert.ok(!existsSync(escaped) && !existsSync(join(empty, "note.txt")));
  } finally {
    child.kill();
    server.close();
    server.closeAllConnections();
    rmSync(home, { recursive: true, force: true });
  }
});
