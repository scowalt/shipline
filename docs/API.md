# Worker API

Every `/v1` route needs `Authorization: Bearer $SHIPLINE_API_TOKEN` (Infisical
project `shipline`, `prod`). `/health` is public.

| Route | Body | Answer |
| --- | --- | --- |
| `POST /v1/shipments` | Tracked: `{"carrier":"ups"\|"fedex"\|"usps"\|"gofo"\|"amazon"\|"lasership"\|"ontrac","tracking_number":"…","label":"…"?,"merchant":"…"?,"order_url":"https://…"?,"destination":"…"?,"order_id":"…"?,"items":[…]?,"item_images":{…}?}`. Pending order (no carrier or tracking number): `{"merchant":"…"?,"label":"…"?,"order_id":"…"?,"destination":"…"?,"estimated_delivery":"YYYY-MM-DD"?,"order_url":"https://…"?,"ordered_at":"…"?,"items":[…]?,"item_images":{…}?}` (at least one of `label`, `items`, `merchant`, or `order_id` required). | `201` with the shipment. Adding a known tracking number again updates its label, merchant, order URL, destination and order while keeping a Done mark; `PATCH` with `archived: false` is the only way to restore it. Posting a pending order with a known `order_id` enriches an existing tracked shipment or updates the existing pending order in place (keeping `archived_at`). |
| `PUT /v1/shipments/{id}/events` | `{"source":"device","status":"…"?,"label":"…"?,"estimated_delivery":"YYYY-MM-DD"?,"estimated_window":{"start","end"}\|null?,"destination":"…"?,"order_id":"…"?,"delivery_photo":{"content_type","data"}?,"events":[{"occurred_at","status","summary","location"?}]}` | `200` with the shipment. Events merge with the stored ones. An Amazon shipment becomes `source: "device"`. A `label` renames the shipment, so push alerts use the phone's current title. A UPS, FedEx, USPS, GOFO, LaserShip or OnTrac shipment keeps `source: "relay"`, and its device events are dropped once its carrier page shows events. When `order_id` matches a pending order, that pending order is absorbed into the shipment. `400` when `estimated_window` is malformed. `404` when there is no such shipment. |
| `PATCH /v1/shipments/{id}` | `{"destination":"…"\|null}`, `{"archived":true\|false}`, or `{"carrier":"…","tracking_number":"…"}` | `200` with the shipment. `destination` sets the destination by hand; later `POST` and `PUT` destinations no longer change it. `archived: true` marks the shipment done: it sets `archived_at`, which stops polling and hides it from the app's list. `archived: false` clears it. Sending `carrier` and `tracking_number` on a pending order promotes it in place with the same `id` (or merges it into an existing tracked shipment if that carrier and number already exist), and returns `400` if the shipment already has a tracking number. `404` when there is no such shipment. |
| `DELETE /v1/shipments/{id}` | | `204`, deleting the tracked shipment (and its events) or the pending order. `404` when there is no such shipment. |
| `GET /v1/shipments` | | `{"shipments":[…]}`, newest first, each with `events` newest first |
| `GET /v1/shipments/{id}/photo` | | `{"content_type","data"}`, the delivery photo with its bytes in base64. `404` when the shipment has none. |
| `GET /v1/relay/requests?wait=20` | | `{"requests":[{"id","carrier","tracking_number"}]}`. Waits up to `wait` seconds (max 20) for work and claims it for 10 minutes. |
| `POST /v1/relay/results` | `{"results":[{"id","body"} or {"id","error"}]}` | `{"recorded":n}` |
| `POST /v1/relay/failures` | Empty. Header `X-Shipline-Relay-Failure: poll` or `results`. | `204` on acceptance, `400` for a missing or unknown step. |
| `POST /v1/native-errors` | `{"code":"cache_decode","platform":"ios","build":"123.4"}` | `204` on acceptance, `400` for an invalid report, `413` above 256 bytes, `429` for a repeated report. |
| `POST /v1/captures?kind=…&url=…` | The scrubbed page HTML, at most 1,900,000 bytes | `201` with `{"id"}`. `413` when too large. |
| `GET /v1/captures` | | `{"captures":[{"id","kind","url","bytes","created_at"}]}`, newest first |
| `GET /v1/captures/{id}` | | The HTML as `text/plain`, with `x-capture-kind` and `x-capture-url` headers |
| `DELETE /v1/captures/{id}` | | `204`, or `404` when there is no such capture |
| `PUT /v1/devices/{token}` | `{"platform":"ios"\|"macos","environment":"sandbox"\|"production","live_activity_start_token":"…"\|null?}` | `204`. Registers the APNs device token for alerts. `live_activity_start_token` is the push-to-start token from ActivityKit: a string sets it, `null` clears it, and leaving it out keeps it. |
| `DELETE /v1/devices/{token}` | | `204` |
| `PUT /v1/live-activities/{key}/devices/{token}` | `{"push_token":"…"}` | `204`, filing the push token of the device's activity `key`. `404` when no activity with that key is running. |
| `DELETE /v1/live-activities/{key}/devices/{token}` | | `204` |

A shipment's `status` is `Ordered` while waiting for a tracking number, `unknown`
until its first readable carrier page, then the status of its newest event:
`PreTransit`, `InTransit`, `OutForDelivery`, `ReadyForPickup`, `Delivered`,
`AttemptFailed`, `Exception` or `ReturnedToSender`. An unreadable page sets
`last_error` and keeps the old status.

## Native errors

The iPhone and Mac apps can report failures off the home network. This public
endpoint requires the existing Shipline bearer token. The token identifies the
app, not a device. Revoking it requires rotating the shared token for all
callers. This route reads and writes no shipment or device records.

The JSON object contains exactly three strings. `platform` is `ios` or `macos`.
`build` is the app's `CFBundleVersion`, one to three dot-separated numbers with
at most 18 characters in total. `code` is `cache_read`, `cache_decode`,
`cache_write`, `response_decode`, `push_registration` or `activity_registration`
(iOS only). Each Worker isolate forwards at most one report per code and
platform per minute. A `204` does not guarantee delivery to PostHog.

## Pending orders

Orders confirmed before a merchant assigns a carrier or tracking number are
stored in `pending_orders` and returned alongside tracked shipments from
`GET /v1/shipments` (newest first by creation time). Pending orders carry
`carrier: null`, `tracking_number: null`, `status: "Ordered"`,
`source: "order"`, optional `merchant` (at most 100 characters) and `order_url`
(`https://`, at most 2,000 characters), and a single `Order confirmed` event at
`ordered_at` (defaulting to UTC now when omitted). Pending orders are never
queued for the relay, polled by cron, sent as push alerts, or included in Live
Activities.

Pending orders become tracked shipments in two ways:

- **Automatic absorption**: when a tracked `POST /v1/shipments` or
  `PUT /v1/shipments/{id}/events` arrives with a matching `order_id` (and
  compatible `merchant`, case-insensitive when both are set), the Worker copies
  the pending order's `merchant`, `order_url`, `label`, `estimated_delivery`,
  `destination` (respecting `destination_manual`), items, and `Order confirmed`
  event (`origin: "order"`, kept when carrier scans arrive) onto the tracked
  shipment and deletes the pending row. If a pending order is posted after a
  tracked shipment already holds that `order_id`, the Worker enriches the
  tracked shipment and returns it instead of creating a duplicate pending row.
- **Manual attachment**: `PATCH /v1/shipments/{id}` with
  `{"carrier":"…","tracking_number":"…"}` promotes the pending order into
  `shipments` under the same `id` (queuing polled carriers for the relay), or
  merges it into the existing tracked shipment if that `(carrier, tracking_number)`
  already exists.

Each event records where it came from: the carrier page through the relay, or
the device through `PUT`. When a relay result for a UPS, FedEx or USPS
shipment has events, that shipment's device events are deleted and later
device events for it are ignored, so an imported scan never shows next to the
carrier's own copy of it. Until then, for example while FedEx blocks the
relay, the device events stay.

## Delivery estimate

`estimated_delivery` is the expected day, `YYYY-MM-DD`. `estimated_window` is
the delivery window Amazon shows for that day, `{"start","end"}`, each an
ISO 8601 time with an offset such as `2026-12-08T07:00:00-06:00`, or `null`
when there is none. `GET` returns both. Old app builds read only the day.

`PUT` writes the window together with the day. Sending `estimated_delivery`
without `estimated_window`, or with `null`, clears the stored window. A `PUT`
with no `estimated_delivery` keeps both. `estimated_window` without
`estimated_delivery` is a `400`, and so is a window whose `start` is not
before its `end` or whose times lack an offset.

A relay result writes the day the carrier page names. USPS writes a window into
its out-for-delivery scan, such as "Expected Delivery Between 12:00pm and
4:00pm", and the Worker stores it as the window, at the scan's local time. A
USPS deadline such as "Expected Delivery by 5:30pm" is stored as a window with
no start, and `GET` shows only its day. FedEx writes the window as
`estDelTimeWindow`, with its own offset. UPS writes `sdd`, `sdst` and `sdt`, the
day and the start and end times at the recipient's local time, and the Worker
adds the delivery city's offset. Either window applies only when it starts
before it ends on the day the page expects. A page without a window keeps the
stored window while it names the same day, and clears it when it names another
day or none.

## Live Activity

On a day with packages out for delivery, the Worker shows one Live Activity
per place on every iPhone that sent a push-to-start token. It starts, updates
and ends the activity with APNs `liveactivity` pushes to topic
`com.scowalt.shipline.push-type.liveactivity`. The app never starts one
itself. `worker/src/Shipline.Worker.Core/LiveActivity.fs` makes every decision,
after each relay result, after each `PUT /v1/shipments/{id}/events` and on the
5-minute cron.

A package belongs to the day of its newest out-for-delivery scan, at its
place (`destination`), in the place's time zone: the US state of a
`destination_city` there, else of the scan, else Eastern. One activity covers
a place for a day:

| Rule | When |
| --- | --- |
| Start | A package at the place is still out and its start time has passed. Its start time is the latest of its first out-for-delivery scan that day, 7:00 AM local, 3 hours before its window opens, and 8 hours before a "by" deadline. The start carries every package still out there. |
| Update | The content changed: a package joined, a window was revised, Amazon's driver is nearby, a window or "by" deadline passed while the package was still out, a package went back to in transit, which removes its row, or a package was delivered, attempted or delayed. A changed row state goes at priority 10, a window revision at 5. |
| End | Nothing at the place is out any more: each package is delivered, in the package room, attempted, delayed by an exception or returned. The final content stays 30 minutes (`dismissal-date`). If every package went back to in transit, nothing is left to show and the activity ends at once. |
| End at once | Midnight local, or 8 hours after the start, when iOS ends it anyway. A package still out after 8 hours starts a fresh activity. |

Every start and update sets `stale-date` 45 minutes ahead. A package that
finished before an activity started is not in it, so a second wave the same
afternoon starts a second activity.

The content state is the app's `DeliveryDay`. Both the Worker and the app test
against `fixtures/api/live-activity-content.json`:

```json
{"packages":[{"id":"…","title":"Rice cooker","carrier":"fedex","phase":{"out":{}},"outSince":1765192440,"due":null,"depot":"Brooklyn, NY"}],"out":1,"delivered":0,"more":0}
```

`packages` holds at most 4 rows, out ones first. `phase` is `out`, `nearby`,
`late`, `delivered` with `at`, `attempted` or `delayed`. `late` is a package
still out after its window or "by" deadline passed. The app shows it in red as
"late, was 12–4 PM" or "late, was by 6:20 PM". The cron runs 15 seconds after
every fifth minute, so a row turns late within 5 minutes of its window, and
within seconds when the window ends on a fifth minute. `due` is `null`,
`{"window":{"start","end"}}` or `{"by":{"deadline"}}`. Times are Unix
seconds. `out` and `delivered` count every package, shown or not, and `more`
counts the rows left out. The attributes are `{"key","day","place"}`, where
`key` is the day and the activity's number that day, such as `2026-12-08-2`.

D1 keeps the push-to-start tokens in `live_activity_start_tokens`, each
activity's key, place, start, last content and end in `live_activity_starts`,
and each device's activity push token in `live_activities`. An APNs answer of
410 or `BadDeviceToken` deletes the token it was sent to.

## Delivery photo

Amazon's track page shows the photo the driver took at the door once a package
is delivered. The image is a signed S3 link that expires after three days, so
the phone downloads it and sends the bytes in `delivery_photo`:
`content_type` is `image/jpeg`, `image/png` or `image/webp`, and `data` is the
base64 of at most 1,000,000 bytes. Anything else is a `400`. A later photo
replaces the stored one, and a `PUT` without `delivery_photo` keeps it.

`GET /v1/shipments` marks each shipment with `has_delivery_photo`, and
`GET /v1/shipments/{id}/photo` returns the photo. Deleting the shipment
deletes its photo.

The phone revisits a package whose order-history card says "Delivered today"
or "Delivered yesterday" while Shipline has an Amazon shipment for that order
without a photo, once per package, and stops when the photo arrives.

## Order numbers

`order_id` is the retailer's order number, such as Amazon's
`114-0000000-0000001`. The phone sends it with every Amazon package, and the
email importer looks it up before adding a shipment, so one package isn't
stored once under its carrier tracking number and again under its order
number. `POST` and `PUT` set it when they carry one and keep the stored value
when they don't. `GET` returns it, or `null`.

The email importer can still get there first, when the phone hasn't seen the
package yet. Its entry is an Amazon shipment whose tracking number is the
order number. When the phone later sends a package with that `order_id`, on
`POST` or `PUT`, the worker folds the email entry into the phone's package:
the package keeps its tracking number and gains the entry's events, and the
email entry goes away. The phone's label, which names the items, replaces the
email's category label.

## Places

Places are one list shared by every device. `GET /v1/places` returns it, and
`PUT /v1/places` replaces the whole list and returns it:

```json
{"places":[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"SoMA","address_lines":["1 Main St","New York, NY 10001"]}]}
```

`id` is a UUID, stored uppercase. `name` is required and at most 60
characters. `address_lines` holds at most 10 lines of at most 200 characters,
with blank lines dropped. A list holds at most 50 places with distinct ids.
The worker stores addresses, so they sit in D1 behind the API token.

Each app keeps a copy for offline start. The first time a device syncs, it
adds its own places to the end of the shared list. After that, the shared list
replaces the device's copy, and an edit on the device replaces the shared
list.

## Destinations

A place has a name and an address. The phone puts a place's name, at most 60
characters, in `destination` on `POST` and `PUT` when an Amazon ship-to
matches one of its places. `destination_manual` is `true`
once `PATCH` set it, and then only another `PATCH` changes it. A `PATCH` with
`null` means "no place" and also wins over auto-matching.

When one order ships in several boxes, a box without a destination takes the
one its order's other boxes have. It stays `null` when those boxes disagree, or
when `PATCH` set it to `null`.

`destination_city` is the city and state the carrier page names as the
destination, such as `Springfield, IL`: UPS `shipToAddress`, FedEx
`destLocationCity`, or else the location of the delivered scan. It stays
`null` until a page shows one.

Event summaries and locations are cleaned when stored: `DELIVERED` reads
`Delivered`, and `NEW YORK, NY, US` reads `New York, NY`. Every `occurred_at`
is ISO 8601 with a UTC offset. When the carrier shows only a local time, as
USPS does, the offset comes from the US state at the end of the location, or
from `America/New_York` when there is none.

## Polling

A cron runs every 5 minutes and queues each shipment whose `next_poll_at` has
passed for the relay. Shipments stay active until archived explicitly with
`PATCH /v1/shipments/{id}`. After each poll, `next_poll_at` moves by the status:

| Status | Next poll |
| --- | --- |
| `PreTransit`, `ReturnedToSender` | 6 h |
| `InTransit`, `AttemptFailed`, `Exception`, `unknown` | 1 h |
| `OutForDelivery` | 10 min |
| `Delivered` | never |

FedEx is never polled more often than every 30 minutes. Amazon (`TBA…`)
shipments are never polled: the phone reads them from the signed-in Amazon
session and sends them with `PUT /v1/shipments/{id}/events`.

## Relay

`relay/relay.ts` runs on beegent as the `shipline-relay` systemd user service.
It long-polls for requests and loads each page with `stealthfox` through
`scripts/record_tracking.py`, one page at a time. GOFO, LaserShip and OnTrac
are the exceptions: their public tracking pages read a JSON endpoint, so the
relay asks that endpoint directly. LaserShip is part of OnTrac, and both kinds
of number are read from OnTrac's `webtrack.ontrac.com` answer. OnTrac answers
404 for a number it doesn't know and for old deliveries (on 2026-12-10 a June
2026 delivery answered 404 and a July 2026 one still had its timeline). The
Worker reads a 404 as a timeline with no events. The script writes a
format-valid placeholder in place of the tracking number, `fixture-token` in
place of USPS's hidden `-token` value, and `00000` in place of USPS ZIP codes,
so the relay and `scripts/record-tracking` fixtures never hold a real number.
The Worker's parsers read none of these. Install or update it with
`relay/install`, which also writes `~/.config/shipline/relay.env` from
Infisical. Logs: `journalctl --user -u shipline-relay`.

After a connection failure, unreadable poll response or upstream server error,
the relay waits for a readable poll response before reporting the first failed
step to `POST /v1/relay/failures`. It sends the notice only once, separately
from polling, so a lost poll reply cannot duplicate the report. The notice
neither claims shipments nor updates the relay heartbeat.

## Amazon captures

Captures are sample Amazon pages for building the Amazon parser. In the app,
the gear button opens an Amazon sign-in in a `WKWebView` that keeps its
cookies on the phone. **More → Capture pages** loads the order history and up
to three track-package and three order-details pages linked from it, scrubs
each page on the phone with `AmazonScrubber`, then uploads it here.

The scrubber drops scripts, styles, SVG, comments and form fields, and removes
the ship-to, recipient and nav location elements. It then redacts email
addresses, phone numbers, and every name, street, apartment and ZIP it read
from those elements on any captured page.

```sh
curl -H "Authorization: Bearer $SHIPLINE_API_TOKEN" https://shipline.scowalt.com/v1/captures
curl -H "Authorization: Bearer $SHIPLINE_API_TOKEN" https://shipline.scowalt.com/v1/captures/<id> > page.html
```
