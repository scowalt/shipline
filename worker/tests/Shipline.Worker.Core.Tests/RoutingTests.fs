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

[<Fact>]
let ``API routes need the token and health does not`` () =
    Assert.Equal(ListShipments, route "GET" "/v1/shipments")
    Assert.Equal(AddShipment, route "POST" "/v1/shipments")
    Assert.Equal(RelayRequests, route "GET" "/v1/relay/requests")
    Assert.Equal(RelayResults, route "POST" "/v1/relay/results")
    Assert.Equal(RelayFailure, route "POST" "/v1/relay/failures")
    Assert.Equal(MethodNotAllowed "POST", route "GET" "/v1/relay/failures")
    Assert.True(needsToken RelayFailure)
    Assert.Equal(MethodNotAllowed "GET, POST", route "DELETE" "/v1/shipments")
    Assert.True(needsToken ListShipments)
    Assert.False(needsToken Health)
    Assert.False(needsToken NotFound)

[<Fact>]
let ``capture routes take an id and need the token`` () =
    Assert.Equal(ListCaptures, route "GET" "/v1/captures")
    Assert.Equal(AddCapture, route "POST" "/v1/captures")
    Assert.Equal(GetCapture "abc", route "GET" "/v1/captures/abc")
    Assert.Equal(DeleteCapture "abc", route "DELETE" "/v1/captures/abc")
    Assert.Equal(MethodNotAllowed "GET, DELETE", route "POST" "/v1/captures/abc")
    Assert.Equal(NotFound, route "GET" "/v1/captures/a/b")
    Assert.True(needsToken (GetCapture "abc"))

[<Fact>]
let ``device events route by shipment id and need the token`` () =
    Assert.Equal(PutShipmentEvents "abc", route "PUT" "/v1/shipments/abc/events")
    Assert.Equal(MethodNotAllowed "PUT", route "POST" "/v1/shipments/abc/events")
    Assert.Equal(NotFound, route "PUT" "/v1/shipments//events")
    Assert.True(needsToken (PutShipmentEvents "abc"))

[<Fact>]
let ``a shipment's delivery photo is read by id and needs the token`` () =
    Assert.Equal(GetDeliveryPhoto "abc", route "GET" "/v1/shipments/abc/photo")
    Assert.Equal(MethodNotAllowed "GET", route "PUT" "/v1/shipments/abc/photo")
    Assert.Equal(NotFound, route "GET" "/v1/shipments//photo")
    Assert.True(needsToken (GetDeliveryPhoto "abc"))

[<Fact>]
let ``a shipment is deleted by id with the token`` () =
    Assert.Equal(DeleteShipment "abc", route "DELETE" "/v1/shipments/abc")
    Assert.Equal(PatchShipment "abc", route "PATCH" "/v1/shipments/abc")
    Assert.Equal(MethodNotAllowed "PATCH, DELETE", route "GET" "/v1/shipments/abc")
    Assert.Equal(NotFound, route "DELETE" "/v1/shipments/a/b")
    Assert.True(needsToken (DeleteShipment "abc"))
