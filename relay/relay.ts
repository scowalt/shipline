import { existsSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const WORKER_URL = process.env.SHIPLINE_WORKER_URL ?? "https://shipline.scowalt.com";
const API_TOKEN = process.env.SHIPLINE_API_TOKEN ?? "";
const STEALTHFOX = process.env.STEALTHFOX ?? `${process.env.HOME}/.local/bin/stealthfox`;
const GOFO_TRACKING_URL = process.env.GOFO_TRACKING_URL ?? "https://www.gofo.com/us/cnee-api/consignee/track/query/page";
const ONTRAC_TRACKING_URL = process.env.ONTRAC_TRACKING_URL ?? "https://webtrack.ontrac.com/PackageServices/tracking/";
const ONTRAC_CARRIERS = new Set(["ontrac", "lasership"]);
const FETCH_SCRIPT = new URL("../scripts/record_tracking.py", import.meta.url).pathname;
const LONG_POLL_SECONDS = 20;
const BROWSER_TIMEOUT_MS = 180_000;
const ERROR_BACKOFF_MS = 15_000;

type RelayRequest = { id: string; carrier: string; tracking_number: string };
type RelayResult = { id: string; body: string } | { id: string; error: string };

async function fetchPage(request: RelayRequest): Promise<string> {
  const dir = mkdtempSync(join(tmpdir(), "shipline-relay-"));
  const out = join(dir, "page");
  try {
    const child = Bun.spawn(
      [STEALTHFOX, "run", "--profile", `shipline-track-${request.carrier}`, FETCH_SCRIPT, request.carrier, request.tracking_number, out],
      { stdout: "ignore", stderr: "pipe" },
    );
    const timer = setTimeout(() => child.kill(), BROWSER_TIMEOUT_MS);
    const errors = await new Response(child.stderr).text();
    await child.exited;
    clearTimeout(timer);
    const page = [`${out}.json`, `${out}.html`].find(existsSync);
    if (child.exitCode !== 0 || page === undefined) throw new Error(`stealthfox exited ${child.exitCode}: ${errors.trim().split("\n").at(-1) ?? ""}`);
    return readFileSync(page, "utf8");
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

async function fetchGofo(trackingNumber: string): Promise<string> {
  const response = await fetch(GOFO_TRACKING_URL, {
    method: "POST",
    signal: AbortSignal.timeout(60_000),
    headers: { "content-type": "application/json", lang: "en", "User-Time-Zone": "UTC" },
    body: JSON.stringify({ numberList: [trackingNumber] }),
  });
  if (!response.ok) throw new Error(`GOFO tracking answered HTTP ${response.status}`);
  return response.text();
}

async function fetchOntrac(trackingNumber: string): Promise<string> {
  const response = await fetch(`${ONTRAC_TRACKING_URL}${encodeURIComponent(trackingNumber)}`, { signal: AbortSignal.timeout(60_000) });
  if (response.status !== 200 && response.status !== 404) throw new Error(`OnTrac tracking answered HTTP ${response.status}`);
  return response.text();
}

async function fetchBody(request: RelayRequest): Promise<string> {
  if (request.carrier === "gofo") return fetchGofo(request.tracking_number);
  if (ONTRAC_CARRIERS.has(request.carrier)) return fetchOntrac(request.tracking_number);
  return fetchPage(request);
}

async function fetchOne(request: RelayRequest): Promise<RelayResult> {
  try {
    const body = await fetchBody(request);
    console.log("Carrier page fetched");
    return { id: request.id, body };
  } catch (error) {
    console.error("Carrier page fetch failed");
    return { id: request.id, error: String(error instanceof Error ? error.message : error) };
  }
}

async function worker(path: string, init: RequestInit = {}): Promise<Response> {
  const response = await fetch(`${WORKER_URL}${path}`, {
    signal: AbortSignal.timeout((LONG_POLL_SECONDS + 15) * 1000),
    ...init,
    headers: { authorization: `Bearer ${API_TOKEN}`, "content-type": "application/json", ...init.headers },
  });
  if (!response.ok) throw response;
  return response;
}

type Step = "poll" | "results";

async function reportable(error: unknown): Promise<boolean> {
  if (!(error instanceof Response)) return true;
  if (error.status !== 500) return error.status >= 500;
  const reply: unknown = await error.json().catch(() => null);
  if (!reply || typeof reply !== "object" || !("error" in reply)) return true;
  const problem = reply.error;
  return !problem || typeof problem !== "object" || !("code" in problem) || problem.code !== "INTERNAL";
}

async function reportInterruption(step: Step) {
  try {
    await worker("/v1/relay/failures", {
      method: "POST",
      headers: { "x-shipline-relay-failure": step },
      signal: AbortSignal.timeout(5000),
      redirect: "error",
    });
  } catch (error) {
    console.error("Relay report failed", error instanceof Response ? error.status : "unreachable");
  }
}

async function cycle(pending: Step | undefined): Promise<Step | undefined> {
  let step: Step = "poll";
  try {
    const response = await worker(`/v1/relay/requests?wait=${LONG_POLL_SECONDS}`);
    const { requests } = (await response.json()) as { requests: RelayRequest[] };
    if (!Array.isArray(requests)) throw new Error("Invalid poll response");
    if (pending) void reportInterruption(pending);
    pending = undefined;
    for (const request of requests) {
      const result = await fetchOne(request);
      step = "results";
      await worker("/v1/relay/results", { method: "POST", body: JSON.stringify({ results: [result] }) });
    }
  } catch (error) {
    const status = error instanceof Response ? error.status : undefined;
    console.error("Relay cycle failed", step, status ?? "no usable response");
    const retry = Bun.sleep(ERROR_BACKOFF_MS);
    const notable = await Promise.race([reportable(error), retry.then(() => true)]);
    await retry;
    return pending ?? (notable ? step : undefined);
  }
}

if (API_TOKEN === "") throw new Error("SHIPLINE_API_TOKEN is required");
console.log("Shipline relay polling");
let pending: Step | undefined;
for (;;) pending = await cycle(pending);
