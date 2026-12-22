import { afterAll, beforeAll, expect, test } from "bun:test";
import { apiToken, startWorker, type RunningWorker } from "./support/worker";

type Delivered = { token: string; topic: string | null; pushType: string | null; jwtValid: boolean; claims: { iss: string; iat: number }; body: unknown };

const live = "a".repeat(64);
const gone = "b".repeat(64);
const received: Delivered[] = [];
let worker: RunningWorker;
let apns: ReturnType<typeof Bun.serve>;

const fromBase64Url = (segment: string) => Uint8Array.from(atob(segment.replace(/-/g, "+").replace(/_/g, "/")), (c) => c.charCodeAt(0));

beforeAll(async () => {
  const pair = (await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"])) as CryptoKeyPair;
  const pkcs8 = new Uint8Array(await crypto.subtle.exportKey("pkcs8", pair.privateKey));
  const pem = `-----BEGIN PRIVATE KEY-----\n${btoa(String.fromCharCode(...pkcs8))}\n-----END PRIVATE KEY-----`;
  apns = Bun.serve({
    port: 0,
    hostname: "127.0.0.1",
    async fetch(request) {
      const token = new URL(request.url).pathname.replace("/3/device/", "");
      const [header, claims, signature] = (request.headers.get("authorization") ?? "").replace("bearer ", "").split(".");
      const jwtValid = await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, pair.publicKey, fromBase64Url(signature), new TextEncoder().encode(`${header}.${claims}`));
      received.push({
        token,
        topic: request.headers.get("apns-topic"),
        pushType: request.headers.get("apns-push-type"),
        jwtValid,
        claims: JSON.parse(new TextDecoder().decode(fromBase64Url(claims))),
        body: await request.json(),
      });
      return token === gone ? Response.json({ reason: "Unregistered" }, { status: 410 }) : new Response(null, { status: 200 });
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

test("device registration needs the API token and a well-formed token", async () => {
  expect((await fetch(`${worker.url}/v1/devices/${live}`, { method: "PUT", body: "{}" })).status).toBe(401);
  expect((await register("not-hex", { platform: "ios", environment: "sandbox" })).status).toBe(400);
  expect((await register(live, { platform: "android", environment: "sandbox" })).status).toBe(400);
  expect((await api(`/v1/devices/${live}`, { method: "DELETE" })).status).toBe(204);
});

test("a status change pushes a signed alert and drops gone devices", async () => {
  expect((await register(live, { platform: "ios", environment: "sandbox" })).status).toBe(204);
  expect((await register(gone, { platform: "macos", environment: "production" })).status).toBe(204);
  const added = await api("/v1/shipments", { method: "POST", body: JSON.stringify({ carrier: "amazon", tracking_number: "TBA000000000001", label: "Shoes" }) });
  const { id } = (await added.json()) as { id: string };

  const put = (status: string) => api(`/v1/shipments/${id}/events`, { method: "PUT", body: JSON.stringify({ source: "device", status }) });
  expect((await put("OutForDelivery")).status).toBe(200);

  expect(received.map((r) => r.token).sort()).toEqual([live, gone]);
  for (const push of received) {
    expect(push).toMatchObject({ topic: "com.scowalt.shipline", pushType: "alert", jwtValid: true, claims: { iss: "TEAMID1234" } });
    expect(push.body).toEqual({ aps: { alert: "Shoes: Out for delivery", sound: "default", "content-available": 1 }, shipment_id: id });
  }

  received.length = 0;
  expect((await put("OutForDelivery")).status).toBe(200);
  expect(received).toEqual([]);

  expect((await put("Delivered")).status).toBe(200);
  expect(received.map((r) => r.token)).toEqual([live]);
}, 30_000);
