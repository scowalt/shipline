# Plan: Shipline, a personal package tracker to replace Parcel

Status: draft. All decisions made 2026-11-29.

## Outcome

Scott tracks every delivery in his own iPhone app instead of Parcel
(`parcelapp.net`, App Store id 375589283), and Parcel can be deleted. Phase 1
matches Parcel's features. Later phases add features Parcel lacks and a native
Mac app.

Proof of done for phase 1: for 30 days, every package Parcel shows also shows in
the new app with the same status, and each status change reaches the phone as a
push within 15 minutes of Parcel's push. A parity log records any miss.

The name, icon and look are our own. "Clone" means feature parity, not Parcel's
branding or art.

## Parcel features to match

From parcelapp.net, read 2026-11-29:

| Parcel feature | Phase |
| --- | --- |
| Add a delivery by tracking number, auto-detect carrier | 1 |
| Delivery list (active / delivered), detail with event timeline | 1 |
| Push on every status change | 1 |
| Carriers: USPS, UPS, FedEx, DHL, Amazon US, OnTrac, LaserShip, Apple Store orders | 1 (US carriers Scott actually gets) |
| Remaining ~300 carriers | 2, via an aggregator, only if needed |
| Amazon order sync from a signed-in Amazon account | 1 |
| Map of delivery location | 1 |
| Day counter (days in transit) | 1 |
| Barcode scanner to add a tracking number | 1 |
| Home Screen and Lock Screen widgets | 1 |
| Live Activity for out-for-delivery | 1 |
| Add by forwarding a shipping email | 1 |
| Mac app | 3 |
| Sync across devices | 3 (comes free: the backend is the source of truth) |
| Apple Watch, iPad, web access | Later, on request |

Before phase 1 starts, Scott exports his current Parcel list (or screenshots it)
so the parity test has a real baseline.

## Architecture

Copy Skyline's shape (`~/Code/skyline`): it already solved the same problem for
flights, with polling, APNs, Live Activities, widgets, a ScoBot API and a
residential relay.

```text
ScoBot (email index) ─┐
Email forward ────────┤  Bearer token
iOS app ◄─────────────┼──► Cloudflare Worker ──► relay on beegent ──► public carrier tracking pages
  (later macOS app)   │      ├─ D1
                      │      ├─ Cron poller
                      │      └─ APNs sender
Amazon (on device) ───┘
```

### Repository layout (same as Skyline)

| Path | Contents |
| --- | --- |
| `Core/` | Swift package: domain (Shipment, Carrier, TrackingEvent, delivery state machine), DTOs. Builds and tests on Linux. Shared by iOS and macOS. |
| `Sources/ShiplineKit/` | API client, Keychain, App Group snapshot store, push registration. Platform-neutral. |
| `Sources/Shipline/` | SwiftUI iOS app. |
| `Sources/ShiplineWidget/` | WidgetKit widgets and ActivityKit Live Activity. |
| `worker/` | Cloudflare Worker + D1 migrations, poller, carrier adapters, APNs, email ingest. |
| `fixtures/` | Recorded carrier responses and API contract vectors, loaded by both test suites. |
| `docs/API.md` | Contract between app and Worker. |

Keep every view that the Mac app will reuse free of UIKit, so phase 3 is a new
target, not a port.

### Domain

- `Shipment`: tracking number, carrier, label, source (`Manual | Email | Amazon
  | ScoBot | Scan`), status, ETA, events, archived flag.
- `DeliveryStatus` as a discriminated union: `InfoReceived | InTransit |
  OutForDelivery | AvailableForPickup | Delivered | Exception of reason |
  Expired`. Every carrier adapter maps into it; nothing outside the adapter sees
  carrier status strings.
- Carrier detection: pure function from tracking number to candidate carriers
  (USPS 20–22 digits / `9x` prefix, UPS `1Z`, FedEx 12/15/20 digits, Amazon
  `TBA`, …), tested against fixtures.

### Polling

Adaptive, like Skyline's cron:

| Status | Poll every |
| --- | --- |
| `InfoReceived` | 6 h |
| `InTransit` | 1 h |
| `OutForDelivery` | 10 min |
| `Delivered`, `Expired` | stop; archive after 3 days |

The cron runs every 5 minutes and polls rows where `next_poll_at <= now`.
Polls go through the relay, so adapters stay polite: one page load per shipment
per poll, spaced by `sitepace`.

### Data sources

| Source | Approach | Risk |
| --- | --- | --- |
| USPS, UPS, FedEx, DHL, Apple | Public tracking pages read by the beegent relay with `stealthfox`, with no sign-in. Each adapter has recorded page fixtures. | Pages change; bot blocks |
| OnTrac, LaserShip | LaserShip is now part of OnTrac: lasership.com redirects to ontrac.com, and OnTrac's tracking page shows LaserShip `1LS…` numbers. That page reads `webtrack.ontrac.com/PackageServices/tracking/<number>`, a public JSON endpoint, so the relay asks it directly. The Worker maps OnTrac's event codes to statuses with OnTrac's own code table (`statusCodes.json` on ontrac.com). | Endpoint changes |
| GOFO | GOFO's public tracking page answers from a JSON endpoint without a browser, so the relay posts the number to it directly. GOFO converts times to the `User-Time-Zone` header's zone but always labels them `-0800`, so the relay asks for UTC and the Worker reads the wall clock as UTC. | Endpoint changes |
| Amazon | No buyer API. Parcel signs in on the device and reads order pages. Do the same in a `WKWebView` on the phone; credentials and cookies never leave it. Also parse Amazon shipping emails as a fallback. | Amazon page changes, bot checks |
| Email | Each shipping email in Scott's synced mail (`email_index` in ScoBot's `knowledge.db`) is scanned for tracking numbers and posted to the Worker, like ScoBot does for Skyline. A forwarding address via Cloudflare Email Routing covers mail from other accounts. | Parsing quality |

The relay token and APNs key live in Infisical project `shipline` (`prod`) and
sync to Worker secrets.

## Phases

Each step ends in something runnable.

### Phase 0: project setup

1. Name and bundle ID: Shipline, `com.scowalt.shipline`.
2. Mission Control OpenTofu: GitHub repo, D1 database, custom domain
   `shipline.scowalt.com`, Infisical project. Add a project entry to `CLAUDE.md`.
3. Scaffold from Skyline: `Core`, `xtool.yml`, `scripts/sim`, `scripts/appstore`,
   `scripts/testflight`, Worker skeleton with `/health`, lefthook + gitleaks,
   comment policy.
4. No carrier developer accounts. Official APIs were tried on 2026-11-29: UPS and
   FedEx require a billed shipping account, USPS's identity check failed and DHL
   rejected the request.
5. `monitor`: add a `/health` check. Alerts router: heartbeat for the poller.

Check: `swift test --package-path Core`, Worker tests, simulator boots the empty
app, `/health` returns 200 in production.

### Phase 1: Parcel parity

1. Domain + carrier detection in `Core`, with fixtures.
2. Worker: shipments CRUD, relay adapters (USPS, UPS, FedEx, DHL first), poller,
   D1 schema.
3. App: list, detail timeline, add by number, barcode scan, map, day counter,
   `-demo` mode with sample shipments in every status.
4. APNs push on status change; Live Activity for `OutForDelivery`; widgets.
5. Amazon on-device sign-in and order sync (`WKWebView`, cookies in the
   Keychain, recorded order-page fixtures for the parser).
6. Email ingest (ScoBot job + forwarding address), also the Amazon fallback.
7. Relay adapters for OnTrac, LaserShip, Apple.
8. TestFlight; run beside Parcel for 30 days with the parity log.

Check: the 30-day parity test in "Outcome".

### Phase 2: bespoke features

Collect from Scott after phase 1. Candidates: auto-archive rules, porch-pirate
alert when delivered and no one home (Home Assistant), ScoBot answering "what's
arriving today", calendar entries for ETAs, returns tracking with refund
deadlines, an aggregator for international carriers.

### Phase 3: macOS app

New target sharing `Core`, `Kit` and the views. Needs Xcode on minith (xtool
builds iOS only); add a `scripts/mac` that builds over SSH the way `scripts/sim`
does. Menu bar extra plus a main window. Push via the same APNs key.

## Decisions

1. App name: **Shipline** (`com.scowalt.shipline`), matching Dayline and Skyline.
2. Backend: **F# compiled by Fable** on Cloudflare Workers, per the workspace
   standard (RNGWars and Ignite run it). Port Skyline's APNs, relay and poller
   logic from TypeScript rather than copying it.
3. Carrier data: **public tracking pages through the beegent relay** for every
   carrier. No official carrier APIs (2026-11-29). An aggregator is considered
   only in phase 2.
4. Amazon: **on-device sign-in in phase 1**, like Parcel. Email parsing stays as
   a fallback when Amazon's bot checks break the sign-in.
5. Repository: **public source**, like Dayline and Skyline. Amazon cookies and
   relay tokens never enter the repository.
