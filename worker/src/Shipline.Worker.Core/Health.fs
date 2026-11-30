module Shipline.Worker.Core.Health

open Shipline.Worker.Core.Reply

let path = "/health"

let body (version: string option) : string =
    jsonObject ([ "status", "ok" ] @ (version |> Option.map (fun id -> "version", id) |> Option.toList))
