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
        if isHex && token.Length >= 64 && token.Length <= 200 && token.Length % 2 = 0 then Some(DeviceToken token) else None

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

type Registration =
    { Platform: Platform
      Environment: ApnsEnvironment }

let parseRegistration (body: string) : Result<Registration, string> =
    match parse body with
    | Error _ -> Error "body is not JSON"
    | Ok json ->
        match text (field "platform" json) |> Option.bind parsePlatform, text (field "environment" json) |> Option.bind parseEnvironment with
        | None, _ -> Error "platform must be ios or macos"
        | _, None -> Error "environment must be sandbox or production"
        | Some platform, Some environment -> Ok { Platform = platform; Environment = environment }

let topic = "com.scowalt.shipline"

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
        [ "aps", JObject [ "alert", JString(alert.Title + ": " + alert.Body); "sound", JString "default" ]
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
