import { describe, expect, test } from "bun:test";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { ManifestValidationError, PluginRegistry, validatePluginManifest } from "../src/manifest";

describe("Plugin manifest validation & registry", () => {
  test("validates builtin plugins directory", () => {
    const builtinDir = resolve(import.meta.dir, "../builtin-plugins");
    const registry = new PluginRegistry({ builtinDir });
    const snapshot = registry.reload();

    expect(snapshot.warnings).toEqual([]);
    const ids = registry.list().map((p) => p.manifest.id);
    expect(ids).toEqual(["antigravity", "claude-code", "codex"]);

    const antigravity = registry.get("antigravity")!;
    expect(antigravity.manifest.transport.type).toBe("acp");
    expect(antigravity.manifest.transport.command).toEqual(["agy", "acp", "--stdio"]);
    expect(antigravity.manifest.transport.mode_args?.full_access).toEqual([
      "--dangerously-skip-permissions",
    ]);
    expect(antigravity.manifest.capabilities?.pty_fallback?.command).toEqual(["agy"]);
    expect(antigravity.source).toBe("builtin");

    const claude = registry.get("claude-code")!;
    expect(claude.manifest.transport.type).toBe("adapter_stdio");
    expect(claude.manifest.custom_actions?.length).toBeGreaterThanOrEqual(1);
  });

  test("user directory overrides builtin plugin with same id and supports hot reload", () => {
    const root = mkdtempSync(join(tmpdir(), "tandock-manifest-test-"));
    try {
      const builtinDir = join(root, "builtin");
      const userDir = join(root, "user");
      mkdirSync(join(builtinDir, "demo"), { recursive: true });
      mkdirSync(join(userDir, "demo"), { recursive: true });

      writeFileSync(
        join(builtinDir, "demo/plugin.json"),
        JSON.stringify({
          schema_version: 1,
          id: "demo",
          name: "Demo Builtin",
          version: "1.0.0",
          transport: { type: "pty", command: ["echo", "builtin"] },
        })
      );

      writeFileSync(
        join(userDir, "demo/plugin.json"),
        JSON.stringify({
          schema_version: 1,
          id: "demo",
          name: "Demo User Override",
          version: "2.0.0",
          transport: { type: "pty", command: ["echo", "user"] },
          custom_actions: [{ id: "ping", label: "Ping", kind: "command" }],
        })
      );

      const registry = new PluginRegistry({ builtinDir, userDir });
      registry.reload();

      const loaded = registry.get("demo")!;
      expect(loaded.source).toBe("user");
      expect(loaded.manifest.name).toBe("Demo User Override");
      expect(loaded.manifest.version).toBe("2.0.0");
      expect(loaded.manifest.custom_actions?.[0]?.id).toBe("ping");

      // Hot reload: add a brand-new user plugin
      mkdirSync(join(userDir, "extra"), { recursive: true });
      writeFileSync(
        join(userDir, "extra/plugin.json"),
        JSON.stringify({
          schema_version: 1,
          id: "extra",
          name: "Extra Plugin",
          version: "0.1.0",
          transport: { type: "acp", command: ["extra-cli", "--acp"] },
        })
      );

      registry.reload();
      expect(registry.list().map((p) => p.manifest.id)).toEqual(["demo", "extra"]);
    } finally {
      rmSync(root, { recursive: true, force: true });
    }
  });

  test("rejects invalid manifests cleanly", () => {
    expect(() => validatePluginManifest({ schema_version: 2, id: "x", name: "X", version: "1" })).toThrow(
      ManifestValidationError
    );
    expect(() =>
      validatePluginManifest({
        schema_version: 1,
        id: "bad-transport",
        name: "Bad",
        version: "1.0.0",
        transport: { type: "websocket", command: ["foo"] },
      })
    ).toThrow(ManifestValidationError);
  });
});
