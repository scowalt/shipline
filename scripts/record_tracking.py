import html
import json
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


def ups(responses):
    body = next(r for u, r in responses if "/track/api/Track/GetStatus" in u)
    package = pick(body["trackDetails"][0], UPS_PACKAGE)
    package["shipmentProgressActivities"] = [pick(a, UPS_ACTIVITY) for a in package["shipmentProgressActivities"] or []]
    return {"trackDetails": [package]}


def fedex(responses):
    body = next(r for u, r in responses if u.split("?")[0].endswith("/track/v2/shipments"))
    package = pick(body["output"]["packages"][0], FEDEX_PACKAGE)
    package["scanEventList"] = [pick(e, FEDEX_EVENT) for e in package["scanEventList"] or []]
    return {"output": {"packages": [package]}}


def usps(markup):
    start = markup.index('<div class="track-bar-container">')
    end = markup.index('<div class="tracking-progress-bar-status-container"', start) if '<div class="tracking-progress-bar-status-container"' in markup[start:] else start + 40000
    section = re.sub(r"<script.*?</script>|<!--.*?-->", "", markup[start:end], flags=re.S)
    return re.sub(r"\b([A-Z]{2})(\s+)\d{5}(?:-\d{4})?\b", r"\1\g<2>00000", section)


responses = []


def capture(response):
    if "json" in response.headers.get("content-type", "") and response.request.resource_type in ("xhr", "fetch"):
        try:
            responses.append((response.url, response.json()))
        except Exception:
            pass


page.on("response", capture)
page.goto(PAGES[carrier], wait_until="domcontentloaded", timeout=60000)
WANTED = {"ups": "/track/api/Track/GetStatus", "fedex": "/track/v2/shipments", "usps": None}
for _ in range(45):
    page.wait_for_timeout(1000)
    if WANTED[carrier] is None or any(WANTED[carrier] in u for u, _ in responses):
        break
page.wait_for_timeout(3000)

if carrier == "usps":
    with open(out + ".html", "w") as f:
        f.write(usps(page.content()) + "\n")
    print(out + ".html")
else:
    with open(out + ".json", "w") as f:
        json.dump(ups(responses) if carrier == "ups" else fedex(responses), f, indent=2)
        f.write("\n")
    print(out + ".json")
