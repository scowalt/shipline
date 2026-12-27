# Shipline

A personal iPhone package tracker with carrier push updates, widgets and Live
Activities. It replaces Parcel for one user. See [docs/PLAN.md](docs/PLAN.md)
for the plan and phases.

## Setup

```sh
mise install
mise run setup
```

`mise run setup` installs the Lefthook pre-commit hooks: gitleaks on staged
changes and the [comment-free source](.comment-policy/README.md) check.

## Layout

| Path | Contents |
| --- | --- |
| `Core/` | `ShiplineCore`: domain and DTOs. Builds and tests on Linux and macOS. |
| `Sources/ShiplineKit/` | Platform-neutral app services: App Group, HTTP transport and the shipments service. |
| `Sources/Shipline/` | The SwiftUI app views, shared by iOS and macOS. |
| `Mac/` | The macOS app: menu bar extra, main window, xcodegen spec. |
| `Sources/ShiplineWidget/` | WidgetKit widgets and the out-for-delivery Live Activity. |
| `worker/` | Cloudflare Worker in F# compiled by Fable. See [worker/README.md](worker/README.md). |
| `Support/` | Info.plist, entitlements and the app icon. |

## Build and test

```sh
swift test --package-path Core
python3 -m unittest discover -s scripts -p 'test_*.py'
xtool dev build --triple arm64-apple-ios-simulator
cd worker && dotnet test Shipline.Worker.slnx && bun install && bun run build && bun run test
```

## Simulator

`scripts/sim` builds on Linux and runs the app in a simulator on a Mac over SSH
(`SHIPLINE_SIM_HOST`, default `minith`; empty runs locally).

```sh
scripts/sim run -demo
scripts/sim screenshot shot.png
scripts/sim frame island.png
scripts/sim frame expanded.png expand
scripts/sim smoke
scripts/sim snapshot
scripts/sim shutdown
```

`-demo` shows sample deliveries in every status instead of calling the Worker,
so a build without an API token still has data. The app writes the deliveries
still on their way to `Snapshots/snapshot-app.json` in the App Group container
whenever its list changes, and the widgets read that file. `snapshot` prints it.
In `-demo`, the place Home and every scanned city have fixed coordinates, so
the maps need no geocoding. `-demo -open demo_in_transit` opens that delivery's
page at launch, which `scripts/sim screenshot` can capture without a tap.

Outside `-demo`, the app turns scan locations into coordinates with MapKit's
`MKGeocodingRequest` and keeps them in `geocode-cache.json` in the App Group
container. A place found once is never requested again; a place MapKit can't
find is asked for again after a day.

Run `scripts/sim shutdown` when you finish with the simulator. Each booted
simulator runs over 150 processes on the Mac, and a few left running use
up the per-user process limit on minith, which then refuses every SSH command.

The app keeps the deliveries from its last successful refresh in
`shipments.json`, in the App Group container on iOS and in Application Support
on the Mac. It shows them when a refresh fails, on a cold launch too, with a
notice that says when they were updated. Delivery photos it has fetched stay in
the Caches directory. `-demo` uses `shipments-demo.json` and keeps no photos.

A status push refreshes the saved list and widget even when the app is in the
background. To catch changes that don't trigger an alert, such as a new delivery
date, the iPhone app also requests a refresh when you leave it. Each refresh
requests the next one at least 15 minutes later. `-demo` skips scheduling.

The interval is a minimum, not a timer. iOS can delay or skip background updates.
If you force-quit Shipline, they stop until you open the app again.

`-offline` makes every request fail as if there were no connection. To see the
cached list in the simulator, run `scripts/sim run -demo`, then
`scripts/sim launch -demo -offline`.

`-demo` also starts a sample Live Activity. `-live-activity one,two,three,landing,landed`
picks the scenes, one activity each: 1, 2 or 3 packages out, one of three
delivered, and all delivered. `screenshot` leaves out the Dynamic Island, so
`frame` records two seconds of the screen and keeps the last frame. With
`expand` it long-presses the island first.

The simulator has no camera, so `-scan-image <png>` makes Scan Label in the
add sheet read that image with Vision instead. `scripts/mac-tools/labels.swift`
renders test labels with CoreImage barcodes (`swiftc labels.swift -o labels &&
./labels <dir>` on the Mac). The simulator can't run Vision's barcode detector,
so there the reader falls back to the printed number under the barcode.

`smoke` passes when the app process is running. `install` removes
`aps-environment` from the app and the widget extension before installing,
because the simulator refuses to launch an ad hoc build that has it.

`build --push` and `run --push` also link `Support/Shipline.entitlements` into
the app's `__TEXT,__entitlements` section. The simulator reads entitlements
from that section, so the app gets a Live Activity push-to-start token and real
APNs sandbox pushes reach it. Launch without `-demo`, because the demo doesn't
ask for tokens. The app keeps the token in its preferences:

```sh
scripts/sim run --push
scripts/sim exec 'c=$(xcrun simctl get_app_container "$SIM" com.scowalt.shipline data)
  /usr/libexec/PlistBuddy -c "Print :ShiplineLiveActivityStartToken" "$c/Library/Preferences/com.scowalt.shipline.plist"'
```

Send a `liveactivity` push to that token at `api.sandbox.push.apple.com` with
the APNs key from Infisical project `shipline`.

## Mac app

xtool builds iOS only, so `scripts/mac` syncs the source to a Mac over SSH
(`SHIPLINE_MAC_HOST`, default `minith`; empty runs locally), generates
`Mac/ShiplineMac.xcodeproj` with xcodegen and builds it with Xcode. It writes
`SHIPLINE_API_TOKEN` from Infisical into the built app's Info.plist, never into
the repository.

```sh
scripts/mac run
scripts/mac snapshot menu.png
```

`snapshot` renders the menu bar content to a PNG from inside the app.
`screenshot <png>` and `click <x> <y>` drive the real screen. SSH to minith is
Tailscale SSH, so they need `tailscaled` (the Homebrew Cellar path) granted
Screen Recording and Device Control and Data Access, again after each Tailscale
upgrade.

## Alerting

The Worker reports errors to PostHog and sends `poller` and `relay` heartbeats
to the alerts router as source `shipline`. See
[worker/README.md](worker/README.md#alerting).

The iPhone and Mac apps report failures to read or save shipments, unreadable
successful responses and rejected push registrations through the
[authenticated Worker route](docs/API.md#native-errors). Reports contain only
the failure category, platform and build. The Worker sends PostHog a fixed
message, never the saved list, token or original error. The app sends at most
one report per category every five minutes while running. It does not queue
reports for later. Demo mode and builds without an API token send none.

On an Apple silicon Mac with the iOS 27 simulator, run `scripts/test-native`
to replay these failures with temporary files and intercepted requests.

## API token

The app reads its bearer token from the `ShiplineAPIToken` key in
`Support/Shipline-Info.plist`. The key is empty in the repository, so local and
CI builds show "This build has no Shipline API token". The TestFlight workflow
fills it from the `SHIPLINE_API_TOKEN` secret of the `testflight` environment,
which mirrors Infisical project `shipline` (`prod`). Never commit a filled-in
value.

## Releasing

`scripts/appstore signing` registers the App IDs (App Groups, plus Push
Notifications for the app) and writes signing files. `scripts/testflight`
builds, signs with `aps-environment` set to `production`, and uploads. Both
work the same way as in Skyline and Dayline. They need the App Store Connect
app record and API key described in `scripts/appstore`.
