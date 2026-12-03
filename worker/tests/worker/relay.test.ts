import { afterAll, beforeAll, expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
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

test("the relay fetches each requested page and posts it back", async () => {
  const added = await api("/v1/shipments", { method: "POST", body: JSON.stringify({ carrier: "usps", tracking_number: "9400100000000000000001" }) });
  const { id } = (await added.json()) as { id: string };

  const relay = startRelay();
  try {
    let shipment: { status: string; events: { summary: string; location: string | null }[] } | undefined;
    for (let tries = 0; tries < 60 && shipment?.status !== "Delivered"; tries++) {
      await Bun.sleep(250);
      const { shipments } = (await (await api("/v1/shipments")).json()) as { shipments: ({ id: string } & NonNullable<typeof shipment>)[] };
      shipment = shipments.find((s) => s.id === id);
    }
    expect(shipment?.status).toBe("Delivered");
    expect(shipment?.events.length).toBe(9);
    expect(shipment?.events[0]).toMatchObject({ summary: "Delivered, Front Desk/Reception/Mail Room", location: "New York, NY" });
  } finally {
    relay.kill();
    await relay.exited;
  }
}, 30_000);

test("the relay reads a GOFO package from GOFO's tracking answer", async () => {
  const asked: unknown[] = [];
  const gofo = Bun.serve({
    port: 0,
    async fetch(request) {
      asked.push({ timeZone: request.headers.get("user-time-zone"), ...(await request.json()) });
      return new Response(readFileSync(join(import.meta.dir, "..", "..", "..", "fixtures", "tracking", "gofo", "delivered.json")), { headers: { "content-type": "application/json" } });
    },
  });
  const added = await api("/v1/shipments", { method: "POST", body: JSON.stringify({ carrier: "gofo", tracking_number: "GFUS00000000000001" }) });
  const { id } = (await added.json()) as { id: string };

  const relay = Bun.spawn(["bun", join(import.meta.dir, "..", "..", "..", "relay", "relay.ts")], {
    env: { ...process.env, SHIPLINE_WORKER_URL: worker.url, SHIPLINE_API_TOKEN: apiToken, GOFO_TRACKING_URL: gofo.url.href, STEALTHFOX: "/nonexistent" },
    stdout: "ignore",
    stderr: "ignore",
  });
  try {
    let shipment: { status: string; events: { summary: string; location: string | null }[] } | undefined;
    for (let tries = 0; tries < 60 && shipment?.status !== "Delivered"; tries++) {
      await Bun.sleep(250);
      const { shipments } = (await (await api("/v1/shipments")).json()) as { shipments: ({ id: string } & NonNullable<typeof shipment>)[] };
      shipment = shipments.find((s) => s.id === id);
    }
    expect(asked).toContainEqual({ timeZone: "UTC", numberList: ["GFUS00000000000001"] });
    expect(shipment?.status).toBe("Delivered");
    expect(shipment?.events.length).toBe(8);
    expect(shipment?.events[0]).toMatchObject({ summary: "Delivered, Door/Yard", location: "New York, NY" });
  } finally {
    relay.kill();
    await relay.exited;
    gofo.stop();
  }
}, 30_000);

test("a FedEx Ground Economy number filed under USPS is read from FedEx once USPS has no tracking", async () => {
  const added = await api("/v1/shipments", { method: "POST", body: JSON.stringify({ carrier: "usps", tracking_number: "9200000000000000000018" }) });
  const { id } = (await added.json()) as { id: string };

  const relay = startRelay();
  try {
    let shipment: { carrier: string; status: string; events: unknown[] } | undefined;
    for (let tries = 0; tries < 60 && shipment?.status !== "OutForDelivery"; tries++) {
      await Bun.sleep(250);
      const { shipments } = (await (await api("/v1/shipments")).json()) as { shipments: ({ id: string } & NonNullable<typeof shipment>)[] };
      shipment = shipments.find((s) => s.id === id);
    }
    expect(shipment).toMatchObject({ carrier: "fedex", status: "OutForDelivery" });
    expect(shipment?.events.length).toBe(9);
  } finally {
    relay.kill();
    await relay.exited;
  }
}, 30_000);

const startRelay = () =>
  Bun.spawn(["bun", join(import.meta.dir, "..", "..", "..", "relay", "relay.ts")], {
    env: { ...process.env, SHIPLINE_WORKER_URL: worker.url, SHIPLINE_API_TOKEN: apiToken, STEALTHFOX: join(import.meta.dir, "support", "fake-stealthfox") },
    stdout: "ignore",
    stderr: "ignore",
  });
