module Shipline.Worker.Core.Shipments

open Shipline.Worker.Core.Json
open Shipline.Worker.Core.Tracking

type Carrier =
    | Ups
    | Fedex
    | Usps
    | Amazon
    | Lasership

let carrierName carrier =
    match carrier with
    | Ups -> "ups"
    | Fedex -> "fedex"
    | Usps -> "usps"
    | Amazon -> "amazon"
    | Lasership -> "lasership"

let parseCarrier (name: string) =
    match name.Trim().ToLowerInvariant() with
    | "ups" -> Some Ups
    | "fedex" -> Some Fedex
    | "usps" -> Some Usps
    | "amazon" -> Some Amazon
    | "lasership" -> Some Lasership
    | _ -> None

let statusName status =
    match status with
    | PreTransit -> "PreTransit"
    | InTransit -> "InTransit"
    | OutForDelivery -> "OutForDelivery"
    | Delivered -> "Delivered"
    | AttemptFailed -> "AttemptFailed"
    | Exception -> "Exception"
    | ReturnedToSender -> "ReturnedToSender"

let private statuses =
    [ PreTransit; InTransit; OutForDelivery; Delivered; AttemptFailed; Exception; ReturnedToSender ]

let parseStatus (name: string) =
    statuses |> List.tryFind (fun s -> statusName s = name)

let private minutes n = n * 60

let fedexFloor = minutes 30

let pollInterval (carrier: Carrier) (status: Status option) : int option =
    let interval =
        match status with
        | Some Delivered -> None
        | Some OutForDelivery -> Some(minutes 10)
        | Some PreTransit
        | Some ReturnedToSender -> Some(minutes 360)
        | Some InTransit
        | Some AttemptFailed
        | Some Exception
        | None -> Some(minutes 60)
    match carrier with
    | Amazon
    | Lasership -> None
    | Fedex -> interval |> Option.map (max fedexFloor)
    | Ups
    | Usps -> interval

type NewShipment =
    { Carrier: Carrier
      TrackingNumber: string
      Label: string option }

let parseNewShipment (body: string) : Result<NewShipment, string> =
    match parse body with
    | Error _ -> Error "body is not JSON"
    | Ok json ->
        let number =
            text (field "tracking_number" json)
            |> Option.map (fun n -> n.Replace(" ", "").ToUpperInvariant())
        match text (field "carrier" json) |> Option.bind parseCarrier, number with
        | None, _ -> Error "carrier must be ups, fedex, usps, amazon or lasership"
        | _, None -> Error "tracking_number is required"
        | Some carrier, Some number ->
            Ok { Carrier = carrier; TrackingNumber = number; Label = text (field "label" json) }

type DeviceUpdate =
    { Status: Status option
      EstimatedDelivery: string option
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
            match status |> Option.map parseStatus with
            | Some None -> Error "status is not a known status"
            | _ when List.contains None events -> Error "events must each have occurred_at, a known status and summary"
            | parsed ->
                let events = events |> List.choose id |> List.sortByDescending (fun e -> e.OccurredAt)
                let newest = events |> List.tryHead |> Option.map (fun e -> e.Status)
                Ok
                    { Status = newest |> Option.orElse (Option.flatten parsed)
                      EstimatedDelivery = text (field "estimated_delivery" json)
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

type Poll =
    | Tracked of events: Event list
    | Unreadable of reason: string

let ingest (carrier: Carrier) (outcome: RelayOutcome) : Poll =
    let parser =
        match carrier with
        | Ups -> ups
        | Fedex -> fedex
        | Usps -> usps
        | Amazon -> fun _ -> Error "Amazon shipments are tracked by the phone"
        | Lasership -> fun _ -> Error "LaserShip shipments are not read from a tracking page"
    match outcome with
    | Failed reason -> Unreadable reason
    | Fetched page ->
        match parser page with
        | Ok events -> Tracked(List.map Display.event events)
        | Error reason -> Unreadable reason

let latestStatus (poll: Poll) : Status option =
    match poll with
    | Tracked(newest :: _) -> Some newest.Status
    | Tracked []
    | Unreadable _ -> None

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
      UpdatedAt: string
      NextPollAt: string option
      LastPolledAt: string option
      LastError: string option
      ArchivedAt: string option
      Events: StoredEvent list }

let shipmentJson (s: StoredShipment) : Json =
    JObject
        [ "id", JString s.Id
          "carrier", JString s.Carrier
          "tracking_number", JString s.TrackingNumber
          "label", optional s.Label
          "status", JString s.Status
          "source", JString s.Source
          "estimated_delivery", optional s.EstimatedDelivery
          "updated_at", JString s.UpdatedAt
          "next_poll_at", optional s.NextPollAt
          "last_polled_at", optional s.LastPolledAt
          "last_error", optional s.LastError
          "archived_at", optional s.ArchivedAt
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
