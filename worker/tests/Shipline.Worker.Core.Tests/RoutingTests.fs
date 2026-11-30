module Shipline.Worker.Core.Tests.RoutingTests

open Xunit
open Shipline.Worker.Core
open Shipline.Worker.Core.Routing

[<Fact>]
let ``GET and HEAD on the health path route to health`` () =
    Assert.Equal(Health, route "GET" "/health")
    Assert.Equal(Health, route "HEAD" "/health")

[<Fact>]
let ``other methods on the health path are not allowed`` () =
    let reply = route "POST" "/health" |> reply None
    Assert.Equal(405, reply.Status)
    Assert.Contains(("allow", "GET, HEAD"), reply.Headers)

[<Fact>]
let ``unknown paths are not found`` () =
    Assert.Equal(NotFound, route "GET" "/nope")
    Assert.Equal(404, (reply None NotFound).Status)
