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
let ``a recording's tracking number and token don't change what it parses to`` (path: string, real: string) =
    let page = fixture path
    let placeholder =
        System.Text.RegularExpressions.Regex.Match(page, "\"tracking(?:Number|Nbr)\": \"([^\"]+)\"|id=\"(\\d+)-token\"").Groups
        |> Seq.skip 1
        |> Seq.find (fun g -> g.Success)
    let realistic = page.Replace(placeholder.Value, real).Replace("fixture-token", "usps-session-token-from-the-live-page")
    let carrier = path.Split('/').[0]
    Assert.NotEqual<string>(page, realistic)
    Assert.Equal(parsedFields carrier page, parsedFields carrier realistic)
