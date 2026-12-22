module Shipline.Worker.Core.Push

open System
open System.Text
open Shipline.Worker.Core.Json
open Shipline.Worker.Core.Tracking

type Platform =
    | Ios
    | Macos

type ApnsEnvironment =
    | Sandbox
    | Production

type DeviceToken = private DeviceToken of string

module DeviceToken =
    let value (DeviceToken token) = token

    let parse (text: string) : DeviceToken option =
        let token = text.Trim().ToLowerInvariant()
        let isHex = token |> Seq.forall (fun c -> (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))
        if isHex && token.Length >= 64 && token.Length <= 1024 && token.Length % 2 = 0 then Some(DeviceToken token) else None

let platformName platform =
    match platform with
    | Ios -> "ios"
    | Macos -> "macos"

let environmentName environment =
    match environment with
    | Sandbox -> "sandbox"
    | Production -> "production"

let parsePlatform (name: string) =
    match name with
    | "ios" -> Some Ios
    | "macos" -> Some Macos
    | _ -> None

let parseEnvironment (name: string) =
    match name with
    | "sandbox" -> Some Sandbox
    | "production" -> Some Production
    | _ -> None

type StartToken =
    | Unchanged
    | Replace of DeviceToken
    | Remove

type Registration =
    { Platform: Platform
      Environment: ApnsEnvironment
      LiveActivityStartToken: StartToken }

let private startTokenIn json : Result<StartToken, string> =
    match json with
    | JObject fields when not (fields |> List.exists (fst >> (=) "live_activity_start_token")) -> Ok Unchanged
    | _ ->
        match field "live_activity_start_token" json with
        | JNull -> Ok Remove
        | JString token ->
            match DeviceToken.parse token with
            | Some token -> Ok(Replace token)
            | None -> Error "live_activity_start_token must be the hex push-to-start token"
        | _ -> Error "live_activity_start_token must be the hex push-to-start token or null"

let parseRegistration (body: string) : Result<Registration, string> =
    match parse body with
    | Error _ -> Error "body is not JSON"
    | Ok json ->
        match text (field "platform" json) |> Option.bind parsePlatform, text (field "environment" json) |> Option.bind parseEnvironment, startTokenIn json with
        | None, _, _ -> Error "platform must be ios or macos"
        | _, None, _ -> Error "environment must be sandbox or production"
        | _, _, Error message -> Error message
        | Some platform, Some environment, Ok startToken ->
            Ok { Platform = platform; Environment = environment; LiveActivityStartToken = startToken }

let parseActivityToken (body: string) : Result<DeviceToken, string> =
    match parse body |> Result.map (field "push_token" >> text) with
    | Ok(Some token) -> DeviceToken.parse token |> Option.map Ok |> Option.defaultValue (Error "push_token must be the hex activity push token")
    | _ -> Error "send push_token as the hex activity push token"

let topic = "com.scowalt.shipline"

type Priority =
    | Immediate
    | PowerSaving

type Kind =
    | Notification
    | LiveActivity of Priority

let headers (kind: Kind) : (string * string) list =
    match kind with
    | Notification -> [ "apns-push-type", "alert"; "apns-topic", topic; "apns-priority", "10" ]
    | LiveActivity priority ->
        [ "apns-push-type", "liveactivity"
          "apns-topic", topic + ".push-type.liveactivity"
          "apns-priority",
          (match priority with
           | Immediate -> "10"
           | PowerSaving -> "5") ]

let staleAfter = 45 * 60

type ActivityAlert = { Title: string; Body: string }

type ActivityEvent =
    | StartActivity of attributes: Json * alert: ActivityAlert
    | UpdateActivity of Priority
    | EndActivity of dismissAt: int

let activityAttributesType = "DeliveryActivityAttributes"

let activityKind (event: ActivityEvent) : Kind =
    match event with
    | StartActivity _
    | EndActivity _ -> LiveActivity Immediate
    | UpdateActivity priority -> LiveActivity priority

let activityPayload (event: ActivityEvent) (contentState: Json) (now: int) : string =
    let stamp seconds = JNumber(float seconds)
    let common = [ "timestamp", stamp now ]
    let fields =
        match event with
        | StartActivity(attributes, alert) ->
            [ "event", JString "start"
              "content-state", contentState
              "stale-date", stamp (now + staleAfter)
              "attributes-type", JString activityAttributesType
              "attributes", attributes
              "alert", JObject [ "title", JString alert.Title; "body", JString alert.Body ] ]
        | UpdateActivity _ -> [ "event", JString "update"; "content-state", contentState; "stale-date", stamp (now + staleAfter) ]
        | EndActivity dismissAt -> [ "event", JString "end"; "content-state", contentState; "dismissal-date", stamp dismissAt ]
    JObject [ "aps", JObject(common @ fields) ] |> serialize

let host environment =
    match environment with
    | Sandbox -> "https://api.sandbox.push.apple.com"
    | Production -> "https://api.push.apple.com"

let base64Url (bytes: byte array) : string =
    Convert.ToBase64String(bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')

let private encodeJson json =
    json |> serialize |> Encoding.UTF8.GetBytes |> base64Url

let jwtSigningInput (keyId: string) (teamId: string) (issuedAt: int) : string =
    let header = JObject [ "alg", JString "ES256"; "kid", JString keyId ]
    let claims = JObject [ "iss", JString teamId; "iat", JNumber(float issuedAt) ]
    encodeJson header + "." + encodeJson claims

let jwtLifetime = 50 * 60

let jwtIsFresh (issuedAt: int) (now: int) = now >= issuedAt && now - issuedAt < jwtLifetime

let alertBody status =
    match status with
    | OutForDelivery -> Some "Out for delivery"
    | ReadyForPickup -> Some "Ready for pickup"
    | Delivered -> Some "Delivered"
    | AttemptFailed -> Some "Delivery attempted"
    | Exception -> Some "Delivery exception"
    | ReturnedToSender -> Some "Returned to sender"
    | Ordered
    | PreTransit
    | InTransit -> None

type Alert =
    { ShipmentId: string
      Title: string
      Body: string }

let alertFor (shipmentId: string) (title: string) (previous: Status option) (next: Status option) : Alert option =
    match next with
    | Some status when previous <> next ->
        alertBody status |> Option.map (fun body -> { ShipmentId = shipmentId; Title = title; Body = body })
    | _ -> None

let shipmentTitle (label: string option) (carrier: string) (trackingNumber: string) =
    match label |> Option.map _.Trim() with
    | Some label when label <> "" -> label
    | _ -> sprintf "%s %s" (carrier.ToUpperInvariant()) trackingNumber

let payload (alert: Alert) : string =
    JObject
        [ "aps", JObject [ "alert", JString(alert.Title + ": " + alert.Body); "sound", JString "default"; "content-available", JNumber 1.0 ]
          "shipment_id", JString alert.ShipmentId ]
    |> serialize

type Delivery =
    | Sent
    | Unregistered
    | Failed of status: int * reason: string

let delivery (status: int) (body: string) : Delivery =
    let reason =
        match parse body with
        | Ok json -> text (field "reason" json) |> Option.defaultValue ""
        | Error _ -> ""
    match status, reason with
    | 200, _ -> Sent
    | 410, _
    | 400, "BadDeviceToken"
    | 400, "DeviceTokenNotForTopic" -> Unregistered
    | _ -> Failed(status, reason)
