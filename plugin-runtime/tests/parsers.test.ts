import { describe, expect, test } from "bun:test";
import { parseClaudeStreamLine } from "../src/parsers/claude-parser";
import { parseCodexStreamLine } from "../src/parsers/codex-parser";

describe("Claude Code stream-json parser", () => {
  test("parses init, stream deltas, assistant tool_use, user tool_result, and final result", () => {
    const init = parseClaudeStreamLine(
      JSON.stringify({ type: "system", subtype: "init", session_id: "c-sess-1", model: "claude-sonnet-4" })
    );
    expect(init.sessionId).toBe("c-sess-1");
    expect(init.events).toEqual([
      {
        type: "stage.status",
        status: "running",
        message: "Claude Code session initialized (claude-sonnet-4)",
      },
    ]);

    const delta = parseClaudeStreamLine(
      JSON.stringify({
        type: "stream_event",
        event: { type: "content_block_delta", delta: { type: "text_delta", text: "Hello " } },
      })
    );
    expect(delta.events).toEqual([{ type: "text.delta", delta: "Hello " }]);

    const assistant = parseClaudeStreamLine(
      JSON.stringify({
        type: "assistant",
        session_id: "c-sess-1",
        message: {
          content: [
            { type: "thinking", thinking: "Inspecting files" },
            { type: "tool_use", id: "tu_1", name: "Edit", input: { file_path: "src/app.ts" } },
          ],
          usage: { input_tokens: 100, cache_read_input_tokens: 20, output_tokens: 50 },
        },
      })
    );
    expect(assistant.events).toEqual([
      { type: "thinking.delta", delta: "Inspecting files" },
      {
        type: "tool.call",
        call_id: "tu_1",
        name: "Edit",
        summary: "Edit: src/app.ts",
        input: { file_path: "src/app.ts" },
      },
      { type: "usage.updated", input_tokens: 120, output_tokens: 50 },
    ]);

    const toolResult = parseClaudeStreamLine(
      JSON.stringify({
        type: "user",
        message: {
          content: [{ type: "tool_result", tool_use_id: "tu_1", is_error: false, content: "Updated 3 lines" }],
        },
      })
    );
    expect(toolResult.events).toEqual([
      { type: "tool.result", call_id: "tu_1", ok: true, summary: "Updated 3 lines" },
    ]);

    const done = parseClaudeStreamLine(
      JSON.stringify({
        type: "result",
        subtype: "success",
        is_error: false,
        result: "All tests pass",
        total_cost_usd: 0.042,
        usage: { input_tokens: 500, output_tokens: 200 },
      })
    );
    expect(done.completed).toEqual({ exit_status: "passed", summary: "All tests pass" });
    expect(done.events).toEqual([
      { type: "usage.updated", input_tokens: 500, output_tokens: 200, cost_usd: 0.042 },
    ]);
  });
});

describe("Codex exec --json parser", () => {
  test("parses thread.started, command_execution with proof, agent_message, and turn.completed", () => {
    const started = parseCodexStreamLine(
      JSON.stringify({ type: "thread.started", thread_id: "th-42" })
    );
    expect(started.threadId).toBe("th-42");
    expect(started.events[0]?.type).toBe("stage.status");

    const cmdStart = parseCodexStreamLine(
      JSON.stringify({
        type: "item.started",
        item: { id: "item-1", type: "command_execution", command: "swift test" },
      })
    );
    expect(cmdStart.events).toEqual([
      {
        type: "tool.call",
        call_id: "item-1",
        name: "command_execution",
        summary: "Run: swift test",
        input: { command: "swift test" },
      },
    ]);

    const cmdDone = parseCodexStreamLine(
      JSON.stringify({
        type: "item.completed",
        item: {
          id: "item-1",
          type: "command_execution",
          command: "swift test",
          exit_code: 0,
          duration_ms: 1850,
          aggregated_output: "Test run with 25 tests passed",
          status: "completed",
        },
      })
    );
    expect(cmdDone.events).toEqual([
      {
        type: "tool.result",
        call_id: "item-1",
        ok: true,
        summary: "Test run with 25 tests passed",
      },
      {
        type: "proof.recorded",
        kind: "command",
        command: "swift test",
        exit_code: 0,
        duration_ms: 1850,
        excerpt: "Test run with 25 tests passed",
      },
    ]);

    const msg = parseCodexStreamLine(
      JSON.stringify({
        type: "item.completed",
        item: { id: "item-2", type: "agent_message", text: "Done implementing M2." },
      })
    );
    expect(msg.events).toEqual([{ type: "text.delta", delta: "Done implementing M2." }]);

    const completed = parseCodexStreamLine(
      JSON.stringify({
        type: "turn.completed",
        usage: { input_tokens: 1000, cached_input_tokens: 200, output_tokens: 300 },
      })
    );
    expect(completed.events).toEqual([
      { type: "usage.updated", input_tokens: 1200, output_tokens: 300 },
    ]);
    expect(completed.completed).toEqual({
      exit_status: "passed",
      summary: "Codex turn completed",
    });
  });
});
