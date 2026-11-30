import { afterAll, beforeAll, expect, test } from "bun:test";
import { startWorker, type RunningWorker } from "./support/worker";

let worker: RunningWorker;

beforeAll(async () => {
  worker = await startWorker();
}, 60_000);

afterAll(async () => {
  await worker.stop();
});

test("GET /health answers ok", async () => {
  const response = await fetch(`${worker.url}/health`);

  expect(response.status).toBe(200);
  expect(response.headers.get("content-type")).toBe("application/json; charset=utf-8");
  expect(await response.json()).toMatchObject({ status: "ok" });
});

test("HEAD /health answers 200 without a body", async () => {
  const response = await fetch(`${worker.url}/health`, { method: "HEAD" });

  expect(response.status).toBe(200);
  expect(await response.text()).toBe("");
});

test("POST /health answers 405 with JSON", async () => {
  const response = await fetch(`${worker.url}/health`, { method: "POST" });

  expect(response.status).toBe(405);
  expect(response.headers.get("allow")).toBe("GET, HEAD");
  expect(await response.json()).toEqual({
    error: { code: "METHOD_NOT_ALLOWED", message: "Method Not Allowed" },
  });
});

test("an unknown route answers 404 with JSON", async () => {
  const response = await fetch(`${worker.url}/nope`);

  expect(response.status).toBe(404);
  expect(await response.json()).toEqual({ error: { code: "NOT_FOUND", message: "Not Found" } });
});
