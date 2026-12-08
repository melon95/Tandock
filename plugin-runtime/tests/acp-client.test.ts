import { describe, expect, test } from "bun:test";
import { resolve } from "node:path";
import { ACPClient, resolveACPModeId } from "../src/acp-client";
import type { ExecutionMode, StandardEvent } from "../src/protocol";

const mockACPScript = resolve(import.meta.dir, "./fixtures/mock-acp-cli.ts");

async function runMockACPTurn(options: {
  mode: ExecutionMode;
  model?: string;
  prompt?: string;
  extraCommandArgs?: string[];
  modeArgs?: Partial<Record<ExecutionMode, string[]>>;
  env?: Record<string, string>;
}) {
  const events: StandardEvent[] = [];
  let completed: { exit_status: string; summary: string } | null = null;
  let resolveDone!: () => void;
  const donePromise = new Promise<void>((r) => {
    resolveDone = r;
  });

  const client = new ACPClient({
    command: [process.execPath, "run", mockACPScript, ...(options.extraCommandArgs ?? [])],
    modeArgs: options.modeArgs,
    cwd: process.cwd(),
    env: options.env,
    context: { todo_id: "todo-mode", step_id: "step-mode", plugin_id: "mock-acp" },
    onEvent: (_ctx, ev) => {
      events.push(ev);
      if (ev.type === "approval.request") {
        void client.replyApproval(ev.approval_id, "allow_once");
      }
    },
    onTurnCompleted: (_ctx, res) => {
      completed = res;
      resolveDone();
    },
  });

  try {
    const sessionId = await client.start(
      options.mode,
      options.prompt ?? "REPORT_STATE",
      undefined,
      options.model
    );
    await donePromise;
    const stateEvent = events.find(
      (e): e is Extract<StandardEvent, { type: "text.delta" }> =>
        e.type === "text.delta" && e.delta.startsWith("STATE:")
    );
    const state = stateEvent ? (JSON.parse(stateEvent.delta.slice("STATE:".length)) as Record<string, unknown>) : null;
    return { sessionId, events, completed, state };
  } finally {
    await client.close();
  }
}

describe("Generic ACP Client", () => {
  test("resolveACPModeId maps Tandock execution modes to ACP mode IDs", () => {
    const agyModes = ["default", "accept-edits", "auto", "plan"];
    expect(resolveACPModeId("read_only", agyModes)).toBe("plan");
    expect(resolveACPModeId("workspace_write", agyModes)).toBe("accept-edits");
    expect(resolveACPModeId("full_access", agyModes)).toBe("auto");

    // Fallback when server does not advertise modes
    expect(resolveACPModeId("read_only")).toBe("plan");
    expect(resolveACPModeId("workspace_write")).toBe("accept-edits");
    expect(resolveACPModeId("full_access")).toBe("auto");

    // Server with custom mode list
    expect(resolveACPModeId("workspace_write", ["default", "read-only"])).toBe("default");
    expect(resolveACPModeId("read_only", ["default", "read-only"])).toBe("read-only");
    expect(resolveACPModeId("full_access", ["custom-only"])).toBeUndefined();
  });

  test("handshakes, streams normalized events, handles approval, and completes turn", async () => {
    const events: StandardEvent[] = [];
    let completed: { exit_status: string; summary: string } | null = null;
    let resolveDone!: () => void;
    const donePromise = new Promise<void>((r) => {
      resolveDone = r;
    });

    const client = new ACPClient({
      command: [process.execPath, "run", mockACPScript],
      cwd: process.cwd(),
      context: { todo_id: "todo-1", step_id: "step-1", plugin_id: "mock-acp" },
      onEvent: (_ctx, ev) => {
        events.push(ev);
        if (ev.type === "approval.request") {
          void client.replyApproval(ev.approval_id, "allow_once");
        }
      },
      onTurnCompleted: (_ctx, res) => {
        completed = res;
        resolveDone();
      },
    });

    try {
      const sessionId = await client.start("workspace_write", "Run NEED_APPROVAL flow");
      expect(sessionId).toBe("acp-sess-1");

      await donePromise;
      expect(completed?.exit_status).toBe("passed");
      expect(events.some((e) => e.type === "thinking.delta")).toBe(true);
      expect(events.some((e) => e.type === "tool.call" && e.call_id === "tc-1")).toBe(true);
      expect(events.some((e) => e.type === "tool.result" && e.call_id === "tc-1" && e.ok)).toBe(true);
      expect(events.some((e) => e.type === "approval.request")).toBe(true);
      expect(
        events.some(
          (e) => e.type === "text.delta" && e.delta.includes("Echo: Run NEED_APPROVAL flow")
        )
      ).toBe(true);
    } finally {
      await client.close();
    }
  });

  test("propagates read_only mode, model selection, and keeps fs capabilities disabled", async () => {
    const { completed, state } = await runMockACPTurn({
      mode: "read_only",
      model: "gemini-4-carbon-medium",
    });

    expect(completed?.exit_status).toBe("passed");
    expect(state?.currentModeId).toBe("plan");
    expect(state?.currentModelId).toBe("gemini-4-carbon-medium");
    expect(state?.clientCapabilities).toEqual({
      fs: { readTextFile: false, writeTextFile: false },
      terminal: false,
    });
  });

  test("propagates full_access mode args, sets auto mode, and auto-approves permission requests", async () => {
    const { completed, events, state } = await runMockACPTurn({
      mode: "full_access",
      prompt: "REPORT_STATE NEED_APPROVAL",
      modeArgs: {
        full_access: ["--dangerously-skip-permissions"],
      },
    });

    expect(completed?.exit_status).toBe("passed");
    expect(state?.currentModeId).toBe("auto");
    expect(state?.argv).toContain("--dangerously-skip-permissions");
    // In full_access mode, permission requests are auto-approved without emitting approval.request
    expect(events.some((e) => e.type === "approval.request")).toBe(false);
    expect(
      events.some(
        (e) =>
          e.type === "text.delta" &&
          e.delta.includes("Permission outcome:") &&
          e.delta.includes("opt-always")
      )
    ).toBe(true);
  });

  test("falls back to session/set_config_option when set_mode and set_model return -32601", async () => {
    const { completed, state } = await runMockACPTurn({
      mode: "workspace_write",
      model: "gemini-4-carbon",
      env: { MOCK_ACP_CAPABILITIES: "config_only" },
    });

    expect(completed?.exit_status).toBe("passed");
    expect(state?.currentModeId).toBe("accept-edits");
    expect(state?.currentModelId).toBe("gemini-4-carbon");
    const rpcLog = (state?.rpcLog as Array<{ method: string }>) ?? [];
    expect(rpcLog.some((r) => r.method === "session/set_mode")).toBe(true);
    expect(rpcLog.some((r) => r.method === "session/set_model")).toBe(true);
    expect(rpcLog.filter((r) => r.method === "session/set_config_option").length).toBe(2);
  });

  test("gracefully ignores -32601 on minimal generic ACP servers", async () => {
    const { completed, state } = await runMockACPTurn({
      mode: "read_only",
      model: "some-custom-model",
      env: { MOCK_ACP_CAPABILITIES: "minimal" },
    });

    expect(completed?.exit_status).toBe("passed");
    expect(state?.currentModeId).toBe("default");
  });

  test("supports session/cancel interrupt", async () => {
    let completed: { exit_status: string; summary: string } | null = null;
    let resolveDone!: () => void;
    const donePromise = new Promise<void>((r) => {
      resolveDone = r;
    });

    const client = new ACPClient({
      command: [process.execPath, "run", mockACPScript],
      cwd: process.cwd(),
      context: { todo_id: "todo-2", step_id: "step-2", plugin_id: "mock-acp" },
      onEvent: () => {},
      onTurnCompleted: (_ctx, res) => {
        completed = res;
        resolveDone();
      },
    });

    try {
      await client.start("read_only", "LONG_RUNNING task");
      await Bun.sleep(60);
      await client.interrupt();
      await donePromise;
      expect(completed?.exit_status).toBe("interrupted");
    } finally {
      await client.close();
    }
  });
});
