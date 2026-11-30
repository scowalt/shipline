import { afterAll, beforeAll, expect, test } from "bun:test";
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

  const relay = Bun.spawn(["bun", join(import.meta.dir, "..", "..", "..", "relay", "relay.ts")], {
    env: { ...process.env, SHIPLINE_WORKER_URL: worker.url, SHIPLINE_API_TOKEN: apiToken, STEALTHFOX: join(import.meta.dir, "support", "fake-stealthfox") },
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
    expect(shipment?.status).toBe("Delivered");
    expect(shipment?.events.length).toBe(9);
    expect(shipment?.events[0]).toMatchObject({ summary: "Delivered, Front Desk/Reception/Mail Room", location: "New York, NY" });
  } finally {
    relay.kill();
    await relay.exited;
  }
}, 30_000);
