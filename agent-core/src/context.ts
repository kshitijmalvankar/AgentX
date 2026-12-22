// How full a chat is: Claude Code's own count, in the few groups AgentX shows.

import type { SDKControlGetContextUsageResponse } from "@anthropic-ai/claude-agent-sdk";

type Category = Pick<SDKControlGetContextUsageResponse["categories"][number], "id" | "kind" | "tokens">;
type Counted = Pick<SDKControlGetContextUsageResponse, "model" | "totalTokens" | "rawMaxTokens" | "autoCompactThreshold" | "isAutoCompactEnabled"> & { categories: Category[] };

export type ContextReport = {
  model: string;
  used: number;
  /** What the model can hold. */
  max: number;
  /** Claude Code sums the chat up by itself at this size. */
  compactsAt?: number;
  parts: { id: string; tokens: number }[];
};

const GROUPS: Record<string, string> = { messages: "messages", skills: "skills", memory_files: "memory", system_prompt: "tools", system_tools: "tools", mcp_tools: "tools", mcp_instructions: "tools", custom_agents: "tools" };

export function contextReport(c: Counted): ContextReport {
  const sums = new Map<string, number>(["messages", "tools", "skills", "memory"].map((id) => [id, 0]));
  for (const { id, kind, tokens } of c.categories) {
    if (kind !== "used") continue;   // free space, the reserve, and tools that aren't loaded
    const group = GROUPS[id ?? ""] ?? "other";
    sums.set(group, (sums.get(group) ?? 0) + tokens);
  }
  return {
    model: c.model,
    used: c.totalTokens,
    max: c.rawMaxTokens,
    compactsAt: c.isAutoCompactEnabled ? c.autoCompactThreshold : undefined,
    parts: [...sums].filter(([, tokens]) => tokens > 0).map(([id, tokens]) => ({ id, tokens })),
  };
}
