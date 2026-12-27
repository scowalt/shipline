module Shipline.Worker.Core.ErrorTracking

open System
open System.Text.RegularExpressions
open Shipline.Worker.Core.Json

type Destination = { Endpoint: string; Key: string }

type Failure =
    { Name: string
      Message: string
      Stack: string option }

type StackFrame =
    { Function: string
      Filename: string option
      Line: int option
      Column: int option
      InApp: bool }

type Incident =
    | Notification of status: int option
    | LiveActivity of status: int option
    | LiveActivitySync
    | RelayPoll
    | RelayResults

type Origin =
    | Fetch of method: string * url: string
    | Cron of expression: string
    | Handled of Incident

type Report =
    { Timestamp: string
      Environment: string
      Release: string option
      Origin: Origin
      Failure: Failure }

let library = "shipline-worker"

let private maxFrames = 50

let private redactions: (Regex * string) list =
    [ Regex(@"-----BEGIN[^-]*-----[\s\S]*?(?:-----END[^-]*-----|$)", RegexOptions.Compiled), "[REDACTED]"
      Regex(@"(https?://)[^/@\s]+@", RegexOptions.Compiled ||| RegexOptions.IgnoreCase), "$1[REDACTED]@"
      Regex(@"(https?://[^\s'""<>?#]+)[?#][^\s'""<>)]*", RegexOptions.Compiled ||| RegexOptions.IgnoreCase), "$1"
      Regex(@"\b(authorization)\s*:\s*(?:[A-Za-z][A-Za-z0-9_-]*\s+)?[^\s,;&|""'})\r\n]+", RegexOptions.Compiled ||| RegexOptions.IgnoreCase), "$1: [REDACTED]"
      Regex(@"\b(set[_-]?cookie|cookie)\s*:\s*[^=\s;|""'}\r\n]+=[^\s;|""'}\r\n]+(?:\s*;\s*[^\s;|""'}\r\n]+)*", RegexOptions.Compiled ||| RegexOptions.IgnoreCase), "$1: [REDACTED]"
      Regex(@"\b(Bearer|Basic)\s+[^\s,;""')]+", RegexOptions.Compiled ||| RegexOptions.IgnoreCase), "$1 [REDACTED]"
      Regex(
          @"([""']?)\b(access[_-]?token|refresh[_-]?token|client[_-]?secret|api[_-]?key|authorization|session[_-]?id|oauth[_-]?state|password|secret|set[_-]?cookie|cookie)\1\s*([:=])\s*([""'])[^""']*\4",
          RegexOptions.Compiled ||| RegexOptions.IgnoreCase
      ),
      "$1$2$1$3$4[REDACTED]$4"
      Regex(
          @"\b(access[_-]?token|refresh[_-]?token|client[_-]?secret|api[_-]?key|authorization|session[_-]?id|oauth[_-]?state|password|secret|set[_-]?cookie|cookie)\s*([:=])\s*[^\s,;&""')]+",
          RegexOptions.Compiled ||| RegexOptions.IgnoreCase
      ),
      "$1$2[REDACTED]"
      Regex(@"\bph[cxs]_[A-Za-z0-9_-]{8,}\b", RegexOptions.Compiled), "[REDACTED]"
      Regex(@"\b[0-9a-f]{32,}\b", RegexOptions.Compiled ||| RegexOptions.IgnoreCase), "[REDACTED]" ]

let destination (host: string) (key: string) : Destination option =
    let host = host.Trim().TrimEnd('/')
    let key = key.Trim()
    let schemeEnd = host.IndexOf "://"

    if schemeEnd <= 0 || key = "" then
        None
    else
        let scheme = host.Substring(0, schemeEnd)
        let authority = host.Substring(schemeEnd + 3)

        if
            (scheme <> "https" && scheme <> "http")
            || authority.StartsWith "/"
            || [ '@'; '?'; '#'; ' ' ] |> List.exists (fun character -> authority.Contains(string character))
        then
            None
        else
            Some { Endpoint = $"{host}/i/v0/e/"; Key = key }

let withoutQuery (url: string) =
    match [ url.IndexOf '?'; url.IndexOf '#' ] |> List.filter (fun index -> index >= 0) with
    | [] -> url
    | cuts -> url.Substring(0, List.min cuts)

let scrub (text: string) =
    if String.IsNullOrEmpty text then
        text
    else
        redactions |> List.fold (fun current (pattern, replacement) -> pattern.Replace(current, replacement)) text

let private scrubWithKey (key: string) (text: string) =
    let withoutKey =
        if String.IsNullOrEmpty key || String.IsNullOrEmpty text then
            text
        else
            text.Replace(key, "[REDACTED]")

    scrub withoutKey

let private tryNonNegativeInt (text: string) =
    match Int32.TryParse text with
    | true, value when value >= 0 -> Some value
    | _ -> None

let private nonEmpty (text: string) = if text = "" then None else Some text

let private splitTrailingInt (text: string) =
    let colon = text.LastIndexOf ':'

    if colon <= 0 then
        None
    else
        match tryNonNegativeInt (text.Substring(colon + 1)) with
        | Some number -> Some(text.Substring(0, colon), number)
        | None -> None

let private parseLocation (location: string) =
    let trimmed = location.Trim()

    match splitTrailingInt trimmed with
    | None -> nonEmpty trimmed, None, None
    | Some(beforeLast, lastNumber) ->
        match splitTrailingInt beforeLast with
        | Some(file, lineNumber) -> nonEmpty file, Some lineNumber, Some lastNumber
        | None -> nonEmpty beforeLast, Some lastNumber, None

let private isExternalFilename (filename: string) =
    let lower = filename.ToLowerInvariant()

    lower.StartsWith "node:"
    || lower.StartsWith "cloudflare:"
    || lower.StartsWith "cloudflare-internal:"
    || lower.StartsWith "internal/"
    || lower.Contains "node_modules/"
    || lower.Contains "<anonymous>"
    || lower = "native"

let private parseFrameLine (sanitize: string -> string) (line: string) : StackFrame option =
    let trimmed = line.Trim()

    if not (trimmed.StartsWith "at ") then
        None
    else
        let rest = trimmed.Substring(3).Trim()

        if rest = "" then
            None
        else
            let func, rawLocation =
                let openParen = rest.IndexOf " ("

                if openParen > 0 && rest.EndsWith ")" then
                    rest.Substring(0, openParen).Trim(), rest.Substring(openParen + 2, rest.Length - openParen - 3)
                elif rest.StartsWith "async " && not (rest.Contains " (") then
                    "<anonymous>", rest.Substring(6).Trim()
                else
                    "<anonymous>", rest

            let rawFile, lineNo, colNo = parseLocation rawLocation

            let cleanFile =
                rawFile
                |> Option.map (withoutQuery >> sanitize)
                |> Option.filter (fun file -> file <> "")

            let inApp =
                match cleanFile with
                | Some file -> not (isExternalFilename file)
                | None -> false

            Some
                { Function = sanitize func
                  Filename = cleanFile
                  Line = lineNo |> Option.filter (fun n -> n > 0)
                  Column = colNo |> Option.filter (fun n -> n > 0)
                  InApp = inApp }

let private parseStackWith (sanitize: string -> string) (stack: string) : StackFrame list =
    stack.Split '\n'
    |> Array.choose (parseFrameLine sanitize)
    |> Array.truncate maxFrames
    |> Array.rev
    |> List.ofArray

let parseStack (stack: string) : StackFrame list = parseStackWith scrub stack

let handler (origin: Origin) =
    match origin with
    | Fetch _ -> "fetch"
    | Cron _ -> "scheduled"
    | Handled(RelayPoll | RelayResults) -> "relay"
    | Handled _ -> "push"

let private operation incident =
    match incident with
    | Notification _ -> "apns.notification"
    | LiveActivity _ -> "apns.live_activity"
    | LiveActivitySync -> "live_activity.sync"
    | RelayPoll -> "relay.poll"
    | RelayResults -> "relay.results"

let handledFailure incident =
    let name, message =
        match incident with
        | Notification(Some status)
        | LiveActivity(Some status) -> "ApnsRejected", $"{operation incident} rejected (HTTP {status})"
        | Notification None
        | LiveActivity None -> "ApnsFailed", $"{operation incident} failed"
        | LiveActivitySync -> "LiveActivitySyncFailed", "Live Activity sync failed"
        | RelayPoll -> "RelayPollFailed", "Relay could not poll for work"
        | RelayResults -> "RelayResultsFailed", "Relay could not submit results"
    { Name = name; Message = message; Stack = None }

let private requestProperties (sanitize: string -> string) (method: string) (url: string) =
    let address = withoutQuery url |> sanitize

    let path =
        match address.IndexOf "://" with
        | -1 -> address
        | schemeEnd ->
            match address.IndexOf('/', schemeEnd + 3) with
            | -1 -> "/"
            | pathStart -> address.Substring pathStart

    [ "transaction", JString $"{method} {path}"
      "request_method", JString method
      "request_url", JString address ]

let private originProperties (sanitize: string -> string) (origin: Origin) =
    match origin with
    | Fetch(method, url) -> requestProperties sanitize method url
    | Cron expression -> [ "transaction", JString $"cron {expression}" ]
    | Handled incident -> [ "transaction", JString(operation incident) ]

let private frameJson (frame: StackFrame) =
    JObject(
        [ "platform", JString "node:javascript"
          "filename", JString(frame.Filename |> Option.defaultValue "<unknown>")
          "function", JString frame.Function ]
        @ (frame.Line |> Option.map (fun line -> "lineno", JNumber(float line)) |> Option.toList)
        @ (frame.Column |> Option.map (fun col -> "colno", JNumber(float col)) |> Option.toList)
        @ [ "in_app", JBool frame.InApp ]
    )

let private thrown (sanitize: string -> string) (report: Report) (frames: StackFrame list) =
    let handled =
        match report.Origin with
        | Handled _ -> true
        | Fetch _
        | Cron _ -> false
    JObject(
        [ "type", JString(sanitize report.Failure.Name)
          "value", JString(sanitize report.Failure.Message)
          "mechanism", JObject [ "type", JString(handler report.Origin); "handled", JBool handled; "synthetic", JBool handled ] ]
        @ (if List.isEmpty frames then
               []
           else
               [ "stacktrace", JObject [ "type", JString "raw"; "frames", JArray(frames |> List.map frameJson) ] ])
    )

let event (key: string) (report: Report) =
    let sanitize = scrubWithKey key

    let frames =
        report.Failure.Stack
        |> Option.map (parseStackWith sanitize)
        |> Option.defaultValue []

    let fallbackStack =
        match report.Failure.Stack, frames with
        | Some stack, [] ->
            let cleaned = sanitize stack
            if String.IsNullOrWhiteSpace cleaned then [] else [ "stack", JString cleaned ]
        | _ -> []

    JObject
        [ "api_key", JString key
          "event", JString "$exception"
          "distinct_id", JString library
          "timestamp", JString report.Timestamp
          "properties",
          JObject(
              [ "$exception_list", JArray [ thrown sanitize report frames ]
                "$exception_level", JString "error"
                "$process_person_profile", JBool false
                "$lib", JString library
                "environment", JString report.Environment
                "handler", JString(handler report.Origin) ]
              @ (report.Release |> Option.map (fun release -> "release", JString release) |> Option.toList)
              @ originProperties sanitize report.Origin
              @ fallbackStack
          ) ]

let body (destination: Destination) (report: Report) = serialize (event destination.Key report)

type NativeReport =
    private
        { Code: string
          Platform: string
          Build: string
          Message: string }

let private nativeMessage platform code =
    match code with
    | "cache_read" -> Some "Could not read saved shipments"
    | "cache_decode" -> Some "Could not decode saved shipments"
    | "cache_write" -> Some "Could not save shipments"
    | "response_decode" -> Some "Could not decode a successful response"
    | "push_registration" -> Some "Could not register for push updates"
    | "activity_registration" when platform = "ios" -> Some "Could not register a Live Activity"
    | _ -> None

let parseNative body =
    match parse body with
    | Ok(JObject [ _; _; _ ] as json) ->
        match field "code" json, field "platform" json, field "build" json with
        | JString code, JString(("ios" | "macos") as platform), JString build
            when build.Length <= 18 && Regex.IsMatch(build, @"^[0-9]+(\.[0-9]+){0,2}(?![\s\S])") ->
            nativeMessage platform code
            |> Option.map (fun message -> { Code = code; Platform = platform; Build = build; Message = message })
        | _ -> None
    | _ -> None

let nativeCategory report = report.Platform, report.Code

let nativeBody (destination: Destination) report =
    let nativeException =
        JObject
            [ "type", JString $"ShiplineNative_{report.Code}"
              "value", JString report.Message
              "mechanism", JObject [ "type", JString "native"; "handled", JBool true; "synthetic", JBool true ] ]
    JObject
        [ "api_key", JString destination.Key
          "event", JString "$exception"
          "distinct_id", JString "shipline-native"
          "properties",
          JObject
              [ "$exception_list", JArray [ nativeException ]
                "$exception_level", JString "error"
                "$process_person_profile", JBool false
                "$geoip_disable", JBool true
                "$lib", JString library
                "handler", JString "native"
                "code", JString report.Code
                "platform", JString report.Platform
                "build", JString report.Build ] ]
    |> serialize
