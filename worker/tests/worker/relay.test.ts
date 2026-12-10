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

test("the relay reads a LaserShip package from OnTrac's tracking answer", async () => {
  const asked: string[] = [];
  const ontrac = Bun.serve({
    port: 0,
    fetch(request) {
      const number = new URL(request.url).pathname.split("/").at(-1) ?? "";
      asked.push(number);
      const page = number === "1LS000000000000" ? "delivered.json" : "not-found.json";
      return new Response(readFileSync(join(import.meta.dir, "..", "..", "..", "fixtures", "tracking", "ontrac", page)), {
        status: page === "delivered.json" ? 200 : 404,
        headers: { "content-type": "application/json" },
      });
    },
  });
  const added = await api("/v1/shipments", { method: "POST", body: JSON.stringify({ carrier: "lasership", tracking_number: "1LS000000000000" }) });
  const { id } = (await added.json()) as { id: string };
  const unknown = await api("/v1/shipments", { method: "POST", body: JSON.stringify({ carrier: "ontrac", tracking_number: "C00000000000000" }) });
  const { id: unknownId } = (await unknown.json()) as { id: string };

  const relay = Bun.spawn(["bun", join(import.meta.dir, "..", "..", "..", "relay", "relay.ts")], {
    env: { ...process.env, SHIPLINE_WORKER_URL: worker.url, SHIPLINE_API_TOKEN: apiToken, ONTRAC_TRACKING_URL: `${ontrac.url.href}PackageServices/tracking/`, STEALTHFOX: "/nonexistent" },
    stdout: "ignore",
    stderr: "ignore",
  });
  type Polled = { id: string; status: string; last_polled_at: string | null; last_error: string | null; estimated_delivery: string | null; events: { summary: string; location: string | null }[] };
  try {
    let shipments: Polled[] = [];
    const polled = (which: string) => shipments.find((s) => s.id === which);
    for (let tries = 0; tries < 60 && !(polled(id)?.status === "Delivered" && polled(unknownId)?.last_polled_at); tries++) {
      await Bun.sleep(250);
      shipments = ((await (await api("/v1/shipments")).json()) as { shipments: Polled[] }).shipments;
    }
    expect(asked).toContain("1LS000000000000");
    expect(asked).toContain("C00000000000000");
    expect(polled(id)?.status).toBe("Delivered");
    expect(polled(id)?.estimated_delivery).toBe("2026-12-02");
    expect(polled(id)?.events.length).toBe(7);
    expect(polled(id)?.events[0]).toMatchObject({ summary: "Package Delivered", location: "New York, NY" });
    expect(polled(unknownId)).toMatchObject({ last_error: null, events: [] });
  } finally {
    relay.kill();
    await relay.exited;
    ontrac.stop();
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

test("a USPS page with no tracking result is reported unreadable and polled again, not lost", async () => {
  const added = await api("/v1/shipments", { method: "POST", body: JSON.stringify({ carrier: "usps", tracking_number: "9400000000000000000042" }) });
  const { id } = (await added.json()) as { id: string };

  const relay = startRelay();
  try {
    type Polled = { id: string; status: string; last_error: string | null; next_poll_at: string | null; events: unknown[] };
    let shipment: Polled | undefined;
    for (let tries = 0; tries < 60 && !shipment?.last_error; tries++) {
      await Bun.sleep(250);
      const { shipments } = (await (await api("/v1/shipments")).json()) as { shipments: Polled[] };
      shipment = shipments.find((s) => s.id === id);
    }
    expect(shipment?.last_error).toContain("usps page has no tracking result");
    expect(shipment?.last_error).toContain("USPS Tracking");
    expect(shipment?.next_poll_at).not.toBeNull();
    expect(shipment?.events).toEqual([]);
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
