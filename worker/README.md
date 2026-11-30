# Shipline Worker

Cloudflare Worker written in F# and compiled to JavaScript by Fable. It will own
the D1 database, the carrier poller and the APNs sender. Today it serves
`GET /health`.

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
