import { describe, expect, test } from "bun:test";
import { resolve } from "node:path";
import { ACPClient } from "../src/acp-client";
import type { StandardEvent } from "../src/protocol";

const mockACPScript = resolve(import.meta.dir, "./fixtures/mock-acp-cli.ts");

describe("Generic ACP Client", () => {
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
