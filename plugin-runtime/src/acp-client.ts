import type { Subprocess } from "bun";
import type {
  ApprovalDecision,
  EmitEventFn,
  ExecutionMode,
  JSONRPCID,
  RuntimeEventContext,
  StandardEvent,
  TurnCompletedFn,
} from "./protocol";

interface PendingRequest {
  resolve: (value: unknown) => void;
  reject: (err: Error) => void;
  timer: ReturnType<typeof setTimeout>;
}

interface PendingPermission {
  requestId: JSONRPCID;
  options?: Array<{ optionId?: string; kind?: string; name?: string }>;
}

export interface ACPClientOptions {
  command: string[];
  cwd: string;
  env?: Record<string, string>;
  context: Omit<RuntimeEventContext, "provider_session_id">;
  onEvent: EmitEventFn;
  onTurnCompleted: TurnCompletedFn;
  requestTimeoutMs?: number;
}

/**
 * Normalize an ACP `session/update` notification payload into zero or more
 * Tandock standard events. Exported as a pure function for unit testing.
 */
export function normalizeACPUpdate(params: Record<string, unknown>): StandardEvent[] {
  const update = (params.update as Record<string, unknown> | undefined) ?? params;
  const kind = String(update.sessionUpdate ?? update.type ?? "");
  const events: StandardEvent[] = [];

  if (kind === "agent_message_chunk" || kind === "text_delta") {
    const content = update.content as Record<string, unknown> | string | undefined;
    const text =
      typeof content === "string"
        ? content
        : typeof content?.text === "string"
          ? content.text
          : typeof update.delta === "string"
            ? update.delta
            : "";
    if (text) {
      events.push({ type: "text.delta", delta: text });
    }
    return events;
  }

  if (kind === "agent_thought_chunk" || kind === "thinking_delta") {
    const content = update.content as Record<string, unknown> | string | undefined;
    const text =
      typeof content === "string"
        ? content
        : typeof content?.text === "string"
          ? content.text
          : typeof update.delta === "string"
            ? update.delta
            : "";
    if (text) {
      events.push({ type: "thinking.delta", delta: text });
    }
    return events;
  }

  if (kind === "tool_call") {
    const callId = String(update.toolCallId ?? update.call_id ?? crypto.randomUUID());
    const name = String(update.title ?? update.name ?? update.kind ?? "tool");
    const rawInput =
      typeof update.rawInput === "object" && update.rawInput !== null
        ? (update.rawInput as Record<string, unknown>)
        : undefined;
    events.push({
      type: "tool.call",
      call_id: callId,
      name,
      summary: String(update.title ?? name),
      input: rawInput,
    });
    return events;
  }

  if (kind === "tool_call_update") {
    const callId = String(update.toolCallId ?? update.call_id ?? "");
    const status = String(update.status ?? "");
    if (status === "completed" || status === "failed" || status === "error") {
      const ok = status === "completed";
      let summary = String(update.title ?? (ok ? "completed" : "failed"));
      let diff: string | undefined;
      if (Array.isArray(update.content)) {
        for (const item of update.content) {
          if (typeof item === "object" && item !== null) {
            const rec = item as Record<string, unknown>;
            if (rec.type === "diff" && typeof rec.newText === "string") {
              diff = String(rec.newText);
            } else if (rec.type === "content" && typeof rec.content === "object" && rec.content !== null) {
              const inner = rec.content as Record<string, unknown>;
              if (typeof inner.text === "string" && inner.text.length > 0) {
                summary = inner.text.slice(0, 300);
              }
            }
          }
        }
      }
      events.push({
        type: "tool.result",
        call_id: callId,
        ok,
        summary,
        diff,
      });
    }
    return events;
  }

  if (kind === "usage_update") {
    const inputTokens = Number(update.inputTokens ?? update.input_tokens ?? 0);
    const outputTokens = Number(update.outputTokens ?? update.output_tokens ?? 0);
    const costUsd = typeof update.costUsd === "number" ? update.costUsd : undefined;
    events.push({
      type: "usage.updated",
      input_tokens: inputTokens,
      output_tokens: outputTokens,
      cost_usd: costUsd,
    });
    return events;
  }

  return events;
}

export class ACPClient {
  private proc: Subprocess<"pipe", "pipe", "pipe"> | null = null;
  private nextId = 1;
  private pending = new Map<number, PendingRequest>();
  private pendingPermissions = new Map<string, PendingPermission>();
  private sessionId = "";
  private closed = false;
  private readonly options: ACPClientOptions;
  private readonly requestTimeoutMs: number;
  private activePromptTask: Promise<void> | null = null;

  constructor(options: ACPClientOptions) {
    this.options = options;
    this.requestTimeoutMs = options.requestTimeoutMs ?? 15_000;
  }

  get providerSessionId(): string {
    return this.sessionId;
  }

  private get eventContext(): RuntimeEventContext {
    return {
      ...this.options.context,
      provider_session_id: this.sessionId,
    };
  }

  async start(mode: ExecutionMode, prompt: string, resumeSessionId?: string): Promise<string> {
    this.spawnProcess();

    // 1. ACP initialize handshake
    await this.sendRequest("initialize", {
      protocolVersion: 1,
      clientCapabilities: {
        fs: { readTextFile: false, writeTextFile: false },
        terminal: false,
      },
      clientInfo: {
        name: "tandock-plugin-runtime",
        version: "0.1.0",
      },
    });

    // 2. session/new or session/load
    if (resumeSessionId) {
      try {
        await this.sendRequest("session/load", {
          sessionId: resumeSessionId,
          cwd: this.options.cwd,
          mcpServers: [],
        });
        this.sessionId = resumeSessionId;
      } catch {
        const res = (await this.sendRequest("session/new", {
          cwd: this.options.cwd,
          mcpServers: [],
        })) as Record<string, unknown>;
        this.sessionId = String(res?.sessionId ?? resumeSessionId);
      }
    } else {
      const res = (await this.sendRequest("session/new", {
        cwd: this.options.cwd,
        mcpServers: [],
      })) as Record<string, unknown>;
      this.sessionId = String(res?.sessionId ?? `acp-${crypto.randomUUID()}`);
    }

    // 3. Dispatch initial prompt asynchronously so session.start returns immediately
    this.dispatchPrompt(prompt);
    return this.sessionId;
  }

  async sendTurn(prompt: string): Promise<void> {
    if (this.closed) {
      throw new Error("ACP session is closed");
    }
    this.dispatchPrompt(prompt);
  }

  async interrupt(): Promise<void> {
    if (this.closed || !this.sessionId) return;
    this.sendNotification("session/cancel", { sessionId: this.sessionId });
  }

  async replyApproval(approvalId: string, decision: ApprovalDecision): Promise<boolean> {
    const perm = this.pendingPermissions.get(approvalId);
    if (!perm) return false;
    this.pendingPermissions.delete(approvalId);

    const outcome =
      decision === "deny"
        ? { outcome: "cancelled" }
        : {
            outcome: "selected",
            optionId: this.pickOptionId(perm.options, decision),
          };

    this.writeJSON({
      jsonrpc: "2.0",
      id: perm.requestId,
      result: { outcome },
    });
    return true;
  }

  async close(): Promise<void> {
    if (this.closed) return;
    this.closed = true;
    for (const [, req] of this.pending) {
      clearTimeout(req.timer);
      req.reject(new Error("ACP client closed"));
    }
    this.pending.clear();
    this.pendingPermissions.clear();

    if (this.proc) {
      try {
        this.proc.stdin.end();
      } catch {
        // ignore
      }
      try {
        this.proc.kill();
      } catch {
        // ignore
      }
      await Promise.race([
        this.proc.exited.catch(() => 0),
        new Promise((r) => setTimeout(r, 1000)),
      ]);
      this.proc = null;
    }
  }

  private pickOptionId(
    options: Array<{ optionId?: string; kind?: string; name?: string }> | undefined,
    decision: ApprovalDecision
  ): string {
    if (!options || options.length === 0) {
      return decision;
    }
    if (decision === "allow_session") {
      const always = options.find((o) => o.kind === "allow_always");
      if (always?.optionId) return always.optionId;
    }
    const once = options.find((o) => o.kind === "allow_once");
    if (once?.optionId) return once.optionId;
    return options[0]?.optionId ?? decision;
  }

  private dispatchPrompt(prompt: string): void {
    this.activePromptTask = this.sendRequest(
      "session/prompt",
      {
        sessionId: this.sessionId,
        prompt: [{ type: "text", text: prompt }],
      },
      10 * 60 * 1000
    )
      .then((res) => {
        const rec = (res as Record<string, unknown>) ?? {};
        const stopReason = String(rec.stopReason ?? "end_turn");
        const exitStatus = stopReason === "cancelled" ? "interrupted" : "passed";
        this.options.onTurnCompleted(this.eventContext, {
          exit_status: exitStatus,
          summary: `ACP turn finished (${stopReason})`,
        });
      })
      .catch((err) => {
        if (this.closed) return;
        this.options.onTurnCompleted(this.eventContext, {
          exit_status: "failed",
          summary: err instanceof Error ? err.message : String(err),
        });
      });
  }

  private spawnProcess(): void {
    const mergedEnv: Record<string, string> = {};
    for (const [k, v] of Object.entries(process.env)) {
      if (typeof v === "string") mergedEnv[k] = v;
    }
    if (this.options.env) {
      Object.assign(mergedEnv, this.options.env);
    }

    this.proc = Bun.spawn(this.options.command, {
      cwd: this.options.cwd,
      env: mergedEnv,
      stdin: "pipe",
      stdout: "pipe",
      stderr: "pipe",
    });

    this.readStdout(this.proc.stdout);
    this.drainStderr(this.proc.stderr);
  }

  private async readStdout(stream: ReadableStream<Uint8Array>): Promise<void> {
    const reader = stream.getReader();
    const decoder = new TextDecoder();
    let buffer = "";
    try {
      while (true) {
        const { done, value } = await reader.read();
        if (done) break;
        buffer += decoder.decode(value, { stream: true });
        let idx: number;
        while ((idx = buffer.indexOf("\n")) !== -1) {
          const line = buffer.slice(0, idx).trim();
          buffer = buffer.slice(idx + 1);
          if (line) {
            this.handleIncomingLine(line);
          }
        }
      }
      if (buffer.trim()) {
        this.handleIncomingLine(buffer.trim());
      }
    } catch {
      // stream closed
    } finally {
      reader.releaseLock();
      for (const [, req] of this.pending) {
        clearTimeout(req.timer);
        req.reject(new Error("ACP process exited unexpectedly"));
      }
      this.pending.clear();
    }
  }

  private async drainStderr(stream: ReadableStream<Uint8Array>): Promise<void> {
    const reader = stream.getReader();
    try {
      while (true) {
        const { done } = await reader.read();
        if (done) break;
      }
    } catch {
      // ignore
    } finally {
      reader.releaseLock();
    }
  }

  private handleIncomingLine(line: string): void {
    let msg: Record<string, unknown>;
    try {
      msg = JSON.parse(line);
    } catch {
      return;
    }

    // Response to our request
    if (msg.id !== undefined && msg.method === undefined) {
      const id = Number(msg.id);
      const pending = this.pending.get(id);
      if (!pending) return;
      this.pending.delete(id);
      clearTimeout(pending.timer);
      if (msg.error) {
        const errObj = msg.error as Record<string, unknown>;
        pending.reject(new Error(String(errObj.message ?? "ACP RPC error")));
      } else {
        pending.resolve(msg.result);
      }
      return;
    }

    // Incoming request from ACP agent (e.g. session/request_permission)
    if (msg.id !== undefined && typeof msg.method === "string") {
      this.handleAgentRequest(msg.id as JSONRPCID, msg.method, (msg.params as Record<string, unknown>) ?? {});
      return;
    }

    // Incoming notification (e.g. session/update)
    if (typeof msg.method === "string") {
      this.handleAgentNotification(msg.method, (msg.params as Record<string, unknown>) ?? {});
    }
  }

  private handleAgentRequest(id: JSONRPCID, method: string, params: Record<string, unknown>): void {
    if (method === "session/request_permission") {
      const approvalId = `acp-perm-${crypto.randomUUID()}`;
      const toolCall = (params.toolCall as Record<string, unknown>) ?? {};
      const options = Array.isArray(params.options)
        ? (params.options as Array<{ optionId?: string; kind?: string; name?: string }>)
        : undefined;

      this.pendingPermissions.set(approvalId, { requestId: id, options });
      this.options.onEvent(this.eventContext, {
        type: "approval.request",
        approval_id: approvalId,
        title: String(toolCall.title ?? "Agent permission request"),
        command: typeof toolCall.rawInput === "string" ? toolCall.rawInput : undefined,
        risk: "medium",
      });
      return;
    }

    this.writeJSON({
      jsonrpc: "2.0",
      id,
      error: { code: -32601, message: `Unsupported client method: ${method}` },
    });
  }

  private handleAgentNotification(method: string, params: Record<string, unknown>): void {
    if (method === "session/update") {
      const events = normalizeACPUpdate(params);
      for (const event of events) {
        this.options.onEvent(this.eventContext, event);
      }
    }
  }

  private sendRequest(
    method: string,
    params: Record<string, unknown>,
    timeoutMs?: number
  ): Promise<unknown> {
    if (!this.proc || this.closed) {
      return Promise.reject(new Error("ACP process is not running"));
    }
    const id = this.nextId++;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pending.delete(id);
        reject(new Error(`ACP request '${method}' timed out`));
      }, timeoutMs ?? this.requestTimeoutMs);
      this.pending.set(id, { resolve, reject, timer });
      this.writeJSON({ jsonrpc: "2.0", id, method, params });
    });
  }

  private sendNotification(method: string, params: Record<string, unknown>): void {
    if (!this.proc || this.closed) return;
    this.writeJSON({ jsonrpc: "2.0", method, params });
  }

  private writeJSON(payload: unknown): void {
    if (!this.proc) return;
    this.proc.stdin.write(JSON.stringify(payload) + "\n");
  }
}
