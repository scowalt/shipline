import html
import json
import random
import re

carrier, number, out = args

PAGES = {
    "ups": f"https://www.ups.com/track?loc=en_US&tracknum={number}",
    "fedex": f"https://www.fedex.com/fedextrack/?trknbr={number}",
    "usps": f"https://tools.usps.com/go/TrackConfirmAction?tLabels={number}",
}

UPS_PACKAGE = ["trackingNumber", "packageStatus", "packageStatusType", "packageStatusCode", "progressBarType", "scheduledDeliveryDate", "deliveredDate", "deliveredTime", "shipmentProgressActivities"]
UPS_ACTIVITY = ["date", "time", "location", "activityScan", "milestoneName", "actCode", "gmtDate", "gmtTime", "gmtOffset"]
FEDEX_PACKAGE = ["trackingNbr", "keyStatus", "keyStatusCD", "mainStatus", "statusWithDetails", "estDeliveryDt", "actDeliveryDt", "scanEventList"]
FEDEX_EVENT = ["date", "time", "gmtOffset", "status", "statusCD", "scanLocation", "scanDetails", "exception", "delException", "delivered"]


def pick(record, keys):
    return {key: record.get(key) for key in keys}


class TrackingUnavailable(Exception):
    pass


def tracking_body(carrier, responses):
    answers = [(status, body) for url, status, body in responses if url.split("?")[0].endswith(WANTED[carrier])]
    if not answers:
        raise TrackingUnavailable(f"{carrier} page made no {WANTED[carrier]} request")
    readable = [body for status, body in answers if status == 200 and body is not None]
    if not readable:
        statuses = ", ".join(str(status) for status, _ in answers)
        raise TrackingUnavailable(f"{carrier} {WANTED[carrier]} answered HTTP {statuses}, likely a bot block")
    return readable[-1]


def ups(body):
    package = pick(body["trackDetails"][0], UPS_PACKAGE)
    package["shipmentProgressActivities"] = [pick(a, UPS_ACTIVITY) for a in package["shipmentProgressActivities"] or []]
    return {"trackDetails": [package]}


def fedex(body):
    package = pick(body["output"]["packages"][0], FEDEX_PACKAGE)
    package["scanEventList"] = [pick(e, FEDEX_EVENT) for e in package["scanEventList"] or []]
    return {"output": {"packages": [package]}}


def usps(markup):
    start = markup.index('<div class="track-bar-container">')
    end = markup.index('<div class="tracking-progress-bar-status-container"', start) if '<div class="tracking-progress-bar-status-container"' in markup[start:] else start + 40000
    section = re.sub(r"<script.*?</script>|<!--.*?-->", "", markup[start:end], flags=re.S)
    return re.sub(r"\b([A-Z]{2})(\s+)\d{5}(?:-\d{4})?\b", r"\1\g<2>00000", section)


WANTED = {"ups": "/track/api/Track/GetStatus", "fedex": "/track/v2/shipments", "usps": None}
responses = []


def json_or_none(response):
    if "json" not in response.headers.get("content-type", ""):
        return None
    try:
        return response.json()
    except Exception:
        return None


def capture(response):
    wanted = WANTED[carrier]
    if wanted is not None and response.url.split("?")[0].endswith(wanted):
        responses.append((response.url, response.status, json_or_none(response)))


def akamai_trusts_browser():
    sensor = next((c["value"] for c in ctx.cookies("https://www.fedex.com") if c["name"] == "_abck"), "")
    return "~0~" in sensor


def browse_like_a_person(seconds):
    for _ in range(seconds):
        page.mouse.move(random.randint(100, 1200), random.randint(100, 800))
        page.wait_for_timeout(random.randint(400, 1000))
        if akamai_trusts_browser():
            return
        page.mouse.wheel(0, random.randint(-200, 300))


if carrier == "fedex" and not akamai_trusts_browser():
    page.goto("https://www.fedex.com/en-us/home.html", wait_until="domcontentloaded", timeout=60000)
    browse_like_a_person(40)

page.on("response", capture)
page.goto(PAGES[carrier], wait_until="domcontentloaded", timeout=60000)
for _ in range(45):
    page.wait_for_timeout(1000)
    if WANTED[carrier] is None or responses:
        break
page.wait_for_timeout(3000)

if carrier == "usps":
    with open(out + ".html", "w") as f:
        f.write(usps(page.content()) + "\n")
    print(out + ".html")
else:
    body = tracking_body(carrier, responses)
    with open(out + ".json", "w") as f:
        json.dump(ups(body) if carrier == "ups" else fedex(body), f, indent=2)
        f.write("\n")
    print(out + ".json")
