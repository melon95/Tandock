// Mock ACP CLI process speaking JSON-RPC 2.0 over stdio
let cancelled = false;
let permissionResolver: ((outcome: unknown) => void) | null = null;
let nextServerReqId = 100;

function writeJSON(obj: unknown): void {
  process.stdout.write(JSON.stringify(obj) + "\n");
}

function sendUpdate(sessionId: string, update: Record<string, unknown>): void {
  writeJSON({
    jsonrpc: "2.0",
    method: "session/update",
    params: { sessionId, update },
  });
}

async function handlePrompt(id: number | string, params: Record<string, unknown>): Promise<void> {
  cancelled = false;
  const sessionId = String(params.sessionId ?? "acp-sess-1");
  const promptArr = Array.isArray(params.prompt) ? params.prompt : [];
  const text = String((promptArr[0] as Record<string, unknown>)?.text ?? "");

  sendUpdate(sessionId, {
    sessionUpdate: "agent_thought_chunk",
    content: { type: "text", text: "Planning approach..." },
  });
  sendUpdate(sessionId, {
    sessionUpdate: "tool_call",
    toolCallId: "tc-1",
    title: "Read File",
    rawInput: { path: "README.md" },
  });
  sendUpdate(sessionId, {
    sessionUpdate: "tool_call_update",
    toolCallId: "tc-1",
    status: "completed",
    title: "Read README.md",
    content: [{ type: "content", content: { type: "text", text: "Read 42 lines" } }],
  });

  if (text.includes("NEED_APPROVAL")) {
    const permId = nextServerReqId++;
    const decision = await new Promise<unknown>((resolve) => {
      permissionResolver = resolve;
      writeJSON({
        jsonrpc: "2.0",
        id: permId,
        method: "session/request_permission",
        params: {
          sessionId,
          toolCall: { toolCallId: "tc-2", title: "Run swift test", rawInput: "swift test" },
          options: [
            { optionId: "opt-once", kind: "allow_once", name: "Allow once" },
            { optionId: "opt-always", kind: "allow_always", name: "Allow always" },
          ],
        },
      });
    });
    sendUpdate(sessionId, {
      sessionUpdate: "agent_message_chunk",
      content: { type: "text", text: `Permission outcome: ${JSON.stringify(decision)}` },
    });
  }

  if (text.includes("LONG_RUNNING")) {
    for (let i = 0; i < 40; i++) {
      if (cancelled) {
        writeJSON({ jsonrpc: "2.0", id, result: { stopReason: "cancelled" } });
        return;
      }
      await Bun.sleep(25);
    }
  }

  sendUpdate(sessionId, {
    sessionUpdate: "agent_message_chunk",
    content: { type: "text", text: `Echo: ${text}` },
  });
  writeJSON({ jsonrpc: "2.0", id, result: { stopReason: "end_turn" } });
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
      let msg: Record<string, unknown>;
      try {
        msg = JSON.parse(line);
      } catch {
        continue;
      }

      // Response to our session/request_permission
      if (msg.id !== undefined && msg.method === undefined && permissionResolver) {
        const resolver = permissionResolver;
        permissionResolver = null;
        resolver(msg.result);
        continue;
      }

      const method = String(msg.method ?? "");
      const params = (msg.params as Record<string, unknown>) ?? {};
      const id = msg.id as number | string | undefined;

      if (method === "initialize" && id !== undefined) {
        writeJSON({
          jsonrpc: "2.0",
          id,
          result: { protocolVersion: 1, agentCapabilities: { loadSession: true } },
        });
      } else if (method === "session/new" && id !== undefined) {
        writeJSON({ jsonrpc: "2.0", id, result: { sessionId: "acp-sess-1" } });
      } else if (method === "session/load" && id !== undefined) {
        writeJSON({ jsonrpc: "2.0", id, result: { ok: true } });
      } else if (method === "session/prompt" && id !== undefined) {
        void handlePrompt(id, params);
      } else if (method === "session/cancel") {
        cancelled = true;
      }
    }
  }
}

void main();
