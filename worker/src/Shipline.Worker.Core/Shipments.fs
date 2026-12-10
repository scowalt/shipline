module Shipline.Worker.Core.Shipments

open System.Text.RegularExpressions
open Shipline.Worker.Core.Json
open Shipline.Worker.Core.Tracking

type Carrier =
    | Ups
    | Fedex
    | Usps
    | Amazon
    | Lasership
    | Ontrac
    | Gofo

let carriers = [ Ups; Fedex; Usps; Amazon; Lasership; Ontrac; Gofo ]

let carrierName carrier =
    match carrier with
    | Ups -> "ups"
    | Fedex -> "fedex"
    | Usps -> "usps"
    | Amazon -> "amazon"
    | Lasership -> "lasership"
    | Ontrac -> "ontrac"
    | Gofo -> "gofo"

let parseCarrier (name: string) =
    let wanted = name.Trim().ToLowerInvariant()
    carriers |> List.tryFind (fun carrier -> carrierName carrier = wanted)

let statusName status =
    match status with
    | PreTransit -> "PreTransit"
    | InTransit -> "InTransit"
    | OutForDelivery -> "OutForDelivery"
    | ReadyForPickup -> "ReadyForPickup"
    | Delivered -> "Delivered"
    | AttemptFailed -> "AttemptFailed"
    | Exception -> "Exception"
    | ReturnedToSender -> "ReturnedToSender"

let private statuses =
    [ PreTransit; InTransit; OutForDelivery; ReadyForPickup; Delivered; AttemptFailed; Exception; ReturnedToSender ]

let parseStatus (name: string) =
    statuses |> List.tryFind (fun s -> statusName s = name)

let private minutes n = n * 60

let fedexFloor = minutes 30

let pollInterval (carrier: Carrier) (status: Status option) : int option =
    let interval =
        match status with
        | Some ReadyForPickup
        | Some Delivered -> None
        | Some OutForDelivery -> Some(minutes 10)
        | Some PreTransit
        | Some ReturnedToSender -> Some(minutes 360)
        | Some InTransit
        | Some AttemptFailed
        | Some Exception
        | None -> Some(minutes 60)
    match carrier with
    | Amazon -> None
    | Fedex -> interval |> Option.map (max fedexFloor)
    | Ups
    | Usps
    | Lasership
    | Ontrac
    | Gofo -> interval

let polledCarriersSql =
    carriers
    |> List.filter (fun carrier -> pollInterval carrier None |> Option.isSome)
    |> List.map (carrierName >> sprintf "'%s'")
    |> String.concat ", "
    |> sprintf "(%s)"

let maxDestinationLength = 60

let private destinationIn json =
    match field "destination" json with
    | JNull -> Ok None
    | JString name when name.Trim() = "" -> Ok None
    | JString name when name.Trim().Length <= maxDestinationLength -> Ok(Some(name.Trim()))
    | _ -> Error(sprintf "destination must be a place name of at most %d characters" maxDestinationLength)

type ShipmentChange =
    | ChooseDestination of string option
    | SetArchived of bool

let parseShipmentChange (body: string) : Result<ShipmentChange, string> =
    match parse body with
    | Ok(JObject fields as json) when fields |> List.exists (fst >> (=) "destination") ->
        destinationIn json |> Result.map ChooseDestination
    | Ok(JObject fields) ->
        match fields |> List.tryFind (fst >> (=) "archived") with
        | Some(_, JBool archived) -> Ok(SetArchived archived)
        | _ -> Error "send destination as a place name or null, or archived as true or false"
    | Ok _ -> Error "send destination as a place name or null, or archived as true or false"
    | Error _ -> Error "body is not JSON"

type Item = { Title: string; ImageUrl: string option }

type NewShipment =
    { Carrier: Carrier
      TrackingNumber: string
      Label: string option
      Destination: string option
      OrderId: string option
      Items: Item list }

let private orderIdIn json =
    text (field "order_id" json) |> Option.map (fun n -> n.Trim()) |> Option.filter (fun n -> n <> "")

let private itemsIn json : Item list =
    let images =
        match field "item_images" json with
        | JObject pairs -> pairs |> List.choose (fun (title, url) -> text url |> Option.filter (fun u -> u.StartsWith "https://") |> Option.map (fun u -> title.Trim(), u)) |> Map.ofList
        | _ -> Map.empty
    field "items" json
    |> items
    |> List.choose text
    |> List.distinct
    |> List.map (fun title -> { Title = title; ImageUrl = images.TryFind title })

let parseNewShipment (body: string) : Result<NewShipment, string> =
    match parse body with
    | Error _ -> Error "body is not JSON"
    | Ok json ->
        let number =
            text (field "tracking_number" json)
            |> Option.map (fun n -> n.Replace(" ", "").ToUpperInvariant())
        match text (field "carrier" json) |> Option.bind parseCarrier, number, destinationIn json with
        | None, _, _ -> Error("carrier must be one of " + (carriers |> List.map carrierName |> String.concat ", "))
        | _, None, _ -> Error "tracking_number is required"
        | _, _, Error message -> Error message
        | Some carrier, Some number, Ok destination ->
            Ok { Carrier = carrier; TrackingNumber = number; Label = text (field "label" json); Destination = destination; OrderId = orderIdIn json; Items = itemsIn json }

type PickupInfo =
    { Room: string
      Location: string option
      Pin: string option
      ReadyAt: string }

let pickupSummary (pickup: PickupInfo) : string =
    match pickup.Location with
    | Some location -> sprintf "%s · %s" pickup.Room location
    | None -> pickup.Room

let private pickupIn json : Result<PickupInfo option, string> =
    match field "pickup" json with
    | JNull -> Ok None
    | JObject _ as obj ->
        match text (field "room" obj), text (field "ready_at" obj) with
        | Some room, Some readyAt when room.Trim() <> "" && readyAt.Trim() <> "" ->
            Ok(
                Some
                    { Room = room.Trim()
                      Location = text (field "location" obj) |> Option.map _.Trim() |> Option.filter ((<>) "")
                      Pin = text (field "pin" obj) |> Option.map _.Trim() |> Option.filter ((<>) "")
                      ReadyAt = readyAt.Trim() }
            )
        | _ -> Error "pickup must include room and ready_at"
    | _ -> Error "pickup must be an object or null"

type DeliveryWindow = { Start: string; End: string }

let private offsetInstant (value: string) : System.DateTime option =
    let m =
        Regex.Match(value, @"^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(?::(\d{2}))?(?:\.\d+)?(Z|[+-]\d{2}:\d{2})$")
    if not m.Success then
        None
    else
        let part (i: int) = if m.Groups.[i].Success then int m.Groups.[i].Value else 0
        let offset =
            let zone = m.Groups.[7].Value
            if zone = "Z" then 0
            else (if zone.[0] = '-' then -1 else 1) * (int (zone.Substring(1, 2)) * 60 + int (zone.Substring(4, 2)))
        let inRange =
            part 2 >= 1 && part 2 <= 12 && part 3 >= 1 && part 3 <= 31 && part 4 <= 23 && part 5 <= 59 && part 6 <= 59
            && abs offset <= 18 * 60
        if not inRange || part 3 > System.DateTime.DaysInMonth(part 1, part 2) then
            None
        else
            Some((System.DateTime(part 1, part 2, part 3, part 4, part 5, part 6)).AddMinutes(float -offset))

let private windowIn json : Result<DeliveryWindow option, string> =
    match field "estimated_window" json with
    | JNull -> Ok None
    | JObject _ as window ->
        match text (field "start" window), text (field "end" window) with
        | Some start, Some finish ->
            match offsetInstant start, offsetInstant finish with
            | Some a, Some b when a < b -> Ok(Some { Start = start; End = finish })
            | Some _, Some _ -> Error "estimated_window start must be before its end"
            | _ -> Error "estimated_window start and end must be ISO 8601 times with an offset, such as 2026-12-08T07:00:00-06:00"
        | _ -> Error "estimated_window must have start and end"
    | _ -> Error "estimated_window must be an object or null"

type DeliveryPhoto = { ContentType: string; Data: string }

let maxPhotoBytes = 1_000_000

let private photoTypes = [ "image/jpeg"; "image/png"; "image/webp" ]

let private base64 = Regex(@"^[A-Za-z0-9+/]+={0,2}$")

let private photoIn json : Result<DeliveryPhoto option, string> =
    match field "delivery_photo" json with
    | JNull -> Ok None
    | JObject _ as photo ->
        match text (field "content_type" photo), field "data" photo with
        | Some contentType, JString data when List.contains contentType photoTypes && data.Length % 4 = 0 && base64.IsMatch data ->
            if data.Length > (maxPhotoBytes + 2) / 3 * 4 then
                Error(sprintf "delivery_photo is limited to %d bytes" maxPhotoBytes)
            else
                Ok(Some { ContentType = contentType; Data = data })
        | _ -> Error "delivery_photo must have content_type image/jpeg, image/png or image/webp and base64 data"
    | _ -> Error "delivery_photo must be an object or null"

let deliveryPhotoJson (photo: DeliveryPhoto) : Json =
    JObject [ "content_type", JString photo.ContentType; "data", JString photo.Data ]

type DeviceUpdate =
    { Status: Status option
      Label: string option
      EstimatedDelivery: string option
      EstimatedWindow: DeliveryWindow option
      Destination: string option
      OrderId: string option
      Items: Item list
      Pickup: PickupInfo option
      DeliveryPhoto: DeliveryPhoto option
      Events: Event list }

let parseDeviceUpdate (body: string) : Result<DeviceUpdate, string> =
    match parse body with
    | Error _ -> Error "body is not JSON"
    | Ok json ->
        match text (field "source" json) with
        | Some source when source <> "device" -> Error "source must be device"
        | _ ->
            let events =
                field "events" json
                |> items
                |> List.map (fun e ->
                    match text (field "occurred_at" e), text (field "status" e) |> Option.bind parseStatus, text (field "summary" e) with
                    | Some occurredAt, Some status, Some summary ->
                        Some(Display.event { OccurredAt = occurredAt; Status = status; Summary = summary; Location = text (field "location" e) })
                    | _ -> None)
            let status = text (field "status" json)
            let estimatedDelivery = text (field "estimated_delivery" json)
            match status |> Option.map parseStatus, destinationIn json, pickupIn json, windowIn json, photoIn json with
            | Some None, _, _, _, _ -> Error "status is not a known status"
            | _ when List.contains None events -> Error "events must each have occurred_at, a known status and summary"
            | _, Error message, _, _, _ -> Error message
            | _, _, Error message, _, _ -> Error message
            | _, _, _, Error message, _ -> Error message
            | _, _, _, _, Error message -> Error message
            | _, _, _, Ok(Some _), _ when estimatedDelivery.IsNone -> Error "estimated_window needs estimated_delivery"
            | parsed, Ok destination, Ok pickup, Ok window, Ok photo ->
                let events = events |> List.choose id |> List.sortByDescending (fun e -> e.OccurredAt)
                let newest = events |> List.tryHead |> Option.map (fun e -> e.Status)
                Ok
                    { Status = newest |> Option.orElse (Option.flatten parsed)
                      Label = text (field "label" json) |> Option.map _.Trim() |> Option.filter ((<>) "")
                      EstimatedDelivery = estimatedDelivery
                      EstimatedWindow = window
                      Destination = destination
                      OrderId = orderIdIn json
                      Items = itemsIn json
                      Pickup = pickup
                      DeliveryPhoto = photo
                      Events = events }

type RelayOutcome =
    | Fetched of body: string
    | Failed of reason: string

type RelayResult = { Id: string; Outcome: RelayOutcome }

let parseRelayResults (body: string) : Result<RelayResult list, string> =
    match parse body with
    | Error _ -> Error "body is not JSON"
    | Ok json ->
        let results =
            field "results" json
            |> items
            |> List.map (fun r ->
                match text (field "id" r), field "body" r, text (field "error" r) with
                | Some id, JString page, _ -> Some { Id = id; Outcome = Fetched page }
                | Some id, _, Some reason -> Some { Id = id; Outcome = Failed reason }
                | _ -> None)
        if List.isEmpty results || List.contains None results then Error "results must each have an id and a body or an error"
        else Ok(List.choose id results)

type TrackedPage =
    { Events: Event list
      DestinationCity: string option
      EstimatedDelivery: Due option }

type Poll =
    | Tracked of TrackedPage
    | Unreadable of reason: string

let private deliveredCity (events: Event list) =
    events |> List.tryPick (fun e -> if e.Status = Delivered then e.Location else None)

let private anchoredAt (place: string option) (due: Due) : Due =
    match due with
    | Day _ -> due
    | Window(start, finish) -> Window(Zones.anchor place start, Zones.anchor place finish)
    | By deadline -> By(Zones.anchor place deadline)

let ingest (carrier: Carrier) (outcome: RelayOutcome) : Poll =
    let none (_: string) : 'a option = None
    let parser, destination, estimate =
        match carrier with
        | Ups -> ups, upsDestination, upsEstimate
        | Fedex -> fedex, fedexDestination, fedexEstimate
        | Usps -> usps, none, uspsEstimate
        | Amazon -> (fun _ -> Error "Amazon shipments are tracked by the phone"), none, none
        | Gofo -> gofo, none, gofoEstimate
        | Lasership
        | Ontrac -> ontrac, ontracDestination, ontracEstimate
    match outcome with
    | Failed reason -> Unreadable reason
    | Fetched page ->
        match parser page with
        | Ok events ->
            let events = List.map Display.event events
            let city = destination page |> Option.bind Display.location |> Option.orElse (deliveredCity events)
            let place = events |> List.tryHead |> Option.bind _.Location
            Tracked
                { Events = events
                  DestinationCity = city
                  EstimatedDelivery = estimate page |> Option.map (anchoredAt place) }
        | Error reason -> Unreadable reason

type EstimateColumns =
    { Date: string option
      WindowStart: string option
      WindowEnd: string option }

let estimateColumns (due: Due option) : EstimateColumns =
    let dayOf (time: string) = Some(time.Substring(0, 10))
    match due with
    | None -> { Date = None; WindowStart = None; WindowEnd = None }
    | Some(Day day) -> { Date = Some day; WindowStart = None; WindowEnd = None }
    | Some(Window(start, finish)) -> { Date = dayOf start; WindowStart = Some start; WindowEnd = Some finish }
    | Some(By deadline) -> { Date = dayOf deadline; WindowStart = None; WindowEnd = Some deadline }

let latestStatus (poll: Poll) : Status option =
    match poll with
    | Tracked { Events = newest :: _ } -> Some newest.Status
    | Tracked { Events = [] }
    | Unreadable _ -> None

let private sharedByFedexAndUsps (trackingNumber: string) =
    trackingNumber.Length = 22 && trackingNumber.StartsWith "92" && Seq.forall System.Char.IsDigit trackingNumber

let carrierToTryNext (carrier: Carrier) (trackingNumber: string) (stored: Status option) (poll: Poll) : Carrier option =
    match carrier, stored, poll with
    | Usps, None, Tracked { Events = [] } when sharedByFedexAndUsps trackingNumber -> Some Fedex
    | Fedex, None, Tracked { Events = [] } when sharedByFedexAndUsps trackingNumber -> Some Usps
    | _ -> None

let authorized (expected: string) (header: string option) : bool =
    match header with
    | Some value when expected <> "" && value.StartsWith "Bearer " ->
        let given = value.Substring 7
        let mutable diff = given.Length ^^^ expected.Length
        for i in 0 .. expected.Length - 1 do
            let c = if i < given.Length then int given.[i] else 0
            diff <- diff ||| (c ^^^ int expected.[i])
        diff = 0
    | _ -> false

type StoredEvent =
    { OccurredAt: string
      Status: string
      Summary: string
      Location: string option }

type StoredShipment =
    { Id: string
      Carrier: string
      TrackingNumber: string
      Label: string option
      Status: string
      Source: string
      EstimatedDelivery: string option
      EstimatedWindow: DeliveryWindow option
      UpdatedAt: string
      NextPollAt: string option
      LastPolledAt: string option
      LastError: string option
      ArchivedAt: string option
      Destination: string option
      DestinationCity: string option
      DestinationManual: bool
      OrderId: string option
      OrderIds: string list
      Items: Item list
      Pickup: PickupInfo option
      HasDeliveryPhoto: bool
      Events: StoredEvent list }

let private pickupJson (pickup: PickupInfo option) : Json =
    match pickup with
    | None -> JNull
    | Some p ->
        JObject
            [ "room", JString p.Room
              "location", optional p.Location
              "pin", optional p.Pin
              "ready_at", JString p.ReadyAt ]

let shipmentJson (s: StoredShipment) : Json =
    JObject
        [ "id", JString s.Id
          "carrier", JString s.Carrier
          "tracking_number", JString s.TrackingNumber
          "label", optional s.Label
          "status", JString s.Status
          "source", JString s.Source
          "estimated_delivery", optional s.EstimatedDelivery
          "estimated_window",
          (match s.EstimatedWindow with
           | Some w -> JObject [ "start", JString w.Start; "end", JString w.End ]
           | None -> JNull)
          "updated_at", JString s.UpdatedAt
          "next_poll_at", optional s.NextPollAt
          "last_polled_at", optional s.LastPolledAt
          "last_error", optional s.LastError
          "archived_at", optional s.ArchivedAt
          "destination", optional s.Destination
          "destination_city", optional s.DestinationCity
          "destination_manual", JBool s.DestinationManual
          "order_id", optional s.OrderId
          "order_ids", JArray(s.OrderIds |> List.map JString)
          "items", JArray(s.Items |> List.map (fun i -> JString i.Title))
          "item_images", JObject(s.Items |> List.choose (fun i -> i.ImageUrl |> Option.map (fun u -> i.Title, JString u)))
          "pickup", pickupJson s.Pickup
          "has_delivery_photo", JBool s.HasDeliveryPhoto
          "events",
          JArray(
              s.Events
              |> List.map (fun e ->
                  JObject
                      [ "occurred_at", JString e.OccurredAt
                        "status", JString e.Status
                        "summary", JString e.Summary
                        "location", optional e.Location ])
          ) ]

type RelayRequest =
    { Id: string
      Carrier: string
      TrackingNumber: string }

let relayRequestsJson (requests: RelayRequest list) : string =
    JObject
        [ "requests",
          JArray(
              requests
              |> List.map (fun r ->
                  JObject [ "id", JString r.Id; "carrier", JString r.Carrier; "tracking_number", JString r.TrackingNumber ])
          ) ]
    |> serialize
