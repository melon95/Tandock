import { ACPClient } from "./acp-client";
import { AdapterStdioClient } from "./adapter-client";
import { checkPluginHealth } from "./health";
import { PluginRegistry } from "./manifest";
import {
  JSONRPC_ERROR_CODES,
  type ApprovalDecision,
  type ApprovalReplyParams,
  type ExecutionMode,
  type JSONRPCNotification,
  type JSONRPCRequest,
  type JSONRPCResponse,
  type LoadedPlugin,
  type RuntimeEventContext,
  type SessionResumeParams,
  type SessionStartParams,
  type StandardEvent,
  type TurnInterruptParams,
  type TurnSendParams,
} from "./protocol";
import { PTYFallbackSession } from "./pty-fallback";

interface ActiveSession {
  providerSessionId: string;
  pluginId: string;
  todoId: string;
  stepId: string;
  sendTurn(prompt: string): Promise<void>;
  interrupt(): Promise<void>;
  replyApproval?(approvalId: string, decision: ApprovalDecision): Promise<boolean>;
  close(): Promise<void>;
}

export interface PluginRuntimeHostOptions {
  builtinPluginsDir?: string;
  userPluginsDir?: string;
  onNotification: (notification: JSONRPCNotification) => void;
  onShutdownRequested?: () => void;
}

class RPCError extends Error {
  readonly code: number;
  constructor(code: number, message: string) {
    super(message);
    this.code = code;
  }
}

export class PluginRuntimeHost {
  private readonly registry: PluginRegistry;
  private readonly sessions = new Map<string, ActiveSession>();
  private readonly onNotification: (notification: JSONRPCNotification) => void;
  private readonly onShutdownRequested?: () => void;
  private readonly startedAtMs = Date.now();
  private shuttingDown = false;

  constructor(options: PluginRuntimeHostOptions) {
    this.registry = new PluginRegistry({
      builtinDir: options.builtinPluginsDir,
      userDir: options.userPluginsDir,
    });
    this.onNotification = options.onNotification;
    this.onShutdownRequested = options.onShutdownRequested;
    if (options.builtinPluginsDir || options.userPluginsDir) {
      this.registry.reload();
    }
  }

  async handleRequest(req: JSONRPCRequest): Promise<JSONRPCResponse> {
    const id = req.id ?? null;
    if (req.jsonrpc !== "2.0" || typeof req.method !== "string" || req.method.length === 0) {
      return {
        jsonrpc: "2.0",
        id,
        error: {
          code: JSONRPC_ERROR_CODES.INVALID_REQUEST,
          message: "Invalid JSON-RPC 2.0 request",
        },
      };
    }

    try {
      const result = await this.dispatch(req.method, req.params ?? {});
      return { jsonrpc: "2.0", id, result };
    } catch (err) {
      if (err instanceof RPCError) {
        return {
          jsonrpc: "2.0",
          id,
          error: { code: err.code, message: err.message },
        };
      }
      return {
        jsonrpc: "2.0",
        id,
        error: {
          code: JSONRPC_ERROR_CODES.INTERNAL_ERROR,
          message: err instanceof Error ? err.message : String(err),
        },
      };
    }
  }

  private async dispatch(method: string, params: Record<string, unknown>): Promise<unknown> {
    switch (method) {
      case "runtime.init": {
        const builtinDir =
          typeof params.builtin_plugins_dir === "string" ? params.builtin_plugins_dir : undefined;
        const userDir =
          typeof params.user_plugins_dir === "string" ? params.user_plugins_dir : undefined;
        if (builtinDir !== undefined || userDir !== undefined) {
          this.registry.configure({ builtinDir, userDir });
        }
        const snapshot = this.registry.reload();
        return {
          ok: true,
          pid: process.pid,
          bun_version: Bun.version,
          started_at_ms: this.startedAtMs,
          plugin_count: snapshot.plugins.size,
          warnings: snapshot.warnings,
        };
      }

      case "plugin.list": {
        return {
          plugins: this.registry.listSummaries(),
          warnings: this.registry.getWarnings(),
        };
      }

      case "plugin.reload": {
        const builtinDir =
          typeof params.builtin_plugins_dir === "string" ? params.builtin_plugins_dir : undefined;
        const userDir =
          typeof params.user_plugins_dir === "string" ? params.user_plugins_dir : undefined;
        if (builtinDir !== undefined || userDir !== undefined) {
          this.registry.configure({ builtinDir, userDir });
        }
        const snapshot = this.registry.reload();
        return {
          plugins: this.registry.listSummaries(),
          warnings: snapshot.warnings,
        };
      }

      case "plugin.healthCheck": {
        const requestedId =
          typeof params.plugin_id === "string" && params.plugin_id.trim().length > 0
            ? params.plugin_id.trim()
            : undefined;
        let targets: LoadedPlugin[];
        if (requestedId) {
          const found = this.registry.get(requestedId);
          if (!found) {
            throw new RPCError(JSONRPC_ERROR_CODES.NOT_FOUND, `Plugin not found: ${requestedId}`);
          }
          targets = [found];
        } else {
          targets = this.registry.list();
        }
        const results = await Promise.all(targets.map((plugin) => checkPluginHealth(plugin)));
        return { results };
      }

      case "session.start": {
        const startParams = this.parseSessionStartParams(params);
        return this.startSession(startParams);
      }

      case "session.resume": {
        const resumeParams = this.parseSessionResumeParams(params);
        return this.resumeSession(resumeParams);
      }

      case "turn.send": {
        const sendParams = this.parseTurnSendParams(params);
        const session = this.sessions.get(sendParams.provider_session_id);
        if (!session) {
          throw new RPCError(
            JSONRPC_ERROR_CODES.NOT_FOUND,
            `Active session not found: ${sendParams.provider_session_id}`
          );
        }
        await session.sendTurn(sendParams.prompt);
        return { ok: true, provider_session_id: session.providerSessionId };
      }

      case "turn.interrupt": {
        const interruptParams = this.parseTurnInterruptParams(params);
        const session = this.sessions.get(interruptParams.provider_session_id);
        if (!session) {
          throw new RPCError(
            JSONRPC_ERROR_CODES.NOT_FOUND,
            `Active session not found: ${interruptParams.provider_session_id}`
          );
        }
        await session.interrupt();
        return { ok: true, provider_session_id: session.providerSessionId };
      }

      case "approval.reply": {
        const replyParams = this.parseApprovalReplyParams(params);
        if (replyParams.provider_session_id) {
          const session = this.sessions.get(replyParams.provider_session_id);
          if (!session) {
            throw new RPCError(
              JSONRPC_ERROR_CODES.NOT_FOUND,
              `Active session not found: ${replyParams.provider_session_id}`
            );
          }
          const accepted = session.replyApproval
            ? await session.replyApproval(replyParams.approval_id, replyParams.decision)
            : false;
          return { ok: accepted, approval_id: replyParams.approval_id };
        }
        // Broadcast lookup across active sessions when provider_session_id is omitted
        for (const session of this.sessions.values()) {
          if (session.replyApproval) {
            const accepted = await session.replyApproval(
              replyParams.approval_id,
              replyParams.decision
            );
            if (accepted) {
              return {
                ok: true,
                approval_id: replyParams.approval_id,
                provider_session_id: session.providerSessionId,
              };
            }
          }
        }
        throw new RPCError(
          JSONRPC_ERROR_CODES.NOT_FOUND,
          `Pending approval not found: ${replyParams.approval_id}`
        );
      }

      case "runtime.shutdown": {
        await this.shutdown();
        return { ok: true };
      }

      default:
        throw new RPCError(
          JSONRPC_ERROR_CODES.METHOD_NOT_FOUND,
          `Method not found: ${method}`
        );
    }
  }

  async shutdown(): Promise<void> {
    if (this.shuttingDown) return;
    this.shuttingDown = true;
    const active = Array.from(this.sessions.values());
    this.sessions.clear();
    await Promise.all(active.map((s) => s.close().catch(() => {})));
    if (this.onShutdownRequested) {
      this.onShutdownRequested();
    }
  }

  private async startSession(params: SessionStartParams): Promise<Record<string, unknown>> {
    const plugin = this.registry.get(params.plugin_id);
    if (!plugin) {
      throw new RPCError(JSONRPC_ERROR_CODES.NOT_FOUND, `Plugin not found: ${params.plugin_id}`);
    }
    return this.launchSession(plugin, params);
  }

  private async resumeSession(params: SessionResumeParams): Promise<Record<string, unknown>> {
    const plugin = this.registry.get(params.plugin_id);
    if (!plugin) {
      throw new RPCError(JSONRPC_ERROR_CODES.NOT_FOUND, `Plugin not found: ${params.plugin_id}`);
    }
    return this.launchSession(
      plugin,
      {
        plugin_id: params.plugin_id,
        todo_id: params.todo_id,
        step_id: params.step_id,
        cwd: params.cwd,
        mode: params.mode ?? "workspace_write",
        model: params.model,
        prompt: params.prompt,
        env: params.env,
      },
      params.provider_session_id
    );
  }

  private async launchSession(
    plugin: LoadedPlugin,
    params: SessionStartParams,
    resumeSessionId?: string
  ): Promise<Record<string, unknown>> {
    const contextBase = {
      todo_id: params.todo_id,
      step_id: params.step_id,
      plugin_id: plugin.manifest.id,
    };
    const mergedEnv = {
      ...(plugin.manifest.transport.env ?? {}),
      ...(params.env ?? {}),
    };

    const emitEvent = (ctx: RuntimeEventContext, event: StandardEvent) => {
      this.onNotification({
        jsonrpc: "2.0",
        method: "event.emit",
        params: {
          todo_id: ctx.todo_id,
          step_id: ctx.step_id,
          plugin_id: ctx.plugin_id,
          provider_session_id: ctx.provider_session_id,
          event,
        },
      });
    };

    const emitCompleted = (
      ctx: RuntimeEventContext,
      result: { exit_status: "passed" | "failed" | "interrupted"; summary: string }
    ) => {
      this.onNotification({
        jsonrpc: "2.0",
        method: "turn.completed",
        params: {
          todo_id: ctx.todo_id,
          step_id: ctx.step_id,
          plugin_id: ctx.plugin_id,
          provider_session_id: ctx.provider_session_id,
          exit_status: result.exit_status,
          summary: result.summary,
        },
      });
    };

    // PTY native mode or Level 3 pty transport
    if (params.mode === "pty_native" || plugin.manifest.transport.type === "pty") {
      const ptyCommand =
        plugin.manifest.transport.type === "pty"
          ? plugin.manifest.transport.command
          : plugin.manifest.capabilities?.pty_fallback?.command;
      if (!ptyCommand || ptyCommand.length === 0) {
        throw new RPCError(
          JSONRPC_ERROR_CODES.VALIDATION_ERROR,
          `Plugin '${plugin.manifest.id}' does not define a PTY command`
        );
      }
      const pty = new PTYFallbackSession({
        command: ptyCommand,
        cwd: params.cwd,
        env: mergedEnv,
        context: contextBase,
        onEvent: emitEvent,
        onTurnCompleted: emitCompleted,
      });
      const sessionId = await pty.start(params.prompt);
      this.sessions.set(sessionId, {
        providerSessionId: sessionId,
        pluginId: plugin.manifest.id,
        todoId: params.todo_id,
        stepId: params.step_id,
        sendTurn: (p) => pty.sendTurn(p),
        interrupt: () => pty.interrupt(),
        close: () => pty.close(),
      });
      return {
        provider_session_id: sessionId,
        plugin_id: plugin.manifest.id,
        transport_type: "pty",
      };
    }

    if (plugin.manifest.transport.type === "acp") {
      const acp = new ACPClient({
        command: plugin.manifest.transport.command,
        modeArgs: plugin.manifest.transport.mode_args,
        cwd: params.cwd,
        env: mergedEnv,
        context: contextBase,
        onEvent: emitEvent,
        onTurnCompleted: emitCompleted,
      });
      const sessionId = await acp.start(params.mode, params.prompt, resumeSessionId, params.model);
      this.sessions.set(sessionId, {
        providerSessionId: sessionId,
        pluginId: plugin.manifest.id,
        todoId: params.todo_id,
        stepId: params.step_id,
        sendTurn: (p) => acp.sendTurn(p),
        interrupt: () => acp.interrupt(),
        replyApproval: (aid, decision) => acp.replyApproval(aid, decision),
        close: () => acp.close(),
      });
      return {
        provider_session_id: sessionId,
        plugin_id: plugin.manifest.id,
        transport_type: "acp",
      };
    }

    // Level 2: adapter_stdio
    const adapter = new AdapterStdioClient({
      command: plugin.manifest.transport.command,
      pluginDirectory: plugin.directory,
      cwd: params.cwd,
      env: mergedEnv,
      context: contextBase,
      onEvent: emitEvent,
      onTurnCompleted: emitCompleted,
    });
    const sessionId = await adapter.start({
      mode: params.mode,
      model: params.model,
      prompt: params.prompt,
      resumeSessionId,
    });
    this.sessions.set(sessionId, {
      providerSessionId: sessionId,
      pluginId: plugin.manifest.id,
      todoId: params.todo_id,
      stepId: params.step_id,
      sendTurn: (p) => adapter.sendTurn(p),
      interrupt: () => adapter.interrupt(),
      replyApproval: (aid, decision) => adapter.replyApproval(aid, decision),
      close: () => adapter.close(),
    });
    return {
      provider_session_id: sessionId,
      plugin_id: plugin.manifest.id,
      transport_type: "adapter_stdio",
    };
  }

  private requireString(params: Record<string, unknown>, key: string): string {
    const val = params[key];
    if (typeof val !== "string" || val.trim().length === 0) {
      throw new RPCError(JSONRPC_ERROR_CODES.INVALID_PARAMS, `Missing or invalid string param: ${key}`);
    }
    return val;
  }

  private parseExecutionMode(raw: unknown): ExecutionMode {
    const value = typeof raw === "string" ? raw : "workspace_write";
    if (
      value === "read_only" ||
      value === "workspace_write" ||
      value === "full_access" ||
      value === "pty_native"
    ) {
      return value;
    }
    throw new RPCError(JSONRPC_ERROR_CODES.INVALID_PARAMS, `Invalid execution mode: ${value}`);
  }

  private parseSessionStartParams(params: Record<string, unknown>): SessionStartParams {
    return {
      plugin_id: this.requireString(params, "plugin_id"),
      todo_id: this.requireString(params, "todo_id"),
      step_id: this.requireString(params, "step_id"),
      cwd: this.requireString(params, "cwd"),
      mode: this.parseExecutionMode(params.mode),
      model: typeof params.model === "string" ? params.model : undefined,
      prompt: typeof params.prompt === "string" ? params.prompt : "",
      env:
        typeof params.env === "object" && params.env !== null
          ? (params.env as Record<string, string>)
          : undefined,
    };
  }

  private parseSessionResumeParams(params: Record<string, unknown>): SessionResumeParams {
    return {
      plugin_id: this.requireString(params, "plugin_id"),
      todo_id: this.requireString(params, "todo_id"),
      step_id: this.requireString(params, "step_id"),
      provider_session_id: this.requireString(params, "provider_session_id"),
      cwd: this.requireString(params, "cwd"),
      mode: params.mode !== undefined ? this.parseExecutionMode(params.mode) : undefined,
      model: typeof params.model === "string" ? params.model : undefined,
      prompt: typeof params.prompt === "string" ? params.prompt : "",
      env:
        typeof params.env === "object" && params.env !== null
          ? (params.env as Record<string, string>)
          : undefined,
    };
  }

  private parseTurnSendParams(params: Record<string, unknown>): TurnSendParams {
    return {
      provider_session_id: this.requireString(params, "provider_session_id"),
      prompt: this.requireString(params, "prompt"),
    };
  }

  private parseTurnInterruptParams(params: Record<string, unknown>): TurnInterruptParams {
    return {
      provider_session_id: this.requireString(params, "provider_session_id"),
    };
  }

  private parseApprovalReplyParams(params: Record<string, unknown>): ApprovalReplyParams {
    const decision = this.requireString(params, "decision");
    if (decision !== "allow_once" && decision !== "allow_session" && decision !== "deny") {
      throw new RPCError(
        JSONRPC_ERROR_CODES.INVALID_PARAMS,
        `Invalid approval decision: ${decision}`
      );
    }
    return {
      provider_session_id:
        typeof params.provider_session_id === "string" && params.provider_session_id.length > 0
          ? params.provider_session_id
          : undefined,
      approval_id: this.requireString(params, "approval_id"),
      decision,
    };
  }
}
