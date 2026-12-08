// Mock ACP CLI process speaking JSON-RPC 2.0 over stdio
const args = process.argv.slice(2);
const minimalMode = args.includes("--minimal") || process.env.MOCK_ACP_CAPABILITIES === "minimal";
const configOnlyMode =
  args.includes("--config-only") || process.env.MOCK_ACP_CAPABILITIES === "config_only";

let cancelled = false;
let permissionResolver: ((outcome: unknown) => void) | null = null;
let nextServerReqId = 100;
let capturedInitCaps: Record<string, unknown> | null = null;
let currentModeId = "default";
let currentModelId = "gemini-4-neon-high";
const rpcLog: Array<{ method: string; params: Record<string, unknown> }> = [];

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

  if (text.includes("REPORT_STATE")) {
    sendUpdate(sessionId, {
      sessionUpdate: "agent_message_chunk",
      content: {
        type: "text",
        text: `STATE:${JSON.stringify({
          argv: args,
          clientCapabilities: capturedInitCaps,
          currentModeId,
          currentModelId,
          rpcLog,
        })}`,
      },
    });
  }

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
        capturedInitCaps = (params.clientCapabilities as Record<string, unknown>) ?? null;
        writeJSON({
          jsonrpc: "2.0",
          id,
          result: { protocolVersion: 1, agentCapabilities: { loadSession: true } },
        });
      } else if (method === "session/new" && id !== undefined) {
        if (minimalMode) {
          writeJSON({ jsonrpc: "2.0", id, result: { sessionId: "acp-sess-1" } });
        } else if (configOnlyMode) {
          writeJSON({
            jsonrpc: "2.0",
            id,
            result: {
              sessionId: "acp-sess-1",
              configOptions: [
                {
                  id: "mode",
                  category: "mode",
                  currentValue: currentModeId,
                  options: [{ value: "default" }, { value: "accept-edits" }, { value: "auto" }, { value: "plan" }],
                },
                {
                  id: "model",
                  category: "model",
                  currentValue: "gemini-4-neon",
                  options: [{ value: "gemini-4-neon" }, { value: "gemini-4-carbon" }],
                },
              ],
            },
          });
        } else {
          writeJSON({
            jsonrpc: "2.0",
            id,
            result: {
              sessionId: "acp-sess-1",
              modes: {
                currentModeId,
                availableModes: [
                  { id: "default", name: "Default" },
                  { id: "accept-edits", name: "Accept edits" },
                  { id: "auto", name: "Auto" },
                  { id: "plan", name: "Plan" },
                ],
              },
              models: {
                currentModelId,
                availableModels: [
                  { modelId: "gemini-4-neon-high", name: "Gemini 4 Neon (High)" },
                  { modelId: "gemini-4-carbon-medium", name: "Gemini 4 Carbon (Medium)" },
                  { modelId: "claude-sonnet-5-5-medium", name: "Claude Sonnet 5.5 (Medium)" },
                ],
              },
              configOptions: [
                {
                  id: "model",
                  category: "model",
                  currentValue: "gemini-4-neon",
                  options: [{ value: "gemini-4-neon" }, { value: "gemini-4-carbon" }],
                },
                {
                  id: "mode",
                  category: "mode",
                  currentValue: currentModeId,
                  options: [{ value: "default" }, { value: "accept-edits" }, { value: "auto" }, { value: "plan" }],
                },
              ],
            },
          });
        }
      } else if (method === "session/load" && id !== undefined) {
        writeJSON({ jsonrpc: "2.0", id, result: { ok: true } });
      } else if (method === "session/set_mode" && id !== undefined) {
        rpcLog.push({ method, params });
        if (minimalMode || configOnlyMode) {
          writeJSON({
            jsonrpc: "2.0",
            id,
            error: { code: -32601, message: "Method not found: session/set_mode" },
          });
        } else {
          currentModeId = String(params.modeId ?? currentModeId);
          writeJSON({ jsonrpc: "2.0", id, result: {} });
        }
      } else if (method === "session/set_model" && id !== undefined) {
        rpcLog.push({ method, params });
        if (minimalMode || configOnlyMode) {
          writeJSON({
            jsonrpc: "2.0",
            id,
            error: { code: -32601, message: "Method not found: session/set_model" },
          });
        } else {
          currentModelId = String(params.modelId ?? currentModelId);
          writeJSON({ jsonrpc: "2.0", id, result: {} });
        }
      } else if (method === "session/set_config_option" && id !== undefined) {
        rpcLog.push({ method, params });
        if (minimalMode) {
          writeJSON({
            jsonrpc: "2.0",
            id,
            error: { code: -32601, message: "Method not found: session/set_config_option" },
          });
        } else {
          const configId = String(params.configId ?? "");
          const value = String(params.value ?? "");
          if (configId === "mode") currentModeId = value;
          if (configId === "model") currentModelId = value;
          writeJSON({ jsonrpc: "2.0", id, result: { configOptions: [] } });
        }
      } else if (method === "session/prompt" && id !== undefined) {
        void handlePrompt(id, params);
      } else if (method === "session/cancel") {
        cancelled = true;
      } else if (id !== undefined) {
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
