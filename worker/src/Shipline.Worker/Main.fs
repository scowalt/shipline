module Shipline.Worker.Main

open Fable.Core
open Fable.Core.JsInterop
open Shipline.Worker.Core

type Headers =
    abstract set: name: string * value: string -> unit

type Request =
    abstract url: string
    abstract method: string

type Response =
    interface
    end

type VersionMetadata =
    abstract id: string

type Env =
    [<Emit("$0.CF_VERSION_METADATA")>]
    abstract versionMetadata: VersionMetadata option

[<Emit("new URL($0).pathname")>]
let private pathname (url: string) : string = jsNative

[<Emit("Promise.resolve($0)")>]
let private resolved (response: Response) : JS.Promise<Response> = jsNative

[<Emit("new Headers()")>]
let private createHeaders () : Headers = jsNative

[<Emit("new Response($0, $1)")>]
let private createResponse (body: objnull) (init: obj) : Response = jsNative

let private toResponse (withBody: bool) (reply: Reply.Reply) : Response =
    let headers = createHeaders ()
    reply.Headers |> List.iter (fun (name, value) -> headers.set (name, value))

    let body: objnull =
        match reply.Body with
        | Some text when withBody -> box text
        | _ -> null

    createResponse body (createObj [ "status" ==> reply.Status; "headers" ==> headers ])

let fetch (request: Request) (env: Env) : JS.Promise<Response> =
    let version = env.versionMetadata |> Option.map (fun metadata -> metadata.id)

    Routing.route request.method (pathname request.url)
    |> Routing.reply version
    |> toResponse (request.method <> "HEAD")
    |> resolved

exportDefault (createObj [ "fetch" ==> fetch ])
