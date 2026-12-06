import type { Subprocess } from "bun";
import { parseCodexStreamLine } from "../../src/parsers/codex-parser";

interface SessionState {
  id: string;
  cwd: string;
  mode: string;
  model?: string;
  threadId?: string;
  activeProc?: Subprocess<"pipe", "pipe", "pipe">;
  interrupted?: boolean;
}

const sessions = new Map<string, SessionState>();

function writeJSON(payload: unknown): void {
  process.stdout.write(JSON.stringify(payload) + "\n");
}

function emitEvent(event: unknown): void {
  writeJSON({
    jsonrpc: "2.0",
    method: "event.emit",
    params: { event },
  });
}

function emitCompleted(
  providerSessionId: string,
  exitStatus: "passed" | "failed" | "interrupted",
  summary: string
): void {
  writeJSON({
    jsonrpc: "2.0",
    method: "turn.completed",
    params: {
      provider_session_id: providerSessionId,
      exit_status: exitStatus,
      summary,
    },
  });
}

function buildCodexArgs(session: SessionState, prompt: string): string[] {
  const args = ["exec"];
  if (session.threadId) {
    args.push("resume", session.threadId);
  }
  args.push("--json");
  if (session.model) {
    args.push("-m", session.model);
  }
  if (session.mode === "read_only") {
    args.push("--sandbox", "read-only");
  } else if (session.mode === "workspace_write") {
    args.push("--sandbox", "workspace-write");
  } else if (session.mode === "full_access") {
    args.push("--sandbox", "danger-full-access");
  }
  args.push(prompt);
  return args;
}

function runTurn(session: SessionState, prompt: string): void {
  session.interrupted = false;
  const binary = process.env.TANDOCK_CODEX_BIN || "codex";
  const args = buildCodexArgs(session, prompt);

  const proc = Bun.spawn([binary, ...args], {
    cwd: session.cwd,
    stdin: "pipe",
    stdout: "pipe",
    stderr: "pipe",
  });
  session.activeProc = proc;

  void (async () => {
    const reader = proc.stdout.getReader();
    const decoder = new TextDecoder();
    let buffer = "";
    let emittedCompleted = false;

    const handleLine = (line: string) => {
      const parsed = parseCodexStreamLine(line);
      if (parsed.threadId) {
        session.threadId = parsed.threadId;
      }
      for (const ev of parsed.events) {
        emitEvent(ev);
      }
      if (parsed.completed) {
        emittedCompleted = true;
        emitCompleted(session.id, parsed.completed.exit_status, parsed.completed.summary);
      }
    };

    try {
      while (true) {
        const { done, value } = await reader.read();
        if (done) break;
        buffer += decoder.decode(value, { stream: true });
        let idx: number;
        while ((idx = buffer.indexOf("\n")) !== -1) {
          const line = buffer.slice(0, idx);
          buffer = buffer.slice(idx + 1);
          handleLine(line);
        }
      }
      if (buffer.trim()) {
        handleLine(buffer);
      }
    } finally {
      reader.releaseLock();
    }

    const exitCode = await proc.exited;
    const stderrText = (await new Response(proc.stderr).text()).trim();
    if (session.activeProc === proc) {
      session.activeProc = undefined;
    }
    if (!emittedCompleted) {
      if (session.interrupted) {
        emitCompleted(session.id, "interrupted", "Codex turn interrupted");
      } else if (exitCode === 0) {
        emitCompleted(session.id, "passed", "Codex turn completed");
      } else {
        emitCompleted(
          session.id,
          "failed",
          stderrText.slice(0, 300) || `codex exited with code ${exitCode}`
        );
      }
    }
  })();
}

async function handleRequest(req: Record<string, unknown>): Promise<void> {
  const id = req.id ?? null;
  const method = String(req.method ?? "");
  const params = (req.params as Record<string, unknown>) ?? {};

  try {
    switch (method) {
      case "adapter.init": {
        writeJSON({
          jsonrpc: "2.0",
          id,
          result: {
            ok: true,
            adapter: "codex",
            capabilities: { read_only_mode: true, resume_session: true, mid_run_steer: true },
          },
        });
        return;
      }

      case "session.start": {
        const sessionId = `codex-${crypto.randomUUID()}`;
        const session: SessionState = {
          id: sessionId,
          cwd: String(params.cwd ?? process.cwd()),
          mode: String(params.mode ?? "workspace_write"),
          model: typeof params.model === "string" ? params.model : undefined,
        };
        sessions.set(sessionId, session);
        writeJSON({ jsonrpc: "2.0", id, result: { provider_session_id: sessionId } });
        runTurn(session, String(params.prompt ?? ""));
        return;
      }

      case "session.resume": {
        const sessionId = String(params.provider_session_id ?? `codex-${crypto.randomUUID()}`);
        const session: SessionState = sessions.get(sessionId) ?? {
          id: sessionId,
          cwd: String(params.cwd ?? process.cwd()),
          mode: String(params.mode ?? "workspace_write"),
          model: typeof params.model === "string" ? params.model : undefined,
          threadId: sessionId,
        };
        sessions.set(sessionId, session);
        writeJSON({ jsonrpc: "2.0", id, result: { provider_session_id: sessionId } });
        runTurn(session, String(params.prompt ?? ""));
        return;
      }

      case "turn.send": {
        const sessionId = String(params.provider_session_id ?? "");
        const session = sessions.get(sessionId);
        if (!session) {
          throw new Error(`Session not found: ${sessionId}`);
        }
        writeJSON({ jsonrpc: "2.0", id, result: { ok: true } });
        runTurn(session, String(params.prompt ?? ""));
        return;
      }

      case "turn.interrupt": {
        const sessionId = String(params.provider_session_id ?? "");
        const session = sessions.get(sessionId);
        if (session?.activeProc) {
          session.interrupted = true;
          try {
            session.activeProc.kill("SIGINT");
          } catch {
            // ignore
          }
        }
        writeJSON({ jsonrpc: "2.0", id, result: { ok: true } });
        return;
      }

      case "approval.reply": {
        writeJSON({ jsonrpc: "2.0", id, result: { accepted: true } });
        return;
      }

      case "adapter.shutdown": {
        for (const session of sessions.values()) {
          if (session.activeProc) {
            try {
              session.activeProc.kill();
            } catch {
              // ignore
            }
          }
        }
        sessions.clear();
        writeJSON({ jsonrpc: "2.0", id, result: { ok: true } });
        setTimeout(() => process.exit(0), 10);
        return;
      }

      default:
        writeJSON({
          jsonrpc: "2.0",
          id,
          error: { code: -32601, message: `Method not found: ${method}` },
        });
    }
  } catch (err) {
    writeJSON({
      jsonrpc: "2.0",
      id,
      error: { code: -32603, message: err instanceof Error ? err.message : String(err) },
    });
  }
}

async function main(): Promise<void> {
  const decoder = new TextDecoder();
  let buffer = "";
  for await (const chunk of Bun.stdin.stream()) {
    buffer += decoder.decode(chunk, { stream: true });
    let idx: number;
    while ((idx = buffer.indexOf("\n")) !== -1) {
      const line = buffer.slice(0, idx).trim();
      buffer = buffer.slice(idx + 1);
      if (!line) continue;
      try {
        await handleRequest(JSON.parse(line));
      } catch {
        // ignore malformed input
      }
    }
  }
}

void main();
