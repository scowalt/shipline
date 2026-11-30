module Shipline.Worker.Core.Routing

open Shipline.Worker.Core.Reply

type Route =
    | Health
    | ListShipments
    | AddShipment
    | RelayRequests
    | RelayResults
    | MethodNotAllowed of allowed: string
    | NotFound

let route (method: string) (path: string) : Route =
    match path, method with
    | p, ("GET" | "HEAD") when p = Health.path -> Health
    | p, _ when p = Health.path -> MethodNotAllowed "GET, HEAD"
    | "/v1/shipments", "GET" -> ListShipments
    | "/v1/shipments", "POST" -> AddShipment
    | "/v1/shipments", _ -> MethodNotAllowed "GET, POST"
    | "/v1/relay/requests", "GET" -> RelayRequests
    | "/v1/relay/requests", _ -> MethodNotAllowed "GET"
    | "/v1/relay/results", "POST" -> RelayResults
    | "/v1/relay/results", _ -> MethodNotAllowed "POST"
    | _ -> NotFound

let needsToken (route: Route) : bool =
    match route with
    | ListShipments
    | AddShipment
    | RelayRequests
    | RelayResults -> true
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
    | ListShipments
    | AddShipment
    | RelayRequests
    | RelayResults
    | NotFound -> error 404 "NOT_FOUND" "Not Found"
