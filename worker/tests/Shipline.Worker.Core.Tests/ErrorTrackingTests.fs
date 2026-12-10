module Shipline.Worker.Core.Tests.ErrorTrackingTests

open System.Text.Json
open Xunit
open Shipline.Worker.Core.ErrorTracking

let private key = "phc_" + String.replicate 4 "Ab3"

let private report =
    { Timestamp = "2026-11-23T01:53:40.657Z"
      Environment = "production"
      Release = Some "8c3f2a10-version"
      Origin = Fetch("GET", "https://shipline.scowalt.com/v1/shipments?code=secret-code&state=secret-state#top")
      Failure =
        { Name = "Error"
          Message = "D1_ERROR: no such table: shipments: SQLITE_ERROR"
          Stack = Some "Error: D1_ERROR\n    at stats (Main.js:10:5)" } }

let private keyLabel = "PRIVATE " + "KEY"

let private destinationOf host = (destination host key).Value

let private sent (report: Report) =
    JsonDocument.Parse(body (destinationOf "https://us.i.posthog.com") report).RootElement

let private text (element: JsonElement) (path: string list) =
    (path |> List.fold (fun (current: JsonElement) name -> current.GetProperty name) element).GetString()

let private has (element: JsonElement) (name: string) =
    let mutable found = Unchecked.defaultof<JsonElement>
    element.TryGetProperty(name, &found)

let private properties (event: JsonElement) = event.GetProperty "properties"

let private thrown (event: JsonElement) =
    (properties event).GetProperty("$exception_list").[0]

[<Theory>]
[<InlineData("https://us.i.posthog.com", "https://us.i.posthog.com/i/v0/e/")>]
[<InlineData(" https://us.i.posthog.com/ ", "https://us.i.posthog.com/i/v0/e/")>]
[<InlineData("http://127.0.0.1:8080", "http://127.0.0.1:8080/i/v0/e/")>]
[<InlineData("https://eu.example.test/relay", "https://eu.example.test/relay/i/v0/e/")>]
let ``a host names the capture endpoint`` (host: string, endpoint: string) =
    Assert.Equal(Some { Endpoint = endpoint; Key = key }, destination host $" {key} ")

[<Theory>]
[<InlineData("", "phc_key")>]
[<InlineData("us.i.posthog.com", "phc_key")>]
[<InlineData("ftp://us.i.posthog.com", "phc_key")>]
[<InlineData("https://", "phc_key")>]
[<InlineData("https:///capture", "phc_key")>]
[<InlineData("https://user@us.i.posthog.com", "phc_key")>]
[<InlineData("https://us.i.posthog.com?x=1", "phc_key")>]
[<InlineData("https://us.i.posthog.com#x", "phc_key")>]
[<InlineData("https://us.i.posthog.com", "")>]
[<InlineData("https://us.i.posthog.com", "  ")>]
let ``an unusable host or key is refused`` (host: string, key: string) = Assert.Equal(None, destination host key)

[<Fact>]
let ``a failure becomes one PostHog exception event with structured stacktrace frames`` () =
    let event = sent report
    Assert.Equal(key, text event [ "api_key" ])
    Assert.Equal("$exception", text event [ "event" ])
    Assert.Equal("shipline-worker", text event [ "distinct_id" ])
    Assert.Equal("2026-11-23T01:53:40.657Z", text event [ "timestamp" ])
    let properties = properties event
    Assert.Equal("error", text properties [ "$exception_level" ])
    Assert.False(properties.GetProperty("$process_person_profile").GetBoolean())
    Assert.Equal("shipline-worker", text properties [ "$lib" ])
    Assert.Equal("production", text properties [ "environment" ])
    Assert.Equal("8c3f2a10-version", text properties [ "release" ])
    Assert.Equal("fetch", text properties [ "handler" ])
    Assert.Equal("GET /v1/shipments", text properties [ "transaction" ])
    Assert.Equal("GET", text properties [ "request_method" ])
    Assert.Equal("https://shipline.scowalt.com/v1/shipments", text properties [ "request_url" ])
    Assert.False(has properties "stack")
    Assert.Equal(1, properties.GetProperty("$exception_list").GetArrayLength())
    let thrown = thrown event
    Assert.Equal("Error", text thrown [ "type" ])
    Assert.Equal(report.Failure.Message, text thrown [ "value" ])
    Assert.Equal("fetch", text thrown [ "mechanism"; "type" ])
    Assert.False(thrown.GetProperty("mechanism").GetProperty("handled").GetBoolean())
    let stacktrace = thrown.GetProperty "stacktrace"
    Assert.Equal("raw", text stacktrace [ "type" ])
    let frames = stacktrace.GetProperty "frames"
    Assert.Equal(1, frames.GetArrayLength())
    let frame = frames.[0]
    Assert.Equal("node:javascript", text frame [ "platform" ])
    Assert.Equal("stats", text frame [ "function" ])
    Assert.Equal("Main.js", text frame [ "filename" ])
    Assert.Equal(10, frame.GetProperty("lineno").GetInt32())
    Assert.Equal(5, frame.GetProperty("colno").GetInt32())
    Assert.True(frame.GetProperty("in_app").GetBoolean())

[<Fact>]
let ``V8 stacks are ordered bottom to top and classify runtime frames`` () =
    let stack =
        String.concat
            "\n"
            [ "Error: boom"
              "    at D1.prepare (cloudflare-internal:d1-api:45:12)"
              "    at async stats (file:///bundle/Main.js:10:5)"
              "    at Main.js:245:12"
              "    at Array.forEach (<anonymous>)" ]

    let frames = (thrown (sent { report with Failure = { report.Failure with Stack = Some stack } })).GetProperty("stacktrace").GetProperty("frames")
    Assert.Equal(4, frames.GetArrayLength())

    Assert.Equal("Array.forEach", text frames.[0] [ "function" ])
    Assert.Equal("<anonymous>", text frames.[0] [ "filename" ])
    Assert.False(frames.[0].GetProperty("in_app").GetBoolean())
    Assert.False(has frames.[0] "lineno")

    Assert.Equal("<anonymous>", text frames.[1] [ "function" ])
    Assert.Equal("Main.js", text frames.[1] [ "filename" ])
    Assert.Equal(245, frames.[1].GetProperty("lineno").GetInt32())
    Assert.Equal(12, frames.[1].GetProperty("colno").GetInt32())
    Assert.True(frames.[1].GetProperty("in_app").GetBoolean())

    Assert.Equal("async stats", text frames.[2] [ "function" ])
    Assert.Equal("file:///bundle/Main.js", text frames.[2] [ "filename" ])
    Assert.Equal(10, frames.[2].GetProperty("lineno").GetInt32())
    Assert.Equal(5, frames.[2].GetProperty("colno").GetInt32())
    Assert.True(frames.[2].GetProperty("in_app").GetBoolean())

    Assert.Equal("D1.prepare", text frames.[3] [ "function" ])
    Assert.Equal("cloudflare-internal:d1-api", text frames.[3] [ "filename" ])
    Assert.Equal(45, frames.[3].GetProperty("lineno").GetInt32())
    Assert.Equal(12, frames.[3].GetProperty("colno").GetInt32())
    Assert.False(frames.[3].GetProperty("in_app").GetBoolean())

[<Fact>]
let ``deep stacks keep the 50 innermost frames`` () =
    let lines = [ for depth in 1..75 -> $"    at fn{depth} (Main.js:{depth}:1)" ]
    let frames = parseStack ("RangeError: max\n" + String.concat "\n" lines)
    Assert.Equal(50, frames.Length)
    Assert.Equal("fn50", frames.Head.Function)
    Assert.Equal("fn1", (List.last frames).Function)

[<Fact>]
let ``unparseable stack text falls back to a scrubbed stack property without stacktrace`` () =
    let event =
        sent
            { report with
                Failure =
                    { report.Failure with
                        Stack = Some "custom trace with Bearer top-secret-token" } }

    let props = properties event
    let ex = thrown event
    Assert.False(has ex "stacktrace")
    Assert.Equal("custom trace with Bearer [REDACTED]", text props [ "stack" ])

[<Fact>]
let ``secrets and query parameters are scrubbed from urls, messages and stack frames`` () =
    let sensitiveReport =
        { report with
            Failure =
                { Name = "Error"
                  Message =
                    $"Bearer shipline-jwt Basic Y2xpZW50OnNlY3JldA== access_token=tok123 refresh_token=ref456 client_secret=sec789 session_id=sid999 {key} https://user:pw@carrier.example.test/api/token?code=oauth-code#frag"
                  Stack =
                    Some
                        $"Error: leaked\n    at callback (https://shipline.scowalt.com/Main.js?code=stack-code&state=stack-state:42:9)" } }

    let event = sent sensitiveReport
    let propsText = (properties event).GetRawText()

    for forbidden in
        [ "secret-code"
          "secret-state"
          "#top"
          "shipline-jwt"
          "Y2xpZW50OnNlY3JldA=="
          "tok123"
          "ref456"
          "sec789"
          "sid999"
          "user:pw"
          "oauth-code"
          "#frag"
          "stack-code"
          "stack-state"
          key ] do
        Assert.DoesNotContain(forbidden, propsText)

    Assert.Equal(key, text event [ "api_key" ])
    let frame = (thrown event).GetProperty("stacktrace").GetProperty("frames").[0]
    Assert.Equal("https://shipline.scowalt.com/Main.js", text frame [ "filename" ])
    Assert.Equal(42, frame.GetProperty("lineno").GetInt32())
    Assert.Equal(9, frame.GetProperty("colno").GetInt32())

[<Fact>]
let ``JSON-quoted secrets and multi-token auth or cookie headers are scrubbed`` () =
    let raw =
        """{"access_token":"BQAsecret123","refresh_token":"AQDsecret456"} access_token="Qtok" client_secret='Qsec' Authorization: Token cf-api-secret-token | Cookie: foo=bar; baz=qux"""

    let cleaned = scrub raw

    for forbidden in [ "BQAsecret123"; "AQDsecret456"; "Qtok"; "Qsec"; "cf-api-secret-token"; "foo=bar"; "baz=qux" ] do
        Assert.DoesNotContain(forbidden, cleaned)

    Assert.Contains("""{"access_token":"[REDACTED]","refresh_token":"[REDACTED]"}""", cleaned)

[<Fact>]
let ``nothing from the query string or fragment reaches PostHog`` () =
    let sent = body (destinationOf "https://us.i.posthog.com") report
    Assert.DoesNotContain("secret-code", sent)
    Assert.DoesNotContain("secret-state", sent)
    Assert.DoesNotContain("#top", sent)

[<Theory>]
[<InlineData("https://shipline.scowalt.com", "https://shipline.scowalt.com", "GET /")>]
[<InlineData("https://shipline.scowalt.com/?a=1", "https://shipline.scowalt.com/", "GET /")>]
[<InlineData("https://shipline.scowalt.com/api/songs/stats#x", "https://shipline.scowalt.com/api/songs/stats", "GET /api/songs/stats")>]
let ``the request url and transaction drop everything after the path`` (url: string, expectedUrl: string, transaction: string) =
    let properties = sent { report with Origin = Fetch("GET", url) } |> properties
    Assert.Equal(expectedUrl, text properties [ "request_url" ])
    Assert.Equal(transaction, text properties [ "transaction" ])

[<Fact>]
let ``a scheduled failure names the cron expression and has no request`` () =
    let event =
        sent
            { report with
                Origin = Cron "*/5 * * * *"
                Release = None
                Failure = { report.Failure with Stack = None } }

    let properties = properties event
    Assert.Equal("cron */5 * * * *", text properties [ "transaction" ])
    Assert.Equal("scheduled", text properties [ "handler" ])
    Assert.Equal("scheduled", text (thrown event) [ "mechanism"; "type" ])
    Assert.False(has properties "request_url")
    Assert.False(has properties "request_method")
    Assert.False(has properties "release")
    Assert.False(has properties "stack")
    Assert.False(has (thrown event) "stacktrace")

[<Fact>]
let ``an APNs signing key and a device token never reach PostHog`` () =
    let pem = $"-----BEGIN {keyLabel}-----\nMIGTAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBHkwdwIBAQQg\nabcDEF123/+=\n-----END {keyLabel}-----"
    let deviceToken = String.replicate 4 "0123456789abcdef"

    let leaking =
        { report with
            Failure =
                { report.Failure with
                    Message = $"apns push failed for {deviceToken} with key {pem} afterwards"
                    Stack = Some $"Error: x\n    at push (https://shipline.scowalt.com/3/device/{deviceToken}?topic=a:1:2)" } }

    let raw = body (destinationOf "https://us.i.posthog.com") leaking

    for forbidden in [ deviceToken; "MIGTAgEAMBMG"; "abcDEF123"; $"BEGIN {keyLabel}"; $"END {keyLabel}" ] do
        Assert.DoesNotContain(forbidden, raw)

    Assert.Contains("afterwards", raw)

[<Fact>]
let ``an unterminated PEM block is redacted to the end of the text`` () =
    Assert.Equal("key [REDACTED]", scrub "key -----BEGIN PRIVATE KEY-----\nMIGTAgEAMBMG")

[<Fact>]
let ``short hex values and dashed ids are kept`` () =
    Assert.Equal("shipment 9b2d6b3e-f819-5bd8-83e4-8aac42030121 code deadbeef", scrub "shipment 9b2d6b3e-f819-5bd8-83e4-8aac42030121 code deadbeef")

[<Fact>]
let ``messages keep quotes, newlines and non-ASCII text in one JSON line`` () =
    let message = "bad \"input\"\nline two\ttab \\ 日本語 🎸"
    let failing = { report with Failure = { report.Failure with Message = message } }
    let raw = body (destinationOf "https://us.i.posthog.com") failing
    Assert.DoesNotContain("\n", raw)
    Assert.Equal(message, text (thrown (sent failing)) [ "value" ])
