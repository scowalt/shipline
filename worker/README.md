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
carries `shipment_id`. Apps register with `PUT /v1/devices/<hex token>` and a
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

The apps read `ShiplineAPNSEnvironment` from Info.plist: `sandbox` in the
repository, and `scripts/testflight` sets it to `production` when it signs a
TestFlight build.
