module Shipline.Worker.Core.Tests.TrackingTests

open System.IO
open Xunit
open Shipline.Worker.Core.Tracking

let private fixtures =
    let rec up (dir: DirectoryInfo | null) =
        match dir with
        | null -> failwith "fixtures/tracking not found above the test binary"
        | dir ->
            let candidate = Path.Combine(dir.FullName, "fixtures", "tracking")
            if Directory.Exists candidate then candidate else up dir.Parent
    up (DirectoryInfo System.AppContext.BaseDirectory)

let private fixture path =
    File.ReadAllText(Path.Combine(fixtures, path))

let private parsed result =
    match result with
    | Ok events -> events
    | Error e -> failwith e

[<Fact>]
let ``UPS delivered page yields the full timeline newest first`` () =
    let events = fixture "ups/delivered.json" |> ups |> parsed
    Assert.Equal(7, events.Length)
    Assert.Equal({ OccurredAt = "2026-11-14T15:10:00-05:00"; Status = Delivered; Summary = "DELIVERED"; Location = Some "NEW YORK, NY, US" }, events.Head)
    Assert.Equal(OutForDelivery, events.[1].Status)
    Assert.Equal("2026-11-14T00:05:00-05:00", events.[3].OccurredAt)
    Assert.Equal(PreTransit, (List.last events).Status)

[<Fact>]
let ``FedEx delivered page yields the full timeline newest first`` () =
    let events = fixture "fedex/delivered.json" |> fedex |> parsed
    Assert.Equal(17, events.Length)
    Assert.Equal({ OccurredAt = "2026-11-17T10:40:29-05:00"; Status = Delivered; Summary = "Delivered"; Location = Some "New York, NY" }, events.Head)
    Assert.Equal(OutForDelivery, events.[1].Status)
    Assert.Equal(None, events.[2].Location)
    Assert.Equal(PreTransit, (List.last events).Status)

[<Fact>]
let ``USPS delivered page yields the full timeline newest first`` () =
    let events = fixture "usps/delivered.html" |> usps |> parsed
    Assert.Equal(9, events.Length)
    Assert.Equal({ OccurredAt = "2026-11-07T15:56:00"; Status = Delivered; Summary = "Delivered, Front Desk/Reception/Mail Room"; Location = Some "NEW YORK, NY 00000" }, events.Head)
    Assert.Equal(OutForDelivery, events.[1].Status)
    Assert.Equal(PreTransit, (List.last events).Status)
    Assert.True(events |> List.skip 2 |> List.take 6 |> List.forall (fun e -> e.Status = InTransit))

[<Fact>]
let ``GOFO delivered answer yields the full timeline newest first, in UTC`` () =
    let events = fixture "gofo/delivered.json" |> gofo |> parsed
    Assert.Equal(8, events.Length)
    Assert.Equal({ OccurredAt = "2026-12-02T08:07:37Z"; Status = Delivered; Summary = "Delivered, Door/Yard"; Location = Some "New York, NY" }, events.Head)
    Assert.Equal(OutForDelivery, events.[1].Status)
    Assert.Equal(InTransit, events.[2].Status)
    Assert.Equal({ OccurredAt = "2026-11-30T17:49:47Z"; Status = PreTransit; Summary = "Shipping Label Created"; Location = None }, List.last events)

[<Fact>]
let ``a GOFO number GOFO doesn't know yet has no events, and a non-GOFO answer is an error`` () =
    Assert.Equal<Event list>([], fixture "gofo/not-found.json" |> gofo |> parsed)
    Assert.True(Result.isError (gofo "<html>blocked</html>"))
    Assert.True(Result.isError (gofo """{"code":500}"""))

[<Fact>]
let ``OnTrac delivered answer yields the full timeline newest first, at each scan's local time`` () =
    let events = fixture "ontrac/delivered.json" |> ontrac |> parsed
    Assert.Equal(7, events.Length)
    Assert.Equal({ OccurredAt = "2026-11-30T20:48:18-05:00"; Status = Delivered; Summary = "Package Delivered"; Location = Some "NEW YORK, NY" }, events.Head)
    Assert.Equal(OutForDelivery, events.[1].Status)
    Assert.Equal({ OccurredAt = "2026-11-30T10:53:33-05:00"; Status = InTransit; Summary = "Loaded onto vehicle"; Location = Some "CARLSTADT, NJ" }, events.[2])
    Assert.Equal({ OccurredAt = "2026-11-27T15:22:20-05:00"; Status = PreTransit; Summary = "On its way to OnTrac"; Location = None }, List.last events)
    Assert.Equal(Some(Day "2026-12-02"), ontracEstimate (fixture "ontrac/delivered.json"))
    Assert.Equal(Some "NEW YORK, NY", ontracDestination (fixture "ontrac/delivered.json"))

[<Fact>]
let ``an OnTrac weather delay is an exception and keeps the time zone of the place it happened`` () =
    let events = fixture "ontrac/weather-delay.json" |> ontrac |> parsed
    Assert.Equal(8, events.Length)
    Assert.Equal({ OccurredAt = "2026-07-17T21:00:00-07:00"; Status = Exception; Summary = "Weather delay"; Location = Some "CHANDLER, AZ" }, events.[4])
    Assert.Equal(Delivered, events.Head.Status)

[<Theory>]
[<InlineData("DLVD", "Delivered")>]
[<InlineData("FOTO", "Delivered")>]
[<InlineData("OD", "OutForDelivery")>]
[<InlineData("HP", "ReadyForPickup")>]
[<InlineData("NDMI", "AttemptFailed")>]
[<InlineData("RS", "ReturnedToSender")>]
[<InlineData("XX", "PreTransit")>]
[<InlineData("LOST", "Exception")>]
[<InlineData("ARRD", "InTransit")>]
let ``OnTrac event codes map to statuses by OnTrac's own code table`` (code: string, expected: string) =
    let answer = sprintf """{"Packages":[{"Events":[{"EventCode":"%s","EventShortDescription":"Scan","ZonedEventDateTime":"2026-12-01T09:00:00-05:00"}]}]}""" code
    Assert.Equal(expected, sprintf "%A" (answer |> ontrac |> parsed |> List.exactlyOne).Status)

[<Fact>]
let ``a number OnTrac doesn't know has no events, and any other answer is an error`` () =
    Assert.Equal<Event list>([], fixture "ontrac/not-found.json" |> ontrac |> parsed)
    Assert.True(Result.isError (ontrac "<html>blocked</html>"))
    Assert.True(Result.isError (ontrac """{"Title":"Internal Server Error","Status":500}"""))

[<Fact>]
let ``pages without tracking data are errors, not empty timelines`` () =
    Assert.True(Result.isError (ups "<html>blocked</html>"))
    Assert.True(Result.isError (usps "<html>We can't find that tracking number</html>"))

[<Theory>]
[<InlineData("Delivery attempted, no access", "AttemptFailed")>]
[<InlineData("Returned to sender", "ReturnedToSender")>]
[<InlineData("Your package will be delivered tomorrow", "InTransit")>]
[<InlineData("Shipping Label Created, USPS Awaiting Item", "PreTransit")>]
let ``summaries classify by wording`` (summary: string, expected: string) =
    Assert.Equal(expected, sprintf "%A" (classify summary))

let private parsedFields (carrier: string) (page: string) =
    match carrier with
    | "ups" -> ups page, upsEstimate page, upsDestination page
    | "fedex" -> fedex page, fedexEstimate page, fedexDestination page
    | "ontrac" -> ontrac page, ontracEstimate page, ontracDestination page
    | _ -> usps page, uspsEstimate page, None

[<Theory>]
[<InlineData("ups/delivered.json", "1Z5R89390357567127")>]
[<InlineData("fedex/delivered.json", "394827561034")>]
[<InlineData("fedex/in-transit.json", "394827561034")>]
[<InlineData("fedex/ground-economy-out-for-delivery.json", "9205590164917312751089")>]
[<InlineData("usps/delivered.html", "9305590164917312751087")>]
[<InlineData("usps/in-transit.html", "9205590164917312751089")>]
[<InlineData("usps/not-available.html", "9205590164917312751089")>]
[<InlineData("usps/pre-transit-with-estimate.html", "9405590164917312751086")>]
[<InlineData("usps/out-for-delivery-by.html", "9405590164917312751086")>]
[<InlineData("ups/delivered-with-destination.json", "1Z5R89390357567127")>]
[<InlineData("fedex/delivered-with-destination.json", "394827561034")>]
[<InlineData("ups/out-for-delivery-window.json", "1Z5R89390357567127")>]
[<InlineData("fedex/out-for-delivery-window.json", "9205590164917312751089")>]
[<InlineData("ontrac/delivered.json", "1LSCXQ12345ABCD")>]
[<InlineData("ontrac/weather-delay.json", "1LSCXQ12345ABCD")>]
let ``a recording's tracking number and token don't change what it parses to`` (path: string, real: string) =
    let page = fixture path
    let placeholder =
        System.Text.RegularExpressions.Regex.Match(page, "\"[Tt]racking(?:Number|Nbr)?\": \"([^\"]+)\"|id=\"(\\d+)-token\"").Groups
        |> Seq.skip 1
        |> Seq.find (fun g -> g.Success)
    let realistic = page.Replace(placeholder.Value, real).Replace("fixture-token", "usps-session-token-from-the-live-page")
    let carrier = path.Split('/').[0]
    Assert.NotEqual<string>(page, realistic)
    Assert.Equal(parsedFields carrier page, parsedFields carrier realistic)

[<Fact>]
let ``UPS and FedEx pages name the city the package is going to`` () =
    Assert.Equal(Some "NEW YORK, NY", upsDestination (fixture "ups/delivered-with-destination.json"))
    Assert.Equal(Some "New York, NY", fedexDestination (fixture "fedex/delivered-with-destination.json"))

let private uspsScanReads (scan: string) =
    (fixture "usps/out-for-delivery-by.html").Replace("Out for Delivery, Expected Delivery by 9:00pm", scan)

[<Fact>]
let ``a USPS out-for-delivery scan promises a window or a deadline on the scan's day`` () =
    Assert.Equal(Some(By "2026-12-10T21:00:00"), uspsEstimate (fixture "usps/out-for-delivery-by.html"))
    for scan, promise in
        [ "Out for Delivery, Expected Delivery by 5:30pm", By "2026-12-10T17:30:00"
          "Out for Delivery, Expected Delivery Between 12:00pm and 4:00pm", Window("2026-12-10T12:00:00", "2026-12-10T16:00:00")
          "Out for Delivery, Expected Delivery Between 1:15pm and 5:15pm", Window("2026-12-10T13:15:00", "2026-12-10T17:15:00")
          "Out for Delivery", Day "2026-12-10" ] do
        Assert.Equal(Some promise, uspsEstimate (uspsScanReads scan))

[<Fact>]
let ``a USPS promise from an earlier day gives way to the day the page now expects`` () =
    let movedOn =
        System.Text.RegularExpressions.Regex.Replace(fixture "usps/out-for-delivery-by.html", @"Thursday(\s*</em>\s*<strong class=""date""><span class=""eta_snip"">\s*)10", "Friday${1}11")
    Assert.Equal(Some(Day "2026-12-11"), uspsEstimate movedOn)

[<Fact>]
let ``a UPS or FedEx out-for-delivery page promises the window the carrier gives`` () =
    Assert.Equal(Some(Window("2026-10-08T12:00:00", "2026-10-08T16:00:00")), upsEstimate (fixture "ups/out-for-delivery-window.json"))
    Assert.Equal(Some(Window("2026-12-02T09:30:00-05:00", "2026-12-02T13:30:00-05:00")), fedexEstimate (fixture "fedex/out-for-delivery-window.json"))

let private withUpsWindow (start: string) (finish: string) =
    (fixture "ups/out-for-delivery-window.json").Replace("\"sdst\": \"12:00:00\"", sprintf "\"sdst\": \"%s\"" start).Replace("\"sdt\": \"16:00:00\"", sprintf "\"sdt\": \"%s\"" finish)

let private withFedexWindow (start: string) (finish: string) =
    (fixture "fedex/out-for-delivery-window.json")
        .Replace("2026-12-02T09:30:00-05:00", start)
        .Replace("2026-12-02T13:30:00-05:00", finish)

[<Fact>]
let ``a UPS or FedEx page with no usable window promises only the day`` () =
    for start, finish in [ "", "16:00:00"; "12:00:00", ""; "16:00:00", "12:00:00"; "noon", "4pm"; "12:00:00", "25:99:99"; "24:00:00", "24:30:00" ] do
        Assert.Equal(Some(Day "2026-10-08"), upsEstimate (withUpsWindow start finish))
    Assert.Equal(Some(Day "2026-10-08"), upsEstimate ((fixture "ups/out-for-delivery-window.json").Replace("\"sdd\": \"20261008\"", "\"sdd\": \"20261009\"")))
    for start, finish in
        [ "", ""
          "2026-12-02T13:30:00-05:00", "2026-12-02T09:30:00-05:00"
          "2026-12-02T09:30:00-05:00", "2026-12-03T13:30:00-05:00"
          "2026-12-03T09:30:00-05:00", "2026-12-03T13:30:00-05:00" ] do
        Assert.Equal(Some(Day "2026-12-02"), fedexEstimate (withFedexWindow start finish))

[<Fact>]
let ``a UPS or FedEx page without a window field keeps its day`` () =
    Assert.Equal(Some(Day "2026-12-02"), fedexEstimate (fixture "fedex/ground-economy-out-for-delivery.json"))
    Assert.Equal(None, upsEstimate (fixture "ups/delivered.json"))
