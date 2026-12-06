import type { Subprocess } from "bun";
import type { EmitEventFn, RuntimeEventContext, TurnCompletedFn } from "./protocol";

export interface PTYFallbackOptions {
  command: string[];
  cwd: string;
  env?: Record<string, string>;
  context: Omit<RuntimeEventContext, "provider_session_id">;
  onEvent: EmitEventFn;
  onTurnCompleted: TurnCompletedFn;
}

export class PTYFallbackSession {
  private proc: Subprocess<"pipe", "pipe", "pipe"> | null = null;
  private readonly sessionId: string;
  private readonly options: PTYFallbackOptions;
  private closed = false;

  constructor(options: PTYFallbackOptions) {
    this.options = options;
    this.sessionId = `pty-${crypto.randomUUID()}`;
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

  async start(prompt: string): Promise<string> {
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

    this.pumpOutput(this.proc.stdout);
    this.pumpOutput(this.proc.stderr);

    if (prompt) {
      this.proc.stdin.write(prompt + "\n");
    }

    this.proc.exited.then((code) => {
      if (this.closed) return;
      this.options.onTurnCompleted(this.eventContext, {
        exit_status: code === 0 ? "passed" : "failed",
        summary: `PTY process exited with code ${code}`,
      });
    });

    return this.sessionId;
  }

  async sendTurn(prompt: string): Promise<void> {
    if (!this.proc || this.closed) {
      throw new Error("PTY session is closed");
    }
    this.proc.stdin.write(prompt + "\n");
  }

  async interrupt(): Promise<void> {
    if (!this.proc || this.closed) return;
    try {
      this.proc.kill("SIGINT");
    } catch {
      // ignore
    }
  }

  async close(): Promise<void> {
    if (this.closed) return;
    this.closed = true;
    if (this.proc) {
      try {
        this.proc.kill();
      } catch {
        // ignore
      }
      await Promise.race([
        this.proc.exited.catch(() => 0),
        new Promise((r) => setTimeout(r, 500)),
      ]);
      this.proc = null;
    }
  }

  private async pumpOutput(stream: ReadableStream<Uint8Array>): Promise<void> {
    const reader = stream.getReader();
    try {
      while (true) {
        const { done, value } = await reader.read();
        if (done) break;
        if (value && value.length > 0) {
          this.options.onEvent(this.eventContext, {
            type: "pty.output",
            data_base64: Buffer.from(value).toString("base64"),
          });
        }
      }
    } catch {
      // closed
    } finally {
      reader.releaseLock();
    }
  }
}
