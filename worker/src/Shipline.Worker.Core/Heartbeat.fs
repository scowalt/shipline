module Shipline.Worker.Core.Heartbeat

type Job =
    | Poller
    | Relay

let source = "shipline"

let jobName job =
    match job with
    | Poller -> "poller"
    | Relay -> "relay"

let interval job =
    match job with
    | Poller -> "15m"
    | Relay -> "30m"

let endpoint (alertsUrl: string) (job: Job) =
    $"{alertsUrl.TrimEnd '/'}/heartbeat/{source}/{jobName job}?every={interval job}"

let bearer (token: string) = "Bearer " + token

let relayQuietAfterSeconds = 180

let relayPolledRecently (nowSeconds: int) (lastPolledAt: int option) =
    match lastPolledAt with
    | Some polledAt -> nowSeconds - polledAt <= relayQuietAfterSeconds
    | None -> false

let due (nowSeconds: int) (relayLastPolledAt: int option) =
    if relayPolledRecently nowSeconds relayLastPolledAt then
        [ Poller; Relay ]
    else
        [ Poller ]
