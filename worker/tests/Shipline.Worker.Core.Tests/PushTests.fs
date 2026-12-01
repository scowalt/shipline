module Shipline.Worker.Core.Tests.PushTests

open System
open System.Text
open Xunit
open Shipline.Worker.Core
open Shipline.Worker.Core.Push
open Shipline.Worker.Core.Tracking

let private token = String.replicate 32 "ab"

let private decode (segment: string) =
    let padded = segment.Replace('-', '+').Replace('_', '/').PadRight(segment.Length + (4 - segment.Length % 4) % 4, '=')
    Convert.FromBase64String padded |> Encoding.UTF8.GetString |> Json.parse

[<Fact>]
let ``device tokens are 64 or more hex characters`` () =
    Assert.Equal(Some token, DeviceToken.parse (token.ToUpperInvariant()) |> Option.map DeviceToken.value)
    Assert.Equal(None, DeviceToken.parse "abc")
    Assert.Equal(None, DeviceToken.parse (String.replicate 32 "zz"))
    Assert.Equal(None, DeviceToken.parse (token + "a"))

[<Fact>]
let ``device routes need the token`` () =
    Assert.Equal(Routing.RegisterDevice token, Routing.route "PUT" ("/v1/devices/" + token))
    Assert.Equal(Routing.UnregisterDevice token, Routing.route "DELETE" ("/v1/devices/" + token))
    Assert.Equal(Routing.MethodNotAllowed "PUT, DELETE", Routing.route "GET" ("/v1/devices/" + token))
    Assert.True(Routing.needsToken (Routing.RegisterDevice token))
    Assert.True(Routing.needsToken (Routing.UnregisterDevice token))

[<Fact>]
let ``registrations name a platform and an APNs environment`` () =
    Assert.Equal(Ok { Platform = Macos; Environment = Sandbox }, parseRegistration """{"platform":"macos","environment":"sandbox"}""")
    Assert.True(Result.isError (parseRegistration """{"platform":"android","environment":"sandbox"}"""))
    Assert.True(Result.isError (parseRegistration """{"platform":"ios","environment":"staging"}"""))

[<Fact>]
let ``the JWT has an ES256 header with the key id and team claims`` () =
    let parts = (jwtSigningInput "KEY123" "TEAM456" 1700000000).Split '.'
    Assert.Equal(2, parts.Length)
    Assert.Equal(Ok(Json.JObject [ "alg", Json.JString "ES256"; "kid", Json.JString "KEY123" ]), decode parts.[0])
    Assert.Equal(Ok(Json.JObject [ "iss", Json.JString "TEAM456"; "iat", Json.JNumber 1700000000.0 ]), decode parts.[1])
    Assert.DoesNotContain("=", parts.[0] + parts.[1])

[<Fact>]
let ``the JWT is reused for 50 minutes`` () =
    Assert.True(jwtIsFresh 1000 (1000 + 49 * 60))
    Assert.False(jwtIsFresh 1000 (1000 + 50 * 60))

[<Fact>]
let ``changing to out for delivery or delivered alerts`` () =
    Assert.Equal(Some { ShipmentId = "s1"; Title = "Shoes"; Body = "Out for delivery" }, alertFor "s1" "Shoes" (Some InTransit) (Some OutForDelivery))
    Assert.Equal(Some "Delivered", alertFor "s1" "Shoes" (Some OutForDelivery) (Some Delivered) |> Option.map _.Body)
    Assert.Equal(Some "Delivered", alertFor "s1" "Shoes" None (Some Delivered) |> Option.map _.Body)

[<Fact>]
let ``unchanged or in transit statuses stay quiet`` () =
    Assert.Equal(None, alertFor "s1" "Shoes" (Some Delivered) (Some Delivered))
    Assert.Equal(None, alertFor "s1" "Shoes" (Some PreTransit) (Some InTransit))
    Assert.Equal(None, alertFor "s1" "Shoes" (Some InTransit) None)

[<Fact>]
let ``unlabeled shipments are titled by carrier and number`` () =
    Assert.Equal("UPS 1Z999", shipmentTitle None "ups" "1Z999")
    Assert.Equal("Shoes", shipmentTitle (Some " Shoes ") "ups" "1Z999")

[<Fact>]
let ``the payload carries the alert and the shipment id`` () =
    let json = payload { ShipmentId = "s1"; Title = "Shoes"; Body = "Out for delivery" } |> Json.parse
    Assert.Equal(
        Ok(Json.JObject [ "aps", Json.JObject [ "alert", Json.JString "Shoes: Out for delivery"; "sound", Json.JString "default" ]; "shipment_id", Json.JString "s1" ]),
        json
    )

[<Fact>]
let ``gone and bad tokens unregister the device`` () =
    Assert.Equal(Delivery.Sent, delivery 200 "")
    Assert.Equal(Delivery.Unregistered, delivery 410 """{"reason":"Unregistered"}""")
    Assert.Equal(Delivery.Unregistered, delivery 400 """{"reason":"BadDeviceToken"}""")
    Assert.Equal(Delivery.Failed(429, "TooManyRequests"), delivery 429 """{"reason":"TooManyRequests"}""")
    Assert.Equal(Delivery.Failed(403, "ExpiredProviderToken"), delivery 403 """{"reason":"ExpiredProviderToken"}""")
