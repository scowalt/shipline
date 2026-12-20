module Shipline.Worker.Core.Tracking

open System
open System.Text.RegularExpressions
open Shipline.Worker.Core.Json

type Status =
    | Ordered
    | PreTransit
    | InTransit
    | OutForDelivery
    | ReadyForPickup
    | Delivered
    | AttemptFailed
    | Exception
    | ReturnedToSender

type Event =
    { OccurredAt: string
      Status: Status
      Summary: string
      Location: string option }

type Due =
    | Day of date: string
    | Window of start: string * finish: string
    | By of deadline: string

let dueDay (due: Due) : string =
    match due with
    | Day day -> day
    | Window(start, _) -> start.Substring(0, 10)
    | By deadline -> deadline.Substring(0, 10)

let classify (summary: string) =
    let s = summary.ToLowerInvariant()
    let has (word: string) = s.Contains word
    if has "return" && has "sender" then ReturnedToSender
    elif has "attempt" then AttemptFailed
    elif has "out for delivery" || has "vehicle for delivery" then OutForDelivery
    elif has "delivered" && not (has "will be delivered") then Delivered
    elif has "label created" || has "created a label" || has "shipment information sent" || has "pre-shipment" || has "awaiting item" then PreTransit
    elif has "exception" || has "delay" || has "damaged" then Exception
    else InTransit

let private pad (n: int) = n.ToString().PadLeft(2, '0')

let private stamp year month day hour minute second offset =
    sprintf "%d-%s-%sT%s:%s:%s%s" year (pad month) (pad day) (pad hour) (pad minute) (pad second) offset

let private clock (value: string) =
    let m = Regex.Match(value.Trim(), @"^(\d{1,2}):(\d{2})(?::(\d{2}))?\s*([AaPp])\.?\s*[Mm]\.?$")
    if not m.Success then None
    else
        let hour = int m.Groups.[1].Value % 12 + (if m.Groups.[4].Value.ToUpperInvariant() = "P" then 12 else 0)
        let second = if m.Groups.[3].Success then int m.Groups.[3].Value else 0
        Some(hour, int m.Groups.[2].Value, second)

let private sortNewestFirst events =
    events |> List.sortByDescending (fun e -> e.OccurredAt)

let private parseJsonWith build source =
    match parse source with
    | Error e -> Error e
    | Ok json ->
        try Ok(build json |> sortNewestFirst) with ex -> Error ex.Message

let ups =
    parseJsonWith (fun json ->
        json
        |> field "trackDetails"
        |> items
        |> List.collect (field "shipmentProgressActivities" >> items)
        |> List.choose (fun a ->
            let date = text (field "date" a) |> Option.map (fun d -> d.Split '/')
            match date, text (field "time" a) |> Option.bind clock, text (field "activityScan" a) with
            | Some [| month; day; year |], Some(h, m, s), Some summary ->
                let milestone = field "milestoneName" a |> field "name" |> text
                let status =
                    match milestone with
                    | Some "Delivered" -> Delivered
                    | Some "Out for Delivery" -> OutForDelivery
                    | Some "Label Created" -> PreTransit
                    | _ -> classify summary
                Some
                    { OccurredAt = stamp (int year) (int month) (int day) h m s (text (field "gmtOffset" a) |> Option.defaultValue "")
                      Status = status
                      Summary = summary
                      Location = text (field "location" a) }
            | _ -> None))

let fedex =
    parseJsonWith (fun json ->
        json
        |> field "output"
        |> field "packages"
        |> items
        |> List.collect (field "scanEventList" >> items)
        |> List.choose (fun e ->
            match text (field "date" e), text (field "time" e), text (field "status" e) with
            | Some date, Some time, Some summary ->
                let status =
                    match text (field "statusCD" e) with
                    | Some "DL" -> Delivered
                    | Some "OD" -> OutForDelivery
                    | Some "OC" -> PreTransit
                    | Some "DE" -> AttemptFailed
                    | Some "RS" -> ReturnedToSender
                    | _ when flag (field "exception" e) || flag (field "delException" e) -> Exception
                    | _ -> classify summary
                Some
                    { OccurredAt = date + "T" + time + (text (field "gmtOffset" e) |> Option.defaultValue "")
                      Status = status
                      Summary = summary
                      Location = text (field "scanLocation" e) }
            | _ -> None))

let private months =
    [ "January"; "February"; "March"; "April"; "May"; "June"; "July"; "August"; "September"; "October"; "November"; "December" ]

let private paragraph cls (block: string) =
    let m = Regex.Match(block, "<p class=\"" + cls + "\">([\\s\\S]*?)</p>")
    if m.Success then
        let inner = Regex.Replace(Regex.Replace(m.Groups.[1].Value, "<[^>]+>", " "), @"\s+", " ").Trim()
        if inner = "" then None else Some inner
    else None

let usps (markup: string) : Result<Event list, string> =
    let blocks = Regex.Split(markup, "<div class=\"tb-step") |> Array.skip 1 |> List.ofArray
    let events =
        blocks
        |> List.choose (fun block ->
            let date =
                paragraph "tb-date" block
                |> Option.map (fun d -> Regex.Match(d, @"^([A-Z][a-z]+) (\d{1,2}), (\d{4}),? (\d{1,2}:\d{2} [AP]M)"))
                |> Option.filter (fun m -> m.Success && List.contains m.Groups.[1].Value months)
            match date, paragraph "tb-status-detail" block with
            | Some m, Some summary ->
                clock m.Groups.[4].Value
                |> Option.map (fun (h, mi, s) ->
                    { OccurredAt = stamp (int m.Groups.[3].Value) (List.findIndex ((=) m.Groups.[1].Value) months + 1) (int m.Groups.[2].Value) h mi s ""
                      Status = classify summary
                      Summary = summary
                      Location = paragraph "tb-location" block })
            | _ -> None)
    if List.isEmpty blocks && markup.Contains "Tracking Not Available" then Ok []
    elif List.isEmpty blocks then Error "no tracking steps"
    else Ok(sortNewestFirst events)

let private cityState city state =
    match city, state with
    | Some c, Some s -> Some(c + ", " + s)
    | _ -> None

let private gofoUtcInstant (value: string) =
    let m = Regex.Match(value, @"^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2})")
    if m.Success then Some(m.Groups.[1].Value + "Z") else None

let private gofoSummary (content: string) =
    Regex.Replace(content, @"\s*For Delivery Issues.*$", "").TrimEnd('.')

let private gofoPackages json =
    match field "data" json with
    | JObject _ as data -> data |> field "success" |> items
    | _ -> failwith "GOFO answered without tracking data"

let gofo =
    parseJsonWith (fun json ->
        gofoPackages json
        |> List.collect (field "trackEventList" >> items)
        |> List.choose (fun e ->
            match text (field "processDate" e) |> Option.bind gofoUtcInstant, text (field "processContent" e) with
            | Some occurredAt, Some content ->
                let summary = gofoSummary content
                let status =
                    match text (field "processCode" e) with
                    | Some "100" -> PreTransit
                    | Some "205" -> Delivered
                    | Some "208" -> OutForDelivery
                    | _ -> classify summary
                Some
                    { OccurredAt = occurredAt
                      Status = status
                      Summary = summary
                      Location = cityState (text (field "processCity" e)) (text (field "processProvince" e)) }
            | _ -> None))

let private ontracStatus (code: string) (summary: string) =
    match code with
    | "DN" | "DLVD" | "CL" | "DM" | "DW" | "OK" | "NFRP" | "DD" | "FOTO" -> Delivered
    | "OFDL" | "OD" -> OutForDelivery
    | "HP" | "AFPR" -> ReadyForPickup
    | "BCLD" | "UTLV" | "RRDV" | "NDMI" | "ACSS" | "NH" | "HO" -> AttemptFailed
    | "CTRF" | "RS" | "CRRT" | "UM" | "EMAR" | "EMOH" | "RETN" | "RETD" -> ReturnedToSender
    | "" | "XX" | "OVRC" | "AUTO" | "EXRL" | "INRL" -> PreTransit
    | "UD" | "DMRT" | "DWDD" | "DC" | "RTNG" | "DR" | "CR" | "EMAD" | "EMOD" | "LOST" | "LC" | "MSPK" | "CCLP" | "RFDM" | "PUKT" | "PURU" -> Exception
    | _ -> classify summary

let private ontracPackages json =
    match field "Packages" json, field "Status" json with
    | JArray packages, _ -> packages
    | _, JNumber 404.0 -> []
    | _ -> failwith "OnTrac answered without tracking data"

let ontrac =
    parseJsonWith (fun json ->
        ontracPackages json
        |> List.collect (field "Events" >> items)
        |> List.choose (fun e ->
            match text (field "ZonedEventDateTime" e), text (field "EventShortDescription" e) with
            | Some occurredAt, Some summary ->
                Some
                    { OccurredAt = occurredAt
                      Status = ontracStatus (text (field "EventCode" e) |> Option.defaultValue "") summary
                      Summary = summary
                      Location = cityState (text (field "City" e)) (text (field "State" e)) }
            | _ -> None))

let private jsonDestination read (source: string) =
    match parse source with
    | Ok json -> read json
    | Error _ -> None

let upsDestination =
    jsonDestination (fun json ->
        json
        |> field "trackDetails"
        |> items
        |> List.tryPick (fun d ->
            let address = field "shipToAddress" d
            cityState (text (field "city" address)) (text (field "state" address))))

let fedexDestination =
    jsonDestination (fun json ->
        json
        |> field "output"
        |> field "packages"
        |> items
        |> List.tryPick (fun p ->
            let recipient = field "recipientAddress" p
            cityState (text (field "city" recipient)) (text (field "stateOrProvinceCode" recipient))))

let ontracDestination =
    jsonDestination (fun json ->
        ontracPackages json
        |> List.tryPick (fun p ->
            let consignee = field "Consignee" p
            cityState (text (field "City" consignee)) (text (field "State" consignee))))

let uspsDestination (markup: string) : string option =
    match usps markup with
    | Ok events ->
        events
        |> List.tryPick (fun e ->
            match e.Status with
            | OutForDelivery
            | ReadyForPickup
            | AttemptFailed
            | Delivered -> e.Location
            | Ordered
            | PreTransit
            | InTransit
            | Exception
            | ReturnedToSender -> None)
    | Error _ -> None

let private isoDay year month day = sprintf "%d-%s-%s" year (pad month) (pad day)

let private jsonDue read (source: string) : Due option =
    match parse source with
    | Ok json -> read json
    | Error _ -> None

let private jsonEstimate read =
    jsonDue (fun json -> read json |> Option.filter (fun (s: string) -> s.Trim() <> "") |> Option.map Day)

let private windowWithin (day: string) (start: string) (finish: string) : Due option =
    let sameDay (stamp: string) = stamp.Length >= 10 && stamp.Substring(0, 10) = day
    if sameDay start && sameDay finish && String.CompareOrdinal(start, finish) < 0 then Some(Window(start, finish)) else None

let private upsDay (value: string) =
    let slashed = Regex.Match(value.Trim(), @"^(\d{1,2})/(\d{1,2})/(\d{4})$")
    let packed = Regex.Match(value.Trim(), @"^(\d{4})(\d{2})(\d{2})$")
    if slashed.Success then Some(isoDay (int slashed.Groups.[3].Value) (int slashed.Groups.[1].Value) (int slashed.Groups.[2].Value))
    elif packed.Success then Some(isoDay (int packed.Groups.[1].Value) (int packed.Groups.[2].Value) (int packed.Groups.[3].Value))
    else None

let private upsWindow (detail: Json) : Due option =
    let clockTime (key: string) =
        text (field key detail)
        |> Option.filter (fun t -> Regex.IsMatch(t, @"^([01]\d|2[0-3]):[0-5]\d:[0-5]\d$"))
    match text (field "sdd" detail) |> Option.bind upsDay, clockTime "sdst", clockTime "sdt" with
    | Some day, Some start, Some finish -> windowWithin day (day + "T" + start) (day + "T" + finish)
    | _ -> None

let upsEstimate =
    jsonDue (fun json ->
        let details = json |> field "trackDetails" |> items
        let scheduled = details |> List.tryPick (fun d -> text (field "scheduledDeliveryDate" d) |> Option.bind upsDay)
        let window =
            details
            |> List.tryPick upsWindow
            |> Option.filter (fun w -> scheduled |> Option.forall (fun day -> day = dueDay w))
        window |> Option.orElse (scheduled |> Option.map Day))

let private fedexWindow (day: string option) (package: Json) : Due option =
    let window = field "estDelTimeWindow" package
    match text (field "estDelTmWindowStart" window), text (field "estDelTmWindowEnd" window) with
    | Some start, Some finish when start.Length >= 10 ->
        windowWithin (day |> Option.defaultValue (start.Substring(0, 10))) start finish
    | _ -> None

let fedexEstimate =
    jsonDue (fun json ->
        let packages = json |> field "output" |> field "packages" |> items
        let day =
            packages
            |> List.tryPick (fun p -> text (field "estDeliveryDt" p))
            |> Option.bind (fun d ->
                let m = Regex.Match(d, @"^(\d{4}-\d{2}-\d{2})")
                if m.Success then Some m.Groups.[1].Value else None)
        packages
        |> List.tryPick (fedexWindow day)
        |> Option.orElse (day |> Option.map Day))

let private uspsPromise (newest: Event) : Due option =
    let at (time: string) =
        clock time
        |> Option.map (fun (h, m, s) -> sprintf "%sT%s:%s:%s" (newest.OccurredAt.Substring(0, 10)) (pad h) (pad m) (pad s))
    let between = Regex.Match(newest.Summary, @"Expected Delivery Between (\d{1,2}:\d{2}\s*[ap]m) and (\d{1,2}:\d{2}\s*[ap]m)", RegexOptions.IgnoreCase)
    let by = Regex.Match(newest.Summary, @"Expected Delivery by (\d{1,2}:\d{2}\s*[ap]m)", RegexOptions.IgnoreCase)
    if between.Success then
        match at between.Groups.[1].Value, at between.Groups.[2].Value with
        | Some start, Some finish when String.CompareOrdinal(start, finish) < 0 -> Some(Window(start, finish))
        | _ -> None
    elif by.Success then
        at by.Groups.[1].Value |> Option.map By
    else
        None

let private uspsBannerDay (markup: string) =
    let block = Regex.Match(markup, "<div class=\"expected_delivery\">([\\s\\S]*?)class=\"hint\"")
    if not block.Success then None
    else
        let words = Regex.Replace(Regex.Replace(block.Groups.[1].Value, "<[^>]+>", " "), @"\s+", " ")
        let m = Regex.Match(words, @"\b(\d{1,2}) ([A-Z][a-z]+) (\d{4})\b")
        if m.Success && List.contains m.Groups.[2].Value months then
            Some(isoDay (int m.Groups.[3].Value) (List.findIndex ((=) m.Groups.[2].Value) months + 1) (int m.Groups.[1].Value))
        else None

let uspsEstimate (markup: string) : Due option =
    let promised =
        match usps markup with
        | Ok(newest :: _) -> uspsPromise newest
        | _ -> None
    match promised, uspsBannerDay markup with
    | Some promise, Some day when dueDay promise = day -> Some promise
    | Some promise, None -> Some promise
    | _, banner -> banner |> Option.map Day

let ontracEstimate =
    jsonEstimate (fun json ->
        ontracPackages json
        |> List.tryPick (fun p -> text (field "ExpectedDeliveryDate" p))
        |> Option.bind (fun d ->
            let m = Regex.Match(d, @"^(\d{4}-\d{2}-\d{2})")
            if m.Success then Some m.Groups.[1].Value else None))

let gofoEstimate =
    jsonEstimate (fun json ->
        gofoPackages json
        |> List.tryPick (fun p -> text (field "estimatedArrivalTime" p))
        |> Option.bind (fun d ->
            let m = Regex.Match(d, @"^(\d{4}-\d{2}-\d{2})")
            if m.Success then Some m.Groups.[1].Value else None))
