import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const workerRoot = join(import.meta.dir, "..", "..", "..");
const wrangler = join(workerRoot, "node_modules", "wrangler", "bin", "wrangler.js");
const startupDeadlineMs = 60_000;

export const apiToken = "test-token";

export type RunningWorker = {
  url: string;
  sql: (statement: string) => Promise<void>;
  rows: (statement: string) => Promise<Record<string, unknown>[]>;
  stop: () => Promise<void>;
};

async function wranglerOnce(args: string[]): Promise<string> {
  const child = Bun.spawn(["node", wrangler, ...args], {
    cwd: workerRoot,
    env: { ...process.env, WRANGLER_SEND_METRICS: "false", CI: "true" },
    stdin: "ignore",
    stdout: "pipe",
    stderr: "pipe",
  });
  const [out, err, code] = await Promise.all([new Response(child.stdout).text(), new Response(child.stderr).text(), child.exited]);
  if (code !== 0) throw new Error(`wrangler ${args.join(" ")} exited ${code}\n${out}${err}`);
  return out;
}

function freePort(): number {
  const listener = Bun.listen({ hostname: "127.0.0.1", port: 0, socket: { data() {} } });
  const { port } = listener;
  listener.stop(true);
  return port;
}

async function drain(stream: ReadableStream<Uint8Array>, into: string[]): Promise<void> {
  const decoder = new TextDecoder();
  for await (const chunk of stream) into.push(decoder.decode(chunk, { stream: true }));
}

export async function startWorker(vars: Record<string, string> = {}): Promise<RunningWorker> {
  const persistTo = mkdtempSync(join(tmpdir(), "shipline-worker-"));
  const local = ["--local", "--persist-to", persistTo];
  await wranglerOnce(["d1", "migrations", "apply", "shipline", ...local]);
  const sql = async (statement: string) => {
    await wranglerOnce(["d1", "execute", "shipline", ...local, "--command", statement]);
  };
  const rows = async (statement: string) => {
    const [result] = JSON.parse(await wranglerOnce(["d1", "execute", "shipline", ...local, "--json", "--command", statement])) as { results: Record<string, unknown>[] }[];
    return result?.results ?? [];
  };
  const port = freePort();
  const child = Bun.spawn(
    [
      "node",
      wrangler,
      "dev",
      "--ip",
      "127.0.0.1",
      "--port",
      String(port),
      "--inspector-port",
      String(freePort()),
      "--persist-to",
      persistTo,
      "--show-interactive-dev-session=false",
      "--test-scheduled",
      "--var",
      `SHIPLINE_API_TOKEN:${apiToken}`,
      ...Object.entries(vars).flatMap(([name, value]) => ["--var", `${name}:${value}`]),
    ],
    {
      cwd: workerRoot,
      env: { ...process.env, WRANGLER_SEND_METRICS: "false", CI: "true" },
      stdin: "ignore",
      stdout: "pipe",
      stderr: "pipe",
    }
  );

  const output: string[] = [];
  const drained = Promise.all([drain(child.stdout, output), drain(child.stderr, output)]);
  const stop = async () => {
    child.kill();
    await child.exited;
    await drained;
    rmSync(persistTo, { recursive: true, force: true });
  };

  const url = `http://127.0.0.1:${port}`;
  const deadline = Date.now() + startupDeadlineMs;
  while (Date.now() < deadline && child.exitCode === null) {
    try {
      if ((await fetch(`${url}/health`)).ok) return { url, sql, rows, stop };
    } catch {}
    await Bun.sleep(250);
  }

  const exitCode = child.exitCode;
  await stop();
  throw new Error(`wrangler dev did not answer /health (exit code ${exitCode})\n${output.join("")}`);
}
