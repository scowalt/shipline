import { expect, test } from "bun:test";
import worker from "../../dist/Main.js";
import { ExportingD1 } from "./support/exporting-d1";
import { reportedException, startSink } from "./support/sink";
import { apiToken } from "./support/worker";

const replay = `
  const sleep = Bun.sleep;
  Bun.sleep = ms => ms === 15000 ? sleep(10) : process.exit(1);
  const online = globalThis.fetch;
  let offline = true;
  globalThis.fetch = async (...args) => {
    if (offline) {
      offline = false;
      throw new Error("private network failure");
    }
    const response = await online(...args);
    if (response.headers.has("drop-reply")) throw new Error("private connection lost");
    return response;
  };
  await import("../../../relay/relay.ts");
`;

async function forward(request: Request, sink: string) {
  const work: Promise<unknown>[] = [];
  const env = { DB: new ExportingD1(), SHIPLINE_API_TOKEN: apiToken, ERROR_TRACKING_HOST: sink, ERROR_TRACKING_KEY: "test-project" };
  const response: Response = await worker.fetch(request, env, { waitUntil: (p: Promise<unknown>) => work.push(p) });
  await Promise.all(work);
  return response;
}

test("the relay reports each interruption once despite lost replies and intermediary errors", async () => {
  const sink = startSink();
  let polls = 0;
  let results = 0;
  let notices = 0;
  const done = Promise.withResolvers<void>();
  const service = Bun.serve({
    hostname: "127.0.0.1",
    port: 0,
    async fetch(request) {
      const url = new URL(request.url);
      if (url.pathname === "/carrier") return new Response("private carrier page");
      if (url.pathname === "/v1/relay/results") {
        results++;
        return Response.json({ error: "private gateway error" }, { status: 500 });
      }
      if (url.pathname === "/v1/relay/failures") {
        notices++;
        const response = await forward(request, sink.url);
        if (notices === 1) return new Response(null, { status: 502 });
        if (notices === 2) response.headers.set("drop-reply", "yes");
        return response;
      }
      polls++;
      if (polls === 2) return new Response("private failure", { status: 503 });
      if (polls === 5) return new Response("<html>private error</html>");
      if (polls === 7) return new Response(null, { status: 401 });
      if (polls === 8) return Response.json({ error: { code: "INTERNAL", message: "Internal Server Error" } }, { status: 500 });
      if (polls === 10) return Response.json({ error: "private gateway error" }, { status: 500 });
      const response = await forward(new Request(url.origin + url.pathname, request), sink.url);
      if (polls === 1) return Response.json({ requests: [{ id: "private-id", carrier: "gofo", tracking_number: "private-tracking" }] });
      if (polls === 3 || polls === 4) response.headers.set("drop-reply", "yes");
      if (polls === 12) done.resolve();
      return response;
    },
  });
  const child = Bun.spawn([process.execPath, "-e", replay], {
    cwd: import.meta.dir,
    env: { SHIPLINE_API_TOKEN: apiToken, SHIPLINE_WORKER_URL: service.url.origin, GOFO_TRACKING_URL: `${service.url.origin}/carrier` },
    stdout: "pipe",
    stderr: "pipe",
  });
  try {
    await Promise.race([done.promise, child.exited, Bun.sleep(5000)]);
    expect(polls).toBeGreaterThanOrEqual(12);
    expect(results).toBe(1);
    const received = await sink.waitFor(3);
    expect(received.map((capture) => reportedException(capture).transaction)).toEqual(["relay.poll", "relay.results", "relay.poll"]);
    expect(notices).toBe(3);
    for (const capture of sink.received) {
      expect(reportedException(capture)).toMatchObject({ library: "shipline-worker", mechanism: { handled: true } });
      expect(capture.body).not.toContain("private");
      expect(capture.body).not.toContain(apiToken);
    }
  } finally {
    child.kill();
    await child.exited;
    service.stop(true);
    sink.stop();
  }
  const logs = (await new Response(child.stdout).text()) + (await new Response(child.stderr).text());
  expect(logs).not.toContain("private");
  expect(logs).not.toContain(apiToken);
  expect(logs.match(/Relay report failed/g)).toHaveLength(2);
}, 20000);

test("the Worker accepts only authenticated, recognized relay failure steps", async () => {
  const sink = startSink();
  const notice = async (authorization: string, step: string) => {
    const request = new Request("https://shipline.test/v1/relay/failures", { method: "POST", headers: { authorization, "x-shipline-relay-failure": step } });
    return (await forward(request, sink.url)).status;
  };
  try {
    expect(await notice("", "poll")).toBe(401);
    expect(await notice(`Bearer ${apiToken}`, "private text")).toBe(400);
    expect(sink.received).toEqual([]);
  } finally {
    sink.stop();
  }
});
