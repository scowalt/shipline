module Shipline.Worker.Core.Tests.ShipmentsTests

open System.IO
open Xunit
open Shipline.Worker.Core.Tracking
open Shipline.Worker.Core.Shipments
open Shipline.Worker.Core.Json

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
    Assert.Equal(None, pollInterval Ups (Some Ordered))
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
        Ok(
            NewShipment.Tracked
                { Carrier = Ups
                  TrackingNumber = "1Z999AA10123456784"
                  Merchant = Some "B&H Photo"
                  OrderUrl = Some "https://www.bhphotovideo.com/c/order/1000000001"
                  Label = Some "Shoes"
                  Destination = None
                  OrderId = None
                  Items = [] }
        ),
        parseNewShipment
            """{"carrier":"UPS","tracking_number":"1z999aa1 0123456784","label":"Shoes","merchant":" B&H Photo ","order_url":"https://www.bhphotovideo.com/c/order/1000000001"}"""
    )
    Assert.True(Result.isError (parseNewShipment """{"carrier":"pigeon","tracking_number":"1"}"""))
    Assert.True(Result.isError (parseNewShipment """{"carrier":"ups"}"""))
    Assert.True(Result.isError (parseNewShipment """{"tracking_number":"1Z999"}"""))
    Assert.True(Result.isError (parseNewShipment """{"carrier":"ups","tracking_number":"1Z1","order_url":"http://example.com"}"""))
    Assert.True(Result.isError (parseNewShipment (sprintf """{"carrier":"ups","tracking_number":"1Z1","merchant":"%s"}""" (String.replicate 101 "m"))))
    Assert.True(Result.isError (parseNewShipment "nope"))

[<Fact>]
let ``a pending order without carrier or tracking number is parsed and validated`` () =
    let body =
        """{"merchant":" B&H Photo ","label":" Roland FP-10 ","order_id":" 1000000001 ","destination":"Home","estimated_delivery":"2026-12-28","order_url":"https://www.bhphotovideo.com/orders/1000000001","ordered_at":"2026-12-20T14:00:00Z","items":["Roland FP-10 Digital Piano"],"item_images":{"Roland FP-10 Digital Piano":"https://static.bhphoto.com/fp10.jpg"}}"""
    Assert.Equal(
        Ok(
            NewShipment.Pending
                { Merchant = Some "B&H Photo"
                  Label = Some "Roland FP-10"
                  OrderId = Some "1000000001"
                  Destination = Some "Home"
                  EstimatedDelivery = Some "2026-12-28"
                  OrderUrl = Some "https://www.bhphotovideo.com/orders/1000000001"
                  OrderedAt = Some "2026-12-20T14:00:00Z"
                  Items = [ { Title = "Roland FP-10 Digital Piano"; ImageUrl = Some "https://static.bhphoto.com/fp10.jpg" } ] }
        ),
        parseNewShipment body
    )
    Assert.Equal(
        Ok(
            NewShipment.Pending
                { Merchant = Some "B&H"
                  Label = None
                  OrderId = None
                  Destination = None
                  EstimatedDelivery = None
                  OrderUrl = None
                  OrderedAt = None
                  Items = [] }
        ),
        parseNewShipment """{"carrier":null,"tracking_number":null,"merchant":"B&H"}"""
    )
    Assert.Equal(Error "provide a label, items, merchant, or order_id", parseNewShipment "{}")
    Assert.True(Result.isError (parseNewShipment """{"carrier":"","tracking_number":"","merchant":"B&H"}"""))
    Assert.True(Result.isError (parseNewShipment (sprintf """{"merchant":"%s"}""" (String.replicate 101 "x"))))
    Assert.True(Result.isError (parseNewShipment (sprintf """{"label":"%s"}""" (String.replicate 201 "x"))))
    Assert.True(Result.isError (parseNewShipment """{"label":"Piano","order_url":"http://bhphotovideo.com"}"""))
    Assert.True(Result.isError (parseNewShipment (sprintf """{"label":"Piano","order_url":"https://example.com/%s"}""" (String.replicate 1990 "a"))))
    Assert.True(Result.isError (parseNewShipment """{"label":"Piano","estimated_delivery":"2026-02-30"}"""))
    Assert.True(Result.isError (parseNewShipment """{"label":"Piano","estimated_delivery":"12/28/2026"}"""))
    Assert.True(Result.isError (parseNewShipment """{"label":"Piano","ordered_at":"2026-12-20T14:00:00"}"""))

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
    for status in [ Ordered; PreTransit; InTransit; OutForDelivery; ReadyForPickup; Delivered; AttemptFailed; Exception; ReturnedToSender ] do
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
let ``LaserShip and OnTrac shipments are polled like UPS and read from OnTrac's tracking answer`` () =
    for carrier, name in [ Lasership, "LaserShip"; Ontrac, "OnTrac" ] do
        Assert.Equal(Some carrier, parseCarrier name)
        Assert.Equal(Some 3600, pollInterval carrier None)
        Assert.Equal(Some 3600, pollInterval carrier (Some InTransit))
        Assert.Equal(None, pollInterval carrier (Some Delivered))
        match ingest carrier (Fetched(fixture "ontrac/delivered.json")) with
        | Tracked page ->
            Assert.Equal(Some Delivered, latestStatus (Tracked page))
            Assert.Equal(Some "New York, NY", page.DestinationCity)
            Assert.Equal(Some(Day "2026-12-02"), page.EstimatedDelivery)
            Assert.Equal(Some "Carlstadt, NJ", page.Events.[1].Location)
        | Unreadable reason -> failwith reason

[<Fact>]
let ``every carrier the relay reads is in the relay's SQL list, and only those`` () =
    Assert.Equal("('ups', 'fedex', 'usps', 'lasership', 'ontrac', 'gofo')", polledCarriersSql)
    for carrier in carriers do
        Assert.Equal(Some carrier, parseCarrier (carrierName carrier))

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

let private windowBody (window: string) =
    "{\"estimated_delivery\":\"2026-12-08\",\"estimated_window\":" + window + "}"

let private windowOf (body: string) =
    match parseDeviceUpdate body with
    | Ok update -> update.EstimatedWindow
    | Error message -> failwith message

[<Fact>]
let ``a device update carries a delivery window with the day it belongs to`` () =
    match parseDeviceUpdate (windowBody """{"start":"2026-12-08T07:00:00-06:00","end":"2026-12-08T11:00:00-06:00"}""") with
    | Error message -> failwith message
    | Ok update ->
        Assert.Equal(Some "2026-12-08", update.EstimatedDelivery)
        Assert.Equal(Some { Start = "2026-12-08T07:00:00-06:00"; End = "2026-12-08T11:00:00-06:00" }, update.EstimatedWindow)

[<Fact>]
let ``a null or missing window is no window`` () =
    Assert.Equal(None, windowOf (windowBody "null"))
    Assert.Equal(None, windowOf """{"estimated_delivery":"2026-12-08"}""")

[<Fact>]
let ``a window is compared as instants, so offsets decide which end is first`` () =
    Assert.True(Result.isOk (parseDeviceUpdate (windowBody """{"start":"2026-12-08T23:00:00-06:00","end":"2026-12-09T06:00:00Z"}""")))
    Assert.True(Result.isOk (parseDeviceUpdate (windowBody """{"start":"2026-12-08T07:00:00Z","end":"2026-12-08T11:00:00-06:00"}""")))
    Assert.True(Result.isError (parseDeviceUpdate (windowBody """{"start":"2026-12-08T07:00:00Z","end":"2026-12-08T07:00:00Z"}""")))
    Assert.True(Result.isError (parseDeviceUpdate (windowBody """{"start":"2026-12-08T11:00:00-06:00","end":"2026-12-08T07:00:00-06:00"}""")))
    Assert.True(Result.isError (parseDeviceUpdate (windowBody """{"start":"2026-12-08T07:00:00Z","end":"2026-12-08T00:30:00-06:00"}""")))

[<Fact>]
let ``a malformed window is refused with a message`` () =
    let malformed =
        [ "\"soon\""
          "[]"
          "{}"
          """{"start":"2026-12-08T07:00:00-06:00"}"""
          """{"start":"7 AM","end":"11 AM"}"""
          """{"start":"2026-12-08T07:00:00","end":"2026-12-08T11:00:00"}"""
          """{"start":"2026-02-30T07:00:00Z","end":"2026-03-01T11:00:00Z"}"""
          """{"start":"2026-12-08T25:00:00Z","end":"2026-12-09T11:00:00Z"}""" ]
    for window in malformed do
        match parseDeviceUpdate (windowBody window) with
        | Error message -> Assert.StartsWith("estimated_window", message)
        | Ok _ -> failwithf "accepted %s" window

[<Fact>]
let ``a window without a day is refused`` () =
    match parseDeviceUpdate """{"estimated_window":{"start":"2026-12-08T07:00:00Z","end":"2026-12-08T11:00:00Z"}}""" with
    | Error message -> Assert.Equal("estimated_window needs estimated_delivery", message)
    | Ok _ -> failwith "accepted a window with no day"

[<Fact>]
let ``a stored window is listed as an object and no window as null`` () =
    let stored =
        { Id = "s"
          Tracking = StoredTracking.Tracked("amazon", "TBA000000000011")
          Merchant = None
          OrderUrl = None
          Label = None
          Status = "InTransit"
          Source = "device"
          EstimatedDelivery = Some "2026-12-08"
          EstimatedWindow = Some { Start = "2026-12-08T07:00:00-06:00"; End = "2026-12-08T11:00:00-06:00" }
          CreatedAt = "2026-12-08T12:00:00Z"
          UpdatedAt = "2026-12-08T12:00:00Z"
          NextPollAt = None
          LastPolledAt = None
          LastError = None
          ArchivedAt = None
          Destination = None
          DestinationCity = None
          DestinationManual = false
          OrderId = None
          OrderIds = []
          Items = []
          Pickup = None
          HasDeliveryPhoto = false
          Events = [] }
    Assert.Contains("\"estimated_window\":{\"start\":\"2026-12-08T07:00:00-06:00\",\"end\":\"2026-12-08T11:00:00-06:00\"}", serialize (shipmentJson stored))
    Assert.Contains("\"estimated_window\":null", serialize (shipmentJson { stored with EstimatedWindow = None }))
    let pending =
        { stored with
            Tracking = StoredTracking.Pending
            Merchant = Some "B&H Photo"
            OrderUrl = Some "https://www.bhphotovideo.com/orders/1000000001"
            Status = "Ordered"
            Source = "order" }
    let pendingWire = serialize (shipmentJson pending)
    Assert.Contains("\"carrier\":null", pendingWire)
    Assert.Contains("\"tracking_number\":null", pendingWire)
    Assert.Contains("\"merchant\":\"B&H Photo\"", pendingWire)
    Assert.Contains("\"order_url\":\"https://www.bhphotovideo.com/orders/1000000001\"", pendingWire)

[<Fact>]
let ``a device update without events keeps its own status`` () =
    Assert.Equal(Ok { Status = Some PreTransit; Label = None; EstimatedDelivery = None; EstimatedWindow = None; Destination = None; OrderId = None; Items = []; Pickup = None; DeliveryPhoto = None; Events = [] }, parseDeviceUpdate """{"status":"PreTransit"}""")

[<Fact>]
let ``a device update carries the delivery photo as base64 picture bytes`` () =
    let photoOf (photo: string) =
        parseDeviceUpdate ("{\"status\":\"Delivered\",\"delivery_photo\":" + photo + "}") |> Result.map _.DeliveryPhoto
    Assert.Equal(Ok(Some { ContentType = "image/jpeg"; Data = "/9j/4AAQ" }), photoOf """{"content_type":"image/jpeg","data":"\/9j\/4AAQ"}""")
    Assert.Equal(Ok None, photoOf "null")
    Assert.True(Result.isError (photoOf """{"content_type":"text/html","data":"/9j/4AAQ"}"""))
    Assert.True(Result.isError (photoOf """{"content_type":"image/jpeg","data":"not base64!"}"""))
    Assert.True(Result.isError (photoOf """{"content_type":"image/jpeg","data":""}"""))
    Assert.True(Result.isError (photoOf "\"https://us-prod-temp.s3.amazonaws.com/imageId-1\""))
    let tooLarge = String.replicate ((maxPhotoBytes + 2) / 3 + 1) "AAAA"
    Assert.Equal(Error "delivery_photo is limited to 1000000 bytes", photoOf ("{\"content_type\":\"image/jpeg\",\"data\":\"" + tooLarge + "\"}"))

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
    let destinationOf body =
        parseNewShipment body
        |> Result.map (function
            | NewShipment.Tracked s -> s.Destination
            | NewShipment.Pending p -> p.Destination)
    Assert.Equal(Ok(Some "Office"), destinationOf """{"carrier":"ups","tracking_number":"1Z1","destination":" Office "}""")
    Assert.Equal(Ok None, destinationOf """{"carrier":"ups","tracking_number":"1Z1","destination":""}""")
    Assert.Equal(Ok(Some "Home"), parseDeviceUpdate """{"destination":"Home"}""" |> Result.map (fun u -> u.Destination))
    Assert.True(Result.isError (parseNewShipment """{"carrier":"ups","tracking_number":"1Z1","destination":7}"""))
    Assert.True(Result.isError (parseDeviceUpdate (sprintf "{\"destination\":\"%s\"}" (String.replicate 61 "x"))))

[<Fact>]
let ``a shipment change chooses a destination, archives, or attaches tracking`` () =
    Assert.Equal(Ok(ChooseDestination(Some "Home")), parseShipmentChange """{"destination":"Home"}""")
    Assert.Equal(Ok(ChooseDestination None), parseShipmentChange """{"destination":null}""")
    Assert.Equal(Ok(SetArchived true), parseShipmentChange """{"archived":true}""")
    Assert.Equal(Ok(SetArchived false), parseShipmentChange """{"archived":false}""")
    Assert.Equal(Ok(AttachTracking(Ups, "1Z999AA10123456784")), parseShipmentChange """{"carrier":"UPS","tracking_number":"1z999aa1 0123456784"}""")
    Assert.True(Result.isError (parseShipmentChange """{"carrier":"ups"}"""))
    Assert.True(Result.isError (parseShipmentChange """{"tracking_number":"1Z999"}"""))
    Assert.True(Result.isError (parseShipmentChange """{"carrier":"pigeon","tracking_number":"1Z999"}"""))
    Assert.True(Result.isError (parseShipmentChange """{"archived":"yes"}"""))
    Assert.True(Result.isError (parseShipmentChange """{}"""))
    Assert.True(Result.isError (parseShipmentChange "nope"))

let rec private withoutNewestScan (json: Json) : Json =
    match json with
    | JObject fields ->
        fields
        |> List.map (fun (name, value) ->
            match name, value with
            | ("shipmentProgressActivities" | "scanEventList"), JArray(_ :: older) -> name, JArray older
            | _ -> name, withoutNewestScan value)
        |> JObject
    | JArray values -> JArray(List.map withoutNewestScan values)
    | other -> other

let private outForDelivery (path: string) =
    match parse (fixture path) with
    | Ok json -> serialize (withoutNewestScan json)
    | Error e -> failwith e

[<Fact>]
let ``a UPS, FedEx or USPS package out for delivery already has its destination city`` () =
    for carrier, page in
        [ Ups, outForDelivery "ups/delivered-with-destination.json"
          Fedex, outForDelivery "fedex/delivered-with-destination.json"
          Usps, fixture "usps/out-for-delivery-by.html" ] do
        match ingest carrier (Fetched page) with
        | Tracked page ->
            Assert.Equal(Some OutForDelivery, latestStatus (Tracked page))
            Assert.Equal(Some "New York, NY", page.DestinationCity)
        | Unreadable reason -> failwith reason

[<Fact>]
let ``a USPS package still in transit has no destination city`` () =
    match ingest Usps (Fetched(fixture "usps/in-transit.html")) with
    | Tracked page -> Assert.Equal(None, page.DestinationCity)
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
        [ Ups, upsScheduled, Some(Day "2026-12-03")
          Fedex, fixture "fedex/in-transit.json", Some(Day "2026-12-01")
          Usps, fixture "usps/pre-transit-with-estimate.html", Some(Day "2026-12-07")
          Usps, fixture "usps/in-transit.html", None
          Ups, fixture "ups/delivered.json", None ] do
        match ingest carrier (Fetched page) with
        | Tracked tracked -> Assert.Equal(expected, tracked.EstimatedDelivery)
        | Unreadable reason -> failwith reason

[<Fact>]
let ``a USPS promise is kept at the delivery city's local time with its day`` () =
    let page = fixture "usps/out-for-delivery-by.html"
    let revised = page.Replace("Expected Delivery by 9:00pm", "Expected Delivery Between 12:00pm and 4:00pm")
    for source, promise, columns in
        [ page, By "2026-12-10T21:00:00-05:00", { Date = Some "2026-12-10"; WindowStart = None; WindowEnd = Some "2026-12-10T21:00:00-05:00" }
          revised,
          Window("2026-12-10T12:00:00-05:00", "2026-12-10T16:00:00-05:00"),
          { Date = Some "2026-12-10"; WindowStart = Some "2026-12-10T12:00:00-05:00"; WindowEnd = Some "2026-12-10T16:00:00-05:00" } ] do
        match ingest Usps (Fetched source) with
        | Tracked tracked ->
            Assert.Equal(Some OutForDelivery, latestStatus (Tracked tracked))
            Assert.Equal(Some promise, tracked.EstimatedDelivery)
            Assert.Equal(columns, estimateColumns tracked.EstimatedDelivery)
        | Unreadable reason -> failwith reason
    Assert.Equal({ Date = Some "2026-12-07"; WindowStart = None; WindowEnd = None }, estimateColumns (Some(Day "2026-12-07")))
    Assert.Equal({ Date = None; WindowStart = None; WindowEnd = None }, estimateColumns None)

[<Fact>]
let ``a UPS or FedEx window is kept at the carrier's local time with its day`` () =
    for carrier, page, window in
        [ Ups,
          fixture "ups/out-for-delivery-window.json",
          Window("2026-10-08T12:00:00-04:00", "2026-10-08T16:00:00-04:00")
          Fedex,
          fixture "fedex/out-for-delivery-window.json",
          Window("2026-12-02T09:30:00-05:00", "2026-12-02T13:30:00-05:00") ] do
        match ingest carrier (Fetched page) with
        | Tracked tracked ->
            Assert.Equal(Some OutForDelivery, latestStatus (Tracked tracked))
            Assert.Equal(Some window, tracked.EstimatedDelivery)
            match window with
            | Window(start, finish) ->
                Assert.Equal({ Date = Some(start.Substring(0, 10)); WindowStart = Some start; WindowEnd = Some finish }, estimateColumns tracked.EstimatedDelivery)
            | _ -> failwith "expected a window"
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
    let orderIdOf body =
        parseNewShipment body
        |> Result.map (function
            | NewShipment.Tracked s -> s.OrderId
            | NewShipment.Pending p -> p.OrderId)
    Assert.Equal(Ok(Some "114-0000000-0000001"), orderIdOf """{"carrier":"amazon","tracking_number":"TBA1","order_id":" 114-0000000-0000001 "}""")
    Assert.Equal(Ok None, orderIdOf """{"carrier":"amazon","tracking_number":"TBA1","order_id":""}""")
    Assert.Equal(Ok(Some "114-1"), parseDeviceUpdate """{"order_id":"114-1"}""" |> Result.map (fun u -> u.OrderId))
    Assert.Equal(Ok [ { Title = "Tripod"; ImageUrl = Some "https://m.media-amazon.com/t.jpg" }; { Title = "Mask"; ImageUrl = None } ], parseDeviceUpdate """{"items":[" Tripod ","","Mask","Tripod"],"item_images":{"Tripod":"https://m.media-amazon.com/t.jpg","Mask":"http://x"}}""" |> Result.map (fun u -> u.Items))

[<Fact>]
let ``a 92 number USPS has no tracking for is tried at FedEx, and back`` () =
    let groundEconomy = "9200000000000000000018"
    let empty = ingest Usps (Fetched(fixture "usps/not-available.html"))
    Assert.Equal(Some Fedex, carrierToTryNext Usps groundEconomy None empty)
    Assert.Equal(Some Usps, carrierToTryNext Fedex groundEconomy None (Tracked { Events = []; DestinationCity = None; EstimatedDelivery = None }))
    Assert.Equal(None, carrierToTryNext Usps groundEconomy (Some InTransit) empty)
    Assert.Equal(None, carrierToTryNext Usps "9400000000000000000016" None empty)
    Assert.Equal(None, carrierToTryNext Usps groundEconomy None (Unreadable "blocked"))
    let fedexPage = ingest Fedex (Fetched(fixture "fedex/ground-economy-out-for-delivery.json"))
    Assert.Equal(Some OutForDelivery, latestStatus fedexPage)
    Assert.Equal(None, carrierToTryNext Fedex groundEconomy None fedexPage)
