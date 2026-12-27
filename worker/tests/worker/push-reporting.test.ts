import { Database, type SQLQueryBindings } from "bun:sqlite";
import { afterEach, beforeEach, expect, mock, spyOn, test } from "bun:test";
import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import worker from "../../dist/Main.js";
import { apiToken } from "./support/worker";

const migrations = join(import.meta.dir, "../../migrations");
const key = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]);
const signingKey = Buffer.from(await crypto.subtle.exportKey("pkcs8", key.privateKey)).toString("base64");
const device = "a".repeat(64);
const start = "b".repeat(64);
const now = "2026-12-10T17:00:00Z";
const privateText = "private carrier text";
const reports: string[] = [];
const logs: string[] = [];
const pushes: string[] = [];
let db: Database;
let answer: (kind: string, url: string) => Response;
let tracking: () => Response;

function statement(sql: string, args: SQLQueryBindings[] = []) {
  const query = db.query(sql);
  return {
    bind: (...values: SQLQueryBindings[]) => statement(sql, values),
    all: async () => ({ results: query.all(...args) }),
    first: async () => query.get(...args),
    run: async () => query.run(...args),
  };
}

const bindings = {
  DB: {
    prepare: statement,
    batch: (statements: ReturnType<typeof statement>[]) => Promise.all(statements.map((s) => s.all())),
  },
  SHIPLINE_API_TOKEN: apiToken,
  APNS_KEY_P8: signingKey,
  APNS_KEY_ID: "test-key",
  APNS_TEAM_ID: "test-team",
  APNS_ORIGIN: "https://push.test",
  ERROR_TRACKING_HOST: "https://errors.test",
  ERROR_TRACKING_KEY: "test-project",
};

beforeEach(() => {
  db = new Database(":memory:");
  for (const file of readdirSync(migrations).sort()) db.exec(readFileSync(join(migrations, file), "utf8"));
  reports.length = logs.length = pushes.length = 0;
  answer = () => new Response(null);
  tracking = () => new Response(null);
  spyOn(Date, "now").mockReturnValue(Date.parse(now));
  const log = (...args: unknown[]) => { logs.push(args.join(" ")); };
  spyOn(console, "error").mockImplementation(log);
  spyOn(console, "warn").mockImplementation(log);
  spyOn(console, "log").mockImplementation(log);
  spyOn(globalThis, "fetch").mockImplementation(async (url, init) => {
    if (url === "https://errors.test/i/v0/e/") {
      reports.push(String(init?.body));
      return tracking();
    }
    if (!String(url).startsWith("https://push.test/3/device/")) throw new Error("unexpected request");
    const kind = new Headers(init?.headers).get("apns-push-type") ?? "";
    pushes.push(kind);
    return answer(kind, String(url));
  });
});

afterEach(() => {
  mock.restore();
  db.close();
});

async function call(path: string, body: unknown, settings = bindings) {
  const work: Promise<unknown>[] = [];
  const request = new Request(`https://shipline.test${path}?private-query`, {
    method: path === "/v1/shipments" || path === "/v1/relay/results" ? "POST" : "PUT",
    headers: { authorization: `Bearer ${apiToken}` },
    body: JSON.stringify(body),
  });
  const response: Response = await worker.fetch(request, settings, { waitUntil: (p: Promise<unknown>) => work.push(p) });
  await Promise.all(work);
  return response;
}

async function setup(carrier = "amazon", trackingNumber = "TBA000000000101") {
  const registration = { platform: "ios", environment: "sandbox", live_activity_start_token: start };
  expect((await call(`/v1/devices/${device}`, registration)).status).toBe(204);
  const added = await call("/v1/shipments", { carrier, tracking_number: trackingNumber, label: "Test parcel" });
  expect(added.status).toBe(201);
  const { id } = await added.json();
  const events = [{ occurred_at: now, status: "OutForDelivery", summary: privateText, location: "New York, NY" }];
  const update = (settings = bindings) => call(`/v1/shipments/${id}/events`, { source: "device", events }, settings);
  return { id, update };
}

function checkReport(id: string, transaction: string, type: string) {
  expect(reports).toHaveLength(1);
  const event = JSON.parse(reports[0]);
  expect(event).toMatchObject({
    event: "$exception",
    distinct_id: "shipline-worker",
    properties: {
      $lib: "shipline-worker",
      $process_person_profile: false,
      transaction,
      $exception_list: [{ type, mechanism: { handled: true } }],
    },
  });
  for (const text of [id, "private-query", device, start, apiToken, signingKey, "TBA000000000101", "Test parcel", privateText, "New York, NY"]) {
    expect([...reports, ...logs].join(" ")).not.toContain(text);
  }
}

for (const [kind, transaction] of [["alert", "apns.notification"], ["liveactivity", "apns.live_activity"]]) {
  test(`${kind}: a rejection is reported once without retrying the status`, async () => {
    const { id, update } = await setup();
    answer = (sent) => sent === kind ? Response.json({ reason: privateText }, { status: 503 }) : new Response(null);
    tracking = () => new Response(null, { status: 429 });
    expect((await update()).status).toBe(200);
    expect((await update()).status).toBe(200);
    expect(pushes).toEqual(["alert", "liveactivity"]);
    checkReport(id, transaction, "ApnsRejected");
    expect(reports[0]).toContain("HTTP 503");
    expect(logs.join(" ")).toContain("error_tracking_rejected");
  });

  test(`${kind}: a thrown send is private even when reporting throws`, async () => {
    const { id, update } = await setup();
    answer = (sent) => {
      if (sent === kind) throw new Error(privateText);
      return new Response(null);
    };
    tracking = () => { throw new Error(privateText); };
    expect((await update()).status).toBe(200);
    expect(pushes).toEqual(["alert", "liveactivity"]);
    checkReport(id, transaction, "ApnsFailed");
    expect(logs.join(" ")).toContain("error_tracking_unreachable");
  });
}

test("success and ordinary device and Live Activity token removal stay quiet", async () => {
  const { update } = await setup();
  const gone = "c".repeat(64);
  expect((await call(`/v1/devices/${gone}`, { platform: "ios", environment: "sandbox" })).status).toBe(204);
  answer = (kind, url) => {
    if (kind === "liveactivity") return Response.json({ reason: "BadDeviceToken" }, { status: 400 });
    return new Response(null, { status: url.endsWith(gone) ? 410 : 200 });
  };
  expect((await update()).status).toBe(200);
  expect(pushes).toEqual(["alert", "alert", "liveactivity"]);
  expect(db.query("SELECT token FROM devices").all()).toEqual([{ token: device }]);
  expect(db.query("SELECT * FROM live_activity_start_tokens").all()).toEqual([]);
  expect(reports).toEqual([]);
});

test("duplicate rejections across devices are counted once per operation", async () => {
  const { update } = await setup();
  const registration = { platform: "ios", environment: "sandbox", live_activity_start_token: "d".repeat(64) };
  expect((await call(`/v1/devices/${"c".repeat(64)}`, registration)).status).toBe(204);
  answer = () => new Response(null, { status: 503 });
  expect((await update()).status).toBe(200);
  expect(pushes).toEqual(["alert", "alert", "liveactivity", "liveactivity"]);
  expect(reports.map((body) => JSON.parse(body).properties.transaction)).toEqual(["apns.notification", "apns.live_activity"]);
});

test("a scheduled Live Activity send and a request-time sync failure each report once", async () => {
  const { id, update } = await setup();
  expect((await update({ ...bindings, APNS_KEY_ID: "" })).status).toBe(200);
  expect(pushes).toEqual([]);
  answer = () => new Response(null, { status: 503 });
  const work: Promise<unknown>[] = [];
  worker.scheduled({}, bindings, { waitUntil: (p: Promise<unknown>) => work.push(p) });
  for (const promise of work) await promise;
  expect(pushes).toEqual(["liveactivity"]);
  checkReport(id, "apns.live_activity", "ApnsRejected");
  reports.length = 0;
  db.exec("ALTER TABLE live_activity_starts RENAME TO missing");
  expect((await update()).status).toBe(200);
  checkReport(id, "live_activity.sync", "LiveActivitySyncFailed");
});

test("a relay result still records the shipment when the alert is rejected", async () => {
  const { id } = await setup("ups", "1Z0000000000000001");
  const body = readFileSync(join(import.meta.dir, "../../../fixtures/tracking/ups/delivered.json"), "utf8");
  answer = () => new Response(null, { status: 503 });
  const response = await call("/v1/relay/results", { results: [{ id, body }] });
  expect(await response.json()).toEqual({ recorded: 1 });
  expect(pushes).toEqual(["alert"]);
  checkReport(id, "apns.notification", "ApnsRejected");
});

test("without error tracking the failed pushes do not change the response", async () => {
  const { update } = await setup();
  answer = () => new Response(null, { status: 503 });
  expect((await update({ ...bindings, ERROR_TRACKING_KEY: "" })).status).toBe(200);
  expect(pushes).toEqual(["alert", "liveactivity"]);
  expect(reports).toEqual([]);
});
