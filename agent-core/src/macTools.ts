// Mac tools for the assistant. The AgentX app defines them (name,
// description, parameters, risk) and runs them; this file only turns the
// definitions into an in-process MCP server ("agentx") whose handlers ask the
// app to do the work over `tool.invoke`. Claude sees them as mcp__agentx__<name>.

import { createSdkMcpServer, tool, type McpSdkServerConfigWithInstance } from "@anthropic-ai/claude-agent-sdk";
import { z } from "zod";
import { frameUntrusted, type PreDecision } from "./policy.ts";
import { handle, request } from "./rpc.ts";

export type ToolRisk = "read" | "create" | "ask";

export type ParamDef = {
  name: string;
  type: "string" | "integer" | "number" | "boolean" | "string[]";
  description: string;
  required: boolean;
  enum?: string[];
};

export type ToolDef = {
  name: string;
  description: string;
  risk: ToolRisk;
  parameters: ParamDef[];
  /** Results are untrusted content (e.g. "your email"): framed as data and they taint the session. */
  untrusted?: string;
  /** Only for sessions someone is watching (screen, selection, other apps' UI). */
  attendedOnly?: boolean;
  /** For coding sessions (the preview). The others are for Mac chats. */
  forCoding?: boolean;
  /** The app looks at each call just before it runs, and can ask the user or refuse (`tool.check`). */
  checked?: boolean;
};

/** Which session the tools are for. */
export type ToolAudience = { unattended?: boolean; coding?: boolean };

type ToolResult = {
  content: ({ type: "text"; text: string } | { type: "image"; data: string; mimeType: string })[];
  isError: boolean;
};

/** How long a Mac tool may take before Claude is told it failed (never hang a conversation). */
export const TOOL_ANSWER_TIMEOUT_MS = 5 * 60 * 1000;

let definitions: ToolDef[] = [];

export function setToolDefinitions(defs: ToolDef[]): void {
  definitions = defs;
}

export function toolDefinitions(): ToolDef[] {
  return definitions;
}

/** zod shape for a tool's parameters. */
export function zodShape(params: ParamDef[]): Record<string, z.ZodType> {
  const shape: Record<string, z.ZodType> = {};
  for (const p of params) {
    let t: z.ZodType;
    switch (p.type) {
      case "integer": t = z.number().int(); break;
      case "number": t = z.number(); break;
      case "boolean": t = z.boolean(); break;
      case "string[]": t = z.array(z.string()); break;
      default: t = p.enum && p.enum.length > 0 ? z.enum(p.enum as [string, ...string[]]) : z.string();
    }
    t = t.describe(p.description);
    shape[p.name] = p.required ? t : t.optional();
  }
  return shape;
}

/** Ask the app to run a tool and turn its answer into an MCP result. */
export async function invokeInApp(name: string, args: Record<string, unknown>, sessionHandle?: string): Promise<ToolResult> {
  try {
    // The longest Mac tool allows 2 minutes; macOS permission prompts can add a little more.
    const result = await request<{ text: string; isError?: boolean; image?: { data: string; mimeType: string } }>(
      "tool.invoke", { handle: sessionHandle, name, args }, undefined, TOOL_ANSWER_TIMEOUT_MS);
    const source = definitions.find((d) => d.name === name)?.untrusted;
    const text = source && !result.isError ? frameUntrusted(source, result.text) : result.text;
    const content: ToolResult["content"] = [];
    // A picture from the app (screen_look) goes first, then the words about it.
    if (result.image && typeof result.image.data === "string" && /^image\/(png|jpeg)$/.test(result.image.mimeType)) {
      content.push({ type: "image", data: result.image.data, mimeType: result.image.mimeType });
    }
    content.push({ type: "text", text });
    return { content, isError: result.isError ?? false };
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    return { content: [{ type: "text", text: `AgentX couldn't run ${name}: ${message}` }], isError: true };
  }
}

/** The tools a session gets: unattended runs don't get the attended-only ones. */
export function toolsFor(opts: ToolAudience = {}): ToolDef[] {
  return definitions.filter((d) => (d.forCoding ?? false) === (opts.coding ?? false) && !(opts.unattended && d.attendedOnly));
}

/** Tools an in-process MCP server can hold (built with the SDK's `tool()`). */
export type ServerTools = NonNullable<Parameters<typeof createSdkMcpServer>[0]["tools"]>;

/** A fresh MCP server for one assistant session. `extra`: AgentX's own tools defined in agent-core (task_finished). */
export function macToolsServer(sessionHandle: string, opts: ToolAudience & { extra?: ServerTools } = {}): McpSdkServerConfigWithInstance {
  return agentxServer([
    ...toolsFor(opts).map((d) =>
      tool(d.name, d.description, zodShape(d.parameters) as any, (args: Record<string, unknown>) => invokeInApp(d.name, args, sessionHandle),
        // Up front instead of behind ToolSearch: saves a round trip on every request, which matters in the
        // launcher. Using other apps is rare, so Claude sees those by name and looks them up when it needs them.
        { alwaysLoad: !d.checked }),
    ),
    ...(opts.extra ?? []),
  ], opts.coding ? PREVIEW_INSTRUCTIONS : undefined);
}

/** Without this, Claude opens the user's browser, or only says where the page is. */
const PREVIEW_INSTRUCTIONS = "The user is working in AgentX, which shows web pages next to this chat. When you've built or changed something that shows in a browser, open it with preview_open instead of their browser, and check it with preview_look or preview_read before you say it works. Keep a dev server running in the background.";

/** The "agentx" MCP server with just these tools. */
function agentxServer(tools: ServerTools, instructions?: string): McpSdkServerConfigWithInstance {
  return createSdkMcpServer({
    name: "agentx",
    version: "0.1.0",
    instructions,
    tools,
  });
}

/** Tools Claude may use without asking: read and create tiers. "ask" tools go through canUseTool. */
export function autoAllowedTools(opts: ToolAudience = {}): string[] {
  return toolsFor(opts).filter((d) => d.risk !== "ask").map((d) => `mcp__agentx__${d.name}`);
}

/** mcp__agentx__ name → what its results are, for tools that return untrusted content. */
export function untrustedToolSources(): Record<string, string> {
  return Object.fromEntries(definitions.filter((d) => d.untrusted).map((d) => [`mcp__agentx__${d.name}`, d.untrusted!]));
}

/** mcp__agentx__ names of the tools whose every call the app checks. */
export function checkedTools(): Set<string> {
  return new Set(definitions.filter((d) => d.checked).map((d) => `mcp__agentx__${d.name}`));
}

/**
 * What the app says about a call that's about to run: only it can see what a click would do. It can ask or
 * refuse, never allow something the policy already asks about. No answer means no.
 */
export async function checkInApp(before: PreDecision, toolName: string, args: unknown, handle: string, ask: typeof request = request): Promise<PreDecision> {
  if (before.decision === "deny" || !checkedTools().has(toolName)) return before;
  try {
    const answer = await ask<{ decision?: string; reason?: string }>(
      "tool.check", { handle, name: toolName.slice("mcp__agentx__".length), args }, undefined, 20_000);
    if (answer?.decision === "allow") return before;
    if (answer?.decision === "ask") return { decision: "ask", reason: answer.reason ?? "AgentX asks before this step." };
    return { decision: "deny", reason: answer?.reason ?? "AgentX doesn't allow this step." };
  } catch {
    return { decision: "deny", reason: "AgentX couldn't check what this step would do, so it didn't happen." };
  }
}

/** mcp__agentx__ names of the tools that always ask. */
export function askTierTools(): Set<string> {
  return new Set(definitions.filter((d) => d.risk === "ask").map((d) => `mcp__agentx__${d.name}`));
}

export function registerMacToolHandlers(): void {
  handle("tools.register", (p: { tools: ToolDef[] }) => {
    setToolDefinitions(p.tools ?? []);
    return { count: definitions.length };
  });

  // Diagnostics: run a tool through the same path Claude's calls take.
  handle("tools.call", (p: { name: string; args?: Record<string, unknown> }) => {
    if (!definitions.some((d) => d.name === p.name)) throw new Error(`No tool named ${p.name}.`);
    return invokeInApp(p.name, p.args ?? {});
  });
}
