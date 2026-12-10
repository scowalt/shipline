import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { apiToken, startWorker, type RunningWorker } from "./support/worker";
import { reportedException, startSink, type Sink } from "./support/sink";

const heartbeatToken = "heartbeat-token-0123456789";
const postHogKey = "phc_testprojectkey123";
const tick = (worker: RunningWorker) => fetch(`${worker.url}/__scheduled?cron=*/5+*+*+*+*`);
const pollAsRelay = (worker: RunningWorker) => fetch(`${worker.url}/v1/relay/requests`, { headers: { authorization: `Bearer ${apiToken}` } });
const listShipments = (worker: RunningWorker, query = "") => fetch(`${worker.url}/v1/shipments${query}`, { headers: { authorization: `Bearer ${apiToken}` } });
const breakShipments = (worker: RunningWorker) => worker.sql("ALTER TABLE shipments RENAME TO shipments_gone");
const settle = () => Bun.sleep(750);

describe("heartbeats", () => {
  let alerts: Sink;
  let worker: RunningWorker;

  beforeAll(async () => {
    alerts = startSink();
    worker = await startWorker({ ALERTS_URL: alerts.url, ALERTS_HEARTBEAT_TOKEN: heartbeatToken });
  }, 90_000);

  afterAll(async () => {
    await worker.stop();
    alerts.stop();
  });

  const beats = () => alerts.received.map((beat) => `${beat.method} ${beat.path}${beat.query}`);

  test("with no relay poll a tick beats the poller only", async () => {
    alerts.received.length = 0;
    expect((await tick(worker)).status).toBe(200);
    expect(await alerts.waitFor(1)).toHaveLength(1);
    await settle();
    expect(beats()).toEqual(["POST /heartbeat/shipline/poller?every=15m"]);
    expect(alerts.received[0]?.authorization).toBe(`Bearer ${heartbeatToken}`);
  });

  test("after the relay polls a tick beats the poller and the relay", async () => {
    expect((await pollAsRelay(worker)).status).toBe(200);
    alerts.received.length = 0;
    expect((await tick(worker)).status).toBe(200);
    expect(await alerts.waitFor(2)).toHaveLength(2);
    expect(beats()).toEqual(["POST /heartbeat/shipline/poller?every=15m", "POST /heartbeat/shipline/relay?every=30m"]);
    for (const beat of alerts.received) expect(beat.authorization).toBe(`Bearer ${heartbeatToken}`);
  });

  test("a relay that last polled over 180 seconds ago is not beaten", async () => {
    await worker.sql(`UPDATE relay_heartbeat SET last_polled_at = ${Math.floor(Date.now() / 1000) - 181}`);
    alerts.received.length = 0;
    expect((await tick(worker)).status).toBe(200);
    await alerts.waitFor(1);
    await settle();
    expect(beats()).toEqual(["POST /heartbeat/shipline/poller?every=15m"]);
  });

  test("a router that refuses the heartbeat does not fail the tick", async () => {
    alerts.answerWith(503);
    alerts.received.length = 0;
    try {
      expect((await tick(worker)).status).toBe(200);
      expect((await alerts.waitFor(1)).length).toBeGreaterThanOrEqual(1);
    } finally {
      alerts.answerWith(200);
    }
  });
});

describe("heartbeats without a token", () => {
  let alerts: Sink;
  let worker: RunningWorker;

  beforeAll(async () => {
    alerts = startSink();
    worker = await startWorker({ ALERTS_URL: alerts.url });
  }, 90_000);

  afterAll(async () => {
    await worker.stop();
    alerts.stop();
  });

  test("a tick sends nothing to the router", async () => {
    await pollAsRelay(worker);
    expect((await tick(worker)).status).toBe(200);
    await settle();
    expect(alerts.received).toEqual([]);
  });
});

describe("a Worker whose database is broken", () => {
  let alerts: Sink;
  let postHog: Sink;
  let worker: RunningWorker;

  beforeAll(async () => {
    alerts = startSink();
    postHog = startSink();
    worker = await startWorker({
      ALERTS_URL: alerts.url,
      ALERTS_HEARTBEAT_TOKEN: heartbeatToken,
      ERROR_TRACKING_HOST: postHog.url,
      ERROR_TRACKING_KEY: postHogKey,
    });
    await breakShipments(worker);
  }, 90_000);

  afterAll(async () => {
    await worker.stop();
    alerts.stop();
    postHog.stop();
  });

  test("an unexpected failure answers 500 and posts one scrubbed $exception", async () => {
    postHog.received.length = 0;
    const response = await listShipments(worker, "?token=query-secret");
    expect(response.status).toBe(500);

    const [capture, ...others] = await postHog.waitFor(1);
    expect(others).toEqual([]);
    if (capture === undefined) throw new Error("PostHog received nothing");
    expect(capture.path).toBe("/i/v0/e/");
    const event = reportedException(capture);
    expect(event).toMatchObject({
      apiKey: postHogKey,
      event: "$exception",
      distinctId: "shipline-worker",
      library: "shipline-worker",
      handler: "fetch",
      transaction: "GET /v1/shipments",
      mechanism: { type: "fetch", handled: false },
    });
    expect(event.requestUrl).toEndWith("/v1/shipments");
    expect(event.value).toContain("shipments");
    expect(capture.body).not.toContain(apiToken);
    expect(capture.body).not.toContain("query-secret");
  });

  test("a PostHog rejection does not change the 500", async () => {
    postHog.answerWith(429);
    postHog.received.length = 0;
    try {
      expect((await listShipments(worker)).status).toBe(500);
      expect(await postHog.waitFor(1)).toHaveLength(1);
    } finally {
      postHog.answerWith(200);
    }
  });

  test("answers the Worker chose to give are not reported", async () => {
    postHog.received.length = 0;
    expect((await fetch(`${worker.url}/v1/shipments`)).status).toBe(401);
    expect((await fetch(`${worker.url}/nope`)).status).toBe(404);
    expect((await fetch(`${worker.url}/health`)).status).toBe(200);
    await settle();
    expect(postHog.received).toEqual([]);
  });

  test("a tick that throws reports the cron and sends no heartbeat", async () => {
    alerts.received.length = 0;
    postHog.received.length = 0;
    await tick(worker);

    const [capture] = await postHog.waitFor(1);
    if (capture === undefined) throw new Error("PostHog received nothing");
    expect(reportedException(capture)).toMatchObject({
      library: "shipline-worker",
      handler: "scheduled",
      transaction: "cron */5 * * * *",
      mechanism: { type: "scheduled", handled: false },
    });
    await settle();
    expect(alerts.received).toEqual([]);
  });
});

describe("without error tracking settings", () => {
  let worker: RunningWorker;

  beforeAll(async () => {
    worker = await startWorker();
    await breakShipments(worker);
  }, 90_000);

  afterAll(async () => {
    await worker.stop();
  });

  test("a failure still answers 500", async () => {
    expect((await listShipments(worker)).status).toBe(500);
  });
});
