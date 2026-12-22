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
let ``live activity tokens of 128 bytes are accepted`` () =
    let activityToken = String.replicate 128 "9f"
    Assert.Equal(Some activityToken, DeviceToken.parse activityToken |> Option.map DeviceToken.value)
    Assert.Equal(Ok activityToken, parseActivityToken (sprintf """{"push_token":"%s"}""" activityToken) |> Result.map DeviceToken.value)
    Assert.Equal(None, DeviceToken.parse (String.replicate 513 "9f"))

[<Fact>]
let ``device routes need the token`` () =
    Assert.Equal(Routing.RegisterDevice token, Routing.route "PUT" ("/v1/devices/" + token))
    Assert.Equal(Routing.UnregisterDevice token, Routing.route "DELETE" ("/v1/devices/" + token))
    Assert.Equal(Routing.MethodNotAllowed "PUT, DELETE", Routing.route "GET" ("/v1/devices/" + token))
    Assert.True(Routing.needsToken (Routing.RegisterDevice token))
    Assert.True(Routing.needsToken (Routing.UnregisterDevice token))

[<Fact>]
let ``live activity token routes name the activity and the device`` () =
    let path = "/v1/live-activities/2026-12-08-1/devices/" + token
    Assert.Equal(Routing.RegisterLiveActivity("2026-12-08-1", token), Routing.route "PUT" path)
    Assert.Equal(Routing.UnregisterLiveActivity("2026-12-08-1", token), Routing.route "DELETE" path)
    Assert.Equal(Routing.MethodNotAllowed "PUT, DELETE", Routing.route "GET" path)
    Assert.Equal(Routing.NotFound, Routing.route "PUT" "/v1/live-activities/2026-12-08-1")
    Assert.True(Routing.needsToken (Routing.RegisterLiveActivity("2026-12-08-1", token)))

[<Fact>]
let ``registrations name a platform and an APNs environment`` () =
    Assert.Equal(Ok { Platform = Macos; Environment = Sandbox; LiveActivityStartToken = Unchanged }, parseRegistration """{"platform":"macos","environment":"sandbox"}""")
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
    Assert.Equal(None, alertFor "s1" "Shoes" None (Some Ordered))
    Assert.Equal(None, alertFor "s1" "Shoes" (Some PreTransit) (Some InTransit))
    Assert.Equal(None, alertFor "s1" "Shoes" (Some InTransit) None)

[<Fact>]
let ``unlabeled shipments are titled by carrier and number`` () =
    Assert.Equal("UPS 1Z999", shipmentTitle None "ups" "1Z999")
    Assert.Equal("Shoes", shipmentTitle (Some " Shoes ") "ups" "1Z999")

[<Fact>]
let ``the payload carries the alert, the background refresh flag and the shipment id`` () =
    let json = payload { ShipmentId = "s1"; Title = "Shoes"; Body = "Out for delivery" } |> Json.parse
    Assert.Equal(
        Ok(
            Json.JObject
                [ "aps", Json.JObject [ "alert", Json.JString "Shoes: Out for delivery"; "sound", Json.JString "default"; "content-available", Json.JNumber 1.0 ]
                  "shipment_id", Json.JString "s1" ]
        ),
        json
    )

[<Fact>]
let ``gone and bad tokens unregister the device`` () =
    Assert.Equal(Delivery.Sent, delivery 200 "")
    Assert.Equal(Delivery.Unregistered, delivery 410 """{"reason":"Unregistered"}""")
    Assert.Equal(Delivery.Unregistered, delivery 400 """{"reason":"BadDeviceToken"}""")
    Assert.Equal(Delivery.Failed(429, "TooManyRequests"), delivery 429 """{"reason":"TooManyRequests"}""")
    Assert.Equal(Delivery.Failed(403, "ExpiredProviderToken"), delivery 403 """{"reason":"ExpiredProviderToken"}""")

[<Fact>]
let ``a registration can set or clear the push-to-start token`` () =
    let start = String.replicate 40 "cd"
    Assert.Equal(
        Ok(Replace(DeviceToken.parse start |> Option.get)),
        parseRegistration (sprintf """{"platform":"ios","environment":"production","live_activity_start_token":"%s"}""" start)
        |> Result.map _.LiveActivityStartToken
    )
    Assert.Equal(Ok Remove, parseRegistration """{"platform":"ios","environment":"production","live_activity_start_token":null}""" |> Result.map _.LiveActivityStartToken)
    Assert.True(Result.isError (parseRegistration """{"platform":"ios","environment":"production","live_activity_start_token":"nope"}"""))

[<Fact>]
let ``an activity token registration carries the hex push token`` () =
    Assert.Equal(Ok token, parseActivityToken (sprintf """{"push_token":"%s"}""" token) |> Result.map DeviceToken.value)
    Assert.True(Result.isError (parseActivityToken """{"push_token":"zz"}"""))
    Assert.True(Result.isError (parseActivityToken "{}"))

[<Fact>]
let ``live activity pushes use their own topic and push type`` () =
    Assert.Equal<(string * string) list>([ "apns-push-type", "alert"; "apns-topic", "com.scowalt.shipline"; "apns-priority", "10" ], headers Notification)
    Assert.Equal<(string * string) list>(
        [ "apns-push-type", "liveactivity"; "apns-topic", "com.scowalt.shipline.push-type.liveactivity"; "apns-priority", "5" ],
        headers (LiveActivity PowerSaving)
    )
    Assert.Equal(LiveActivity Immediate, activityKind (StartActivity(Json.JNull, { Title = "t"; Body = "b" })))
    Assert.Equal(LiveActivity Immediate, activityKind (EndActivity 0))
    Assert.Equal(LiveActivity PowerSaving, activityKind (UpdateActivity PowerSaving))

let private content = Json.JObject [ "out", Json.JNumber 1.0 ]

[<Fact>]
let ``a start push carries the attributes, the alert and a 45-minute stale date`` () =
    let attributes = Json.JObject [ "key", Json.JString "2026-12-08-1" ]
    Assert.Equal(
        Ok(
            Json.JObject
                [ "aps",
                  Json.JObject
                      [ "timestamp", Json.JNumber 1000.0
                        "event", Json.JString "start"
                        "content-state", content
                        "stale-date", Json.JNumber 3700.0
                        "attributes-type", Json.JString "DeliveryActivityAttributes"
                        "attributes", attributes
                        "alert", Json.JObject [ "title", Json.JString "Rice cooker"; "body", Json.JString "Out for delivery" ] ] ]
        ),
        activityPayload (StartActivity(attributes, { Title = "Rice cooker"; Body = "Out for delivery" })) content 1000 |> Json.parse
    )

[<Fact>]
let ``update and end pushes carry the content with a stale or dismissal date`` () =
    Assert.Equal(
        Ok(Json.JObject [ "aps", Json.JObject [ "timestamp", Json.JNumber 1000.0; "event", Json.JString "update"; "content-state", content; "stale-date", Json.JNumber 3700.0 ] ]),
        activityPayload (UpdateActivity Immediate) content 1000 |> Json.parse
    )
    Assert.Equal(
        Ok(Json.JObject [ "aps", Json.JObject [ "timestamp", Json.JNumber 1000.0; "event", Json.JString "end"; "content-state", content; "dismissal-date", Json.JNumber 2800.0 ] ]),
        activityPayload (EndActivity 2800) content 1000 |> Json.parse
    )

[<Fact>]
let ``a start push for a busy day fits APNs' 4 KB live activity limit`` () =
    let rows =
        [ for i in 1..12 ->
              { LiveActivity.Row.Id = sprintf "%08d-0000-4000-8000-000000000000" i
                LiveActivity.Row.Title = String.replicate 59 "W" + "…"
                LiveActivity.Row.Carrier = "lasership"
                LiveActivity.Row.Phase = LiveActivity.Delivered 1765000000
                LiveActivity.Row.OutSince = 1765000000
                LiveActivity.Row.Due = Some(LiveActivity.Window(1765000000, 1765010000))
                LiveActivity.Row.Depot = Some "Upper Allen Twp, PA" } ]
    let alert = { Title = "12 packages out for delivery"; Body = String.replicate 3 (String.replicate 60 "W") }
    let attributes = LiveActivity.attributes "2026-12-08-12" { Day = "2026-12-08"; Place = Some(String.replicate 60 "P") }
    let body = activityPayload (StartActivity(attributes, alert)) (LiveActivity.contentState rows) 1765000000
    Assert.True(Encoding.UTF8.GetByteCount body < 4096, sprintf "%d bytes" (Encoding.UTF8.GetByteCount body))
