import { describe, expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { fedex, ontrac, ups, usps } from "../../dist/Shipline.Worker.Core/Tracking.js";

const fixture = (path: string) => readFileSync(new URL(`../../../fixtures/tracking/${path}`, import.meta.url), "utf8");

const timeline = (result: { tag: number; fields: [unknown] }) => {
  expect(result.tag).toBe(0);
  return [...(result.fields[0] as Iterable<{ OccurredAt: string; Summary: string }>)];
};

describe("compiled tracking parsers", () => {
  test("UPS", () => {
    const events = timeline(ups(fixture("ups/delivered.json")));
    expect(events.length).toBe(7);
    expect(events[0].OccurredAt).toBe("2026-11-14T15:10:00-05:00");
  });

  test("FedEx", () => {
    const events = timeline(fedex(fixture("fedex/delivered.json")));
    expect(events.length).toBe(17);
    expect(events[0].OccurredAt).toBe("2026-11-17T10:40:29-05:00");
  });

  test("USPS", () => {
    const events = timeline(usps(fixture("usps/delivered.html")));
    expect(events.length).toBe(9);
    expect(events[0].Summary).toBe("Delivered, Front Desk/Reception/Mail Room");
  });

  test("OnTrac", () => {
    const events = timeline(ontrac(fixture("ontrac/weather-delay.json")));
    expect(events.length).toBe(8);
    expect(events[4].OccurredAt).toBe("2026-07-17T21:00:00-07:00");
    expect(timeline(ontrac(fixture("ontrac/not-found.json")))).toEqual([]);
  });
});

describe("compiled display cleanup", () => {
  test("matches the .NET output", async () => {
    const { summary, location } = await import("../../dist/Shipline.Worker.Core/Display.js");
    expect(summary("DELIVERED ")).toBe("Delivered");
    expect(location("NEW YORK, NY, US")).toBe("New York, NY");
    expect(location("New York, NY, United States")).toBe("New York, NY");
    expect(location("United States")).toBeUndefined();
  });
});

describe("compiled time zones", () => {
  test("USPS events gain the offset of their place", async () => {
    const { event } = await import("../../dist/Shipline.Worker.Core/Display.js");
    const events = timeline(usps(fixture("usps/delivered.html"))).map((e) => event(e) as { OccurredAt: string });
    expect(events.length).toBe(9);
    for (const e of events) expect(e.OccurredAt).toMatch(/[+-]\d{2}:\d{2}$/);
  });

  test("DST and fixed zones", async () => {
    const { anchor } = await import("../../dist/Shipline.Worker.Core/Zones.js");
    expect(anchor("Salt Lake City, UT", "2026-11-29T20:27:00")).toBe("2026-11-29T20:27:00-07:00");
    expect(anchor("Tangent, OR", "2026-07-04T09:00:00")).toBe("2026-07-04T09:00:00-07:00");
    expect(anchor("Phoenix, AZ", "2026-07-04T09:00:00")).toBe("2026-07-04T09:00:00-07:00");
    expect(anchor(undefined, "2026-11-01T01:30:00")).toBe("2026-11-01T01:30:00-04:00");
    expect(anchor(undefined, "2026-11-01T02:30:00")).toBe("2026-11-01T02:30:00-05:00");
  });
});
