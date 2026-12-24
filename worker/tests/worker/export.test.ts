import { afterAll, beforeEach, describe, expect, test } from "bun:test";
import worker from "../../dist/Main.js";
import { ExportingD1, exportRunning } from "./support/exporting-d1";
import { reportedException, startSink } from "./support/sink";
import { apiToken } from "./support/worker";

const heartbeatToken = "heartbeat-token-0123456789";
const alerts = startSink();
const postHog = startSink();

afterAll(() => {
  alerts.stop();
  postHog.stop();
});

beforeEach(() => {
  alerts.received.length = 0;
  postHog.received.length = 0;
});

function bindings(database: ExportingD1) {
  return {
    DB: database,
    SHIPLINE_API_TOKEN: apiToken,
    ALERTS_URL: alerts.url,
    ALERTS_HEARTBEAT_TOKEN: heartbeatToken,
    ERROR_TRACKING_HOST: postHog.url,
    ERROR_TRACKING_KEY: "phc_testprojectkey123",
  };
}

async function ask(database: ExportingD1, method: string, path: string, body?: unknown): Promise<Response> {
  const background: Promise<unknown>[] = [];
  const request = new Request(`https://shipline.test${path}`, {
    method,
    headers: { authorization: `Bearer ${apiToken}` },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const response: Response = await worker.fetch(request, bindings(database), { waitUntil: (work: Promise<unknown>) => background.push(work) });
  await Promise.all(background);
  return response;
}

async function tick(database: ExportingD1): Promise<void> {
  const background: Promise<unknown>[] = [];
  worker.scheduled({ cron: "*/5 * * * *" }, bindings(database), { waitUntil: (work: Promise<unknown>) => background.push(work) });
  await Promise.all(background);
}

const reported = () => postHog.received.map((capture) => reportedException(capture).value);
const beats = () => alerts.received.map((beat) => `${beat.method} ${beat.path}${beat.query}`);
const answeredAbout = (database: ExportingD1, table: string) => database.answered.filter((statements) => statements.some((sql) => sql.includes(table)));

describe("while D1 exports the database for its daily backup", () => {
  test("the relay's poll is answered once the export ends, with nothing reported", async () => {
    const database = new ExportingD1();
    database.refusalsLeft = 2;

    const response = await ask(database, "GET", "/v1/relay/requests");

    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ requests: [] });
    expect(database.refused).toBe(2);
    expect(answeredAbout(database, "relay_heartbeat")).toHaveLength(1);
    expect(reported()).toEqual([]);
  });

  test("a batch of writes is stored once, after the export ends", async () => {
    const database = new ExportingD1();
    database.refusalsLeft = 2;
    const home = { id: "00000000-0000-0000-0000-000000000001", name: "Home", address_lines: ["1 Main St", "New York, NY 10001"] };

    const response = await ask(database, "PUT", "/v1/places", { places: [home] });

    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ places: [home] });
    expect(database.refused).toBe(2);
    expect(answeredAbout(database, "places")).toHaveLength(1);
    expect(answeredAbout(database, "places")[0]).toHaveLength(2);
    expect(reported()).toEqual([]);
  });

  test("the five-minute tick runs once the export ends and sends its heartbeat", async () => {
    const database = new ExportingD1();
    database.refusalsLeft = 2;

    await tick(database);

    expect(database.refused).toBe(2);
    expect(answeredAbout(database, "poll_requested_at = ?1")).toHaveLength(1);
    expect(beats()).toEqual(["POST /heartbeat/shipline/poller?every=15m"]);
    expect(reported()).toEqual([]);
  });

  test("an export that outlasts ten seconds answers 500 and is reported, as before", async () => {
    const database = new ExportingD1();
    database.refusalsLeft = Number.MAX_SAFE_INTEGER;
    const asked = performance.now();

    const response = await ask(database, "GET", "/v1/relay/requests");

    expect(response.status).toBe(500);
    expect(performance.now() - asked).toBeGreaterThanOrEqual(9_900);
    expect(database.answered).toEqual([]);
    expect(reported()).toEqual([exportRunning]);
  }, 60_000);
});

describe("a D1 failure that is not an export", () => {
  test("answers 500 and is reported without asking D1 again", async () => {
    const database = new ExportingD1();
    database.brokenWith = "D1_ERROR: no such table: relay_heartbeat: SQLITE_ERROR";

    const response = await ask(database, "GET", "/v1/relay/requests");

    expect(response.status).toBe(500);
    expect(database.asked).toBe(1);
    expect(reported()).toEqual(["D1_ERROR: no such table: relay_heartbeat: SQLITE_ERROR"]);
  });
});
