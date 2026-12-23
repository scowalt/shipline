import { afterAll, beforeAll, expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { apiToken, startWorker, type RunningWorker } from "./support/worker";

let worker: RunningWorker;

beforeAll(async () => {
  worker = await startWorker();
}, 90_000);

afterAll(async () => {
  await worker.stop();
});

const fixture = (path: string) => readFileSync(new URL(`../../../fixtures/tracking/${path}`, import.meta.url), "utf8");

const api = (path: string, init: RequestInit = {}) =>
  fetch(`${worker.url}${path}`, { ...init, headers: { authorization: `Bearer ${apiToken}`, ...init.headers } });

const add = async (carrier: string, tracking_number: string, label?: string) => {
  const response = await api("/v1/shipments", { method: "POST", body: JSON.stringify({ carrier, tracking_number, label }) });
  expect(response.status).toBe(201);
  return (await response.json()) as { id: string; status: string };
};

const claimed = async () => {
  const response = await api("/v1/relay/requests");
  expect(response.status).toBe(200);
  return ((await response.json()) as { requests: { id: string; carrier: string; tracking_number: string }[] }).requests;
};

const report = async (results: unknown[]) => {
  const response = await api("/v1/relay/results", { method: "POST", body: JSON.stringify({ results }) });
  expect(response.status).toBe(200);
  return response.json();
};

type Shipment = {
  id: string;
  carrier: string | null;
  tracking_number: string | null;
  merchant: string | null;
  order_url: string | null;
  status: string;
  source: string;
  estimated_delivery: string | null;
  estimated_window: { start: string; end: string } | null;
  next_poll_at: string | null;
  last_polled_at: string | null;
  last_error: string | null;
  archived_at: string | null;
  destination: string | null;
  destination_city: string | null;
  destination_manual: boolean;
  order_id: string | null;
  order_ids: string[];
  items: string[];
  item_images: Record<string, string>;
  pickup: { room: string; location: string | null; pin: string | null; ready_at: string } | null;
  has_delivery_photo: boolean;
  label: string | null;
  events: { occurred_at: string; status: string; summary: string; location: string | null }[];
};

const shipment = async (id: string) => {
  const { shipments } = (await (await api("/v1/shipments")).json()) as { shipments: Shipment[] };
  return shipments.find((s) => s.id === id)!;
};

test("the API refuses requests without the token", async () => {
  expect((await fetch(`${worker.url}/v1/shipments`)).status).toBe(401);
  expect((await fetch(`${worker.url}/v1/relay/requests`, { headers: { authorization: "Bearer wrong" } })).status).toBe(401);
});

test("a bad shipment is a 400", async () => {
  const response = await api("/v1/shipments", { method: "POST", body: JSON.stringify({ carrier: "pigeon", tracking_number: "1" }) });
  expect(response.status).toBe(400);
});

test("a new UPS shipment goes to the relay and comes back as a clean timeline", async () => {
  const { id, status } = await add("ups", "1Z999AA10123456784", "Test parcel");
  expect(status).toBe("unknown");

  const requests = await claimed();
  expect(requests).toContainEqual({ id, carrier: "ups", tracking_number: "1Z999AA10123456784" });
  expect(await claimed()).toEqual([]);

  expect(await report([{ id, body: fixture("ups/delivered.json") }])).toEqual({ recorded: 1 });
  const stored = await shipment(id);
  expect(stored.status).toBe("Delivered");
  expect(stored.next_poll_at).toBeNull();
  expect(stored.last_error).toBeNull();
  expect(stored.events.length).toBe(7);
  expect(stored.events[0]).toEqual({ occurred_at: "2026-11-14T15:10:00-05:00", status: "Delivered", summary: "Delivered", location: "New York, NY" });
  expect(stored.events.at(-1)!.location).toBeNull();
  expect(stored.destination_city).toBe("New York, NY");

  await report([{ id, body: fixture("ups/delivered.json") }]);
  expect((await shipment(id)).events.length).toBe(7);
});

test("an unreadable FedEx page is recorded and retried no sooner than 30 minutes", async () => {
  const { id } = await add("fedex", "123456789012");
  await claimed();
  const before = Date.now();
  expect(await report([{ id, body: "<html>blocked</html>" }])).toEqual({ recorded: 1 });

  const stored = await shipment(id);
  expect(stored.status).toBe("unknown");
  expect(stored.last_error).not.toBeNull();
  expect(Date.parse(stored.next_poll_at!) - before).toBeGreaterThanOrEqual(30 * 60 * 1000 - 2000);
});

test("the cron sends due shipments back to the relay", async () => {
  const { id } = await add("usps", "9400100000000000000000");
  await claimed();
  await report([{ id, error: "timeout" }]);
  expect(await claimed()).toEqual([]);

  await worker.sql("UPDATE shipments SET next_poll_at = 0 WHERE tracking_number = '9400100000000000000000'");
  expect((await fetch(`${worker.url}/__scheduled?cron=*/5+*+*+*+*`)).status).toBe(200);
  expect((await claimed()).map((r) => r.id)).toEqual([id]);
});

test("LaserShip and OnTrac shipments are sent to the relay when added and again when their next poll is due", async () => {
  const laser = await add("lasership", "1LSCYM0000000000", "Air filters");
  const ontrac = await add("ontrac", "C00000000000000", "Desk mat");
  const firstClaims = await claimed();
  expect(firstClaims).toContainEqual({ id: laser.id, carrier: "lasership", tracking_number: "1LSCYM0000000000" });
  expect(firstClaims).toContainEqual({ id: ontrac.id, carrier: "ontrac", tracking_number: "C00000000000000" });
  await report([
    { id: laser.id, error: "timeout" },
    { id: ontrac.id, error: "timeout" },
  ]);

  await worker.sql(`UPDATE shipments SET next_poll_at = 0 WHERE id IN ('${laser.id}', '${ontrac.id}')`);
  expect((await fetch(`${worker.url}/__scheduled?cron=*/5+*+*+*+*`)).status).toBe(200);
  const ids = (await claimed()).map((r) => r.id);
  expect(ids).toContain(laser.id);
  expect(ids).toContain(ontrac.id);
});

test("an Amazon order-number shipment takes device events and is never polled", async () => {
  const order = await add("amazon", "113-0000000-0000000", "Desk lamp");
  expect((await shipment(order.id)).tracking_number).toBe("113-0000000-0000000");
  await worker.sql(`UPDATE shipments SET next_poll_at = 0 WHERE id = '${order.id}'`);
  expect((await fetch(`${worker.url}/__scheduled?cron=*/5+*+*+*+*`)).status).toBe(200);
  expect((await claimed()).map((r) => r.id)).not.toContain(order.id);

  const response = await api(`/v1/shipments/${order.id}/events`, {
    method: "PUT",
    body: JSON.stringify({ source: "device", events: [{ occurred_at: "2026-11-20T14:02:00-05:00", status: "Delivered", summary: "Delivered", location: null }] }),
  });
  expect(response.status).toBe(200);
  const stored = (await response.json()) as Shipment;
  expect(stored.carrier).toBe("amazon");
  expect(stored.status).toBe("Delivered");
});

test("an Amazon shipment is never sent to the relay and takes events from the device", async () => {
  const { id } = await add("amazon", "TBA000000000001", "Travel keyboard");
  expect((await claimed()).map((r) => r.id)).not.toContain(id);

  const put = (body: unknown) => api(`/v1/shipments/${id}/events`, { method: "PUT", body: JSON.stringify(body) });
  const response = await put({
    source: "device",
    estimated_delivery: "2026-11-30",
    events: [
      { occurred_at: "2026-11-29T19:40:00-06:00", status: "InTransit", summary: "Package arrived at a carrier facility.", location: "Springfield, US" },
      { occurred_at: "2026-11-30T07:44:00-06:00", status: "OutForDelivery", summary: "Package is out for delivery.", location: null },
    ],
  });
  expect(response.status).toBe(200);
  const stored = (await response.json()) as Shipment & { source: string; estimated_delivery: string | null };
  expect(stored.status).toBe("OutForDelivery");
  expect(stored.source).toBe("device");
  expect(stored.estimated_delivery).toBe("2026-11-30");
  expect(stored.next_poll_at).toBeNull();
  expect(stored.events.map((e) => e.summary)).toEqual(["Package is out for delivery.", "Package arrived at a carrier facility."]);

  await put({ source: "device", events: [{ occurred_at: "2026-11-30T07:44:00-06:00", status: "OutForDelivery", summary: "Package is out for delivery.", location: null }] });
  expect((await shipment(id)).events.length).toBe(2);

  expect((await put({ status: "Teleported" })).status).toBe(400);
  expect((await api(`/v1/shipments/missing/events`, { method: "PUT", body: "{}" })).status).toBe(404);
  expect((await fetch(`${worker.url}/v1/shipments/${id}/events`, { method: "PUT", body: "{}" })).status).toBe(401);

  await worker.sql(`UPDATE shipments SET next_poll_at = 0 WHERE id = '${id}'`);
  expect((await fetch(`${worker.url}/__scheduled?cron=*/5+*+*+*+*`)).status).toBe(200);
  expect((await claimed()).map((r) => r.id)).not.toContain(id);
});

test("a relay-polled shipment keeps imported events until its carrier page has some, then shows only the carrier's", async () => {
  const { id } = await add("usps", "9400100000000000000123", "Imported parcel");
  await claimed();
  const imported = {
    source: "device",
    events: [
      { occurred_at: "2026-11-10T09:00:04-05:00", status: "PreTransit", summary: "Shipping Label Created", location: null },
      { occurred_at: "2026-11-11T10:00:04-05:00", status: "InTransit", summary: "Arrived at USPS Facility", location: "Denver, CO" },
    ],
  };
  const put = () => api(`/v1/shipments/${id}/events`, { method: "PUT", body: JSON.stringify(imported) });
  const stored = (await (await put()).json()) as Shipment & { source: string };
  expect(stored.source).toBe("relay");
  expect(stored.events.length).toBe(2);

  await report([{ id, error: "blocked" }]);
  expect((await shipment(id)).events.length).toBe(2);

  await report([{ id, body: fixture("usps/delivered.html") }]);
  const tracked = await shipment(id);
  expect(tracked.events.length).toBe(9);
  expect(tracked.events.map((e) => e.occurred_at)).not.toContain("2026-11-11T10:00:04-05:00");

  await put();
  expect((await shipment(id)).events.length).toBe(9);
});

test("a shipment can be deleted with its events", async () => {
  const { id } = await add("amazon", "113-0000000-0000099", "Duplicate");
  await api(`/v1/shipments/${id}/events`, {
    method: "PUT",
    body: JSON.stringify({ source: "device", events: [{ occurred_at: "2026-11-20T14:02:00-05:00", status: "InTransit", summary: "Shipped", location: null }] }),
  });
  expect((await fetch(`${worker.url}/v1/shipments/${id}`, { method: "DELETE" })).status).toBe(401);
  expect((await api(`/v1/shipments/${id}`, { method: "DELETE" })).status).toBe(204);
  expect(await shipment(id)).toBeUndefined();
  expect((await api(`/v1/shipments/${id}`, { method: "DELETE" })).status).toBe(404);
  const re = await add("amazon", "113-0000000-0000099");
  expect((await shipment(re.id)).events).toEqual([]);
});

test("a shipment can be archived and restored", async () => {
  const { id } = await add("ups", "1Z999AA10000000077");
  const archived = await api(`/v1/shipments/${id}`, { method: "PATCH", body: JSON.stringify({ archived: true }) });
  expect(archived.status).toBe(200);
  const archivedAt = ((await archived.json()) as Shipment).archived_at;
  expect(archivedAt).not.toBeNull();
  await api(`/v1/shipments/${id}`, { method: "PATCH", body: JSON.stringify({ archived: true }) });
  expect((await shipment(id)).archived_at).toBe(archivedAt);

  await api(`/v1/shipments/${id}`, { method: "PATCH", body: JSON.stringify({ archived: false }) });
  expect((await shipment(id)).archived_at).toBeNull();
  expect((await api(`/v1/shipments/${id}`, { method: "PATCH", body: JSON.stringify({ archived: 1 }) })).status).toBe(400);
});

test("adding a known number again keeps its Done mark and still updates the label", async () => {
  const { id } = await add("ups", "1Z999AA10000000078", "First label");
  const archived = await api(`/v1/shipments/${id}`, { method: "PATCH", body: JSON.stringify({ archived: true }) });
  const archivedAt = ((await archived.json()) as Shipment).archived_at;
  expect(archivedAt).not.toBeNull();

  const again = await add("ups", "1Z999AA10000000078", "Second label");
  expect(again.id).toBe(id);
  const stored = await shipment(id);
  expect(stored.archived_at).toBe(archivedAt);
  expect(stored.label).toBe("Second label");
  expect((await claimed()).map((r) => r.id)).not.toContain(id);
});

test("a destination comes from the device until a manual choice overrides it", async () => {
  const created = await api("/v1/shipments", {
    method: "POST",
    body: JSON.stringify({ carrier: "amazon", tracking_number: "113-0000000-0000055", destination: "Office" }),
  });
  const { id } = (await created.json()) as { id: string };
  expect((await shipment(id)).destination).toBe("Office");

  const put = (destination: string) =>
    api(`/v1/shipments/${id}/events`, { method: "PUT", body: JSON.stringify({ source: "device", destination, events: [] }) });
  await put("Cabin");
  expect((await shipment(id)).destination).toBe("Cabin");

  const patched = await api(`/v1/shipments/${id}`, { method: "PATCH", body: JSON.stringify({ destination: "Home" }) });
  expect(patched.status).toBe(200);
  expect(((await patched.json()) as Shipment).destination_manual).toBe(true);
  await put("Cabin");
  expect((await shipment(id)).destination).toBe("Home");

  await api(`/v1/shipments/${id}`, { method: "PATCH", body: JSON.stringify({ destination: null }) });
  await put("Cabin");
  expect((await shipment(id)).destination).toBeNull();

  expect((await api(`/v1/shipments/${id}`, { method: "PATCH", body: "{}" })).status).toBe(400);
  expect((await api("/v1/shipments/missing", { method: "PATCH", body: JSON.stringify({ destination: "Home" }) })).status).toBe(404);
});

test("a device update renames the shipment, and one without a label keeps it", async () => {
  const { id } = await add("amazon", "TBA000000000081", "Amazon Grocery + 1 more");
  const put = (body: object) => api(`/v1/shipments/${id}/events`, { method: "PUT", body: JSON.stringify({ source: "device", events: [], ...body }) });
  await put({ label: "Enriched White Long Grain Rice + 1 more" });
  expect((await shipment(id)).label).toBe("Enriched White Long Grain Rice + 1 more");
  await put({});
  expect((await shipment(id)).label).toBe("Enriched White Long Grain Rice + 1 more");
  await put({ label: "  " });
  expect((await shipment(id)).label).toBe("Enriched White Long Grain Rice + 1 more");
});

test("a shipment keeps the order number it was sent", async () => {
  const created = await api("/v1/shipments", {
    method: "POST",
    body: JSON.stringify({ carrier: "amazon", tracking_number: "TBA000000000077", order_id: "114-0000000-0000077" }),
  });
  const { id } = (await created.json()) as { id: string };
  expect((await shipment(id)).order_id).toBe("114-0000000-0000077");

  await api(`/v1/shipments/${id}/events`, { method: "PUT", body: JSON.stringify({ source: "device", events: [] }) });
  expect((await shipment(id)).order_id).toBe("114-0000000-0000077");

  await api(`/v1/shipments/${id}/events`, { method: "PUT", body: JSON.stringify({ source: "device", order_id: "114-0000000-0000078", events: [] }) });
  expect((await shipment(id)).order_id).toBe("114-0000000-0000078");

  const { id: plain } = await add("amazon", "TBA000000000079");
  expect((await shipment(plain)).order_id).toBeNull();
});

test("a package shared by several orders keeps every order's items once", async () => {
  const post = (items: string[], order_id: string) =>
    api("/v1/shipments", { method: "POST", body: JSON.stringify({ carrier: "usps", tracking_number: "9300000000000000000031", order_id, items }) });
  const { id } = (await (await post(["Manta Pro Sleep Mask"], "113-0000000-0000001")).json()) as { id: string };
  await post(["Lamicall Tablet Floor Tripod", "Manta Pro Sleep Mask"], "114-0000000-0000002");
  await api(`/v1/shipments/${id}/events`, {
    method: "PUT",
    body: JSON.stringify({ source: "device", items: ["RUXELY Magnetic Charger"], item_images: { "RUXELY Magnetic Charger": "https://m.media-amazon.com/r.jpg" }, events: [] }),
  });
  await post(["Manta Pro Sleep Mask"], "113-0000000-0000001");
  expect((await shipment(id)).item_images).toEqual({ "RUXELY Magnetic Charger": "https://m.media-amazon.com/r.jpg" });

  expect((await shipment(id)).items).toEqual(["Manta Pro Sleep Mask", "Lamicall Tablet Floor Tripod", "RUXELY Magnetic Charger"]);
  await api(`/v1/shipments/${id}/events`, { method: "PUT", body: JSON.stringify({ source: "device", order_id: "112-0000000-0000003", events: [] }) });
  expect((await shipment(id)).order_ids).toEqual(["113-0000000-0000001", "114-0000000-0000002", "112-0000000-0000003"]);
  const { id: plain } = await add("ups", "1Z999AA10123456700");
  expect((await shipment(plain)).items).toEqual([]);
});

test("the phone's package takes over the entry an Amazon email made for its order", async () => {
  const order = "114-0000000-0000090";
  const { id } = await add("amazon", order, "Amazon: Oral Care");
  await api(`/v1/shipments/${id}/events`, {
    method: "PUT",
    body: JSON.stringify({ source: "device", order_id: order, events: [{ occurred_at: "2026-11-30T23:01:51Z", status: "InTransit", summary: "Shipped" }] }),
  });

  const created = await api("/v1/shipments", {
    method: "POST",
    body: JSON.stringify({ carrier: "amazon", tracking_number: "TBA000000000090", label: "CariFree toothpaste", order_id: order }),
  });
  const merged = (await created.json()) as { id: string };

  const { shipments } = (await (await api("/v1/shipments")).json()) as { shipments: Shipment[] };
  const forOrder = shipments.filter((s) => s.order_id === order || s.tracking_number === order);
  expect(forOrder.map((s) => [s.id, s.tracking_number])).toEqual([[merged.id, "TBA000000000090"]]);
  expect(forOrder[0]).toMatchObject({ label: "CariFree toothpaste", events: [{ summary: "Shipped" }] });
});

test("an Amazon email entry folds into the package the phone already tracks once it learns the order", async () => {
  const order = "114-0000000-0000091";
  const { id: pkg } = await add("amazon", "TBA000000000091", "Zojirushi mug");
  const { id: entry } = await add("amazon", order, "Amazon: Kitchen & Dining");
  await api(`/v1/shipments/${entry}/events`, {
    method: "PUT",
    body: JSON.stringify({ source: "device", events: [{ occurred_at: "2026-11-30T23:01:51Z", status: "InTransit", summary: "Shipped" }] }),
  });

  await api(`/v1/shipments/${pkg}/events`, { method: "PUT", body: JSON.stringify({ source: "device", order_id: order, events: [] }) });

  const { shipments } = (await (await api("/v1/shipments")).json()) as { shipments: Shipment[] };
  const forOrder = shipments.filter((s) => s.order_id === order || s.tracking_number === order);
  expect(forOrder.map((s) => s.id)).toEqual([pkg]);
  expect(forOrder[0]).toMatchObject({ label: "Zojirushi mug", events: [{ summary: "Shipped" }] });
});

test("a USPS shipment absorbs the Amazon email entry for its order on add and on order update", async () => {
  const orderOnAdd = "113-0000000-0000092";
  const { id: emailEntry } = await add("amazon", orderOnAdd, "Amazon: Oral Care");
  await api(`/v1/shipments/${emailEntry}/events`, {
    method: "PUT",
    body: JSON.stringify({
      source: "device",
      order_id: orderOnAdd,
      destination: "SoMA",
      events: [{ occurred_at: "2026-11-30T17:41:41Z", status: "InTransit", summary: "Shipped" }],
    }),
  });

  const created = await api("/v1/shipments", {
    method: "POST",
    body: JSON.stringify({
      carrier: "usps",
      tracking_number: "9400000000000000000092",
      label: "CariFree toothpaste",
      order_id: orderOnAdd,
    }),
  });
  expect(created.status).toBe(201);
  const uspsPkg = (await created.json()) as Shipment;
  expect(uspsPkg.carrier).toBe("usps");
  expect(uspsPkg.destination).toBe("SoMA");
  expect(uspsPkg.order_ids).toEqual([orderOnAdd]);
  expect(uspsPkg.events).toMatchObject([{ summary: "Shipped" }]);

  const afterAdd = ((await (await api("/v1/shipments")).json()) as { shipments: Shipment[] }).shipments;
  expect(afterAdd.filter((s) => s.order_id === orderOnAdd || s.tracking_number === orderOnAdd).map((s) => s.id)).toEqual([uspsPkg.id]);
  expect((await claimed()).map((r) => r.id)).toContain(uspsPkg.id);

  const orderOnPut = "113-0000000-0000093";
  const { id: existingUsps } = await add("usps", "9400000000000000000093", "Thermal Henley");
  await claimed();
  await report([{ id: existingUsps, body: fixture("usps/delivered.html") }]);
  const { id: laterEmail } = await add("amazon", orderOnPut, "Amazon: Tops");
  await api(`/v1/shipments/${laterEmail}/events`, {
    method: "PUT",
    body: JSON.stringify({ source: "device", events: [{ occurred_at: "2026-12-01T05:17:30Z", status: "InTransit", summary: "Shipped" }] }),
  });

  await api(`/v1/shipments/${existingUsps}/events`, {
    method: "PUT",
    body: JSON.stringify({ source: "device", order_id: orderOnPut, events: [] }),
  });

  const afterPut = ((await (await api("/v1/shipments")).json()) as { shipments: Shipment[] }).shipments;
  const forSecond = afterPut.filter((s) => s.order_id === orderOnPut || s.tracking_number === orderOnPut);
  expect(forSecond.map((s) => s.id)).toEqual([existingUsps]);
  expect(forSecond[0].events.map((e) => e.summary)).not.toContain("Shipped");
});

test("the cron never auto-archives delivered shipments", async () => {
  const { id } = await add("amazon", "TBA000000000094", "CeraVe cleanser");
  await api(`/v1/shipments/${id}/events`, {
    method: "PUT",
    body: JSON.stringify({
      source: "device",
      events: [{ occurred_at: "2026-11-26T13:48:33Z", status: "Delivered", summary: "Delivered" }],
    }),
  });
  await worker.sql(`UPDATE shipments SET updated_at = '2026-11-20T00:00:00.000Z' WHERE id = '${id}'`);
  expect((await fetch(`${worker.url}/__scheduled?cron=*/5+*+*+*+*`)).status).toBe(200);
  expect((await shipment(id)).archived_at).toBeNull();
});

test("places are one shared list that a PUT replaces", async () => {
  const listed = async () => (await (await api("/v1/places")).json()) as { places: unknown[] };
  expect(await listed()).toEqual({ places: [] });

  const soma = { id: "6f9619ff-8b86-d011-b42d-00c04fc964ff", name: "SoMA", address_lines: ["1 Main St", "New York, NY 10001"] };
  const parents = { id: "00000000-0000-0000-0000-000000000001", name: "Parents", address_lines: ["Saint Charles, IL 60174"] };
  const saved = await api("/v1/places", { method: "PUT", body: JSON.stringify({ places: [parents, soma] }) });
  expect(saved.status).toBe(200);
  const stored = { places: [parents, { ...soma, id: soma.id.toUpperCase() }] };
  expect(await saved.json()).toEqual(stored);
  expect(await listed()).toEqual(stored);

  const refused = await api("/v1/places", { method: "PUT", body: JSON.stringify({ places: [{ ...soma, name: "" }] }) });
  expect(refused.status).toBe(400);
  expect(await listed()).toEqual(stored);

  expect((await api("/v1/places", { method: "PUT", body: JSON.stringify({ places: [soma] }) })).status).toBe(200);
  expect(((await listed()).places as { name: string }[]).map((p) => p.name)).toEqual(["SoMA"]);

  expect((await fetch(`${worker.url}/v1/places`)).status).toBe(401);
});

test("an Amazon delivery window is stored with its day, replaced with it, and cleared by a day alone", async () => {
  const { id } = await add("amazon", "TBA000000000021", "Groceries");
  const put = (body: unknown) => api(`/v1/shipments/${id}/events`, { method: "PUT", body: JSON.stringify({ source: "device", ...(body as object) }) });
  const morning = { start: "2026-12-08T07:00:00-06:00", end: "2026-12-08T11:00:00-06:00" };
  const afternoon = { start: "2026-12-08T15:00:00-06:00", end: "2026-12-08T19:00:00-06:00" };

  expect((await shipment(id)).estimated_window).toBeNull();

  const first = await put({ estimated_delivery: "2026-12-08", estimated_window: morning });
  expect(first.status).toBe(200);
  const stored = (await first.json()) as Shipment;
  expect(stored.estimated_delivery).toBe("2026-12-08");
  expect(stored.estimated_window).toEqual(morning);
  expect((await shipment(id)).estimated_window).toEqual(morning);

  await put({ status: "InTransit", events: [] });
  expect((await shipment(id)).estimated_window).toEqual(morning);

  await put({ estimated_delivery: "2026-12-08", estimated_window: afternoon });
  expect((await shipment(id)).estimated_window).toEqual(afternoon);

  await put({ estimated_delivery: "2026-12-09" });
  const dayOnly = await shipment(id);
  expect(dayOnly.estimated_delivery).toBe("2026-12-09");
  expect(dayOnly.estimated_window).toBeNull();

  await put({ estimated_delivery: "2026-12-09", estimated_window: afternoon });
  await put({ estimated_delivery: "2026-12-09", estimated_window: null });
  expect((await shipment(id)).estimated_window).toBeNull();
});

test("a malformed delivery window is a 400 that leaves the stored window alone", async () => {
  const { id } = await add("amazon", "TBA000000000022", "Groceries");
  const put = (body: unknown) => api(`/v1/shipments/${id}/events`, { method: "PUT", body: JSON.stringify({ source: "device", ...(body as object) }) });
  const window = { start: "2026-12-08T07:00:00-06:00", end: "2026-12-08T11:00:00-06:00" };
  await put({ estimated_delivery: "2026-12-08", estimated_window: window });

  const backwards = await put({ estimated_delivery: "2026-12-08", estimated_window: { start: window.end, end: window.start } });
  expect(backwards.status).toBe(400);
  expect(JSON.stringify(await backwards.json())).toContain("estimated_window");
  expect((await put({ estimated_delivery: "2026-12-08", estimated_window: { start: "7 AM", end: "11 AM" } })).status).toBe(400);
  expect((await put({ estimated_delivery: "2026-12-08", estimated_window: "soon" })).status).toBe(400);
  expect((await put({ estimated_window: window })).status).toBe(400);

  const stored = await shipment(id);
  expect(stored.estimated_delivery).toBe("2026-12-08");
  expect(stored.estimated_window).toEqual(window);
});

test("a relay poll keeps a stored window while the carrier still names its day", async () => {
  const { id } = await add("usps", "9400100000000000000998", "Parcel");
  await claimed();
  const window = { start: "2026-12-07T07:00:00-05:00", end: "2026-12-07T11:00:00-05:00" };
  await api(`/v1/shipments/${id}/events`, { method: "PUT", body: JSON.stringify({ source: "device", estimated_delivery: "2026-12-07", estimated_window: window }) });

  await report([{ id, body: fixture("usps/pre-transit-with-estimate.html") }]);
  const polled = await shipment(id);
  expect(polled.estimated_delivery).toBe("2026-12-07");
  expect(polled.estimated_window).toEqual(window);
});

test("a USPS out-for-delivery scan's deadline and window are stored at the delivery city's local time", async () => {
  const { id } = await add("usps", "9400100000000000000997", "Parcel");
  await claimed();
  const page = fixture("usps/out-for-delivery-by.html");
  const scanReads = (scan: string) => page.replace("Out for Delivery, Expected Delivery by 9:00pm", scan);
  const stored = async () => (await worker.rows(`SELECT estimated_delivery, estimated_window_start, estimated_window_end FROM shipments WHERE id = '${id}'`))[0];

  await report([{ id, body: page }]);
  expect((await shipment(id)).status).toBe("OutForDelivery");
  expect(await stored()).toEqual({ estimated_delivery: "2026-12-10", estimated_window_start: null, estimated_window_end: "2026-12-10T21:00:00-05:00" });
  expect((await shipment(id)).estimated_window).toBeNull();

  await report([{ id, body: scanReads("Out for Delivery, Expected Delivery Between 12:00pm and 4:00pm") }]);
  const window = { start: "2026-12-10T12:00:00-05:00", end: "2026-12-10T16:00:00-05:00" };
  expect((await shipment(id)).estimated_window).toEqual(window);

  await report([{ id, body: scanReads("Out for Delivery") }]);
  const unrevised = await shipment(id);
  expect(unrevised.status).toBe("OutForDelivery");
  expect(unrevised.estimated_delivery).toBe("2026-12-10");
  expect(unrevised.estimated_window).toEqual(window);
});

test("a UPS, FedEx or USPS package out for delivery has its destination city before it is delivered", async () => {
  const upsPage = JSON.parse(fixture("ups/delivered-with-destination.json")) as { trackDetails: { shipmentProgressActivities: unknown[] }[] };
  const fedexPage = JSON.parse(fixture("fedex/delivered-with-destination.json")) as { output: { packages: { scanEventList: unknown[] }[] } };
  upsPage.trackDetails[0]?.shipmentProgressActivities.shift();
  fedexPage.output.packages[0]?.scanEventList.shift();
  const ups = await add("ups", "1Z999AA10123456785", "Boots");
  const fedex = await add("fedex", "385000000009", "Rice cooker");
  const usps = await add("usps", "9400100000000000000996", "Parcel");
  await claimed();
  await report([
    { id: ups.id, body: JSON.stringify(upsPage) },
    { id: fedex.id, body: JSON.stringify(fedexPage) },
    { id: usps.id, body: fixture("usps/out-for-delivery-by.html") },
  ]);
  for (const { id } of [ups, fedex, usps]) {
    const out = await shipment(id);
    expect(out.status).toBe("OutForDelivery");
    expect(out.destination_city).toBe("New York, NY");
  }
});

test("a UPS or FedEx package out for delivery stores the window its carrier gives, at the carrier's local time", async () => {
  const ups = await add("ups", "1Z999AA10123456786", "Boots");
  const fedex = await add("fedex", "385000000010", "Rice cooker");
  await claimed();
  await report([
    { id: ups.id, body: fixture("ups/out-for-delivery-window.json") },
    { id: fedex.id, body: fixture("fedex/out-for-delivery-window.json") },
  ]);
  const upsOut = await shipment(ups.id);
  expect(upsOut).toMatchObject({ status: "OutForDelivery", estimated_delivery: "2026-10-08" });
  expect(upsOut.estimated_window).toEqual({ start: "2026-10-08T12:00:00-04:00", end: "2026-10-08T16:00:00-04:00" });
  const fedexOut = await shipment(fedex.id);
  expect(fedexOut).toMatchObject({ status: "OutForDelivery", estimated_delivery: "2026-12-02" });
  expect(fedexOut.estimated_window).toEqual({ start: "2026-12-02T09:30:00-05:00", end: "2026-12-02T13:30:00-05:00" });
});

test("a relay poll that moves the estimated day clears a window", async () => {
  const { id } = await add("usps", "9400100000000000000999", "Parcel");
  await claimed();
  const window = { start: "2026-12-08T07:00:00-06:00", end: "2026-12-08T11:00:00-06:00" };
  await api(`/v1/shipments/${id}/events`, { method: "PUT", body: JSON.stringify({ source: "device", estimated_delivery: "2026-12-08", estimated_window: window }) });
  expect((await shipment(id)).estimated_window).toEqual(window);

  await report([{ id, error: "blocked" }]);
  expect((await shipment(id)).estimated_window).toEqual(window);

  await report([{ id, body: fixture("usps/pre-transit-with-estimate.html") }]);
  const polled = await shipment(id);
  expect(polled.estimated_delivery).toBe("2026-12-07");
  expect(polled.estimated_window).toBeNull();
});

test("a delivery photo from the phone is kept with the shipment and served until the shipment is deleted", async () => {
  const { id } = await add("amazon", "5B7Q2T526FIXTURE0099", "Groceries");
  const other = await add("amazon", "5B7Q2T526FIXTURE0098", "Other");
  const bytes = new Uint8Array(45_000).map((_, i) => (i < 3 ? [0xff, 0xd8, 0xff][i] : i % 251));
  const data = Buffer.from(bytes).toString("base64");
  const put = (body: object) => api(`/v1/shipments/${id}/events`, { method: "PUT", body: JSON.stringify({ source: "device", events: [], ...body }) });
  expect((await shipment(id)).has_delivery_photo).toBe(false);
  expect((await api(`/v1/shipments/${id}/photo`)).status).toBe(404);

  expect((await put({ status: "Delivered", delivery_photo: { content_type: "image/jpeg", data } })).status).toBe(200);
  expect((await shipment(id)).has_delivery_photo).toBe(true);
  expect((await shipment(other.id)).has_delivery_photo).toBe(false);
  const served = await api(`/v1/shipments/${id}/photo`);
  expect(served.status).toBe(200);
  expect(await served.json()).toEqual({ content_type: "image/jpeg", data });
  expect((await fetch(`${worker.url}/v1/shipments/${id}/photo`)).status).toBe(401);

  expect((await put({ status: "Delivered" })).status).toBe(200);
  expect((await shipment(id)).has_delivery_photo).toBe(true);
  expect((await put({ delivery_photo: { content_type: "text/html", data: "PGh0bWw+" } })).status).toBe(400);
  expect(((await (await api(`/v1/shipments/${id}/photo`)).json()) as { data: string }).data).toBe(data);

  expect((await api(`/v1/shipments/${id}`, { method: "DELETE" })).status).toBe(204);
  expect((await api(`/v1/shipments/${id}/photo`)).status).toBe(404);
  const again = await add("amazon", "5B7Q2T526FIXTURE0099");
  expect((await shipment(again.id)).has_delivery_photo).toBe(false);
});

test("a pending order is created, listed, never polled, and validates bad inputs", async () => {
  const response = await api("/v1/shipments", {
    method: "POST",
    body: JSON.stringify({
      merchant: "B&H Photo",
      order_id: "1000000001",
      label: "Roland FP-10",
      destination: "Home",
      estimated_delivery: "2026-12-28",
      order_url: "https://www.bhphotovideo.com/orders/1000000001",
      ordered_at: "2026-12-20T14:30:00Z",
      items: ["Roland FP-10 Digital Piano", "KS-10X Stand"],
      item_images: { "Roland FP-10 Digital Piano": "https://static.bhphoto.com/fp10.jpg" },
    }),
  });
  expect(response.status).toBe(201);
  const created = (await response.json()) as Shipment;
  expect(created).toMatchObject({
    carrier: null,
    tracking_number: null,
    merchant: "B&H Photo",
    order_url: "https://www.bhphotovideo.com/orders/1000000001",
    label: "Roland FP-10",
    status: "Ordered",
    source: "order",
    estimated_delivery: "2026-12-28",
    estimated_window: null,
    next_poll_at: null,
    last_polled_at: null,
    last_error: null,
    archived_at: null,
    destination: "Home",
    destination_city: null,
    destination_manual: false,
    order_id: "1000000001",
    order_ids: ["1000000001"],
    items: ["Roland FP-10 Digital Piano", "KS-10X Stand"],
    item_images: { "Roland FP-10 Digital Piano": "https://static.bhphoto.com/fp10.jpg" },
    pickup: null,
    has_delivery_photo: false,
    events: [{ occurred_at: "2026-12-20T14:30:00Z", status: "Ordered", summary: "Order confirmed", location: null }],
  });
  expect(await shipment(created.id)).toEqual(created);

  expect((await fetch(`${worker.url}/__scheduled?cron=*/5+*+*+*+*`)).status).toBe(200);
  expect((await claimed()).map((r) => r.id)).not.toContain(created.id);

  const withoutOrderedAt = await api("/v1/shipments", {
    method: "POST",
    body: JSON.stringify({ merchant: "Sweetwater", label: "Sustain Pedal" }),
  });
  expect(withoutOrderedAt.status).toBe(201);
  const defaulted = (await withoutOrderedAt.json()) as Shipment;
  expect(defaulted.events[0]!.occurred_at).toMatch(/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$/);

  expect((await api("/v1/shipments", { method: "POST", body: JSON.stringify({}) })).status).toBe(400);
  expect((await api("/v1/shipments", { method: "POST", body: JSON.stringify({ carrier: "ups" }) })).status).toBe(400);
  expect((await api("/v1/shipments", { method: "POST", body: JSON.stringify({ tracking_number: "1Z999" }) })).status).toBe(400);
  expect((await api("/v1/shipments", { method: "POST", body: JSON.stringify({ label: "Piano", order_url: "http://example.com" }) })).status).toBe(400);
  expect((await api("/v1/shipments", { method: "POST", body: JSON.stringify({ label: "Piano", estimated_delivery: "2026-02-30" }) })).status).toBe(400);
  expect((await api("/v1/shipments", { method: "POST", body: JSON.stringify({ label: "Piano", ordered_at: "2026-12-20" }) })).status).toBe(400);
});

test("re-posting a pending order updates it in place and preserves archived_at", async () => {
  const first = await api("/v1/shipments", {
    method: "POST",
    body: JSON.stringify({
      merchant: "B&H Photo",
      order_id: "BH-IDEMPOTENT-1",
      label: "Roland FP-10",
      destination: "Office",
      items: ["Roland FP-10"],
      ordered_at: "2026-12-20T10:00:00Z",
    }),
  });
  expect(first.status).toBe(201);
  const { id } = (await first.json()) as Shipment;

  const archived = await api(`/v1/shipments/${id}`, { method: "PATCH", body: JSON.stringify({ archived: true }) });
  expect(archived.status).toBe(200);
  const archivedAt = ((await archived.json()) as Shipment).archived_at;
  expect(archivedAt).not.toBeNull();

  const second = await api("/v1/shipments", {
    method: "POST",
    body: JSON.stringify({
      merchant: "b&h photo",
      order_id: "BH-IDEMPOTENT-1",
      label: "Roland FP-10 Bundle",
      estimated_delivery: "2026-12-29",
      order_url: "https://www.bhphotovideo.com/orders/BH-IDEMPOTENT-1",
      items: ["Roland FP-10", "Bench"],
      item_images: { "Roland FP-10": "https://static.bhphoto.com/fp10.jpg" },
    }),
  });
  expect(second.status).toBe(201);
  const updated = (await second.json()) as Shipment;
  expect(updated.id).toBe(id);
  expect(updated.label).toBe("Roland FP-10 Bundle");
  expect(updated.estimated_delivery).toBe("2026-12-29");
  expect(updated.order_url).toBe("https://www.bhphotovideo.com/orders/BH-IDEMPOTENT-1");
  expect(updated.items).toEqual(["Roland FP-10", "Bench"]);
  expect(updated.item_images).toEqual({ "Roland FP-10": "https://static.bhphoto.com/fp10.jpg" });
  expect(updated.archived_at).toBe(archivedAt);

  const { shipments } = (await (await api("/v1/shipments")).json()) as { shipments: Shipment[] };
  expect(shipments.filter((s) => s.order_id === "BH-IDEMPOTENT-1").map((s) => s.id)).toEqual([id]);
});

test("a tracked shipment absorbs a matching pending order and keeps the Order confirmed event", async () => {
  const pendingRes = await api("/v1/shipments", {
    method: "POST",
    body: JSON.stringify({
      merchant: "B&H Photo",
      order_id: "BH-ABSORB-1",
      label: "Roland FP-10",
      destination: "Home",
      estimated_delivery: "2026-12-28",
      order_url: "https://www.bhphotovideo.com/orders/BH-ABSORB-1",
      ordered_at: "2026-12-20T09:00:00Z",
      items: ["Roland FP-10 Digital Piano"],
      item_images: { "Roland FP-10 Digital Piano": "https://static.bhphoto.com/fp10.jpg" },
    }),
  });
  expect(pendingRes.status).toBe(201);
  const pending = (await pendingRes.json()) as Shipment;

  await api(`/v1/shipments/${pending.id}`, { method: "PATCH", body: JSON.stringify({ destination: "SoMA" }) });

  const shippedRes = await api("/v1/shipments", {
    method: "POST",
    body: JSON.stringify({
      carrier: "ups",
      tracking_number: "1Z999AA10123456901",
      order_id: "BH-ABSORB-1",
      destination: "Office",
    }),
  });
  expect(shippedRes.status).toBe(201);
  const shipped = (await shippedRes.json()) as Shipment;
  expect(shipped.carrier).toBe("ups");
  expect(shipped.tracking_number).toBe("1Z999AA10123456901");
  expect(shipped.merchant).toBe("B&H Photo");
  expect(shipped.order_url).toBe("https://www.bhphotovideo.com/orders/BH-ABSORB-1");
  expect(shipped.label).toBe("Roland FP-10");
  expect(shipped.estimated_delivery).toBe("2026-12-28");
  expect(shipped.destination).toBe("SoMA");
  expect(shipped.destination_manual).toBe(true);
  expect(shipped.items).toEqual(["Roland FP-10 Digital Piano"]);
  expect(shipped.item_images).toEqual({ "Roland FP-10 Digital Piano": "https://static.bhphoto.com/fp10.jpg" });
  expect(shipped.events).toEqual([{ occurred_at: "2026-12-20T09:00:00Z", status: "Ordered", summary: "Order confirmed", location: null }]);

  expect(await shipment(pending.id)).toBeUndefined();
  expect((await claimed()).map((r) => r.id)).toContain(shipped.id);

  await report([{ id: shipped.id, body: fixture("ups/delivered.json") }]);
  const afterCarrier = await shipment(shipped.id);
  expect(afterCarrier.status).toBe("Delivered");
  expect(afterCarrier.events).toContainEqual({ occurred_at: "2026-12-20T09:00:00Z", status: "Ordered", summary: "Order confirmed", location: null });

  const mixedCasePending = (await (await api("/v1/shipments", {
    method: "POST",
    body: JSON.stringify({
      merchant: "lululemon",
      order_id: "c100000000000001",
      label: "lululemon: Linerless shorts",
      ordered_at: "2026-12-19T12:00:00Z",
    }),
  })).json()) as Shipment;
  const mixedCaseShipped = (await (await api("/v1/shipments", {
    method: "POST",
    body: JSON.stringify({
      carrier: "lasership",
      tracking_number: "1LSCYM0000000909",
      order_id: "C100000000000001",
    }),
  })).json()) as Shipment;
  expect(mixedCaseShipped.merchant).toBe("lululemon");
  expect(mixedCaseShipped.label).toBe("lululemon: Linerless shorts");
  expect(await shipment(mixedCasePending.id)).toBeUndefined();

  const putPendingRes = await api("/v1/shipments", {
    method: "POST",
    body: JSON.stringify({
      merchant: "B&H Photo",
      order_id: "BH-ABSORB-PUT",
      label: "Headphones",
      order_url: "https://www.bhphotovideo.com/orders/BH-ABSORB-PUT",
      ordered_at: "2026-12-20T11:00:00Z",
      items: ["Sony MDR-7506"],
    }),
  });
  const putPending = (await putPendingRes.json()) as Shipment;
  const { id: trackedPut } = await add("amazon", "TBA000000000902");
  const putRes = await api(`/v1/shipments/${trackedPut}/events`, {
    method: "PUT",
    body: JSON.stringify({ source: "device", order_id: "BH-ABSORB-PUT", events: [] }),
  });
  expect(putRes.status).toBe(200);
  const mergedOnPut = (await putRes.json()) as Shipment;
  expect(mergedOnPut.merchant).toBe("B&H Photo");
  expect(mergedOnPut.order_url).toBe("https://www.bhphotovideo.com/orders/BH-ABSORB-PUT");
  expect(mergedOnPut.items).toEqual(["Sony MDR-7506"]);
  expect(await shipment(putPending.id)).toBeUndefined();
});

test("posting a pending order for an already-tracked order enriches it instead of duplicating", async () => {
  const { id } = await add("ups", "1Z999AA10123456903");
  await api(`/v1/shipments/${id}`, { method: "PATCH", body: JSON.stringify({ destination: "Cabin" }) });
  await api("/v1/shipments", {
    method: "POST",
    body: JSON.stringify({ carrier: "ups", tracking_number: "1Z999AA10123456903", order_id: "BH-OUT-OF-ORDER" }),
  });

  const pendingRes = await api("/v1/shipments", {
    method: "POST",
    body: JSON.stringify({
      merchant: "B&H Photo",
      order_id: "BH-OUT-OF-ORDER",
      label: "Audio Interface",
      destination: "Office",
      order_url: "https://www.bhphotovideo.com/orders/BH-OUT-OF-ORDER",
      items: ["Focusrite Scarlett"],
    }),
  });
  expect(pendingRes.status).toBe(201);
  const enriched = (await pendingRes.json()) as Shipment;
  expect(enriched.id).toBe(id);
  expect(enriched.carrier).toBe("ups");
  expect(enriched.merchant).toBe("B&H Photo");
  expect(enriched.order_url).toBe("https://www.bhphotovideo.com/orders/BH-OUT-OF-ORDER");
  expect(enriched.label).toBe("Audio Interface");
  expect(enriched.destination).toBe("Cabin");
  expect(enriched.destination_manual).toBe(true);
  expect(enriched.items).toEqual(["Focusrite Scarlett"]);

  const { shipments } = (await (await api("/v1/shipments")).json()) as { shipments: Shipment[] };
  expect(shipments.filter((s) => s.order_id === "BH-OUT-OF-ORDER").map((s) => s.id)).toEqual([id]);
});

const postShipment = async (body: Record<string, unknown>) => {
  const response = await api("/v1/shipments", { method: "POST", body: JSON.stringify(body) });
  expect(response.status).toBe(201);
  return (await response.json()) as Shipment;
};

const destinationsOf = async (boxes: Shipment[]) =>
  Promise.all(boxes.map(async ({ id }) => (await shipment(id)).destination));

test("every box of an order gets the order's destination", async () => {
  await postShipment({ merchant: "B&H Photo", order_id: "BH-BOXES-1", label: "Piano kit", destination: "SoMA" });
  const boxes = [];
  for (const tracking_number of ["554000000001", "554000000002", "554000000003"]) {
    boxes.push(await postShipment({ carrier: "fedex", tracking_number, order_id: "bh-boxes-1" }));
  }
  expect(boxes.map((box) => box.destination)).toEqual(["SoMA", "SoMA", "SoMA"]);
  expect(boxes.map((box) => box.destination_manual)).toEqual([false, false, false]);

  const linkedLater = await postShipment({ carrier: "fedex", tracking_number: "554000000004" });
  expect(linkedLater.destination).toBeNull();
  const linked = await api(`/v1/shipments/${linkedLater.id}/events`, {
    method: "PUT",
    body: JSON.stringify({ source: "device", order_id: "BH-BOXES-1", events: [] }),
  });
  expect(((await linked.json()) as Shipment).destination).toBe("SoMA");
});

test("an order posted after its boxes gives every box its destination", async () => {
  const boxes = [];
  for (const tracking_number of ["554000000011", "554000000012"]) {
    boxes.push(await postShipment({ carrier: "fedex", tracking_number, order_id: "BH-BOXES-2" }));
  }
  await postShipment({ merchant: "B&H Photo", order_id: "BH-BOXES-2", label: "Piano kit", destination: "SoMA" });
  expect(await destinationsOf(boxes)).toEqual(["SoMA", "SoMA"]);
});

test("a box keeps its own destination, a cleared one, and none when its order gives no single answer", async () => {
  const own = await postShipment({ carrier: "fedex", tracking_number: "554000000021", order_id: "BH-BOXES-3", destination: "Office" });
  const cleared = await postShipment({ carrier: "fedex", tracking_number: "554000000022", order_id: "BH-BOXES-3" });
  await api(`/v1/shipments/${cleared.id}`, { method: "PATCH", body: JSON.stringify({ destination: null }) });
  const other = await postShipment({ carrier: "fedex", tracking_number: "554000000023", order_id: "BH-BOXES-3", destination: "Cabin" });
  const unclear = await postShipment({ carrier: "fedex", tracking_number: "554000000024", order_id: "BH-BOXES-3" });
  expect(await destinationsOf([own, cleared, other, unclear])).toEqual(["Office", null, "Cabin", null]);

  await postShipment({ carrier: "fedex", tracking_number: "554000000031", order_id: "1001", merchant: "Shop A", destination: "SoMA" });
  const otherShop = await postShipment({ carrier: "fedex", tracking_number: "554000000032", order_id: "1001", merchant: "Shop B" });
  expect(otherShop.destination).toBeNull();
});

test("PATCH edits a pending order, promotes it in place with tracking, or merges with an existing tracked shipment", async () => {
  const createdRes = await api("/v1/shipments", {
    method: "POST",
    body: JSON.stringify({
      merchant: "B&H Photo",
      order_id: "BH-PROMOTE-1",
      label: "Piano Bench",
      order_url: "https://www.bhphotovideo.com/orders/BH-PROMOTE-1",
      ordered_at: "2026-12-20T08:00:00Z",
      items: ["Roland RPB-100"],
      item_images: { "Roland RPB-100": "https://static.bhphoto.com/bench.jpg" },
    }),
  });
  const created = (await createdRes.json()) as Shipment;

  const destRes = await api(`/v1/shipments/${created.id}`, { method: "PATCH", body: JSON.stringify({ destination: "Home" }) });
  expect(destRes.status).toBe(200);
  expect(((await destRes.json()) as Shipment)).toMatchObject({ destination: "Home", destination_manual: true });

  const archRes = await api(`/v1/shipments/${created.id}`, { method: "PATCH", body: JSON.stringify({ archived: true }) });
  expect(archRes.status).toBe(200);
  expect(((await archRes.json()) as Shipment).archived_at).not.toBeNull();
  const unarchRes = await api(`/v1/shipments/${created.id}`, { method: "PATCH", body: JSON.stringify({ archived: false }) });
  expect(unarchRes.status).toBe(200);
  expect(((await unarchRes.json()) as Shipment).archived_at).toBeNull();

  const promoteRes = await api(`/v1/shipments/${created.id}`, {
    method: "PATCH",
    body: JSON.stringify({ carrier: "fedex", tracking_number: "7700 1234 5678" }),
  });
  expect(promoteRes.status).toBe(200);
  const promoted = (await promoteRes.json()) as Shipment;
  expect(promoted.id).toBe(created.id);
  expect(promoted.carrier).toBe("fedex");
  expect(promoted.tracking_number).toBe("770012345678");
  expect(promoted.status).toBe("unknown");
  expect(promoted.source).toBe("relay");
  expect(promoted.merchant).toBe("B&H Photo");
  expect(promoted.order_url).toBe("https://www.bhphotovideo.com/orders/BH-PROMOTE-1");
  expect(promoted.order_ids).toEqual(["BH-PROMOTE-1"]);
  expect(promoted.destination).toBe("Home");
  expect(promoted.destination_manual).toBe(true);
  expect(promoted.items).toEqual(["Roland RPB-100"]);
  expect(promoted.item_images).toEqual({ "Roland RPB-100": "https://static.bhphoto.com/bench.jpg" });
  expect(promoted.events).toEqual([{ occurred_at: "2026-12-20T08:00:00Z", status: "Ordered", summary: "Order confirmed", location: null }]);
  expect((await claimed()).map((r) => r.id)).toContain(promoted.id);

  const alreadyTracked = await api(`/v1/shipments/${promoted.id}`, {
    method: "PATCH",
    body: JSON.stringify({ carrier: "ups", tracking_number: "1Z999AA10123456904" }),
  });
  expect(alreadyTracked.status).toBe(400);
  expect((await api("/v1/shipments/missing-id", { method: "PATCH", body: JSON.stringify({ carrier: "ups", tracking_number: "1Z999AA10123456904" }) })).status).toBe(404);

  const { id: existingId } = await add("ups", "1Z999AA10123456905");
  const mergePendingRes = await api("/v1/shipments", {
    method: "POST",
    body: JSON.stringify({
      merchant: "B&H Photo",
      order_id: "BH-MERGE-1",
      label: "USB Cable",
      order_url: "https://www.bhphotovideo.com/orders/BH-MERGE-1",
      ordered_at: "2026-12-20T07:00:00Z",
      items: ["Anker USB-C Cable"],
    }),
  });
  const mergePending = (await mergePendingRes.json()) as Shipment;
  const mergedRes = await api(`/v1/shipments/${mergePending.id}`, {
    method: "PATCH",
    body: JSON.stringify({ carrier: "ups", tracking_number: "1Z999AA10123456905" }),
  });
  expect(mergedRes.status).toBe(200);
  const merged = (await mergedRes.json()) as Shipment;
  expect(merged.id).toBe(existingId);
  expect(merged.merchant).toBe("B&H Photo");
  expect(merged.order_url).toBe("https://www.bhphotovideo.com/orders/BH-MERGE-1");
  expect(merged.order_id).toBe("BH-MERGE-1");
  expect(merged.order_ids).toEqual(["BH-MERGE-1"]);
  expect(merged.items).toEqual(["Anker USB-C Cable"]);
  expect(merged.events).toContainEqual({ occurred_at: "2026-12-20T07:00:00Z", status: "Ordered", summary: "Order confirmed", location: null });
  expect(await shipment(mergePending.id)).toBeUndefined();
});

test("a pending order can be deleted", async () => {
  const createdRes = await api("/v1/shipments", {
    method: "POST",
    body: JSON.stringify({ merchant: "B&H Photo", label: "Delete me", items: ["Cable"] }),
  });
  const { id } = (await createdRes.json()) as Shipment;
  expect((await api(`/v1/shipments/${id}`, { method: "DELETE" })).status).toBe(204);
  expect(await shipment(id)).toBeUndefined();
  expect((await api(`/v1/shipments/${id}`, { method: "DELETE" })).status).toBe(404);
});
