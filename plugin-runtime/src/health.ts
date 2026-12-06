import { existsSync } from "node:fs";
import { resolve } from "node:path";
import type { LoadedPlugin, PluginHealthCheckItem } from "./protocol";

function resolveBinary(binary: string, pluginDir: string): string | null {
  if (binary.startsWith("./") || binary.startsWith("../") || binary.startsWith("/")) {
    const candidate = binary.startsWith("/") ? binary : resolve(pluginDir, binary);
    return existsSync(candidate) ? candidate : null;
  }
  return Bun.which(binary);
}

async function runVersionCommand(
  binaryPath: string,
  args: string[],
  timeoutMs = 4000
): Promise<{ ok: boolean; output: string }> {
  try {
    const proc = Bun.spawn([binaryPath, ...args], {
      stdout: "pipe",
      stderr: "pipe",
    });

    const timeout = new Promise<"timeout">((r) => setTimeout(() => r("timeout"), timeoutMs));
    const done = proc.exited.then(() => "done" as const);
    const race = await Promise.race([done, timeout]);
    if (race === "timeout") {
      try {
        proc.kill();
      } catch {
        // ignore
      }
      return { ok: false, output: "version check timed out" };
    }

    const stdout = await new Response(proc.stdout).text();
    const stderr = await new Response(proc.stderr).text();
    const combined = (stdout || stderr).trim();
    const firstLine = combined.split(/\r?\n/)[0]?.trim() ?? "";
    return { ok: proc.exitCode === 0, output: firstLine };
  } catch (err) {
    return { ok: false, output: err instanceof Error ? err.message : String(err) };
  }
}

export async function checkPluginHealth(plugin: LoadedPlugin): Promise<PluginHealthCheckItem> {
  const { manifest, source, directory } = plugin;
  const detect = manifest.detect;
  const binaryName = detect?.binary ?? manifest.transport.command[0];

  if (!binaryName) {
    return {
      plugin_id: manifest.id,
      name: manifest.name,
      source,
      transport_type: manifest.transport.type,
      healthy: false,
      message: "no binary configured in manifest",
    };
  }

  const resolvedPath = resolveBinary(binaryName, directory);
  if (!resolvedPath) {
    return {
      plugin_id: manifest.id,
      name: manifest.name,
      source,
      transport_type: manifest.transport.type,
      healthy: false,
      binary: binaryName,
      login_command: detect?.login_command,
      message: `binary '${binaryName}' not found in PATH`,
    };
  }

  // Also check relative script path for adapter_stdio (e.g. ["bun", "run", "./adapter.ts"])
  if (manifest.transport.type === "adapter_stdio") {
    for (const token of manifest.transport.command.slice(1)) {
      if (token.startsWith("./") || token.startsWith("../")) {
        const scriptPath = resolve(directory, token);
        if (!existsSync(scriptPath)) {
          return {
            plugin_id: manifest.id,
            name: manifest.name,
            source,
            transport_type: manifest.transport.type,
            healthy: false,
            binary: binaryName,
            resolved_path: resolvedPath,
            message: `adapter entry not found: ${scriptPath}`,
          };
        }
      }
    }
  }

  const versionArgs = detect?.version_args;
  if (versionArgs && versionArgs.length > 0) {
    const versionResult = await runVersionCommand(resolvedPath, versionArgs);
    if (!versionResult.ok) {
      return {
        plugin_id: manifest.id,
        name: manifest.name,
        source,
        transport_type: manifest.transport.type,
        healthy: false,
        binary: binaryName,
        resolved_path: resolvedPath,
        login_command: detect?.login_command,
        message: versionResult.output || `failed to execute '${binaryName} ${versionArgs.join(" ")}'`,
      };
    }
    return {
      plugin_id: manifest.id,
      name: manifest.name,
      source,
      transport_type: manifest.transport.type,
      healthy: true,
      binary: binaryName,
      resolved_path: resolvedPath,
      version: versionResult.output || undefined,
      login_command: detect?.login_command,
      message: "ok",
    };
  }

  return {
    plugin_id: manifest.id,
    name: manifest.name,
    source,
    transport_type: manifest.transport.type,
    healthy: true,
    binary: binaryName,
    resolved_path: resolvedPath,
    login_command: detect?.login_command,
    message: "ok",
  };
}
