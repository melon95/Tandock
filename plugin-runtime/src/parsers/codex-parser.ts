import type { StandardEvent } from "../protocol";

export interface CodexParseResult {
  events: StandardEvent[];
  threadId?: string;
  completed?: {
    exit_status: "passed" | "failed";
    summary: string;
  };
}

/**
 * Pure parser for a single NDJSON line emitted by:
 * `codex exec --json` / `codex exec resume --json`
 */
export function parseCodexStreamLine(line: string): CodexParseResult {
  const trimmed = line.trim();
  if (!trimmed) return { events: [] };

  let obj: Record<string, unknown>;
  try {
    obj = JSON.parse(trimmed);
  } catch {
    return { events: [] };
  }

  const events: StandardEvent[] = [];
  const type = String(obj.type ?? "");
  const threadId = typeof obj.thread_id === "string" ? obj.thread_id : undefined;

  if (type === "thread.started") {
    events.push({
      type: "stage.status",
      status: "running",
      message: `Codex thread started (${threadId ?? "new"})`,
    });
    return { events, threadId };
  }

  if (type === "turn.started") {
    return { events, threadId };
  }

  if (type === "item.started") {
    const item = (obj.item as Record<string, unknown>) ?? {};
    const itemType = String(item.type ?? "");
    const itemId = String(item.id ?? crypto.randomUUID());

    if (itemType === "command_execution") {
      const command = String(item.command ?? "");
      events.push({
        type: "tool.call",
        call_id: itemId,
        name: "command_execution",
        summary: command ? `Run: ${command.slice(0, 120)}` : "command_execution",
        input: { command },
      });
    } else if (itemType === "file_change") {
      const changes = Array.isArray(item.changes) ? item.changes : [];
      const firstPath =
        changes.length > 0 && typeof (changes[0] as Record<string, unknown>).path === "string"
          ? String((changes[0] as Record<string, unknown>).path)
          : "files";
      events.push({
        type: "tool.call",
        call_id: itemId,
        name: "file_change",
        summary: `Edit ${firstPath}`,
        input: { changes },
      });
    } else if (itemType === "mcp_tool_call") {
      const tool = String(item.tool ?? item.name ?? "mcp_tool");
      events.push({
        type: "tool.call",
        call_id: itemId,
        name: tool,
        summary: `MCP: ${tool}`,
        input:
          typeof item.arguments === "object" && item.arguments !== null
            ? (item.arguments as Record<string, unknown>)
            : undefined,
      });
    }
    return { events, threadId };
  }

  if (type === "item.completed") {
    const item = (obj.item as Record<string, unknown>) ?? {};
    const itemType = String(item.type ?? "");
    const itemId = String(item.id ?? crypto.randomUUID());

    if (itemType === "agent_message" && typeof item.text === "string" && item.text.length > 0) {
      events.push({ type: "text.delta", delta: item.text });
    } else if (itemType === "reasoning" && typeof item.text === "string" && item.text.length > 0) {
      events.push({ type: "thinking.delta", delta: item.text });
    } else if (itemType === "command_execution") {
      const exitCode = typeof item.exit_code === "number" ? item.exit_code : 0;
      const ok = item.status !== "failed" && exitCode === 0;
      const output = typeof item.aggregated_output === "string" ? item.aggregated_output.trim() : "";
      events.push({
        type: "tool.result",
        call_id: itemId,
        ok,
        summary: output.slice(0, 300) || `exit_code=${exitCode}`,
      });
      if (typeof item.command === "string") {
        events.push({
          type: "proof.recorded",
          kind: "command",
          command: item.command,
          exit_code: exitCode,
          duration_ms: typeof item.duration_ms === "number" ? item.duration_ms : 0,
          excerpt: output.slice(0, 300),
        });
      }
    } else if (itemType === "file_change") {
      const ok = item.status !== "failed";
      const changes = Array.isArray(item.changes) ? item.changes : [];
      const summary = changes
        .map((c) => {
          const rec = c as Record<string, unknown>;
          return `${String(rec.kind ?? "update")} ${String(rec.path ?? "")}`.trim();
        })
        .join(", ");
      events.push({
        type: "tool.result",
        call_id: itemId,
        ok,
        summary: summary || "file_change completed",
      });
    } else if (itemType === "mcp_tool_call") {
      const ok = item.status !== "failed" && !item.error;
      events.push({
        type: "tool.result",
        call_id: itemId,
        ok,
        summary: ok ? "ok" : String(item.error ?? "mcp tool failed"),
      });
    }
    return { events, threadId };
  }

  if (type === "turn.completed") {
    const usage = obj.usage as Record<string, unknown> | undefined;
    if (usage) {
      events.push({
        type: "usage.updated",
        input_tokens: Number(usage.input_tokens ?? 0) + Number(usage.cached_input_tokens ?? 0),
        output_tokens: Number(usage.output_tokens ?? 0),
      });
    }
    return {
      events,
      threadId,
      completed: {
        exit_status: "passed",
        summary: "Codex turn completed",
      },
    };
  }

  if (type === "turn.failed" || type === "error") {
    const errObj = obj.error as Record<string, unknown> | string | undefined;
    const message =
      typeof errObj === "string"
        ? errObj
        : typeof errObj?.message === "string"
          ? errObj.message
          : typeof obj.message === "string"
            ? obj.message
            : "Codex turn failed";
    return {
      events,
      threadId,
      completed: {
        exit_status: "failed",
        summary: message,
      },
    };
  }

  return { events, threadId };
}
