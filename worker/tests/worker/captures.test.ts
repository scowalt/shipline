import { afterAll, beforeAll, expect, test } from "bun:test";
import { apiToken, startWorker, type RunningWorker } from "./support/worker";

let worker: RunningWorker;

beforeAll(async () => {
  worker = await startWorker();
}, 90_000);

afterAll(async () => {
  await worker.stop();
});

const api = (path: string, init: RequestInit = {}) =>
  fetch(`${worker.url}${path}`, { ...init, headers: { authorization: `Bearer ${apiToken}`, ...init.headers } });

const upload = (kind: string, url: string, html: string) =>
  api(`/v1/captures?kind=${kind}&url=${encodeURIComponent(url)}`, { method: "POST", headers: { "content-type": "text/html" }, body: html });

test("captures need the token", async () => {
  expect((await fetch(`${worker.url}/v1/captures`)).status).toBe(401);
  expect((await fetch(`${worker.url}/v1/captures/x`, { method: "DELETE" })).status).toBe(401);
});

test("a capture is stored, listed, read back as HTML and deleted", async () => {
  const html = "<html><body><div class=\"order\">Shipped – 🚚</div></body></html>";
  const created = await upload("order-history", "https://www.amazon.com/gp/css/order-history", html);
  expect(created.status).toBe(201);
  const { id } = (await created.json()) as { id: string };

  const { captures } = (await (await api("/v1/captures")).json()) as { captures: { id: string; kind: string; url: string; bytes: number }[] };
  expect(captures).toContainEqual(expect.objectContaining({ id, kind: "order-history", url: "https://www.amazon.com/gp/css/order-history", bytes: new TextEncoder().encode(html).length }));

  const one = await api(`/v1/captures/${id}`);
  expect(one.status).toBe(200);
  expect(one.headers.get("x-capture-kind")).toBe("order-history");
  expect(await one.text()).toBe(html);

  expect((await api(`/v1/captures/${id}`, { method: "DELETE" })).status).toBe(204);
  expect((await api(`/v1/captures/${id}`)).status).toBe(404);
  expect((await api(`/v1/captures/${id}`, { method: "DELETE" })).status).toBe(404);
});

test("a bad or oversized capture is refused", async () => {
  expect((await upload("Track Page", "https://www.amazon.com/", "<html/>")).status).toBe(400);
  expect((await upload("track", "https://www.amazon.com/", "x".repeat(1_900_001))).status).toBe(413);
});
