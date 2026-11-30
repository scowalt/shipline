module Shipline.Worker.Core.Routing

open Shipline.Worker.Core.Reply

type Route =
    | Health
    | MethodNotAllowed of allowed: string
    | NotFound

let route (method: string) (path: string) : Route =
    match path, method with
    | p, ("GET" | "HEAD") when p = Health.path -> Health
    | p, _ when p = Health.path -> MethodNotAllowed "GET, HEAD"
    | _ -> NotFound

let reply (version: string option) (route: Route) : Reply =
    match route with
    | Health -> json 200 (Health.body version)
    | MethodNotAllowed allowed ->
        let reply = error 405 "METHOD_NOT_ALLOWED" "Method Not Allowed"
        { reply with Headers = ("allow", allowed) :: reply.Headers }
    | NotFound -> error 404 "NOT_FOUND" "Not Found"
