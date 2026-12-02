module Shipline.Worker.Core.Tests.ShipmentsTests

open System.IO
open Xunit
open Shipline.Worker.Core.Tracking
open Shipline.Worker.Core.Shipments

let private fixture path =
    let rec up (dir: DirectoryInfo | null) =
        match dir with
        | null -> failwith "fixtures/tracking not found above the test binary"
        | dir ->
            let candidate = Path.Combine(dir.FullName, "fixtures", "tracking", path)
            if File.Exists candidate then candidate else up dir.Parent
    File.ReadAllText(up (DirectoryInfo System.AppContext.BaseDirectory))

[<Fact>]
let ``polling follows the adaptive schedule`` () =
    Assert.Equal(Some(6 * 3600), pollInterval Ups (Some PreTransit))
    Assert.Equal(Some 3600, pollInterval Ups (Some InTransit))
    Assert.Equal(Some 600, pollInterval Usps (Some OutForDelivery))
    Assert.Equal(None, pollInterval Ups (Some Delivered))
    Assert.Equal(Some 3600, pollInterval Ups None)

[<Fact>]
let ``FedEx is never polled more often than every 30 minutes`` () =
    Assert.Equal(Some 1800, pollInterval Fedex (Some OutForDelivery))
    Assert.Equal(Some(6 * 3600), pollInterval Fedex (Some PreTransit))
    Assert.Equal(None, pollInterval Fedex (Some Delivered))

[<Fact>]
let ``a new shipment needs a known carrier and a tracking number`` () =
    Assert.Equal(
        Ok { Carrier = Ups; TrackingNumber = "1Z2EE9400306563242"; Label = Some "Shoes"; Destination = None; OrderId = None; Items = [] },
        parseNewShipment """{"carrier":"UPS","tracking_number":"1z2ee 9400306563242","label":"Shoes"}"""
    )
    Assert.True(Result.isError (parseNewShipment """{"carrier":"pigeon","tracking_number":"1"}"""))
    Assert.True(Result.isError (parseNewShipment """{"carrier":"ups"}"""))
    Assert.True(Result.isError (parseNewShipment "nope"))

[<Fact>]
let ``relay results carry a page or an error`` () =
    Assert.Equal(
        Ok [ { Id = "a"; Outcome = Fetched "{}" }; { Id = "b"; Outcome = Failed "timeout" } ],
        parseRelayResults """{"results":[{"id":"a","body":"{}"},{"id":"b","error":"timeout"}]}"""
    )
    Assert.True(Result.isError (parseRelayResults """{"results":[{"id":"a"}]}"""))
    Assert.True(Result.isError (parseRelayResults """{"results":[]}"""))

[<Fact>]
let ``ingest parses with the carrier's parser and cleans for display`` () =
    match ingest Ups (Fetched(fixture "ups/delivered.json")) with
    | Tracked { Events = events; DestinationCity = city } ->
        Assert.Equal(7, events.Length)
        Assert.Equal(Some "New York, NY", city)
        Assert.Equal({ Event.OccurredAt = "2026-11-14T15:10:00-05:00"; Status = Delivered; Summary = "Delivered"; Location = Some "New York, NY" }, events.Head)
        Assert.Equal(None, (List.last events).Location)
        Assert.Equal(Some Delivered, latestStatus (Tracked { Events = events; DestinationCity = city; EstimatedDelivery = None }))
    | Unreadable reason -> failwith reason

[<Fact>]
let ``unreadable pages and relay failures are recorded, not thrown`` () =
    Assert.True(
        match ingest Fedex (Fetched "<html>blocked</html>") with
        | Unreadable _ -> true
        | Tracked _ -> false
    )
    Assert.Equal(Unreadable "timeout", ingest Usps (Failed "timeout"))
    Assert.Equal(None, latestStatus (Unreadable "timeout"))

[<Fact>]
let ``only the exact bearer token is authorized`` () =
    Assert.True(authorized "secret" (Some "Bearer secret"))
    Assert.False(authorized "secret" (Some "Bearer secreT"))
    Assert.False(authorized "secret" (Some "Bearer secret2"))
    Assert.False(authorized "secret" (Some "secret"))
    Assert.False(authorized "secret" None)
    Assert.False(authorized "" (Some "Bearer "))

[<Fact>]
let ``statuses round-trip through their stored names`` () =
    for status in [ PreTransit; InTransit; OutForDelivery; Delivered; AttemptFailed; Exception; ReturnedToSender ] do
        Assert.Equal(Some status, parseStatus (statusName status))
    Assert.Equal(None, parseStatus "unknown")

[<Fact>]
let ``Amazon shipments are never polled`` () =
    Assert.Equal(None, pollInterval Amazon None)
    Assert.Equal(None, pollInterval Amazon (Some OutForDelivery))
    Assert.Equal(Some Amazon, parseCarrier "Amazon")

[<Fact>]
let ``GOFO shipments are polled like UPS and read from GOFO's tracking answer`` () =
    Assert.Equal(Some Gofo, parseCarrier "GOFO")
    Assert.Equal("gofo", carrierName Gofo)
    Assert.Equal(Some 3600, pollInterval Gofo (Some InTransit))
    Assert.Equal(None, pollInterval Gofo (Some Delivered))
    match ingest Gofo (Fetched(fixture "gofo/delivered.json")) with
    | Tracked page ->
        Assert.Equal(Some Delivered, latestStatus (Tracked page))
        Assert.Equal(Some "New York, NY", page.DestinationCity)
    | Unreadable reason -> failwith reason

[<Fact>]
let ``LaserShip shipments are accepted but never polled`` () =
    Assert.Equal(Some Lasership, parseCarrier "LaserShip")
    Assert.Equal("lasership", carrierName Lasership)
    Assert.Equal(None, pollInterval Lasership None)
    Assert.Equal(None, pollInterval Lasership (Some InTransit))

[<Fact>]
let ``a device update carries events and the newest status wins`` () =
    let body =
        """{"source":"device","status":"PreTransit","estimated_delivery":"2026-11-30","events":[
             {"occurred_at":"2026-11-29T19:40:00-06:00","status":"InTransit","summary":"Package arrived at a carrier facility.","location":"Springfield, US"},
             {"occurred_at":"2026-11-30T07:44:00-06:00","status":"OutForDelivery","summary":"Package is out for delivery.","location":null}]}"""
    match parseDeviceUpdate body with
    | Error message -> failwith message
    | Ok update ->
        Assert.Equal(Some OutForDelivery, update.Status)
        Assert.Equal(Some "2026-11-30", update.EstimatedDelivery)
        Assert.True(([ "Package is out for delivery."; "Package arrived at a carrier facility." ] = (update.Events |> List.map (fun e -> e.Summary))))

[<Fact>]
let ``a device update without events keeps its own status`` () =
    Assert.Equal(Ok { Status = Some PreTransit; EstimatedDelivery = None; Destination = None; OrderId = None; Items = []; Pickup = None; Events = [] }, parseDeviceUpdate """{"status":"PreTransit"}""")

[<Fact>]
let ``a device update parses pickup details and ready for pickup status`` () =
    let body =
        """{"status":"ReadyForPickup","destination":"SoMA","pickup":{"room":"Package Room 3","location":"Envelope","pin":"802414","ready_at":"2026-12-01T00:58:35Z"}}"""
    match parseDeviceUpdate body with
    | Error message -> failwith message
    | Ok update ->
        Assert.Equal(Some ReadyForPickup, update.Status)
        Assert.Equal(Some "SoMA", update.Destination)
        Assert.Equal(Some { Room = "Package Room 3"; Location = Some "Envelope"; Pin = Some "802414"; ReadyAt = "2026-12-01T00:58:35Z" }, update.Pickup)
        Assert.Equal("Package Room 3 · Envelope", pickupSummary update.Pickup.Value)
    Assert.True(Result.isError (parseDeviceUpdate """{"pickup":{"room":""}}"""))
    Assert.Equal(None, pollInterval Ups (Some ReadyForPickup))

[<Fact>]
let ``a bad device update is refused`` () =
    Assert.True(Result.isError (parseDeviceUpdate """{"source":"relay"}"""))
    Assert.True(Result.isError (parseDeviceUpdate """{"status":"Teleported"}"""))
    Assert.True(Result.isError (parseDeviceUpdate """{"events":[{"status":"InTransit"}]}"""))
    Assert.True(Result.isError (parseDeviceUpdate "nope"))

[<Fact>]
let ``a shipment can name its destination place`` () =
    Assert.Equal(Ok(Some "Office"), parseNewShipment """{"carrier":"ups","tracking_number":"1Z1","destination":" Office "}""" |> Result.map (fun s -> s.Destination))
    Assert.Equal(Ok None, parseNewShipment """{"carrier":"ups","tracking_number":"1Z1","destination":""}""" |> Result.map (fun s -> s.Destination))
    Assert.Equal(Ok(Some "Home"), parseDeviceUpdate """{"destination":"Home"}""" |> Result.map (fun u -> u.Destination))
    Assert.True(Result.isError (parseNewShipment """{"carrier":"ups","tracking_number":"1Z1","destination":7}"""))
    Assert.True(Result.isError (parseDeviceUpdate (sprintf "{\"destination\":\"%s\"}" (String.replicate 61 "x"))))

[<Fact>]
let ``a shipment change chooses a destination or archives`` () =
    Assert.Equal(Ok(ChooseDestination(Some "Home")), parseShipmentChange """{"destination":"Home"}""")
    Assert.Equal(Ok(ChooseDestination None), parseShipmentChange """{"destination":null}""")
    Assert.Equal(Ok(SetArchived true), parseShipmentChange """{"archived":true}""")
    Assert.Equal(Ok(SetArchived false), parseShipmentChange """{"archived":false}""")
    Assert.True(Result.isError (parseShipmentChange """{"archived":"yes"}"""))
    Assert.True(Result.isError (parseShipmentChange """{}"""))
    Assert.True(Result.isError (parseShipmentChange "nope"))

let private upsPage = """{"trackDetails":[{"shipToAddress":{"city":"SPRINGFIELD","state":"IL","country":"US"},"shipmentProgressActivities":[
  {"date":"11/12/2026","time":"9:00 A.M.","location":"LOUISVILLE, KY, US","activityScan":"Departed from Facility","gmtOffset":"-05:00"}]}]}"""

let private fedexPage = """{"output":{"packages":[{"destLocationCity":"SPRINGFIELD","destLocationStateCD":"IL","scanEventList":[
  {"date":"2026-11-12","time":"09:00:00","gmtOffset":"-05:00","status":"In transit","statusCD":"IT","scanLocation":"MEMPHIS, TN"}]}]}}"""

[<Fact>]
let ``ingest reads the destination city the carrier page shows`` () =
    for carrier, page in [ Ups, upsPage; Fedex, fedexPage ] do
        match ingest carrier (Fetched page) with
        | Tracked page -> Assert.Equal(Some "Springfield, IL", page.DestinationCity)
        | Unreadable reason -> failwith reason

[<Fact>]
let ``an in-transit page without a destination has no city`` () =
    let page = """{"trackDetails":[{"shipmentProgressActivities":[
      {"date":"11/12/2026","time":"9:00 A.M.","location":"LOUISVILLE, KY, US","activityScan":"Departed from Facility","gmtOffset":"-05:00"}]}]}"""
    match ingest Ups (Fetched page) with
    | Tracked page -> Assert.Equal(None, page.DestinationCity)
    | Unreadable reason -> failwith reason

[<Fact>]
let ``ingest reads the estimated delivery day each carrier page shows`` () =
    let upsScheduled = """{"trackDetails":[{"scheduledDeliveryDate":"12/03/2026","shipmentProgressActivities":[
      {"date":"11/30/2026","time":"9:00 A.M.","location":"LOUISVILLE, KY, US","activityScan":"Departed from Facility","gmtOffset":"-05:00"}]}]}"""
    for carrier, page, expected in
        [ Ups, upsScheduled, Some "2026-12-03"
          Fedex, fixture "fedex/in-transit.json", Some "2026-12-01"
          Usps, fixture "usps/pre-transit-with-estimate.html", Some "2026-12-07"
          Usps, fixture "usps/in-transit.html", None
          Ups, fixture "ups/delivered.json", None ] do
        match ingest carrier (Fetched page) with
        | Tracked tracked -> Assert.Equal(expected, tracked.EstimatedDelivery)
        | Unreadable reason -> failwith reason

[<Fact>]
let ``a USPS page without tracking yet is waiting on the carrier, not an error`` () =
    match ingest Usps (Fetched(fixture "usps/not-available.html")) with
    | Tracked page ->
        Assert.Empty(page.Events)
        Assert.Equal(None, latestStatus (Tracked page))
    | Unreadable reason -> failwith reason
    Assert.True(
        match ingest Usps (Fetched "<html>blocked</html>") with
        | Unreadable _ -> true
        | Tracked _ -> false
    )

[<Fact>]
let ``a shipment can carry its order number`` () =
    Assert.Equal(Ok(Some "114-6563900-4233011"), parseNewShipment """{"carrier":"amazon","tracking_number":"TBA1","order_id":" 114-6563900-4233011 "}""" |> Result.map (fun s -> s.OrderId))
    Assert.Equal(Ok None, parseNewShipment """{"carrier":"amazon","tracking_number":"TBA1","order_id":""}""" |> Result.map (fun s -> s.OrderId))
    Assert.Equal(Ok(Some "114-1"), parseDeviceUpdate """{"order_id":"114-1"}""" |> Result.map (fun u -> u.OrderId))
    Assert.Equal(Ok [ { Title = "Tripod"; ImageUrl = Some "https://m.media-amazon.com/t.jpg" }; { Title = "Mask"; ImageUrl = None } ], parseDeviceUpdate """{"items":[" Tripod ","","Mask","Tripod"],"item_images":{"Tripod":"https://m.media-amazon.com/t.jpg","Mask":"http://x"}}""" |> Result.map (fun u -> u.Items))

[<Fact>]
let ``a 92 number USPS has no tracking for is tried at FedEx, and back`` () =
    let groundEconomy = "9274897642143734639626"
    let empty = ingest Usps (Fetched(fixture "usps/not-available.html"))
    Assert.Equal(Some Fedex, carrierToTryNext Usps groundEconomy None empty)
    Assert.Equal(Some Usps, carrierToTryNext Fedex groundEconomy None (Tracked { Events = []; DestinationCity = None; EstimatedDelivery = None }))
    Assert.Equal(None, carrierToTryNext Usps groundEconomy (Some InTransit) empty)
    Assert.Equal(None, carrierToTryNext Usps "9400150105799139837940" None empty)
    Assert.Equal(None, carrierToTryNext Usps groundEconomy None (Unreadable "blocked"))
    let fedexPage = ingest Fedex (Fetched(fixture "fedex/ground-economy-out-for-delivery.json"))
    Assert.Equal(Some OutForDelivery, latestStatus fedexPage)
    Assert.Equal(None, carrierToTryNext Fedex groundEconomy None fedexPage)
