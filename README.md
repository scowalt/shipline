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
| `Sources/ShiplineKit/` | Platform-neutral app services: App Group, later the API client and Keychain. |
| `Sources/Shipline/` | The SwiftUI iOS app. |
| `Sources/ShiplineWidget/` | WidgetKit widgets and, later, the Live Activity. |
| `worker/` | Cloudflare Worker in F# compiled by Fable. See [worker/README.md](worker/README.md). |
| `Support/` | Info.plist, entitlements and the app icon. |

## Build and test

```sh
swift test --package-path Core
xtool dev build --triple arm64-apple-ios-simulator
cd worker && dotnet test Shipline.Worker.slnx && bun install && bun run build && bun run test
```

## Simulator

`scripts/sim` builds on Linux and runs the app in a simulator on a Mac over SSH
(`SHIPLINE_SIM_HOST`, default `minith`; empty runs locally).

```sh
scripts/sim run
scripts/sim screenshot shot.png
scripts/sim smoke
```

`smoke` passes when the app process is running. `install` removes
`aps-environment` before installing, because the simulator refuses to launch an
ad hoc build that has it.

## Releasing

`scripts/appstore signing` registers the App IDs (App Groups, plus Push
Notifications for the app) and writes signing files. `scripts/testflight`
builds, signs with `aps-environment` set to `production`, and uploads. Both
work the same way as in Skyline and Dayline. They need the App Store Connect
app record and API key described in `scripts/appstore`.
