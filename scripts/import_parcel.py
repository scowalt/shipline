import argparse
import json
import os
import re
import sys
import urllib.request
from dataclasses import dataclass
from datetime import datetime
from zoneinfo import ZoneInfo

CARRIERS = {"amzlus": "amazon", "fedex": "fedex", "usps": "usps", "ups": "ups", "laser": "lasership"}
POLLED = {"ups", "fedex", "usps"}

DELIVERY_STATUS = {
    0: "Delivered",
    2: "InTransit",
    3: "InTransit",
    4: "OutForDelivery",
    6: "AttemptFailed",
    7: "Exception",
    8: "PreTransit",
}

KEYWORDS = [
    ("returned to sender", "ReturnedToSender"),
    ("out for delivery", "OutForDelivery"),
    ("delivered", "Delivered"),
    ("attempt", "AttemptFailed"),
    ("exception", "Exception"),
    ("preparing", "PreTransit"),
    ("label", "PreTransit"),
    ("information sent", "PreTransit"),
    ("data was sent", "PreTransit"),
    ("info received", "PreTransit"),
    ("information received", "PreTransit"),
]

FORMATS = [
    "%Y-%m-%d %H:%M:%S",
    "%B %d, %Y %H:%M",
    "%B %d, %Y %I:%M %p",
    "%B %d %Y %I:%M %p",
    "%B %d %Y",
]

WEEKDAY_WITHOUT_YEAR = re.compile(r"^[A-Za-z]+, ([A-Za-z]+ \d{1,2})(.*)$")


@dataclass(frozen=True)
class Delivery:
    carrier: str
    tracking_number: str
    label: str
    status: str | None
    events: list[dict]
    skipped: list[str]


def parse_date(text: str, zone: ZoneInfo, today: datetime) -> datetime | None:
    cleaned = re.sub(r"\s+", " ", text.strip()).replace(" am", " AM").replace(" pm", " PM")
    undated = WEEKDAY_WITHOUT_YEAR.match(cleaned)
    if undated:
        cleaned = f"{undated[1]} {today.year}{undated[2]}"
    for fmt in FORMATS:
        try:
            parsed = datetime.strptime(cleaned, fmt)
        except ValueError:
            continue
        if undated and parsed > today.replace(tzinfo=None):
            parsed = parsed.replace(year=today.year - 1)
        return parsed.replace(tzinfo=zone)
    return None


def event_status(summary: str) -> str:
    lowered = summary.lower()
    return next((status for word, status in KEYWORDS if word in lowered), "InTransit")


def convert(raw: dict, zone: ZoneInfo, today: datetime) -> Delivery:
    delivery_status = DELIVERY_STATUS.get(raw.get("status_code"))
    events, skipped = [], []
    for e in raw.get("events", []):
        occurred = parse_date(e.get("date", ""), zone, today)
        if occurred is None:
            skipped.append(f"{e.get('event')!r} at {e.get('date')!r}")
            continue
        events.append(
            {
                "occurred_at": occurred.isoformat(),
                "status": event_status(e["event"]),
                "summary": e["event"],
                "location": e.get("location"),
            }
        )
    events.sort(key=lambda e: e["occurred_at"], reverse=True)
    if events and delivery_status:
        events[0]["status"] = delivery_status
    return Delivery(
        carrier=CARRIERS[raw["carrier_code"]],
        tracking_number=raw["tracking_number"],
        label=raw["description"],
        status=delivery_status,
        events=events,
        skipped=skipped,
    )


def call(base: str, token: str, method: str, path: str, body: dict) -> dict:
    request = urllib.request.Request(
        base + path,
        method=method,
        data=json.dumps(body).encode(),
        headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json", "User-Agent": "shipline-import"},
    )
    with urllib.request.urlopen(request) as response:
        return json.load(response)


def main() -> None:
    parser = argparse.ArgumentParser(description="Import Parcel deliveries into Shipline.")
    parser.add_argument("parcel_json", help="Response of GET https://api.parcel.app/external/deliveries/")
    parser.add_argument("--api", default="https://shipline.scowalt.com")
    parser.add_argument("--zone", default="America/New_York", help="Time zone Parcel shows event times in")
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    zone = ZoneInfo(args.zone)
    today = datetime.now(zone)
    with open(args.parcel_json) as f:
        deliveries = [convert(d, zone, today) for d in json.load(f)["deliveries"]]
    token = os.environ.get("SHIPLINE_API_TOKEN", "")
    if not args.dry_run and not token:
        sys.exit("SHIPLINE_API_TOKEN is required")
    for d in deliveries:
        print(f"{d.carrier:10} {d.label[:40]:40} status={d.status} events={len(d.events)} skipped={len(d.skipped)}")
        for s in d.skipped:
            print(f"    skipped unparsed event {s}")
        if args.dry_run:
            continue
        created = call(args.api, token, "POST", "/v1/shipments", {"carrier": d.carrier, "tracking_number": d.tracking_number, "label": d.label})
        if d.events or (d.status and d.carrier not in POLLED):
            update = {"source": "device", "events": d.events}
            if d.status:
                update["status"] = d.status
            stored = call(args.api, token, "PUT", f"/v1/shipments/{created['id']}/events", update)
            print(f"    {created['id']} -> {stored['status']} with {len(stored['events'])} events")
        else:
            print(f"    {created['id']} -> {created['status']}, left to the relay")


if __name__ == "__main__":
    main()
