export type JSONRPCID = string | number | null;

export interface JSONRPCRequest {
  jsonrpc: "2.0";
  id?: JSONRPCID;
  method: string;
  params?: Record<string, unknown>;
}

export interface JSONRPCError {
  code: number;
  message: string;
  data?: unknown;
}

export interface JSONRPCResponse {
  jsonrpc: "2.0";
  id: JSONRPCID;
  result?: unknown;
  error?: JSONRPCError;
}

export interface JSONRPCNotification {
  jsonrpc: "2.0";
  method: string;
  params?: Record<string, unknown>;
}

export const JSONRPC_ERROR_CODES = {
  PARSE_ERROR: -32700,
  INVALID_REQUEST: -32600,
  METHOD_NOT_FOUND: -32601,
  INVALID_PARAMS: -32602,
  INTERNAL_ERROR: -32603,
  VALIDATION_ERROR: -32000,
  NOT_FOUND: -32004,
} as const;

export type ExecutionMode = "read_only" | "workspace_write" | "full_access" | "pty_native";
export type ApprovalDecision = "allow_once" | "allow_session" | "deny";
export type RiskLevel = "low" | "medium" | "high";

export type StandardEvent =
  | { type: "text.delta"; delta: string }
  | { type: "thinking.delta"; delta: string }
  | {
      type: "tool.call";
      call_id: string;
      name: string;
      summary: string;
      input?: Record<string, unknown>;
    }
  | {
      type: "tool.result";
      call_id: string;
      ok: boolean;
      summary: string;
      diff?: string;
    }
  | {
      type: "approval.request";
      approval_id: string;
      title: string;
      command?: string;
      risk: RiskLevel;
    }
  | {
      type: "stage.status";
      status: string;
      message: string;
    }
  | {
      type: "artifact.updated";
      kind: string;
      version: number;
    }
  | {
      type: "proof.recorded";
      kind: string;
      command: string;
      exit_code: number;
      duration_ms: number;
      excerpt: string;
    }
  | {
      type: "usage.updated";
      input_tokens: number;
      output_tokens: number;
      cost_usd?: number;
    }
  | {
      type: "pty.output";
      data_base64: string;
    };

export type PluginTransportType = "acp" | "adapter_stdio" | "pty";

export interface PluginDetectConfig {
  binary: string;
  version_args?: string[];
  login_command?: string[];
}

export interface PluginTransportConfig {
  type: PluginTransportType;
  command: string[];
  env?: Record<string, string>;
  mode_args?: Partial<Record<ExecutionMode, string[]>>;
}

export interface PluginCustomAction {
  id: string;
  label: string;
  description?: string;
  kind?: "command" | "toggle" | "select";
  options?: string[];
}

export interface PluginCapabilities {
  read_only_mode?: boolean;
  resume_session?: boolean;
  mid_run_steer?: boolean;
  pty_fallback?: {
    command: string[];
  };
}

export interface PluginManifest {
  schema_version: number;
  id: string;
  name: string;
  version: string;
  icon?: string;
  default_roles?: string[];
  detect?: PluginDetectConfig;
  transport: PluginTransportConfig;
  capabilities?: PluginCapabilities;
  custom_actions?: PluginCustomAction[];
}

export type PluginSource = "builtin" | "user";

export interface LoadedPlugin {
  manifest: PluginManifest;
  source: PluginSource;
  directory: string;
  manifestPath: string;
}

export interface PluginSummary {
  id: string;
  name: string;
  version: string;
  icon?: string;
  source: PluginSource;
  directory: string;
  transport_type: PluginTransportType;
  default_roles: string[];
  capabilities: PluginCapabilities;
  custom_actions: PluginCustomAction[];
}

export interface PluginHealthCheckItem {
  plugin_id: string;
  name: string;
  source: PluginSource;
  transport_type: PluginTransportType;
  healthy: boolean;
  binary?: string;
  resolved_path?: string;
  version?: string;
  login_command?: string[];
  message: string;
}

export interface SessionStartParams {
  plugin_id: string;
  todo_id: string;
  step_id: string;
  cwd: string;
  mode: ExecutionMode;
  model?: string;
  prompt: string;
  env?: Record<string, string>;
}

export interface SessionResumeParams {
  plugin_id: string;
  todo_id: string;
  step_id: string;
  provider_session_id: string;
  cwd: string;
  mode?: ExecutionMode;
  model?: string;
  prompt: string;
  env?: Record<string, string>;
}

export interface TurnSendParams {
  provider_session_id: string;
  prompt: string;
}

export interface TurnInterruptParams {
  provider_session_id: string;
}

export interface ApprovalReplyParams {
  provider_session_id?: string;
  approval_id: string;
  decision: ApprovalDecision;
}

export interface RuntimeEventContext {
  todo_id: string;
  step_id: string;
  plugin_id: string;
  provider_session_id: string;
}

export type EmitEventFn = (ctx: RuntimeEventContext, event: StandardEvent) => void;
export type TurnCompletedFn = (
  ctx: RuntimeEventContext,
  result: { exit_status: "passed" | "failed" | "interrupted"; summary: string }
) => void;
