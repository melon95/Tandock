import { existsSync, readdirSync, readFileSync, statSync } from "node:fs";
import { join, resolve } from "node:path";
import type {
  ExecutionMode,
  LoadedPlugin,
  PluginCapabilities,
  PluginCustomAction,
  PluginDetectConfig,
  PluginManifest,
  PluginSource,
  PluginSummary,
  PluginTransportType,
} from "./protocol";

const VALID_TRANSPORTS = new Set<PluginTransportType>(["acp", "adapter_stdio", "pty"]);
const VALID_EXECUTION_MODES = new Set<ExecutionMode>([
  "read_only",
  "workspace_write",
  "full_access",
  "pty_native",
]);

export class ManifestValidationError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "ManifestValidationError";
  }
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function isNonEmptyString(value: unknown): value is string {
  return typeof value === "string" && value.trim().length > 0;
}

function isStringArray(value: unknown): value is string[] {
  return Array.isArray(value) && value.every((item) => typeof item === "string");
}

export function validatePluginManifest(raw: unknown, filePath = "<memory>"): PluginManifest {
  if (!isRecord(raw)) {
    throw new ManifestValidationError(`${filePath}: manifest must be a JSON object`);
  }

  const schemaVersion = raw.schema_version;
  if (typeof schemaVersion !== "number" || !Number.isInteger(schemaVersion) || schemaVersion !== 1) {
    throw new ManifestValidationError(`${filePath}: schema_version must be integer 1`);
  }

  const id = raw.id;
  if (!isNonEmptyString(id) || !/^[a-z0-9][a-z0-9._-]*$/i.test(id)) {
    throw new ManifestValidationError(`${filePath}: id must be a valid non-empty plugin identifier`);
  }

  const name = raw.name;
  if (!isNonEmptyString(name)) {
    throw new ManifestValidationError(`${filePath}: name must be a non-empty string`);
  }

  const version = raw.version;
  if (!isNonEmptyString(version)) {
    throw new ManifestValidationError(`${filePath}: version must be a non-empty string`);
  }

  if (raw.icon !== undefined && typeof raw.icon !== "string") {
    throw new ManifestValidationError(`${filePath}: icon must be a string`);
  }

  if (raw.default_roles !== undefined && !isStringArray(raw.default_roles)) {
    throw new ManifestValidationError(`${filePath}: default_roles must be an array of strings`);
  }

  let detect: PluginDetectConfig | undefined;
  if (raw.detect !== undefined) {
    if (!isRecord(raw.detect) || !isNonEmptyString(raw.detect.binary)) {
      throw new ManifestValidationError(`${filePath}: detect.binary must be a non-empty string`);
    }
    if (raw.detect.version_args !== undefined && !isStringArray(raw.detect.version_args)) {
      throw new ManifestValidationError(`${filePath}: detect.version_args must be an array of strings`);
    }
    if (raw.detect.login_command !== undefined && !isStringArray(raw.detect.login_command)) {
      throw new ManifestValidationError(`${filePath}: detect.login_command must be an array of strings`);
    }
    detect = {
      binary: raw.detect.binary,
      version_args: raw.detect.version_args as string[] | undefined,
      login_command: raw.detect.login_command as string[] | undefined,
    };
  }

  if (!isRecord(raw.transport)) {
    throw new ManifestValidationError(`${filePath}: transport must be an object`);
  }
  const transportType = raw.transport.type;
  if (typeof transportType !== "string" || !VALID_TRANSPORTS.has(transportType as PluginTransportType)) {
    throw new ManifestValidationError(
      `${filePath}: transport.type must be one of "acp", "adapter_stdio", "pty"`
    );
  }
  if (!isStringArray(raw.transport.command) || raw.transport.command.length === 0) {
    throw new ManifestValidationError(`${filePath}: transport.command must be a non-empty string array`);
  }
  let transportEnv: Record<string, string> | undefined;
  if (raw.transport.env !== undefined) {
    if (!isRecord(raw.transport.env)) {
      throw new ManifestValidationError(`${filePath}: transport.env must be a string map`);
    }
    transportEnv = {};
    for (const [k, v] of Object.entries(raw.transport.env)) {
      if (typeof v !== "string") {
        throw new ManifestValidationError(`${filePath}: transport.env.${k} must be a string`);
      }
      transportEnv[k] = v;
    }
  }
  let transportModeArgs: Partial<Record<ExecutionMode, string[]>> | undefined;
  if (raw.transport.mode_args !== undefined) {
    if (!isRecord(raw.transport.mode_args)) {
      throw new ManifestValidationError(`${filePath}: transport.mode_args must be an object`);
    }
    transportModeArgs = {};
    for (const [modeKey, argsVal] of Object.entries(raw.transport.mode_args)) {
      if (!VALID_EXECUTION_MODES.has(modeKey as ExecutionMode)) {
        throw new ManifestValidationError(
          `${filePath}: transport.mode_args.${modeKey} is not a valid execution mode`
        );
      }
      if (!isStringArray(argsVal)) {
        throw new ManifestValidationError(
          `${filePath}: transport.mode_args.${modeKey} must be a string array`
        );
      }
      transportModeArgs[modeKey as ExecutionMode] = argsVal;
    }
  }

  let capabilities: PluginCapabilities | undefined;
  if (raw.capabilities !== undefined) {
    if (!isRecord(raw.capabilities)) {
      throw new ManifestValidationError(`${filePath}: capabilities must be an object`);
    }
    for (const flag of ["read_only_mode", "resume_session", "mid_run_steer"] as const) {
      if (raw.capabilities[flag] !== undefined && typeof raw.capabilities[flag] !== "boolean") {
        throw new ManifestValidationError(`${filePath}: capabilities.${flag} must be a boolean`);
      }
    }
    let ptyFallback: { command: string[] } | undefined;
    if (raw.capabilities.pty_fallback !== undefined) {
      if (
        !isRecord(raw.capabilities.pty_fallback) ||
        !isStringArray(raw.capabilities.pty_fallback.command) ||
        raw.capabilities.pty_fallback.command.length === 0
      ) {
        throw new ManifestValidationError(
          `${filePath}: capabilities.pty_fallback.command must be a non-empty string array`
        );
      }
      ptyFallback = { command: raw.capabilities.pty_fallback.command };
    }
    capabilities = {
      read_only_mode: raw.capabilities.read_only_mode as boolean | undefined,
      resume_session: raw.capabilities.resume_session as boolean | undefined,
      mid_run_steer: raw.capabilities.mid_run_steer as boolean | undefined,
      pty_fallback: ptyFallback,
    };
  }

  let customActions: PluginCustomAction[] | undefined;
  if (raw.custom_actions !== undefined) {
    if (!Array.isArray(raw.custom_actions)) {
      throw new ManifestValidationError(`${filePath}: custom_actions must be an array`);
    }
    customActions = raw.custom_actions.map((item, idx) => {
      if (!isRecord(item) || !isNonEmptyString(item.id) || !isNonEmptyString(item.label)) {
        throw new ManifestValidationError(
          `${filePath}: custom_actions[${idx}] must have non-empty id and label`
        );
      }
      if (item.description !== undefined && typeof item.description !== "string") {
        throw new ManifestValidationError(
          `${filePath}: custom_actions[${idx}].description must be a string`
        );
      }
      if (
        item.kind !== undefined &&
        item.kind !== "command" &&
        item.kind !== "toggle" &&
        item.kind !== "select"
      ) {
        throw new ManifestValidationError(
          `${filePath}: custom_actions[${idx}].kind must be command | toggle | select`
        );
      }
      if (item.options !== undefined && !isStringArray(item.options)) {
        throw new ManifestValidationError(
          `${filePath}: custom_actions[${idx}].options must be a string array`
        );
      }
      return {
        id: item.id,
        label: item.label,
        description: item.description as string | undefined,
        kind: item.kind as "command" | "toggle" | "select" | undefined,
        options: item.options as string[] | undefined,
      };
    });
  }

  return {
    schema_version: schemaVersion,
    id: id.trim(),
    name: name.trim(),
    version: version.trim(),
    icon: raw.icon as string | undefined,
    default_roles: raw.default_roles as string[] | undefined,
    detect,
    transport: {
      type: transportType as PluginTransportType,
      command: raw.transport.command,
      env: transportEnv,
      mode_args: transportModeArgs,
    },
    capabilities,
    custom_actions: customActions,
  };
}

export interface PluginScanWarning {
  directory: string;
  error: string;
}

export interface PluginRegistrySnapshot {
  plugins: Map<string, LoadedPlugin>;
  warnings: PluginScanWarning[];
}

function scanDirectory(
  rootDir: string,
  source: PluginSource,
  target: Map<string, LoadedPlugin>,
  warnings: PluginScanWarning[]
): void {
  if (!rootDir || !existsSync(rootDir)) {
    return;
  }
  const absRoot = resolve(rootDir);
  let entries: string[];
  try {
    entries = readdirSync(absRoot).sort();
  } catch (err) {
    warnings.push({
      directory: absRoot,
      error: err instanceof Error ? err.message : String(err),
    });
    return;
  }

  for (const entry of entries) {
    const pluginDir = join(absRoot, entry);
    let isDir = false;
    try {
      isDir = statSync(pluginDir).isDirectory();
    } catch {
      continue;
    }
    if (!isDir) continue;

    const manifestPath = join(pluginDir, "plugin.json");
    if (!existsSync(manifestPath)) continue;

    try {
      const content = readFileSync(manifestPath, "utf8");
      const parsed = JSON.parse(content);
      const manifest = validatePluginManifest(parsed, manifestPath);
      target.set(manifest.id, {
        manifest,
        source,
        directory: pluginDir,
        manifestPath,
      });
    } catch (err) {
      warnings.push({
        directory: pluginDir,
        error: err instanceof Error ? err.message : String(err),
      });
    }
  }
}

export class PluginRegistry {
  private builtinDir?: string;
  private userDir?: string;
  private plugins = new Map<string, LoadedPlugin>();
  private warnings: PluginScanWarning[] = [];

  constructor(options?: { builtinDir?: string; userDir?: string }) {
    this.builtinDir = options?.builtinDir;
    this.userDir = options?.userDir;
  }

  configure(options: { builtinDir?: string; userDir?: string }): void {
    if (options.builtinDir !== undefined) {
      this.builtinDir = options.builtinDir;
    }
    if (options.userDir !== undefined) {
      this.userDir = options.userDir;
    }
  }

  reload(): PluginRegistrySnapshot {
    const next = new Map<string, LoadedPlugin>();
    const warnings: PluginScanWarning[] = [];

    if (this.builtinDir) {
      scanDirectory(this.builtinDir, "builtin", next, warnings);
    }
    if (this.userDir) {
      // User directory overrides builtin plugins with the same id.
      scanDirectory(this.userDir, "user", next, warnings);
    }

    this.plugins = next;
    this.warnings = warnings;
    return { plugins: next, warnings };
  }

  get(pluginId: string): LoadedPlugin | undefined {
    return this.plugins.get(pluginId);
  }

  list(): LoadedPlugin[] {
    return Array.from(this.plugins.values()).sort((a, b) =>
      a.manifest.id.localeCompare(b.manifest.id)
    );
  }

  listSummaries(): PluginSummary[] {
    return this.list().map((plugin) => ({
      id: plugin.manifest.id,
      name: plugin.manifest.name,
      version: plugin.manifest.version,
      icon: plugin.manifest.icon,
      source: plugin.source,
      directory: plugin.directory,
      transport_type: plugin.manifest.transport.type,
      default_roles: plugin.manifest.default_roles ?? [],
      capabilities: plugin.manifest.capabilities ?? {},
      custom_actions: plugin.manifest.custom_actions ?? [],
    }));
  }

  getWarnings(): PluginScanWarning[] {
    return [...this.warnings];
  }
}
