# Shipline Worker

Cloudflare Worker written in F# and compiled to JavaScript by Fable. It owns
the D1 database, the carrier poller and the APNs sender.

| Path | Contents |
| --- | --- |
| `src/Shipline.Worker.Core/` | Pure F#: routing, replies, health. Runs on .NET and under Fable. |
| `src/Shipline.Worker/` | The Fable entry point that binds the Workers runtime. |
| `tests/Shipline.Worker.Core.Tests/` | xUnit tests for the core on .NET. |
| `tests/worker/` | Bun tests that run the compiled Worker in `wrangler dev`. |

```sh
dotnet tool restore
dotnet test Shipline.Worker.slnx
bun install
bun run build
bun run test
```

Dependencies are Fable.Core, FSharp.Core, the xUnit test packages and
Wrangler, pinned in `Directory.Packages.props`, `packages.lock.json` and
`bun.lock`.

## Deploy

The Worker serves `https://shipline.scowalt.com` and uses the D1 database `shipline`.

```bash
bun run deploy
```

This builds with Fable, applies `migrations/` to the remote database and deploys. It needs `CLOUDFLARE_API_TOKEN` and `CLOUDFLARE_ACCOUNT_ID`. `SHIPLINE_API_TOKEN` is a Worker secret; its value is in Infisical project `shipline` (`942fb869-f931-49e6-acd5-48caecce707f`), environment `prod`.

## Push notifications

When a shipment's status changes to out for delivery, delivered, attempted,
exception or returned, the Worker sends an APNs alert such as
`Shoes: Out for delivery` to every device in the `devices` table. The payload
carries `shipment_id` and `content-available`, so the app refreshes its list
when the alert arrives. Apps register with `PUT /v1/devices/<hex token>` and a
body of `{"platform":"ios"|"macos","environment":"sandbox"|"production"}`, and
unregister with `DELETE`. Both need the API token. APNs answers of 410 or
`BadDeviceToken` delete the device.

The APNs key lives in three Worker secrets. Their values are in Infisical
project `shipline`, environment `prod`. Set each with `wrangler secret put`,
never in `wrangler.jsonc`, a commit or a log:

| Secret | Meaning |
| --- | --- |
| `APNS_KEY_P8` | The `.p8` signing key, PEM text |
| `APNS_KEY_ID` | The key's 10-character key ID |
| `APNS_TEAM_ID` | The Apple developer team ID |

```sh
infisical secrets get APNS_KEY_P8 --projectId 942fb869-f931-49e6-acd5-48caecce707f --env prod --plain --silent | npx wrangler secret put APNS_KEY_P8
```

Repeat for `APNS_KEY_ID` and `APNS_TEAM_ID`. Until all three exist the Worker
skips sending. The tests set `APNS_ORIGIN` to point the sender at a fake APNs
server; production leaves it unset.

Live Activities go out through the same key. A device that registers with a
`live_activity_start_token` gets a `liveactivity` push-to-start on a day with
packages out, and the app files each activity's own push token with
`PUT /v1/live-activities/{key}/devices/{token}`. The rules are in
[docs/API.md](../docs/API.md#live-activity).

The apps read `ShiplineAPNSEnvironment` from Info.plist: `sandbox` in the
repository, and `scripts/testflight` sets it to `production` when it signs a
TestFlight build.

## Alerting

Scott hears about the Worker through the alerts router at
`https://alerts.scowalt.com` (`ALERTS_URL` in `wrangler.jsonc`), under the
router source `shipline`.

| Secret | Meaning |
| --- | --- |
| `ERROR_TRACKING_HOST` | `https://us.i.posthog.com` |
| `ERROR_TRACKING_KEY` | The PostHog project token (`phc_...`) |
| `ALERTS_HEARTBEAT_TOKEN` | The router's bearer token for source `shipline` |

An unexpected failure in a request or the cron tick still answers 500 or
rethrows, and also posts a `$exception` event with library `shipline-worker`
to PostHog project 308110 ("Shipline, Skyline and Steam Value", shared by the
three apps). The PostHog destination turns a new issue into the P3 router alert
`posthog:shipline:<issue id>`. Reports scrub bearer tokens, URL queries, the
APNs key and device tokens. See the
[error tracking standard](https://github.com/scowalt/mission-control/blob/main/docs/standards/error-tracking.md).

A failed notification, Live Activity push or Live Activity sync still leaves
shipment updates intact. The Worker reports the operation and, for a rejected
push, the HTTP status. It reports identical failures only once per request or
cron tick. Retired device and activity tokens are removed without an incident.

After a failed poll or result submission, the relay remembers the first failed
step until it reads a valid poll response. It then sends one separate notice to
the Worker, which reports it using the same settings as above. The notice is
best effort: a restart can lose the pending step, and a lost reply to the
notice never triggers a retry. The relay heartbeat still covers ongoing outages.
Client errors and the Worker's own `INTERNAL` replies don't trigger a second report.

D1 refuses every query while it exports the database, which the daily backup
does at 07:00 UTC for a few seconds. The Worker asks a refused query or batch
again every 250 ms for up to 10 seconds, then fails as above. Any other D1
error fails at once. The relay gives a poll 15 seconds beyond its 20-second
long poll, so a poll that waits out an export still answers in time.

Each cron tick that finishes its due-shipments update posts these heartbeats to
`<ALERTS_URL>/heartbeat/shipline/<job>?every=<interval>`:

| Job | Interval | Sent when |
| --- | --- | --- |
| `poller` | `15m` | Every successful tick, every 5 minutes. |
| `relay` | `30m` | A successful tick, and the beegent relay called `GET /v1/relay/requests` within the last 180 seconds. |

A failing tick sends no heartbeat, so the router raises the silence. The
`relay_heartbeat` table keeps when the relay last polled. With a missing URL or
token, nothing is sent. A refused or unreachable router or PostHog is logged and
never fails a request or a tick.
