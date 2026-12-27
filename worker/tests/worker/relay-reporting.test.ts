import { expect, test } from "bun:test";
import worker from "../../dist/Main.js";
import { ExportingD1 } from "./support/exporting-d1";
import { reportedException, startSink } from "./support/sink";
import { apiToken } from "./support/worker";

const replay = `
  Bun.sleep = async ms => { if (ms !== 15000) process.exit(1) };
  const online = globalThis.fetch;
  globalThis.fetch = async () => {
    globalThis.fetch = online;
    throw new Error("private network failure");
  };
  await import("../../../relay/relay.ts");
`;

test("the relay reports a failed poll and a failed result once on reconnect", async () => {
  const postHog = startSink();
  const db = new ExportingD1();
  const env = { DB: db, SHIPLINE_API_TOKEN: apiToken, ERROR_TRACKING_HOST: postHog.url, ERROR_TRACKING_KEY: "test-project" };
  let polls = 0;
  let results = 0;
  const done = Promise.withResolvers<void>();
  const service = Bun.serve({
    hostname: "127.0.0.1",
    port: 0,
    async fetch(request) {
      const url = new URL(request.url);
      if (url.pathname === "/carrier") return new Response("private carrier page");
      if (url.pathname === "/v1/relay/results") {
        results++;
        return new Response("private failure", { status: 502 });
      }
      polls++;
      if (polls === 2) return new Response("private failure", { status: 503 });
      if (polls === 4) return new Response(null, { status: 401 });
      if (polls === 5) return Response.json({ error: { code: "INTERNAL" } }, { status: 500 });
      const work: Promise<unknown>[] = [];
      const response = await worker.fetch(new Request(url.origin + url.pathname, request), env, { waitUntil: (p: Promise<unknown>) => work.push(p) });
      await Promise.all(work);
      if (polls === 1) return Response.json({ requests: [{ id: "private-id", carrier: "gofo", tracking_number: "private-tracking" }] });
      if (polls === 6) done.resolve();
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
    expect(polls).toBeGreaterThanOrEqual(6);
    expect(results).toBe(1);
    expect(postHog.received.map((capture) => reportedException(capture).transaction)).toEqual(["relay.poll", "relay.results"]);
    for (const capture of postHog.received) {
      expect(reportedException(capture)).toMatchObject({ library: "shipline-worker", mechanism: { handled: true } });
      expect(capture.body).not.toContain("private");
      expect(capture.body).not.toContain(apiToken);
    }
  } finally {
    child.kill();
    await child.exited;
    service.stop(true);
    postHog.stop();
  }
  const logs = (await new Response(child.stdout).text()) + (await new Response(child.stderr).text());
  expect(logs).not.toContain("private");
  expect(logs).not.toContain(apiToken);
}, 10000);

test("only authenticated polls accept recognized relay failure markers", async () => {
  const sink = startSink();
  const env = { DB: new ExportingD1(), SHIPLINE_API_TOKEN: apiToken, ERROR_TRACKING_HOST: sink.url, ERROR_TRACKING_KEY: "test-project" };
  const poll = async (authorization: string, failure: string) => {
    const work: Promise<unknown>[] = [];
    const request = new Request("https://shipline.test/v1/relay/requests", { headers: { authorization, "x-shipline-relay-failure": failure } });
    const response = await worker.fetch(request, env, { waitUntil: (p: Promise<unknown>) => work.push(p) });
    await Promise.all(work);
    return response.status;
  };
  try {
    expect(await poll("", "poll")).toBe(401);
    expect(await poll(`Bearer ${apiToken}`, "private text")).toBe(200);
    expect(sink.received).toEqual([]);
  } finally {
    sink.stop();
  }
});
