// Mock Level-2 adapter_stdio plugin for unit & Swift integration tests
const pendingApprovals = new Map<string, (decision: string) => void>();
let activeTimer: ReturnType<typeof setTimeout> | null = null;
let sessionCounter = 0;

function writeJSON(obj: unknown): void {
  process.stdout.write(JSON.stringify(obj) + "\n");
}

function emitEvent(event: Record<string, unknown>): void {
  writeJSON({ jsonrpc: "2.0", method: "event.emit", params: { event } });
}

function emitCompleted(
  providerSessionId: string,
  exitStatus: "passed" | "failed" | "interrupted",
  summary: string
): void {
  writeJSON({
    jsonrpc: "2.0",
    method: "turn.completed",
    params: { provider_session_id: providerSessionId, exit_status: exitStatus, summary },
  });
}

async function runMockTurn(sessionId: string, prompt: string): Promise<void> {
  emitEvent({ type: "thinking.delta", delta: "Analyzing task prompt..." });
  emitEvent({
    type: "tool.call",
    call_id: "call-1",
    name: "read_file",
    summary: "Read Package.swift",
    input: { path: "Package.swift" },
  });
  emitEvent({
    type: "tool.result",
    call_id: "call-1",
    ok: true,
    summary: "Read 106 lines",
  });

  if (prompt.includes("APPROVE_ME")) {
    const approvalId = `appr-${sessionId}`;
    const decision = await new Promise<string>((resolve) => {
      pendingApprovals.set(approvalId, resolve);
      emitEvent({
        type: "approval.request",
        approval_id: approvalId,
        title: "Run verification command",
        command: "swift test",
        risk: "medium",
      });
    });
    emitEvent({ type: "text.delta", delta: `Approval decision=${decision}. ` });
    if (decision === "deny") {
      emitCompleted(sessionId, "failed", "Denied by user");
      return;
    }
  }

  if (prompt.includes("SLEEP_TURN")) {
    await new Promise<void>((resolve) => {
      activeTimer = setTimeout(() => {
        activeTimer = null;
        emitEvent({ type: "text.delta", delta: "Completed after sleep" });
        emitCompleted(sessionId, "passed", "Slept and passed");
        resolve();
      }, 5000);
    });
    return;
  }

  emitEvent({ type: "text.delta", delta: `Mock adapter handled: ${prompt}` });
  emitEvent({ type: "usage.updated", input_tokens: 120, output_tokens: 45, cost_usd: 0.002 });
  emitCompleted(sessionId, "passed", "Mock turn completed");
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
      let req: Record<string, unknown>;
      try {
        req = JSON.parse(line);
      } catch {
        continue;
      }

      const id = req.id ?? null;
      const method = String(req.method ?? "");
      const params = (req.params as Record<string, unknown>) ?? {};

      if (method === "adapter.init") {
        writeJSON({ jsonrpc: "2.0", id, result: { ok: true, adapter: "mock-adapter" } });
      } else if (method === "session.start") {
        sessionCounter++;
        const sid = `mock-sess-${sessionCounter}`;
        writeJSON({ jsonrpc: "2.0", id, result: { provider_session_id: sid } });
        void runMockTurn(sid, String(params.prompt ?? ""));
      } else if (method === "session.resume") {
        const sid = String(params.provider_session_id ?? `mock-sess-resumed`);
        writeJSON({ jsonrpc: "2.0", id, result: { provider_session_id: sid } });
        void runMockTurn(sid, String(params.prompt ?? ""));
      } else if (method === "turn.send") {
        const sid = String(params.provider_session_id ?? "");
        writeJSON({ jsonrpc: "2.0", id, result: { ok: true } });
        void runMockTurn(sid, String(params.prompt ?? ""));
      } else if (method === "turn.interrupt") {
        const sid = String(params.provider_session_id ?? "");
        if (activeTimer) {
          clearTimeout(activeTimer);
          activeTimer = null;
        }
        writeJSON({ jsonrpc: "2.0", id, result: { ok: true } });
        emitCompleted(sid, "interrupted", "Interrupted by host");
      } else if (method === "approval.reply") {
        const aid = String(params.approval_id ?? "");
        const decision = String(params.decision ?? "deny");
        const resolver = pendingApprovals.get(aid);
        if (resolver) {
          pendingApprovals.delete(aid);
          resolver(decision);
          writeJSON({ jsonrpc: "2.0", id, result: { accepted: true } });
        } else {
          writeJSON({ jsonrpc: "2.0", id, result: { accepted: false } });
        }
      } else if (method === "adapter.shutdown") {
        writeJSON({ jsonrpc: "2.0", id, result: { ok: true } });
        setTimeout(() => process.exit(0), 10);
      } else {
        writeJSON({
          jsonrpc: "2.0",
          id,
          error: { code: -32601, message: `Method not found: ${method}` },
        });
      }
    }
  }
}

void main();
