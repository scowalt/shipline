module Shipline.Worker.Core.Tests.LiveActivityTests

open System
open System.IO
open Xunit
open Shipline.Worker.Core
open Shipline.Worker.Core.Json
open Shipline.Worker.Core.LiveActivity

let private fixtures =
    let rec up (dir: DirectoryInfo | null) =
        match dir with
        | null -> failwith "fixtures not found above the test binary"
        | dir ->
            let candidate = Path.Combine(dir.FullName, "fixtures", "live-activity")
            if Directory.Exists candidate then Path.Combine(dir.FullName, "fixtures") else up dir.Parent
    up (DirectoryInfo AppContext.BaseDirectory)

let private fixture (name: string) =
    match File.ReadAllText(Path.Combine(fixtures, name)) |> parse with
    | Ok json -> json
    | Error message -> failwith message

let private unix (stamp: string) = Zones.unixOf stamp |> Option.get

let private required name json = text (field name json) |> Option.get

let private package (json: Json) : Package =
    { Id = required "id" json
      Title = required "title" json
      Carrier = required "carrier" json
      Status = Shipments.parseStatus (required "status" json) |> Option.get
      Place = text (field "destination" json)
      DestinationCity = text (field "destination_city" json)
      WindowStart = text (field "estimated_window_start" json)
      WindowEnd = text (field "estimated_window_end" json)
      Events =
        field "events" json
        |> items
        |> List.map (fun e ->
            { Tracking.Event.OccurredAt = required "occurred_at" e
              Status = Shipments.parseStatus (required "status" e) |> Option.get
              Summary = required "summary" e
              Location = text (field "location" e) }) }

let private vectors = fixture "api/live-activity-content.json" |> field "cases" |> items

let private vector name =
    vectors |> List.find (fun c -> text (field "name" c) = Some name)

let private startedFrom (previous: Json) : Running =
    let now = unix (required "now" previous)
    { Key = "2026-12-03-1"
      Group = { Day = Zones.dayOf Zones.eastern now; Place = Some "SoMA" }
      StartedAt = now
      Rows = field "content" previous |> field "packages" |> serialize |> parseStoredRows }

[<Theory>]
[<InlineData("one-fedex")>]
[<InlineData("three-usps")>]
[<InlineData("one-of-three-delivered")>]
[<InlineData("all-delivered")>]
[<InlineData("window-passed")>]
[<InlineData("deadline-passed")>]
[<InlineData("five-out")>]
let ``the Worker sends the content the app's shared vectors expect`` (name: string) =
    let case = vector name
    let now = unix (required "now" case)
    let running = text (field "previous" case) |> Option.map (vector >> startedFrom) |> Option.toList
    let decisions = decide (field "packages" case |> items |> List.map package) running now
    let expected = field "content" case
    match required "decision" case, decisions with
    | "start", [ Start(_, rows, _) ] -> Assert.Equal(expected, contentState rows)
    | "update", [ Update(_, rows, priority) ] ->
        Assert.Equal(expected, contentState rows)
        Assert.Equal(Push.Immediate, priority)
    | "end", [ End(_, rows, dismissAt) ] ->
        Assert.Equal(expected, contentState rows)
        Assert.Equal(unix (required "dismiss_at" case), dismissAt)
    | wanted, other -> failwithf "expected one %s decision, got %A" wanted other

type private Replayed =
    { Key: string
      Group: Group
      StartedAt: int
      Rows: Row list
      EndedAt: int option
      DismissAt: int option }

let private productionRuns = fixture "live-activity/production-runs.json" |> field "packages" |> items |> List.map package

let private asOf (now: int) (p: Package) : Package option =
    let seen = p.Events |> List.filter (fun e -> unix e.OccurredAt <= now)
    match seen |> List.sortByDescending (fun e -> unix e.OccurredAt) with
    | [] -> None
    | newest :: _ -> Some { p with Events = seen; Status = newest.Status }

let private replay (packages: Package list) : Replayed list =
    let scanDays =
        packages
        |> List.collect _.Events
        |> List.filter (fun e -> e.Status = Tracking.OutForDelivery)
        |> List.map (fun e -> Zones.dayOf Zones.eastern (unix e.OccurredAt))
        |> List.distinct
    let ticks =
        scanDays
        |> List.collect (fun day ->
            let midnight = Zones.unixAt Zones.eastern (DateTime.Parse day)
            [ for step in 0 .. 2 * 288 -> midnight + step * 300 ])
    let instants = packages |> List.collect _.Events |> List.map (fun e -> unix e.OccurredAt)
    let timeline = ticks @ instants |> List.distinct |> List.sort
    let apply (activities: Replayed list) (now: int) =
        let running =
            activities
            |> List.filter (fun a -> a.EndedAt.IsNone)
            |> List.map (fun a -> { Running.Key = a.Key; Group = a.Group; StartedAt = a.StartedAt; Rows = a.Rows })
        decide (List.choose (asOf now) packages) running now
        |> List.fold
            (fun (acc: Replayed list) decision ->
                match decision with
                | Start(group, rows, _) ->
                    let wave = acc |> List.filter (fun a -> a.Group.Day = group.Day) |> List.length
                    acc @ [ { Key = sprintf "%s-%d" group.Day (wave + 1); Group = group; StartedAt = now; Rows = rows; EndedAt = None; DismissAt = None } ]
                | Update(key, rows, _) -> acc |> List.map (fun a -> if a.Key = key then { a with Rows = rows } else a)
                | End(key, rows, dismissAt) ->
                    acc |> List.map (fun a -> if a.Key = key then { a with Rows = rows; EndedAt = Some now; DismissAt = Some dismissAt } else a))
            activities
    timeline |> List.fold apply []

let private replayed = lazy (replay productionRuns)

let private expectedRuns =
    [ "2026-09-19", None, "2026-09-19T10:01:00-04:00", "2026-09-19T11:10:00-04:00", 1
      "2026-10-08", None, "2026-10-08T09:50:00-04:00", "2026-10-08T12:28:00-04:00", 1
      "2026-10-20", None, "2026-10-20T07:00:00-04:00", "2026-10-20T12:56:00-04:00", 1
      "2026-11-14", None, "2026-11-14T09:45:00-05:00", "2026-11-14T15:10:00-05:00", 1
      "2026-11-29", Some "SoMA", "2026-11-29T10:14:00-05:00", "2026-11-29T12:52:00-05:00", 1
      "2026-11-29", Some "SoMA", "2026-11-29T18:18:00-05:00", "2026-11-29T21:47:00-05:00", 1
      "2026-11-30", Some "Parents", "2026-11-30T07:44:00-06:00", "2026-11-30T11:47:13-06:00", 1
      "2026-11-30", Some "Parents", "2026-11-30T15:31:00-06:00", "2026-11-30T15:52:00-06:00", 1
      "2026-12-01", Some "SoMA", "2026-12-01T07:00:00-05:00", "2026-12-01T11:09:53-05:00", 1
      "2026-12-01", Some "Parents", "2026-12-01T07:46:00-06:00", "2026-12-01T08:48:10-06:00", 1
      "2026-12-01", Some "SoMA", "2026-12-01T22:42:38-05:00", "2026-12-02T00:00:00-05:00", 1
      "2026-12-02", Some "SoMA", "2026-12-02T07:00:00-05:00", "2026-12-02T13:10:00-05:00", 2
      "2026-12-03", Some "SoMA", "2026-12-03T13:00:00-05:00", "2026-12-03T15:50:00-05:00", 3
      "2026-12-07", Some "SoMA", "2026-12-07T13:00:00-05:00", "2026-12-07T17:50:00-05:00", 1
      "2026-12-08", Some "SoMA", "2026-12-08T07:00:00-05:00", "2026-12-08T11:27:57-05:00", 2
      "2026-12-08", Some "SoMA", "2026-12-08T15:33:00-05:00", "2026-12-08T18:13:00-05:00", 1 ]

[<Fact>]
let ``replaying the 20 production runs starts and ends one activity per wave`` () =
    let actual =
        replayed.Force()
        |> List.map (fun a -> a.Group.Day, a.Group.Place, a.StartedAt, a.EndedAt, a.Rows.Length)
    let expected =
        expectedRuns |> List.map (fun (day, place, started, ended, rows) -> day, place, unix started, Some(unix ended), rows)
    Assert.Equal<(string * string option * int * int option * int) list>(expected, actual)

[<Fact>]
let ``every replayed run is shown, ends within iOS's 8 hours and never starts before 7 AM`` () =
    let activities = replayed.Force()
    let shown = activities |> List.collect (fun a -> a.Rows |> List.map (fun (r: Row) -> r.Id)) |> List.distinct
    Assert.Equal(20, shown.Length)
    for a in activities do
        let zone = if a.Group.Place = Some "Parents" then Zones.Observing -6 else Zones.eastern
        Assert.True(a.EndedAt.Value - a.StartedAt <= activityLimit, sprintf "%s ran %d s" a.Key (a.EndedAt.Value - a.StartedAt))
        Assert.True((Zones.wallClock zone a.StartedAt).Hour >= 7, sprintf "%s started before 7 AM" a.Key)

[<Fact>]
let ``a finished wave lingers 30 minutes and a midnight end goes at once`` () =
    for a in replayed.Force() do
        let wanted = if a.Key = "2026-12-01-3" then a.EndedAt.Value else a.EndedAt.Value + lingerWhenDone
        Assert.Equal(Some wanted, a.DismissAt)

let private outAt (scan: string) (extra: Package -> Package) : Package =
    extra
        { Id = "p1"
          Title = "Rice cooker"
          Carrier = "fedex"
          Status = Tracking.OutForDelivery
          Place = Some "SoMA"
          DestinationCity = Some "New York, NY"
          WindowStart = None
          WindowEnd = None
          Events = [ { OccurredAt = scan; Status = Tracking.OutForDelivery; Summary = "On FedEx vehicle for delivery"; Location = Some "Brooklyn, NY" } ] }

let private starts (packages: Package list) (now: string) =
    decide packages [] (unix now)
    |> List.exists (function
        | Start _ -> true
        | _ -> false)

[<Fact>]
let ``a package out before dawn starts its activity at 7 AM local`` () =
    let early = outAt "2026-12-02T02:24:00-05:00" id
    Assert.False(starts [ early ] "2026-12-02T06:55:00-05:00")
    Assert.True(starts [ early ] "2026-12-02T07:00:00-05:00")

[<Fact>]
let ``a window starts the activity 3 hours before it opens`` () =
    let windowed = outAt "2026-12-02T06:10:00-05:00" (fun p -> { p with WindowStart = Some "2026-12-02T13:15:00-05:00"; WindowEnd = Some "2026-12-02T17:15:00-05:00" })
    Assert.False(starts [ windowed ] "2026-12-02T10:10:00-05:00")
    Assert.True(starts [ windowed ] "2026-12-02T10:15:00-05:00")

[<Fact>]
let ``a deadline starts the activity 8 hours before it`` () =
    let promised = outAt "2026-12-03T07:11:00-05:00" (fun p -> { p with WindowEnd = Some "2026-12-03T21:00:00-05:00" })
    Assert.False(starts [ promised ] "2026-12-03T12:55:00-05:00")
    Assert.True(starts [ promised ] "2026-12-03T13:00:00-05:00")

[<Fact>]
let ``a window from another day is ignored`` () =
    let stale = outAt "2026-12-03T07:11:00-05:00" (fun p -> { p with WindowStart = Some "2026-12-02T13:15:00-05:00"; WindowEnd = Some "2026-12-02T17:15:00-05:00" })
    Assert.True(starts [ stale ] "2026-12-03T07:15:00-05:00")

[<Fact>]
let ``7 AM is the destination's 7 AM`` () =
    let parents = outAt "2026-12-01T05:46:00-06:00" (fun p -> { p with Place = Some "Parents"; DestinationCity = Some "Saint Charles, IL" })
    Assert.False(starts [ parents ] "2026-12-01T06:55:00-06:00")
    Assert.True(starts [ parents ] "2026-12-01T07:00:00-06:00")

[<Fact>]
let ``a package out yesterday starts nothing today`` () =
    Assert.False(starts [ outAt "2026-12-01T22:42:38-05:00" id ] "2026-12-02T07:00:00-05:00")

let private runningSince (started: string) (rows: Row list) : Running =
    { Key = "2026-12-02-1"
      Group = { Day = "2026-12-02"; Place = Some "SoMA" }
      StartedAt = unix started
      Rows = rows }

let private startRows packages now =
    match decide packages [] (unix now) with
    | [ Start(_, rows, _) ] -> rows
    | other -> failwithf "expected a start, got %A" other

[<Fact>]
let ``a running activity is never started again`` () =
    let out = outAt "2026-12-02T06:14:00-05:00" id
    let rows = startRows [ out ] "2026-12-02T07:00:00-05:00"
    Assert.Empty(decide [ out ] [ runningSince "2026-12-02T07:00:00-05:00" rows ] (unix "2026-12-02T07:05:00-05:00"))

[<Theory>]
[<InlineData("Delivered")>]
[<InlineData("ReadyForPickup")>]
[<InlineData("AttemptFailed")>]
[<InlineData("Exception")>]
[<InlineData("ReturnedToSender")>]
let ``the activity ends 30 minutes after its last package stops being out`` (status: string) =
    let out = outAt "2026-12-02T06:14:00-05:00" id
    let rows = startRows [ out ] "2026-12-02T07:00:00-05:00"
    let final = Shipments.parseStatus status |> Option.get
    let settled =
        { out with
            Status = final
            Events = out.Events @ [ { OccurredAt = "2026-12-02T11:28:17-05:00"; Status = final; Summary = status; Location = Some "New York, NY" } ] }
    let now = unix "2026-12-02T11:30:00-05:00"
    match decide [ settled ] [ runningSince "2026-12-02T07:00:00-05:00" rows ] now with
    | [ End(_, [ row ], dismissAt) ] ->
        Assert.False(isOut row.Phase)
        Assert.Equal(now + 30 * 60, dismissAt)
    | other -> failwithf "expected an end, got %A" other

[<Fact>]
let ``a delivered row is green with its time`` () =
    let out = outAt "2026-12-02T06:14:00-05:00" id
    let other = { outAt "2026-12-02T06:50:00-05:00" id with Id = "p2"; Title = "Dress shoes" }
    let rows = startRows [ out; other ] "2026-12-02T07:00:00-05:00"
    let delivered =
        { out with
            Status = Tracking.Delivered
            Events = out.Events @ [ { OccurredAt = "2026-12-02T11:28:17-05:00"; Status = Tracking.Delivered; Summary = "Delivered"; Location = Some "New York, NY" } ] }
    match decide [ delivered; other ] [ runningSince "2026-12-02T07:00:00-05:00" rows ] (unix "2026-12-02T11:30:00-05:00") with
    | [ Update(_, [ first; second ], Push.Immediate) ] ->
        Assert.Equal(("p2", Out), (first.Id, first.Phase))
        Assert.Equal(("p1", Delivered(unix "2026-12-02T11:28:17-05:00")), (second.Id, second.Phase))
    | other -> failwithf "expected an update, got %A" other

[<Fact>]
let ``a new window revision updates quietly`` () =
    let out = outAt "2026-12-02T06:10:00-05:00" (fun p -> { p with WindowEnd = Some "2026-12-02T21:00:00-05:00" })
    let rows = startRows [ out ] "2026-12-02T13:00:00-05:00"
    let revised = { out with WindowStart = Some "2026-12-02T14:00:00-05:00"; WindowEnd = Some "2026-12-02T18:00:00-05:00" }
    match decide [ revised ] [ runningSince "2026-12-02T13:00:00-05:00" rows ] (unix "2026-12-02T13:05:00-05:00") with
    | [ Update(_, [ row ], Push.PowerSaving) ] -> Assert.Equal(Some(Window(unix "2026-12-02T14:00:00-05:00", unix "2026-12-02T18:00:00-05:00")), row.Due)
    | other -> failwithf "expected an update, got %A" other

[<Fact>]
let ``after 8 hours the activity ends and a fresh one starts for what is still out`` () =
    let out = outAt "2026-12-02T06:14:00-05:00" id
    let rows = startRows [ out ] "2026-12-02T07:00:00-05:00"
    let now = unix "2026-12-02T15:00:00-05:00"
    match decide [ out ] [ runningSince "2026-12-02T07:00:00-05:00" rows ] now with
    | [ End("2026-12-02-1", _, dismissAt); Start(group, [ _ ], _) ] ->
        Assert.Equal(now, dismissAt)
        Assert.Equal({ Day = "2026-12-02"; Place = Some "SoMA" }, group)
    | other -> failwithf "expected an end and a start, got %A" other

[<Fact>]
let ``every activity ends at midnight`` () =
    let out = outAt "2026-12-01T22:42:38-05:00" id
    let rows = startRows [ out ] "2026-12-01T22:45:00-05:00"
    let running = { runningSince "2026-12-01T22:45:00-05:00" rows with Group = { Day = "2026-12-01"; Place = Some "SoMA" } }
    let midnight = unix "2026-12-02T00:00:00-05:00"
    match decide [ out ] [ running ] midnight with
    | [ End(_, _, dismissAt) ] -> Assert.Equal(midnight, dismissAt)
    | other -> failwithf "expected an end, got %A" other

[<Fact>]
let ``Amazon's driver-nearby scan shows the row as nearby`` () =
    let out =
        outAt "2026-12-08T09:48:00-05:00" (fun p ->
            { p with
                Carrier = "amazon"
                Events = p.Events @ [ { OccurredAt = "2026-12-08T10:49:00-05:00"; Status = Tracking.OutForDelivery; Summary = "Driver is nearby and arriving soon"; Location = None } ] })
    match startRows [ out ] "2026-12-08T10:50:00-05:00" with
    | [ row ] -> Assert.Equal((Nearby, unix "2026-12-08T09:48:00-05:00"), (row.Phase, row.OutSince))
    | other -> failwithf "expected one row, got %A" other

let private backInTransit (p: Package) =
    { p with
        Status = Tracking.InTransit
        Events = p.Events @ [ { OccurredAt = "2026-12-02T12:40:00-05:00"; Status = Tracking.InTransit; Summary = "Arriving Late"; Location = Some "New York, NY" } ] }

[<Fact>]
let ``a package back in transit leaves the card at the next update`` () =
    let out = outAt "2026-12-02T06:14:00-05:00" id
    let other = { outAt "2026-12-02T06:50:00-05:00" id with Id = "p2"; Title = "Dress shoes" }
    let rows = startRows [ out; other ] "2026-12-02T07:00:00-05:00"
    match decide [ backInTransit out; other ] [ runningSince "2026-12-02T07:00:00-05:00" rows ] (unix "2026-12-02T12:45:00-05:00") with
    | [ Update(_, [ row ], Push.Immediate) ] -> Assert.Equal(("p2", Out), (row.Id, row.Phase))
    | other -> failwithf "expected an update without p1, got %A" other

[<Fact>]
let ``the last package back in transit ends the activity at once`` () =
    let out = outAt "2026-12-02T06:14:00-05:00" id
    let rows = startRows [ out ] "2026-12-02T07:00:00-05:00"
    let now = unix "2026-12-02T12:45:00-05:00"
    match decide [ backInTransit out ] [ runningSince "2026-12-02T07:00:00-05:00" rows ] now with
    | [ End("2026-12-02-1", _, dismissAt) ] -> Assert.Equal(now, dismissAt)
    | other -> failwithf "expected an end, got %A" other

[<Theory>]
[<InlineData("2026-12-02T13:00:00-05:00", "2026-12-02T16:00:00-05:00")>]
[<InlineData(null, "2026-12-02T18:20:00-05:00")>]
let ``a row turns late the moment its window or deadline passes`` (windowStart: string | null, windowEnd: string) =
    let out = outAt "2026-12-02T07:11:00-05:00" (fun p -> { p with WindowStart = Option.ofObj windowStart; WindowEnd = Some windowEnd })
    let rows = startRows [ out ] "2026-12-02T11:00:00-05:00"
    let running = runningSince "2026-12-02T11:00:00-05:00" rows
    let passes = unix windowEnd
    Assert.Empty(decide [ out ] [ running ] (passes - 1))
    match decide [ out ] [ running ] passes with
    | [ Update(_, [ row ], Push.Immediate) ] -> Assert.Equal(Late, row.Phase)
    | other -> failwithf "expected a late update, got %A" other
    let late = { running with Rows = [ { rows.Head with Phase = Late } ] }
    Assert.Empty(decide [ out ] [ late ] (passes + 300))

[<Fact>]
let ``a late package still counts as out`` () =
    let out = outAt "2026-12-02T07:11:00-05:00" (fun p -> { p with WindowEnd = Some "2026-12-02T18:20:00-05:00" })
    match startRows [ out ] "2026-12-02T18:25:00-05:00" with
    | [ row ] ->
        Assert.Equal(Late, row.Phase)
        Assert.Equal(JNumber 1.0, contentState [ row ] |> field "out")
    | other -> failwithf "expected one row, got %A" other

[<Fact>]
let ``stored rows read back as they were written`` () =
    let late = startRows [ outAt "2026-12-02T07:11:00-05:00" (fun p -> { p with WindowEnd = Some "2026-12-02T18:20:00-05:00" }) ] "2026-12-02T18:25:00-05:00"
    let rows = (replayed.Force() |> List.collect _.Rows) @ startRows [ outAt "2026-12-02T06:14:00-05:00" id ] "2026-12-02T07:00:00-05:00" @ late
    Assert.Equal<Row list>(rows, parseStoredRows (storedRows rows))

[<Fact>]
let ``long titles are cut to 60 characters`` () =
    let long = outAt "2026-12-02T06:14:00-05:00" (fun p -> { p with Title = String.replicate 80 "x" })
    match startRows [ long ] "2026-12-02T07:00:00-05:00" with
    | [ row ] -> Assert.Equal(String.replicate 59 "x" + "…", row.Title)
    | other -> failwithf "expected one row, got %A" other
