import { afterAll, beforeAll, expect, test } from "bun:test";
import { apiToken, startWorker, type RunningWorker } from "./support/worker";

type Push = { token: string; topic: string | null; pushType: string | null; priority: string | null; body: { aps: Record<string, unknown> } };

const device = "a".repeat(64);
const startToken = "c".repeat(256);
const goneStartToken = "d".repeat(64);
const goneDevice = "e".repeat(64);
const activityToken = "f".repeat(256);
const received: Push[] = [];
let worker: RunningWorker;
let apns: ReturnType<typeof Bun.serve>;

const places: [string, string][] = [
  ["San Juan, PR", "America/Puerto_Rico"],
  ["New York, NY", "America/New_York"],
  ["Chicago, IL", "America/Chicago"],
  ["Denver, CO", "America/Denver"],
  ["Los Angeles, CA", "America/Los_Angeles"],
  ["Anchorage, AK", "America/Anchorage"],
  ["Honolulu, HI", "Pacific/Honolulu"],
  ["Hagatna, GU", "Pacific/Guam"],
];

const localHour = (zone: string) => Number(new Intl.DateTimeFormat("en-US", { timeZone: zone, hour: "numeric", hourCycle: "h23" }).format(new Date()));
const [daytimeCity] = places.find(([, zone]) => localHour(zone) >= 8 && localHour(zone) <= 21) ?? places[0];
const minutesAgo = (minutes: number) => new Date(Date.now() - minutes * 60_000).toISOString().replace(/\.\d{3}Z$/, "Z");

beforeAll(async () => {
  const pair = (await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"])) as CryptoKeyPair;
  const pkcs8 = new Uint8Array(await crypto.subtle.exportKey("pkcs8", pair.privateKey));
  const pem = `-----BEGIN PRIVATE KEY-----\n${btoa(String.fromCharCode(...pkcs8))}\n-----END PRIVATE KEY-----`;
  apns = Bun.serve({
    port: 0,
    hostname: "127.0.0.1",
    async fetch(request) {
      const token = new URL(request.url).pathname.replace("/3/device/", "");
      received.push({
        token,
        topic: request.headers.get("apns-topic"),
        pushType: request.headers.get("apns-push-type"),
        priority: request.headers.get("apns-priority"),
        body: (await request.json()) as Push["body"],
      });
      return token === goneStartToken ? Response.json({ reason: "Unregistered" }, { status: 410 }) : new Response(null, { status: 200 });
    },
  });
  worker = await startWorker({ APNS_KEY_P8: pem, APNS_KEY_ID: "KEYID12345", APNS_TEAM_ID: "TEAMID1234", APNS_ORIGIN: `http://127.0.0.1:${apns.port}` });
}, 90_000);

afterAll(async () => {
  await worker.stop();
  apns.stop(true);
});

const api = (path: string, init: RequestInit = {}) =>
  fetch(`${worker.url}${path}`, { ...init, headers: { authorization: `Bearer ${apiToken}`, ...init.headers } });

const register = (token: string, body: unknown) => api(`/v1/devices/${token}`, { method: "PUT", body: JSON.stringify(body) });

const liveActivityPushes = () => received.filter((push) => push.pushType === "liveactivity");

test("out-for-delivery packages start, update and end one live activity", async () => {
  expect((await register(device, { platform: "ios", environment: "sandbox", live_activity_start_token: startToken })).status).toBe(204);
  expect((await register(goneDevice, { platform: "ios", environment: "production", live_activity_start_token: goneStartToken })).status).toBe(204);
  expect((await register(device, { platform: "ios", environment: "sandbox", live_activity_start_token: "nope" })).status).toBe(400);

  const added = await api("/v1/shipments", { method: "POST", body: JSON.stringify({ carrier: "amazon", tracking_number: "TBA000000000101", label: "Rice cooker" }) });
  const { id } = (await added.json()) as { id: string };
  const out = { occurred_at: minutesAgo(10), status: "OutForDelivery", summary: "Package is out for delivery.", location: daytimeCity };
  const put = (events: unknown[]) => api(`/v1/shipments/${id}/events`, { method: "PUT", body: JSON.stringify({ source: "device", events }) });

  expect((await put([out])).status).toBe(200);
  const [start, ...others] = liveActivityPushes();
  expect(others.map((push) => push.token)).toEqual([goneStartToken]);
  expect(start).toMatchObject({ token: startToken, topic: "com.scowalt.shipline.push-type.liveactivity", priority: "10" });
  expect(start.body.aps).toMatchObject({
    event: "start",
    "attributes-type": "DeliveryActivityAttributes",
    alert: { title: "Rice cooker", body: "Out for delivery" },
    "content-state": { out: 1, delivered: 0, more: 0, packages: [{ id, title: "Rice cooker", carrier: "amazon", phase: { out: {} }, due: null }] },
  });
  const { key } = start.body.aps.attributes as { key: string };
  expect(key).toMatch(/^\d{4}-\d{2}-\d{2}-1$/);
  expect((start.body.aps["stale-date"] as number) - (start.body.aps.timestamp as number)).toBe(45 * 60);
  expect(await worker.rows("SELECT device_token FROM live_activity_start_tokens")).toEqual([{ device_token: device }]);

  received.length = 0;
  expect((await put([out])).status).toBe(200);
  expect((await fetch(`${worker.url}/__scheduled?cron=*/5+*+*+*+*`)).status).toBe(200);
  await Bun.sleep(500);
  expect(liveActivityPushes()).toEqual([]);

  const token = (path: string, body: unknown) => api(path, { method: "PUT", body: JSON.stringify(body) });
  expect((await token(`/v1/live-activities/${key}/devices/${device}`, { push_token: activityToken })).status).toBe(204);
  expect((await token(`/v1/live-activities/2001-01-01-1/devices/${device}`, { push_token: activityToken })).status).toBe(404);
  expect((await token(`/v1/live-activities/${key}/devices/${device}`, { push_token: "zz" })).status).toBe(400);

  const second = await api("/v1/shipments", { method: "POST", body: JSON.stringify({ carrier: "amazon", tracking_number: "TBA000000000102", label: "Dress shoes" }) });
  const { id: shoesId } = (await second.json()) as { id: string };
  const putShoes = (events: unknown[]) => api(`/v1/shipments/${shoesId}/events`, { method: "PUT", body: JSON.stringify({ source: "device", events }) });
  received.length = 0;
  expect((await putShoes([{ ...out, occurred_at: minutesAgo(5) }])).status).toBe(200);
  const [joined, ...afterJoin] = liveActivityPushes();
  expect(afterJoin).toEqual([]);
  expect(joined).toMatchObject({ token: activityToken, priority: "10" });
  expect(joined.body.aps).toMatchObject({ event: "update", "content-state": { out: 2, delivered: 0 } });

  const delivered = { occurred_at: minutesAgo(1), status: "Delivered", summary: "Package delivered to reception.", location: daytimeCity };
  received.length = 0;
  expect((await put([out, delivered])).status).toBe(200);
  const [green, ...afterGreen] = liveActivityPushes();
  expect(afterGreen).toEqual([]);
  expect(green).toMatchObject({ token: activityToken, topic: "com.scowalt.shipline.push-type.liveactivity", priority: "10" });
  expect(green.body.aps).toMatchObject({
    event: "update",
    "content-state": { out: 1, delivered: 1, packages: [{ id: shoesId, phase: { out: {} } }, { id, phase: { delivered: {} } }] },
  });
  expect(await worker.rows("SELECT ended_at FROM live_activity_starts")).toEqual([{ ended_at: null }]);

  received.length = 0;
  expect((await putShoes([{ ...out, occurred_at: minutesAgo(5) }, delivered])).status).toBe(200);
  const [end, ...extra] = liveActivityPushes();
  expect(extra).toEqual([]);
  expect(end).toMatchObject({ token: activityToken, topic: "com.scowalt.shipline.push-type.liveactivity", priority: "10" });
  expect(end.body.aps).toMatchObject({ event: "end", "content-state": { out: 0, delivered: 2 } });
  expect((end.body.aps["dismissal-date"] as number) - (end.body.aps.timestamp as number)).toBe(30 * 60);

  expect(await worker.rows("SELECT activity_key, ended_at IS NOT NULL AS ended FROM live_activity_starts")).toEqual([{ activity_key: key, ended: 1 }]);
  expect(await worker.rows("SELECT * FROM live_activities")).toEqual([]);

  received.length = 0;
  expect((await putShoes([{ ...out, occurred_at: minutesAgo(5) }, delivered])).status).toBe(200);
  expect(liveActivityPushes()).toEqual([]);
}, 60_000);
