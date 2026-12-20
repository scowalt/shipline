module Shipline.Worker.Core.LiveActivity

open System
open Shipline.Worker.Core.Json

type Phase =
    | Out
    | Nearby
    | Late
    | Delivered of at: int
    | Attempted
    | Delayed

type Due =
    | Window of start: int * finish: int
    | By of deadline: int

type Row =
    { Id: string
      Title: string
      Carrier: string
      Phase: Phase
      OutSince: int
      Due: Due option
      Depot: string option }

type Package =
    { Id: string
      Title: string
      Carrier: string
      Status: Tracking.Status
      Place: string option
      DestinationCity: string option
      WindowStart: string option
      WindowEnd: string option
      Events: Tracking.Event list }

type Group = { Day: string; Place: string option }

type Running =
    { Key: string
      Group: Group
      StartedAt: int
      Rows: Row list }

type Decision =
    | Start of Group * Row list * Push.ActivityAlert
    | Update of key: string * Row list * Push.Priority
    | End of key: string * Row list * dismissAt: int

let shownPackages = 4
let maxTitleLength = 60
let lingerWhenDone = 30 * 60
let activityLimit = 8 * 60 * 60
let private hour = 60 * 60
let private earliestStart = 7
let private windowLead = 3 * hour

let isOut (phase: Phase) =
    match phase with
    | Out
    | Nearby
    | Late -> true
    | Delivered _
    | Attempted
    | Delayed -> false

type private Run =
    { Package: Package
      Group: Group
      StartsAt: int
      Row: Row }

let private driverNearby (scan: Tracking.Event) = scan.Summary.ToLowerInvariant().Contains "driver is nearby"

let private shortTitle (title: string) =
    let trimmed = title.Trim()
    if trimmed.Length <= maxTitleLength then trimmed else trimmed.Substring(0, maxTitleLength - 1).TrimEnd() + "…"

let private wallOn (day: string) (hours: int) =
    DateTime(int (day.Substring(0, 4)), int (day.Substring(5, 2)), int (day.Substring(8, 2))).AddHours(float hours)

let private zoneOfPlace (packages: Package list) (place: string option) : Zones.Zone =
    let here = packages |> List.filter (fun p -> p.Place = place)
    let scanned =
        here |> List.collect (fun p -> p.Events |> List.filter (fun e -> e.Status = Tracking.OutForDelivery) |> List.map _.Location)
    (List.map _.DestinationCity here) @ scanned
    |> List.tryPick Zones.tryOfLocation
    |> Option.defaultValue Zones.eastern

let private dueOn (zone: Zones.Zone) (day: string) (p: Package) : Due option =
    let onDay seconds = Zones.dayOf zone seconds = day
    match p.WindowStart |> Option.map Zones.unixOf, p.WindowEnd |> Option.bind Zones.unixOf with
    | Some(Some start), Some finish when start < finish && onDay start -> Some(Window(start, finish))
    | None, Some deadline when onDay deadline -> Some(By deadline)
    | _ -> None

let private startRule (zone: Zones.Zone) (day: string) (outSince: int) (due: Due option) =
    let promise =
        match due with
        | Some(Window(start, _)) -> [ start - windowLead ]
        | Some(By deadline) -> [ deadline - activityLimit ]
        | None -> []
    List.max (outSince :: Zones.unixAt zone (wallOn day earliestStart) :: promise)

let private hasPassed (now: int) (due: Due option) =
    match due with
    | Some(Window(_, finish)) -> now >= finish
    | Some(By deadline) -> now >= deadline
    | None -> false

let private run (zoneOf: string option -> Zones.Zone) (now: int) (p: Package) : Run option =
    let timed = p.Events |> List.choose (fun e -> Zones.unixOf e.OccurredAt |> Option.map (fun t -> t, e))
    let scans = timed |> List.filter (fun (_, e) -> e.Status = Tracking.OutForDelivery)
    if List.isEmpty scans then
        None
    else
        let zone = zoneOf p.Place
        let newestScanAt, newestScan = scans |> List.maxBy fst
        let day = Zones.dayOf zone newestScanAt
        let outSince, firstScan = scans |> List.filter (fun (t, _) -> Zones.dayOf zone t = day) |> List.minBy fst
        let landedAt =
            timed
            |> List.filter (fun (t, e) -> t >= outSince && (e.Status = Tracking.Delivered || e.Status = Tracking.ReadyForPickup))
            |> List.map fst
            |> List.sort
            |> List.tryHead
            |> Option.defaultValue (timed |> List.map fst |> List.max)
        let due = dueOn zone day p
        let phase =
            match p.Status with
            | Tracking.Delivered
            | Tracking.ReadyForPickup -> Some(Delivered landedAt)
            | Tracking.AttemptFailed -> Some Attempted
            | Tracking.Exception
            | Tracking.ReturnedToSender -> Some Delayed
            | Tracking.OutForDelivery when driverNearby newestScan -> Some Nearby
            | Tracking.OutForDelivery when hasPassed now due -> Some Late
            | Tracking.OutForDelivery -> Some Out
            | Tracking.Ordered
            | Tracking.InTransit
            | Tracking.PreTransit -> None
        phase
        |> Option.map (fun phase ->
            { Package = p
              Group = { Day = day; Place = p.Place }
              StartsAt = startRule zone day outSince due
              Row =
                { Id = p.Id
                  Title = shortTitle p.Title
                  Carrier = p.Carrier
                  Phase = phase
                  OutSince = outSince
                  Due = due
                  Depot = firstScan.Location } })

let private rank (row: Row) =
    let dueAt =
        match row.Due with
        | Some(Window(start, _)) -> start
        | Some(By deadline) -> deadline
        | None -> Int32.MaxValue
    match row.Phase with
    | Nearby -> 0, 0, row.OutSince
    | Out
    | Late -> 1, dueAt, row.OutSince
    | Attempted
    | Delayed -> 2, 0, row.OutSince
    | Delivered at -> 3, at, row.OutSince

let private ordered (rows: Row list) : Row list = rows |> List.sortBy (fun row -> rank row, row.Id)

let private priority (before: Row list) (after: Row list) : Push.Priority =
    let phases rows = rows |> List.map (fun (r: Row) -> r.Id, r.Phase) |> Map.ofList
    if phases before <> phases after then Push.Immediate else Push.PowerSaving

let private alertFor (rows: Row list) : Push.ActivityAlert =
    match rows with
    | [ only ] -> { Push.ActivityAlert.Title = only.Title; Body = "Out for delivery" }
    | _ ->
        let named = rows |> List.truncate 3 |> List.map _.Title |> String.concat ", "
        let hidden = rows.Length - 3
        { Push.ActivityAlert.Title = sprintf "%d packages out for delivery" rows.Length
          Body = if hidden > 0 then sprintf "%s +%d more" named hidden else named }

let decide (packages: Package list) (running: Running list) (now: int) : Decision list =
    let zoneOf = zoneOfPlace packages
    let runs = packages |> List.choose (run zoneOf now)
    let byId = runs |> List.map (fun r -> r.Package.Id, r) |> Map.ofList
    let today (place: string option) = Zones.dayOf (zoneOf place) now
    let current = runs |> List.filter (fun r -> r.Group.Day = today r.Group.Place)
    let settle (activity: Running) =
        let joining = current |> List.filter (fun r -> r.Group = activity.Group && isOut r.Row.Phase) |> List.map _.Package.Id
        let rows =
            (List.map (fun (row: Row) -> row.Id) activity.Rows) @ joining
            |> List.distinct
            |> List.choose byId.TryFind
            |> List.map _.Row
            |> ordered
        if today activity.Group.Place <> activity.Group.Day || now >= activity.StartedAt + activityLimit then
            Some(End(activity.Key, rows, now))
        elif List.isEmpty rows then
            Some(End(activity.Key, activity.Rows, now))
        elif not (List.exists (fun (row: Row) -> isOut row.Phase) rows) then
            Some(End(activity.Key, rows, now + lingerWhenDone))
        elif rows <> activity.Rows then
            Some(Update(activity.Key, rows, priority activity.Rows rows))
        else
            None
    let settled = running |> List.choose settle
    let ended =
        settled
        |> List.choose (function
            | End(key, _, _) -> Some key
            | Start _
            | Update _ -> None)
    let occupied = running |> List.filter (fun a -> not (List.contains a.Key ended)) |> List.map _.Group
    let starts =
        current
        |> List.groupBy _.Group
        |> List.filter (fun (group, _) -> not (List.contains group occupied))
        |> List.choose (fun (group, members) ->
            let out = members |> List.filter (fun r -> isOut r.Row.Phase)
            if out |> List.exists (fun r -> now >= r.StartsAt) then
                let rows = out |> List.map _.Row |> ordered
                Some(Start(group, rows, alertFor rows))
            else
                None)
    settled @ starts

let private number (n: int) = JNumber(float n)

let private phaseJson (phase: Phase) : Json =
    match phase with
    | Out -> JObject [ "out", JObject [] ]
    | Nearby -> JObject [ "nearby", JObject [] ]
    | Late -> JObject [ "late", JObject [] ]
    | Delivered at -> JObject [ "delivered", JObject [ "at", number at ] ]
    | Attempted -> JObject [ "attempted", JObject [] ]
    | Delayed -> JObject [ "delayed", JObject [] ]

let private dueJson (due: Due option) : Json =
    match due with
    | None -> JNull
    | Some(Window(start, finish)) -> JObject [ "window", JObject [ "start", number start; "end", number finish ] ]
    | Some(By deadline) -> JObject [ "by", JObject [ "deadline", number deadline ] ]

let private rowJson (row: Row) : Json =
    JObject
        [ "id", JString row.Id
          "title", JString row.Title
          "carrier", JString row.Carrier
          "phase", phaseJson row.Phase
          "outSince", number row.OutSince
          "due", dueJson row.Due
          "depot", optional row.Depot ]

let contentState (rows: Row list) : Json =
    let count test = rows |> List.filter (fun (row: Row) -> test row.Phase) |> List.length |> number
    JObject
        [ "packages", JArray(rows |> List.truncate shownPackages |> List.map rowJson)
          "out", count isOut
          "delivered",
          count (function
              | Delivered _ -> true
              | _ -> false)
          "more", number (max 0 (rows.Length - shownPackages)) ]

let attributes (key: string) (group: Group) : Json =
    JObject [ "key", JString key; "day", JString group.Day; "place", optional group.Place ]

let storedRows (rows: Row list) : string = JArray(List.map rowJson rows) |> serialize

let private whole (json: Json) =
    match json with
    | JNumber n when n = Math.Floor n -> Some(int n)
    | _ -> None

let private phaseIn (json: Json) : Phase option =
    match json with
    | JObject [ "out", _ ] -> Some Out
    | JObject [ "nearby", _ ] -> Some Nearby
    | JObject [ "late", _ ] -> Some Late
    | JObject [ "attempted", _ ] -> Some Attempted
    | JObject [ "delayed", _ ] -> Some Delayed
    | JObject [ "delivered", at ] -> whole (field "at" at) |> Option.map Delivered
    | _ -> None

let private dueIn (json: Json) : Due option option =
    match json with
    | JNull -> Some None
    | JObject [ "window", window ] ->
        match whole (field "start" window), whole (field "end" window) with
        | Some start, Some finish -> Some(Some(Window(start, finish)))
        | _ -> None
    | JObject [ "by", by ] -> whole (field "deadline" by) |> Option.map (By >> Some)
    | _ -> None

let private rowIn (json: Json) : Row option =
    match field "id" json, field "title" json, field "carrier" json, phaseIn (field "phase" json), whole (field "outSince" json), dueIn (field "due" json) with
    | JString id, JString title, JString carrier, Some phase, Some outSince, Some due ->
        Some
            { Id = id
              Title = title
              Carrier = carrier
              Phase = phase
              OutSince = outSince
              Due = due
              Depot =
                match field "depot" json with
                | JString depot -> Some depot
                | _ -> None }
    | _ -> None

let parseStoredRows (stored: string) : Row list =
    match parse stored with
    | Ok(JArray rows) -> rows |> List.choose rowIn
    | _ -> []
