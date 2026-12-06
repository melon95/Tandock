import type { StandardEvent } from "../protocol";

export interface ClaudeParseResult {
  events: StandardEvent[];
  sessionId?: string;
  completed?: {
    exit_status: "passed" | "failed";
    summary: string;
  };
}

function summarizeToolInput(name: string, input: Record<string, unknown> | undefined): string {
  if (!input) return name;
  if (typeof input.command === "string") return `${name}: ${input.command.slice(0, 120)}`;
  if (typeof input.file_path === "string") return `${name}: ${input.file_path}`;
  if (typeof input.path === "string") return `${name}: ${input.path}`;
  if (typeof input.pattern === "string") return `${name}: ${input.pattern}`;
  return name;
}

/**
 * Pure parser for a single NDJSON line emitted by:
 * `claude -p --output-format stream-json --verbose`
 */
export function parseClaudeStreamLine(line: string): ClaudeParseResult {
  const trimmed = line.trim();
  if (!trimmed) return { events: [] };

  let obj: Record<string, unknown>;
  try {
    obj = JSON.parse(trimmed);
  } catch {
    return { events: [] };
  }

  const events: StandardEvent[] = [];
  const sessionId = typeof obj.session_id === "string" ? obj.session_id : undefined;
  const type = String(obj.type ?? "");

  if (type === "system") {
    const subtype = String(obj.subtype ?? "");
    if (subtype === "init") {
      events.push({
        type: "stage.status",
        status: "running",
        message: `Claude Code session initialized (${String(obj.model ?? "default")})`,
      });
    }
    return { events, sessionId };
  }

  if (type === "stream_event") {
    const ev = (obj.event as Record<string, unknown>) ?? {};
    const delta = (ev.delta as Record<string, unknown>) ?? {};
    if (ev.type === "content_block_delta") {
      if (delta.type === "text_delta" && typeof delta.text === "string" && delta.text.length > 0) {
        events.push({ type: "text.delta", delta: delta.text });
      } else if (
        delta.type === "thinking_delta" &&
        typeof delta.thinking === "string" &&
        delta.thinking.length > 0
      ) {
        events.push({ type: "thinking.delta", delta: delta.thinking });
      }
    }
    return { events, sessionId };
  }

  if (type === "assistant") {
    const message = (obj.message as Record<string, unknown>) ?? {};
    const content = Array.isArray(message.content) ? message.content : [];
    for (const block of content) {
      if (typeof block !== "object" || block === null) continue;
      const rec = block as Record<string, unknown>;
      if (rec.type === "text" && typeof rec.text === "string" && rec.text.length > 0) {
        events.push({ type: "text.delta", delta: rec.text });
      } else if (
        rec.type === "thinking" &&
        typeof rec.thinking === "string" &&
        rec.thinking.length > 0
      ) {
        events.push({ type: "thinking.delta", delta: rec.thinking });
      } else if (rec.type === "tool_use") {
        const callId = String(rec.id ?? crypto.randomUUID());
        const name = String(rec.name ?? "tool");
        const input =
          typeof rec.input === "object" && rec.input !== null
            ? (rec.input as Record<string, unknown>)
            : undefined;
        events.push({
          type: "tool.call",
          call_id: callId,
          name,
          summary: summarizeToolInput(name, input),
          input,
        });
      }
    }

    const usage = message.usage as Record<string, unknown> | undefined;
    if (usage) {
      const inputTokens =
        Number(usage.input_tokens ?? 0) +
        Number(usage.cache_read_input_tokens ?? 0) +
        Number(usage.cache_creation_input_tokens ?? 0);
      const outputTokens = Number(usage.output_tokens ?? 0);
      if (inputTokens > 0 || outputTokens > 0) {
        events.push({
          type: "usage.updated",
          input_tokens: inputTokens,
          output_tokens: outputTokens,
        });
      }
    }
    return { events, sessionId };
  }

  if (type === "user") {
    const message = (obj.message as Record<string, unknown>) ?? {};
    const content = Array.isArray(message.content) ? message.content : [];
    for (const block of content) {
      if (typeof block !== "object" || block === null) continue;
      const rec = block as Record<string, unknown>;
      if (rec.type === "tool_result") {
        const callId = String(rec.tool_use_id ?? "");
        const isError = rec.is_error === true;
        const rawText =
          typeof rec.content === "string"
            ? rec.content
            : Array.isArray(rec.content)
              ? rec.content
                  .map((c) =>
                    typeof c === "object" && c !== null && typeof (c as Record<string, unknown>).text === "string"
                      ? String((c as Record<string, unknown>).text)
                      : ""
                  )
                  .join("\n")
              : "";
        events.push({
          type: "tool.result",
          call_id: callId,
          ok: !isError,
          summary: rawText.trim().slice(0, 300) || (isError ? "tool failed" : "ok"),
        });
      }
    }
    return { events, sessionId };
  }

  if (type === "result") {
    const isError = obj.is_error === true || obj.subtype === "error_during_execution";
    const usage = obj.usage as Record<string, unknown> | undefined;
    if (usage || typeof obj.total_cost_usd === "number") {
      events.push({
        type: "usage.updated",
        input_tokens: Number(usage?.input_tokens ?? 0),
        output_tokens: Number(usage?.output_tokens ?? 0),
        cost_usd: typeof obj.total_cost_usd === "number" ? obj.total_cost_usd : undefined,
      });
    }
    const summary =
      typeof obj.result === "string" && obj.result.trim().length > 0
        ? obj.result.trim().slice(0, 500)
        : isError
          ? "Claude Code execution failed"
          : "Claude Code turn completed";
    return {
      events,
      sessionId,
      completed: {
        exit_status: isError ? "failed" : "passed",
        summary,
      },
    };
  }

  return { events, sessionId };
}
