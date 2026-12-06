import { describe, expect, test } from "bun:test";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import type { JSONRPCNotification } from "../src/protocol";
import { PluginRuntimeHost } from "../src/runtime";

const mockAdapterPath = resolve(import.meta.dir, "./fixtures/mock-adapter.ts");

function createTempPluginDirs() {
  const root = mkdtempSync(join(tmpdir(), "tandock-runtime-test-"));
  const builtinDir = resolve(import.meta.dir, "../builtin-plugins");
  const userDir = join(root, "user-plugins");
  mkdirSync(join(userDir, "mock-adapter"), { recursive: true });

  writeFileSync(
    join(userDir, "mock-adapter/plugin.json"),
    JSON.stringify({
      schema_version: 1,
      id: "mock-adapter",
      name: "Mock Adapter",
      version: "1.0.0",
      detect: {
        binary: process.execPath,
        version_args: ["--version"],
      },
      transport: {
        type: "adapter_stdio",
        command: ["bun", "run", mockAdapterPath],
      },
      capabilities: {
        read_only_mode: true,
        resume_session: true,
        mid_run_steer: true,
      },
    })
  );

  return { root, builtinDir, userDir };
}

describe("PluginRuntimeHost end-to-end", () => {
  test("init, list, healthCheck, session.start with approval, turn.send, and shutdown", async () => {
    const { root, builtinDir, userDir } = createTempPluginDirs();
    const notifications: JSONRPCNotification[] = [];

    const host = new PluginRuntimeHost({
      builtinPluginsDir: builtinDir,
      userPluginsDir: userDir,
      onNotification: (n) => notifications.push(n),
    });

    try {
      const initRes = await host.handleRequest({
        jsonrpc: "2.0",
        id: 1,
        method: "runtime.init",
        params: { builtin_plugins_dir: builtinDir, user_plugins_dir: userDir },
      });
      expect(initRes.error).toBeUndefined();
      expect((initRes.result as Record<string, unknown>).plugin_count).toBe(4);

      const listRes = await host.handleRequest({
        jsonrpc: "2.0",
        id: 2,
        method: "plugin.list",
      });
      const plugins = (listRes.result as { plugins: Array<{ id: string }> }).plugins;
      expect(plugins.map((p) => p.id)).toEqual([
        "antigravity",
        "claude-code",
        "codex",
        "mock-adapter",
      ]);

      const healthRes = await host.handleRequest({
        jsonrpc: "2.0",
        id: 3,
        method: "plugin.healthCheck",
        params: { plugin_id: "mock-adapter" },
      });
      const healthItem = (healthRes.result as { results: Array<{ healthy: boolean; version?: string }> })
        .results[0];
      expect(healthItem.healthy).toBe(true);
      expect(healthItem.version).toBeTruthy();

      // Start a session that triggers an approval.request
      const startRes = await host.handleRequest({
        jsonrpc: "2.0",
        id: 4,
        method: "session.start",
        params: {
          plugin_id: "mock-adapter",
          todo_id: "todo-10",
          step_id: "step-10",
          cwd: root,
          mode: "workspace_write",
          prompt: "Please APPROVE_ME and run",
        },
      });
      expect(startRes.error).toBeUndefined();
      const sessionId = String((startRes.result as Record<string, unknown>).provider_session_id);
      expect(sessionId).toBeTruthy();

      // Wait until approval.request arrives
      let approvalId = "";
      for (let i = 0; i < 40; i++) {
        const found = notifications.find(
          (n) =>
            n.method === "event.emit" &&
            (n.params?.event as Record<string, unknown> | undefined)?.type === "approval.request"
        );
        if (found) {
          approvalId = String((found.params?.event as Record<string, unknown>).approval_id);
          break;
        }
        await Bun.sleep(25);
      }
      expect(approvalId).toBeTruthy();

      // Reply approval without explicit provider_session_id (broadcast lookup)
      const approveRes = await host.handleRequest({
        jsonrpc: "2.0",
        id: 5,
        method: "approval.reply",
        params: { approval_id: approvalId, decision: "allow_once" },
      });
      expect(approveRes.error).toBeUndefined();
      expect((approveRes.result as Record<string, unknown>).ok).toBe(true);

      // Wait for turn.completed
      let completed = false;
      for (let i = 0; i < 40; i++) {
        if (notifications.some((n) => n.method === "turn.completed")) {
          completed = true;
          break;
        }
        await Bun.sleep(25);
      }
      expect(completed).toBe(true);

      // Send a follow-up turn.send
      const countBefore = notifications.filter((n) => n.method === "turn.completed").length;
      const sendRes = await host.handleRequest({
        jsonrpc: "2.0",
        id: 6,
        method: "turn.send",
        params: { provider_session_id: sessionId, prompt: "Follow-up steer" },
      });
      expect(sendRes.error).toBeUndefined();

      for (let i = 0; i < 40; i++) {
        if (notifications.filter((n) => n.method === "turn.completed").length > countBefore) {
          break;
        }
        await Bun.sleep(25);
      }
      expect(notifications.filter((n) => n.method === "turn.completed").length).toBe(countBefore + 1);

      const shutdownRes = await host.handleRequest({
        jsonrpc: "2.0",
        id: 7,
        method: "runtime.shutdown",
      });
      expect((shutdownRes.result as Record<string, unknown>).ok).toBe(true);
    } finally {
      await host.shutdown();
      rmSync(root, { recursive: true, force: true });
    }
  });
});
