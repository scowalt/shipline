import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { apiToken, startWorker, type RunningWorker } from "./support/worker";
import { startSink, type Sink } from "./support/sink";

const key = "test-native-project";
const report = { code: "cache_decode", platform: "ios", build: "123.4.5" };

function post(worker: RunningWorker, body: string, token = apiToken) {
  return fetch(`${worker.url}/v1/native-errors?private=fixture`, {
    method: "POST",
    headers: { "content-type": "application/json", authorization: `Bearer ${token}`, "x-private": "fixture" },
    body,
  });
}

describe("native error reports", () => {
  let sink: Sink;
  let worker: RunningWorker;

  beforeAll(async () => {
    sink = startSink();
    worker = await startWorker({ ERROR_TRACKING_HOST: sink.url, ERROR_TRACKING_KEY: key });
  }, 90_000);

  afterAll(async () => {
    await worker.stop();
    sink.stop();
  });

  test("only authenticated, bounded app reports reach the sink", async () => {
    const body = JSON.stringify(report);
    expect((await fetch(`${worker.url}/v1/native-errors`)).status).toBe(405);
    expect((await fetch(`${worker.url}/v1/native-errors`, { method: "POST", body })).status).toBe(401);
    expect((await post(worker, body, "wrong")).status).toBe(401);
    expect((await post(worker, body.padEnd(257))).status).toBe(413);
    for (const invalid of [
      "{", "null", "[]", "{}", `[${body}]`, `{"code":"cache_write",${body.slice(1)}`,
      body.replace("cache_decode", "cache_\\decode"),
      ...[
        { details: "fixture" }, { code: "other" }, { code: ["cache_read"] }, { platform: "watchos" },
        { code: "activity_registration", platform: "macos" }, { platform: null }, { build: 1 }, { build: "" }, { build: "12..3" }, { build: "1.2.3.4" },
        { build: "123\n" }, { build: "1".repeat(19) }, { build: "not-a-build" },
      ].map((fields) => JSON.stringify({ ...report, ...fields })),
    ]) {
      expect((await post(worker, invalid)).status).toBe(400);
    }
    await Bun.sleep(250);
    expect(sink.received).toEqual([]);
  });

  test("each category forwards only a fixed handled exception and app version", async () => {
    const messages = {
      cache_decode: "Could not decode saved shipments",
      cache_read: "Could not read saved shipments",
      cache_write: "Could not save shipments",
      response_decode: "Could not decode a successful response",
      push_registration: "Could not register for push updates",
      activity_registration: "Could not register a Live Activity",
    };
    let count = 0;
    for (const [code, message] of Object.entries(messages)) {
      const platform = code === "cache_decode" || code === "activity_registration" ? "ios" : "macos";
      const body = JSON.stringify({ ...report, code, platform });
      expect((await post(worker, body)).status).toBe(204);
      expect((await post(worker, body)).status).toBe(429);
      const captures = await sink.waitFor(++count);
      expect(captures).toHaveLength(count);
      const event = captures[count - 1];
      expect(event).toMatchObject({ method: "POST", path: "/i/v0/e/", query: "", authorization: null });
      expect(JSON.parse(event.body)).toEqual({
        api_key: key,
        event: "$exception",
        distinct_id: "shipline-native",
        properties: {
          $lib: "shipline-worker",
          $process_person_profile: false,
          $geoip_disable: true,
          $exception_level: "error",
          $exception_list: [{
            type: `ShiplineNative_${code}`,
            value: message,
            mechanism: { type: "native", handled: true, synthetic: true },
          }],
          handler: "native",
          code, platform, build: report.build,
        },
      });
    }
  });

  test("a rejected delivery cannot cause a retry or another exception", async () => {
    sink.answerWith(503);
    const count = sink.received.length;
    const body = JSON.stringify({ ...report, platform: "macos", build: "1" });
    expect((await post(worker, body)).status).toBe(204);
    expect(await sink.waitFor(count + 1)).toHaveLength(count + 1);
    await Bun.sleep(250);
    expect(sink.received).toHaveLength(count + 1);
  });
});

test("missing tracking key disables forwarding", async () => {
  const sink = startSink();
  const worker = await startWorker({ ERROR_TRACKING_HOST: sink.url });
  try {
    expect((await post(worker, JSON.stringify(report))).status).toBe(204);
    await Bun.sleep(250);
    expect(sink.received).toEqual([]);
  } finally {
    await worker.stop();
    sink.stop();
  }
}, 90_000);
