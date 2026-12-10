import json
import random
import re

PAGES = {
    "ups": "https://www.ups.com/track?loc=en_US&tracknum={}",
    "fedex": "https://www.fedex.com/fedextrack/?trknbr={}",
    "usps": "https://tools.usps.com/go/TrackConfirmAction?tLabels={}",
}

UPS_PACKAGE = ["trackingNumber", "packageStatus", "packageStatusType", "packageStatusCode", "progressBarType", "scheduledDeliveryDate", "deliveredDate", "deliveredTime", "shipmentProgressActivities"]
UPS_WINDOW = ["sdd", "sdst", "sdt"]
UPS_SHIP_TO = ["city", "state", "country"]
UPS_ACTIVITY = ["date", "time", "location", "activityScan", "milestoneName", "actCode", "gmtDate", "gmtTime", "gmtOffset"]
FEDEX_PACKAGE = ["trackingNbr", "keyStatus", "keyStatusCD", "mainStatus", "statusWithDetails", "estDeliveryDt", "actDeliveryDt", "scanEventList"]
FEDEX_RECIPIENT = ["city", "stateOrProvinceCode", "countryCode"]
FEDEX_WINDOW = ["estDelTmWindowStart", "estDelTmWindowEnd"]
ONTRAC_TRACKING = "https://webtrack.ontrac.com/PackageServices/tracking/{}"
ONTRAC_PACKAGE = ["Tracking", "ExpectedDeliveryDate", "UtcExpectedDeliveryDateTime", "UtcDeliveryDateTime", "TenderedDate", "Consignee", "Events"]
ONTRAC_EVENT = ["UtcEventDateTime", "EventCode", "Status", "EventShortDescription", "EventLongDescription", "ZonedEventDateTime", "TimeZone", "City", "State"]
ONTRAC_NOT_FOUND = ["Title", "Status"]
FEDEX_EVENT = ["date", "time", "gmtOffset", "status", "statusCD", "scanLocation", "scanDetails", "exception", "delException", "delivered"]

UPS_EXAMPLE_NUMBER = "1Z999AA10123456784"
USPS_ROUTING_PREFIX = "420"
FEDEX_BARCODE_WEIGHTS = [1, 7, 3] * 4 + [1]
FIXTURE_TOKEN = "fixture-token"
S10_WEIGHTS = [8, 6, 4, 2, 3, 5, 9, 7]


def compact(number):
    return re.sub(r"\s", "", number).upper()


def mod10_check(body):
    total = sum(int(digit) * (3 if index % 2 == 0 else 1) for index, digit in enumerate(reversed(body)))
    return str((10 - total % 10) % 10)


def s10_check(serial):
    remainder = 11 - sum(int(digit) * weight for digit, weight in zip(serial, S10_WEIGHTS)) % 11
    return str({10: 0, 11: 5}.get(remainder, remainder))


def usps_package_code(text):
    if not (text.startswith(USPS_ROUTING_PREFIX) and text.isdigit()):
        return None
    for zip_length in (9, 5):
        code = text[len(USPS_ROUTING_PREFIX) + zip_length:]
        if len(code) in (20, 22, 26) and code.startswith("9") and mod10_check(code[:-1]) == code[-1]:
            return code
    return None


def is_fedex_barcode(text):
    if not (len(text) == 34 and text.isdigit() and (text.startswith("96") or not text.startswith("9"))):
        return False
    checked = [int(digit) for digit in text[-14:]]
    return sum(digit * weight for digit, weight in zip(checked, FEDEX_BARCODE_WEIGHTS)) % 11 % 10 == checked[-1]


def placeholder(number):
    text = compact(number)
    code = usps_package_code(text)
    if code:
        return USPS_ROUTING_PREFIX + "0" * (len(text) - len(USPS_ROUTING_PREFIX) - len(code)) + placeholder(code)
    if is_fedex_barcode(text):
        return text[:3] + "0" * (len(text) - 3)
    if text.startswith("1Z") and len(text) == 18:
        return UPS_EXAMPLE_NUMBER
    if text.startswith("1LS"):
        return "1LS" + "0" * (len(text) - 3)
    if re.fullmatch(r"[A-Z]{2}\d{9}US", text):
        return text[:2] + "00000000" + s10_check("00000000") + "US"
    if text.isdigit() and len(text) > 4:
        body = text[:3] + "0" * (len(text) - 4)
        return body + mod10_check(body)
    return re.sub(r"\d", "0", text)


def scrub_number(text, number):
    real = compact(number)
    if not real:
        return text
    spaced = r"\s?".join(re.escape(character) for character in real)
    return re.sub(spaced, placeholder(number), text, flags=re.I)


def scrub_tokens(markup):
    def fixture_value(match):
        tag = match.group(0)
        if not re.search(r'\bid="[^"]*-token"', tag):
            return tag
        return re.sub(r'\bvalue="[^"]*"', f'value="{FIXTURE_TOKEN}"', tag)

    return re.sub(r"<input\b[^>]*>", fixture_value, markup)


def pick(record, keys):
    return {key: record.get(key) for key in keys}


class TrackingUnavailable(Exception):
    pass


TRACK_SECTION = '<div class="track-bar-container">'
WANTED = {"ups": "/track/api/Track/GetStatus", "fedex": "/track/v2/shipments", "usps": None}


def tracking_body(carrier, responses):
    answers = [(status, body) for url, status, body in responses if url.split("?")[0].endswith(WANTED[carrier])]
    if not answers:
        raise TrackingUnavailable(f"{carrier} page made no {WANTED[carrier]} request")
    readable = [body for status, body in answers if status == 200 and body is not None]
    if not readable:
        statuses = ", ".join(str(status) for status, _ in answers)
        raise TrackingUnavailable(f"{carrier} {WANTED[carrier]} answered HTTP {statuses}, likely a bot block")
    return readable[-1]


def as_json(document, number):
    return scrub_number(json.dumps(document, indent=2), number) + "\n"


def ups(body, number):
    found = body["trackDetails"][0]
    package = pick(found, UPS_PACKAGE)
    package["trackingNumber"] = placeholder(number)
    package["shipmentProgressActivities"] = [pick(a, UPS_ACTIVITY) for a in package["shipmentProgressActivities"] or []]
    if found.get("shipToAddress"):
        package["shipToAddress"] = pick(found["shipToAddress"], UPS_SHIP_TO)
    package.update({key: found[key] for key in UPS_WINDOW if key in found})
    return as_json({"trackDetails": [package]}, number)


def fedex(body, number):
    found = body["output"]["packages"][0]
    package = pick(found, FEDEX_PACKAGE)
    package["trackingNbr"] = placeholder(number)
    package["scanEventList"] = [pick(e, FEDEX_EVENT) for e in package["scanEventList"] or []]
    if found.get("recipientAddress"):
        package["recipientAddress"] = pick(found["recipientAddress"], FEDEX_RECIPIENT)
    if found.get("estDelTimeWindow"):
        package["estDelTimeWindow"] = pick(found["estDelTimeWindow"], FEDEX_WINDOW)
    return as_json({"output": {"packages": [package]}}, number)


def ontrac(body, number):
    if "Packages" not in body:
        return as_json(pick(body, ONTRAC_NOT_FOUND), number)
    packages = []
    for found in body["Packages"]:
        package = pick(found, ONTRAC_PACKAGE)
        package["Tracking"] = placeholder(number)
        package["Consignee"] = pick(found.get("Consignee") or {}, ["City", "State"])
        package["Events"] = [pick(e, ONTRAC_EVENT) for e in found.get("Events") or []]
        packages.append(package)
    return as_json({"Packages": packages}, number)


def record_ontrac(ctx, number, out):
    response = ctx.request.get(ONTRAC_TRACKING.format(number), timeout=60000)
    if response.status not in (200, 404):
        raise TrackingUnavailable(f"OnTrac tracking answered HTTP {response.status}")
    path = out + ".json"
    with open(path, "w") as f:
        f.write(ontrac(response.json(), number))
    print(path)


def describe_page(markup):
    title = re.search(r"<title>(.*?)</title>", markup, flags=re.S | re.I)
    heading = re.search(r"<h1[^>]*>(.*?)</h1>", markup, flags=re.S | re.I)
    parts = [re.sub(r"\s+", " ", re.sub(r"<[^>]+>", " ", match.group(1))).strip() for match in (title, heading) if match]
    return f"{len(markup)} bytes, title and heading: {' | '.join(parts) or 'none'}"


def usps_section(markup):
    if TRACK_SECTION not in markup:
        raise TrackingUnavailable(f"usps page has no tracking result ({describe_page(markup)})")
    start = markup.index(TRACK_SECTION)
    end = markup.index('<div class="tracking-progress-bar-status-container"', start) if '<div class="tracking-progress-bar-status-container"' in markup[start:] else start + 40000
    return re.sub(r"<script.*?</script>|<!--.*?-->", "", markup[start:end], flags=re.S)


def usps_scrub(section, number):
    without_zips = re.sub(r"\b([A-Z]{2})(\s+)\d{5}(?:-\d{4})?\b", r"\1\g<2>00000", section)
    return scrub_tokens(scrub_number(without_zips, number)) + "\n"


def usps(markup, number):
    return usps_scrub(usps_section(markup), number)


def json_or_none(response):
    if "json" not in response.headers.get("content-type", ""):
        return None
    try:
        return response.json()
    except Exception:
        return None


def record(page, ctx, carrier, number, out):
    if carrier == "ontrac":
        return record_ontrac(ctx, number, out)
    responses = []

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
    page.goto(PAGES[carrier].format(number), wait_until="domcontentloaded", timeout=60000)
    for _ in range(45):
        page.wait_for_timeout(1000)
        if WANTED[carrier] is None or responses:
            break
    page.wait_for_timeout(3000)

    if carrier == "usps":
        path, text = out + ".html", usps(page.content(), number)
    else:
        body = tracking_body(carrier, responses)
        path, text = out + ".json", (ups if carrier == "ups" else fedex)(body, number)
    with open(path, "w") as f:
        f.write(text)
    print(path)


if __name__ == "__main__":
    record(page, ctx, *args)
