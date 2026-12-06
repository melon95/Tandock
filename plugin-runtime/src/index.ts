import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { JSONRPC_ERROR_CODES, type JSONRPCNotification, type JSONRPCRequest } from "./protocol";
import { PluginRuntimeHost } from "./runtime";

function parseCLIArgs(argv: string[]): { builtinDir?: string; userDir?: string } {
  let builtinDir: string | undefined;
  let userDir: string | undefined;
  for (let i = 0; i < argv.length; i++) {
    if (argv[i] === "--builtin-plugins" && i + 1 < argv.length) {
      builtinDir = argv[i + 1];
      i++;
    } else if (argv[i] === "--user-plugins" && i + 1 < argv.length) {
      userDir = argv[i + 1];
      i++;
    }
  }
  if (!builtinDir) {
    const here = dirname(fileURLToPath(import.meta.url));
    builtinDir = resolve(here, "../builtin-plugins");
  }
  return { builtinDir, userDir };
}

function writeLine(obj: unknown): void {
  process.stdout.write(JSON.stringify(obj) + "\n");
}

async function main(): Promise<void> {
  const { builtinDir, userDir } = parseCLIArgs(process.argv.slice(2));
  let exitAfterFlush = false;

  const host = new PluginRuntimeHost({
    builtinPluginsDir: builtinDir,
    userPluginsDir: userDir,
    onNotification: (notification: JSONRPCNotification) => {
      writeLine(notification);
    },
    onShutdownRequested: () => {
      exitAfterFlush = true;
    },
  });

  const handleSignal = async () => {
    await host.shutdown();
    process.exit(0);
  };
  process.on("SIGTERM", handleSignal);
  process.on("SIGINT", handleSignal);

  const decoder = new TextDecoder();
  let buffer = "";

  const processLine = async (line: string): Promise<void> => {
    let req: JSONRPCRequest;
    try {
      req = JSON.parse(line);
    } catch (err) {
      writeLine({
        jsonrpc: "2.0",
        id: null,
        error: {
          code: JSONRPC_ERROR_CODES.PARSE_ERROR,
          message: `Parse error: ${err instanceof Error ? err.message : String(err)}`,
        },
      });
      return;
    }

    const response = await host.handleRequest(req);
    writeLine(response);
    if (exitAfterFlush) {
      setTimeout(() => process.exit(0), 10);
    }
  };

  for await (const chunk of Bun.stdin.stream()) {
    buffer += decoder.decode(chunk, { stream: true });
    let idx: number;
    while ((idx = buffer.indexOf("\n")) !== -1) {
      const line = buffer.slice(0, idx).trim();
      buffer = buffer.slice(idx + 1);
      if (line.length > 0) {
        // Dispatch concurrently so long-running RPCs don't block interrupt/approval
        void processLine(line);
      }
    }
  }

  if (buffer.trim().length > 0) {
    await processLine(buffer.trim());
  }

  await host.shutdown();
  process.exit(0);
}

main().catch((err) => {
  process.stderr.write(`[tandock-plugin-runtime] fatal: ${err instanceof Error ? err.stack : String(err)}\n`);
  process.exit(1);
});
