module Shipline.Worker.Core.Captures

open System
open Shipline.Worker.Core.Json

let maxBytes = 1_900_000

let private kindPattern (kind: string) =
    kind.Length <= 40 && kind |> Seq.forall (fun c -> (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c = '-')

type NewCapture = { Kind: string; Url: string; Html: string }

type CaptureRejection =
    | Invalid of message: string
    | TooLarge

let parseNewCapture (kind: string option) (url: string option) (html: string) (bytes: int) : Result<NewCapture, CaptureRejection> =
    let present = Option.map (fun (s: string) -> s.Trim()) >> Option.filter (String.IsNullOrEmpty >> not)
    match present kind, present url with
    | None, _ -> Error(Invalid "kind is required")
    | Some k, _ when not (kindPattern k) -> Error(Invalid "kind must be lowercase letters, digits and dashes")
    | _, None -> Error(Invalid "url is required")
    | _, Some u when not (u.StartsWith "https://") -> Error(Invalid "url must be https")
    | _ when bytes > maxBytes -> Error TooLarge
    | _ when String.IsNullOrWhiteSpace html -> Error(Invalid "body must be the page HTML")
    | Some k, Some u -> Ok { Kind = k; Url = u; Html = html }

type CaptureSummary =
    { Id: string
      Kind: string
      Url: string
      Bytes: int
      CreatedAt: string }

let summaryJson (capture: CaptureSummary) : Json =
    JObject
        [ "id", JString capture.Id
          "kind", JString capture.Kind
          "url", JString capture.Url
          "bytes", JNumber(float capture.Bytes)
          "created_at", JString capture.CreatedAt ]

let listJson (captures: CaptureSummary list) : string =
    JObject [ "captures", JArray(List.map summaryJson captures) ] |> serialize
