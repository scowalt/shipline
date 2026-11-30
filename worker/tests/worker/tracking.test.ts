import { describe, expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { fedex, ups, usps } from "../../dist/Shipline.Worker.Core/Tracking.js";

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
