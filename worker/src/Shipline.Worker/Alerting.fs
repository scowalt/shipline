module Shipline.Worker.Alerting

open Fable.Core
open Fable.Core.JsInterop
open Shipline.Worker.Core

type Context =
    abstract waitUntil: JS.Promise<unit> -> unit

type SendResponse =
    abstract ok: bool
    abstract status: int

type HeartbeatTarget = { AlertsUrl: string; Token: string }

type Settings =
    { Destination: ErrorTracking.Destination option
      Release: string option
      Heartbeat: HeartbeatTarget option }

let private sendTimeoutMilliseconds = 5000

[<Emit("fetch($0, $1)")>]
let private httpFetch (url: string) (init: obj) : JS.Promise<SendResponse> = jsNative

[<Emit("AbortSignal.timeout($0)")>]
let private timeoutSignal (milliseconds: int) : obj = jsNative

[<Emit("new Date().toISOString()")>]
let private isoNow () : string = jsNative

[<Emit("$0 instanceof Error ? $0.name : 'Error'")>]
let private errorName (failure: exn) : string = jsNative

[<Emit("(() => { try { return $0 instanceof Error ? $0.message : String($0); } catch { return 'Unknown error'; } })()")>]
let private errorMessage (failure: exn) : string = jsNative

[<Emit("$0 != null && typeof $0.stack === 'string' ? $0.stack : undefined")>]
let private errorStack (failure: exn) : string option = jsNative

let private logEvent (payload: obj) = JS.console.log (JS.JSON.stringify payload)

let private present (value: string option) =
    value |> Option.filter (fun text -> text <> "")

let settings (host: string option) (key: string option) (alertsUrl: string option) (token: string option) (release: string option) =
    let destination =
        match present host, present key with
        | None, None -> None
        | host, key ->
            match ErrorTracking.destination (Option.defaultValue "" host) (Option.defaultValue "" key) with
            | Some destination -> Some destination
            | None ->
                logEvent {| event = "error_tracking_config_invalid" |}
                None

    { Destination = destination
      Release = release
      Heartbeat =
        match present alertsUrl, present token with
        | Some alertsUrl, Some token -> Some { AlertsUrl = alertsUrl; Token = token }
        | _ -> None }

let private deliver (event: string) (url: string) (init: obj) =
    async {
        try
            let! response = httpFetch url init |> Async.AwaitPromise
            if not response.ok then logEvent {| event = $"{event}_rejected"; status = response.status |}
        with _ ->
            logEvent {| event = $"{event}_unreachable" |}
    }

let private sendException (context: Context) (destination: ErrorTracking.Destination) body redirect =
    deliver
        "error_tracking"
        destination.Endpoint
        (createObj
            [ "method" ==> "POST"
              "headers" ==> createObj [ "content-type" ==> "application/json" ]
              "body" ==> body
              "redirect" ==> redirect
              "signal" ==> timeoutSignal sendTimeoutMilliseconds ])
    |> Async.StartAsPromise
    |> context.waitUntil

let private capture (context: Context) origin (details: unit -> Settings * ErrorTracking.Failure) =
    try
        let settings, failed = details ()
        let event =
            match origin with
            | ErrorTracking.Handled _ -> "handled_error"
            | _ -> "unhandled_error"
        logEvent
            {| event = event
               handler = ErrorTracking.handler origin
               name = ErrorTracking.scrub failed.Name
               reason = ErrorTracking.scrub failed.Message |}

        match settings.Destination with
        | None -> ()
        | Some destination ->
            let body =
                ErrorTracking.body
                    destination
                    { Timestamp = isoNow ()
                      Environment = "production"
                      Release = settings.Release
                      Origin = origin
                      Failure = failed }

            sendException context destination body "follow"
    with _ ->
        ()

let private lastNativeReport = System.Collections.Generic.Dictionary<string * string, int>()

let reportNative settings context now report =
    let category = ErrorTracking.nativeCategory report
    match settings.Destination, lastNativeReport.TryGetValue category with
    | None, _ -> true
    | Some _, (true, last) when now - last < 60 -> false
    | Some destination, _ ->
        lastNativeReport.[category] <- now
        try
            sendException context destination (ErrorTracking.nativeBody destination report) "manual"
        with _ ->
            ()
        true

let report settings context origin (failure: exn) =
    capture context origin (fun () ->
        settings,
        { Name = errorName failure
          Message = errorMessage failure
          Stack = errorStack failure })

let handledReporter (settings: Lazy<Settings>) context =
    let seen = System.Collections.Generic.HashSet<ErrorTracking.Incident>()
    fun incident ->
        if seen.Add incident then
            capture context (ErrorTracking.Handled incident) (fun () -> settings.Value, ErrorTracking.handledFailure incident)

let private beat (target: HeartbeatTarget) (job: Heartbeat.Job) =
    deliver
        $"heartbeat_{Heartbeat.jobName job}"
        (Heartbeat.endpoint target.AlertsUrl job)
        (createObj
            [ "method" ==> "POST"
              "headers" ==> createObj [ "authorization" ==> Heartbeat.bearer target.Token ]
              "signal" ==> timeoutSignal sendTimeoutMilliseconds ])

let sendHeartbeats (settings: Settings) (nowSeconds: int) (relayLastPolledAt: int option) =
    async {
        match settings.Heartbeat with
        | None -> ()
        | Some target ->
            for job in Heartbeat.due nowSeconds relayLastPolledAt do
                do! beat target job
    }
