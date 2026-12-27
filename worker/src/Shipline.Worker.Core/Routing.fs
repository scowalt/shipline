module Shipline.Worker.Core.Routing

open Shipline.Worker.Core.Reply

type Route =
    | Health
    | NativeError
    | ListShipments
    | AddShipment
    | RelayRequests
    | RelayResults
    | RelayFailure
    | ListCaptures
    | AddCapture
    | GetCapture of id: string
    | DeleteCapture of id: string
    | PutShipmentEvents of id: string
    | GetDeliveryPhoto of id: string
    | DeleteShipment of id: string
    | PatchShipment of id: string
    | RegisterDevice of token: string
    | UnregisterDevice of token: string
    | RegisterLiveActivity of key: string * deviceToken: string
    | UnregisterLiveActivity of key: string * deviceToken: string
    | ListPlaces
    | ReplacePlaces
    | MethodNotAllowed of allowed: string
    | NotFound

let private capturePrefix = "/v1/captures/"

let private (|CaptureId|_|) (path: string) =
    if path.StartsWith capturePrefix then
        let id = path.Substring capturePrefix.Length
        if id <> "" && not (id.Contains "/") then Some id else None
    else
        None

let private shipmentPrefix = "/v1/shipments/"
let private shipmentPart (suffix: string) (path: string) =
    if path.StartsWith shipmentPrefix && path.EndsWith suffix then
        let id = path.Substring(shipmentPrefix.Length, path.Length - shipmentPrefix.Length - suffix.Length)
        if id <> "" && not (id.Contains "/") then Some id else None
    else
        None

let private (|ShipmentEvents|_|) (path: string) = shipmentPart "/events" path

let private (|ShipmentPhoto|_|) (path: string) = shipmentPart "/photo" path

let private (|ShipmentId|_|) (path: string) =
    if path.StartsWith shipmentPrefix then
        let id = path.Substring shipmentPrefix.Length
        if id <> "" && not (id.Contains "/") then Some id else None
    else
        None

let private devicePrefix = "/v1/devices/"

let private (|DeviceToken|_|) (path: string) =
    if path.StartsWith devicePrefix then
        let token = path.Substring devicePrefix.Length
        if token <> "" && not (token.Contains "/") then Some token else None
    else
        None

let private liveActivityPrefix = "/v1/live-activities/"

let private (|LiveActivityDevice|_|) (path: string) =
    if path.StartsWith liveActivityPrefix then
        match path.Substring(liveActivityPrefix.Length).Split '/' with
        | [| key; "devices"; token |] when key <> "" && token <> "" -> Some(key, token)
        | _ -> None
    else
        None

let route (method: string) (path: string) : Route =
    match path, method with
    | p, ("GET" | "HEAD") when p = Health.path -> Health
    | p, _ when p = Health.path -> MethodNotAllowed "GET, HEAD"
    | "/v1/native-errors", "POST" -> NativeError
    | "/v1/native-errors", _ -> MethodNotAllowed "POST"
    | "/v1/shipments", "GET" -> ListShipments
    | "/v1/shipments", "POST" -> AddShipment
    | "/v1/shipments", _ -> MethodNotAllowed "GET, POST"
    | ShipmentEvents id, "PUT" -> PutShipmentEvents id
    | ShipmentEvents _, _ -> MethodNotAllowed "PUT"
    | ShipmentPhoto id, "GET" -> GetDeliveryPhoto id
    | ShipmentPhoto _, _ -> MethodNotAllowed "GET"
    | ShipmentId id, "DELETE" -> DeleteShipment id
    | ShipmentId id, "PATCH" -> PatchShipment id
    | ShipmentId _, _ -> MethodNotAllowed "PATCH, DELETE"
    | "/v1/relay/requests", "GET" -> RelayRequests
    | "/v1/relay/requests", _ -> MethodNotAllowed "GET"
    | "/v1/relay/results", "POST" -> RelayResults
    | "/v1/relay/results", _ -> MethodNotAllowed "POST"
    | "/v1/relay/failures", "POST" -> RelayFailure
    | "/v1/relay/failures", _ -> MethodNotAllowed "POST"
    | "/v1/captures", "GET" -> ListCaptures
    | "/v1/captures", "POST" -> AddCapture
    | "/v1/captures", _ -> MethodNotAllowed "GET, POST"
    | CaptureId id, "GET" -> GetCapture id
    | CaptureId id, "DELETE" -> DeleteCapture id
    | CaptureId _, _ -> MethodNotAllowed "GET, DELETE"
    | DeviceToken token, "PUT" -> RegisterDevice token
    | DeviceToken token, "DELETE" -> UnregisterDevice token
    | DeviceToken _, _ -> MethodNotAllowed "PUT, DELETE"
    | LiveActivityDevice(key, token), "PUT" -> RegisterLiveActivity(key, token)
    | LiveActivityDevice(key, token), "DELETE" -> UnregisterLiveActivity(key, token)
    | LiveActivityDevice _, _ -> MethodNotAllowed "PUT, DELETE"
    | "/v1/places", "GET" -> ListPlaces
    | "/v1/places", "PUT" -> ReplacePlaces
    | "/v1/places", _ -> MethodNotAllowed "GET, PUT"
    | _ -> NotFound

let needsToken (route: Route) : bool =
    match route with
    | NativeError
    | RelayFailure
    | ListShipments
    | AddShipment
    | RelayRequests
    | RelayResults
    | ListCaptures
    | AddCapture
    | GetCapture _
    | DeleteCapture _
    | PutShipmentEvents _
    | GetDeliveryPhoto _
    | DeleteShipment _
    | PatchShipment _
    | RegisterDevice _
    | UnregisterDevice _
    | RegisterLiveActivity _
    | UnregisterLiveActivity _
    | ListPlaces
    | ReplacePlaces -> true
    | Health
    | MethodNotAllowed _
    | NotFound -> false

let unauthorized: Reply = error 401 "UNAUTHORIZED" "Unauthorized"

let badRequest (message: string) : Reply = error 400 "BAD_REQUEST" message

let reply (version: string option) (route: Route) : Reply =
    match route with
    | Health -> json 200 (Health.body version)
    | MethodNotAllowed allowed ->
        let reply = error 405 "METHOD_NOT_ALLOWED" "Method Not Allowed"
        { reply with Headers = ("allow", allowed) :: reply.Headers }
    | NativeError
    | RelayFailure
    | ListShipments
    | AddShipment
    | RelayRequests
    | RelayResults
    | ListCaptures
    | AddCapture
    | GetCapture _
    | DeleteCapture _
    | PutShipmentEvents _
    | GetDeliveryPhoto _
    | DeleteShipment _
    | PatchShipment _
    | RegisterDevice _
    | UnregisterDevice _
    | RegisterLiveActivity _
    | UnregisterLiveActivity _
    | ListPlaces
    | ReplacePlaces
    | NotFound -> error 404 "NOT_FOUND" "Not Found"
