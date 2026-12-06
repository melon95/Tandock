import type { Subprocess } from "bun";
import { resolve } from "node:path";
import type {
  ApprovalDecision,
  EmitEventFn,
  ExecutionMode,
  RuntimeEventContext,
  StandardEvent,
  TurnCompletedFn,
} from "./protocol";

interface PendingRequest {
  resolve: (value: unknown) => void;
  reject: (err: Error) => void;
  timer: ReturnType<typeof setTimeout>;
}

export interface AdapterClientOptions {
  command: string[];
  pluginDirectory: string;
  cwd: string;
  env?: Record<string, string>;
  context: Omit<RuntimeEventContext, "provider_session_id">;
  onEvent: EmitEventFn;
  onTurnCompleted: TurnCompletedFn;
  requestTimeoutMs?: number;
}

export function resolveAdapterCommand(command: string[], pluginDirectory: string): string[] {
  return command.map((token, idx) => {
    if (idx === 0 && token === "bun") {
      return process.execPath;
    }
    if (token.startsWith("./") || token.startsWith("../")) {
      return resolve(pluginDirectory, token);
    }
    return token;
  });
}

export class AdapterStdioClient {
  private proc: Subprocess<"pipe", "pipe", "pipe"> | null = null;
  private nextId = 1;
  private pending = new Map<number, PendingRequest>();
  private sessionId = "";
  private closed = false;
  private readonly options: AdapterClientOptions;
  private readonly requestTimeoutMs: number;

  constructor(options: AdapterClientOptions) {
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

  async start(params: {
    mode: ExecutionMode;
    model?: string;
    prompt: string;
    resumeSessionId?: string;
  }): Promise<string> {
    this.spawnProcess();

    // 1. Handshake
    await this.sendRequest("adapter.init", {
      plugin_id: this.options.context.plugin_id,
      plugin_dir: this.options.pluginDirectory,
    });

    // 2. Start or resume session
    if (params.resumeSessionId) {
      const res = (await this.sendRequest("session.resume", {
        provider_session_id: params.resumeSessionId,
        cwd: this.options.cwd,
        mode: params.mode,
        model: params.model,
        prompt: params.prompt,
      })) as Record<string, unknown>;
      this.sessionId = String(res?.provider_session_id ?? params.resumeSessionId);
    } else {
      const res = (await this.sendRequest("session.start", {
        cwd: this.options.cwd,
        mode: params.mode,
        model: params.model,
        prompt: params.prompt,
      })) as Record<string, unknown>;
      this.sessionId = String(res?.provider_session_id ?? `adapter-${crypto.randomUUID()}`);
    }

    return this.sessionId;
  }

  async sendTurn(prompt: string): Promise<void> {
    await this.sendRequest("turn.send", {
      provider_session_id: this.sessionId,
      prompt,
    });
  }

  async interrupt(): Promise<void> {
    if (this.closed) return;
    try {
      await this.sendRequest("turn.interrupt", {
        provider_session_id: this.sessionId,
      });
    } catch {
      // best effort
    }
  }

  async replyApproval(approvalId: string, decision: ApprovalDecision): Promise<boolean> {
    if (this.closed) return false;
    const res = (await this.sendRequest("approval.reply", {
      provider_session_id: this.sessionId,
      approval_id: approvalId,
      decision,
    })) as Record<string, unknown> | undefined;
    return res?.accepted !== false;
  }

  async close(): Promise<void> {
    if (this.closed) return;
    this.closed = true;

    if (this.proc) {
      try {
        this.writeJSON({
          jsonrpc: "2.0",
          id: this.nextId++,
          method: "adapter.shutdown",
          params: {},
        });
        this.proc.stdin.end();
      } catch {
        // ignore
      }
      await Promise.race([
        this.proc.exited.catch(() => 0),
        new Promise((r) => setTimeout(r, 600)),
      ]);
      try {
        this.proc.kill();
      } catch {
        // ignore
      }
      this.proc = null;
    }

    for (const [, req] of this.pending) {
      clearTimeout(req.timer);
      req.reject(new Error("Adapter client closed"));
    }
    this.pending.clear();
  }

  private spawnProcess(): void {
    const mergedEnv: Record<string, string> = {};
    for (const [k, v] of Object.entries(process.env)) {
      if (typeof v === "string") mergedEnv[k] = v;
    }
    if (this.options.env) {
      Object.assign(mergedEnv, this.options.env);
    }

    const cmd = resolveAdapterCommand(this.options.command, this.options.pluginDirectory);
    this.proc = Bun.spawn(cmd, {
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
      // closed
    } finally {
      reader.releaseLock();
      for (const [, req] of this.pending) {
        clearTimeout(req.timer);
        req.reject(new Error("Adapter process exited unexpectedly"));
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

    if (msg.id !== undefined && msg.method === undefined) {
      const id = Number(msg.id);
      const pending = this.pending.get(id);
      if (!pending) return;
      this.pending.delete(id);
      clearTimeout(pending.timer);
      if (msg.error) {
        const errObj = msg.error as Record<string, unknown>;
        pending.reject(new Error(String(errObj.message ?? "Adapter RPC error")));
      } else {
        pending.resolve(msg.result);
      }
      return;
    }

    if (typeof msg.method === "string") {
      const params = (msg.params as Record<string, unknown>) ?? {};
      if (msg.method === "event.emit") {
        const event = (params.event as StandardEvent | undefined) ?? (params as unknown as StandardEvent);
        if (event && typeof event.type === "string") {
          this.options.onEvent(this.eventContext, event);
        }
      } else if (msg.method === "turn.completed") {
        const rawStatus = String(params.exit_status ?? "passed");
        const exitStatus: "passed" | "failed" | "interrupted" =
          rawStatus === "failed" || rawStatus === "interrupted" ? rawStatus : "passed";
        this.options.onTurnCompleted(this.eventContext, {
          exit_status: exitStatus,
          summary: String(params.summary ?? ""),
        });
      }
    }
  }

  private sendRequest(method: string, params: Record<string, unknown>): Promise<unknown> {
    if (!this.proc || this.closed) {
      return Promise.reject(new Error("Adapter process is not running"));
    }
    const id = this.nextId++;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pending.delete(id);
        reject(new Error(`Adapter request '${method}' timed out`));
      }, this.requestTimeoutMs);
      this.pending.set(id, { resolve, reject, timer });
      this.writeJSON({ jsonrpc: "2.0", id, method, params });
    });
  }

  private writeJSON(payload: unknown): void {
    if (!this.proc) return;
    this.proc.stdin.write(JSON.stringify(payload) + "\n");
  }
}
