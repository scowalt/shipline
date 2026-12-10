module Shipline.Worker.Core.Tests.HeartbeatTests

open Xunit
open Shipline.Worker.Core.Heartbeat

[<Fact>]
let ``the poller beats every 15 minutes under the shipline source`` () =
    Assert.Equal("https://alerts.example.test/heartbeat/shipline/poller?every=15m", endpoint "https://alerts.example.test" Poller)

[<Fact>]
let ``the relay beats every 30 minutes and a trailing slash is ignored`` () =
    Assert.Equal("https://alerts.example.test/heartbeat/shipline/relay?every=30m", endpoint "https://alerts.example.test/" Relay)

[<Fact>]
let ``the token travels as a bearer credential`` () = Assert.Equal("Bearer abc", bearer "abc")

[<Theory>]
[<InlineData(1000, 1000, true)>]
[<InlineData(1180, 1000, true)>]
[<InlineData(1181, 1000, false)>]
[<InlineData(5000, 1000, false)>]
let ``the relay counts as polling for 180 seconds after its last request`` (now: int, polledAt: int, expected: bool) =
    Assert.Equal(expected, relayPolledRecently now (Some polledAt))

[<Fact>]
let ``a relay that never polled is not polling`` () = Assert.False(relayPolledRecently 1000 None)

[<Fact>]
let ``a recent relay poll adds the relay beat`` () = Assert.Equal<Job list>([ Poller; Relay ], due 1100 (Some 1000))

[<Fact>]
let ``a silent relay leaves only the poller beat`` () =
    Assert.Equal<Job list>([ Poller ], due 1500 (Some 1000))
    Assert.Equal<Job list>([ Poller ], due 1500 None)
