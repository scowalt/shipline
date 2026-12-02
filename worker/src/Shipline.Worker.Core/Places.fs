module Shipline.Worker.Core.Places

open System
open Shipline.Worker.Core.Json

let maxPlaces = 50
let maxNameLength = 60
let maxAddressLines = 10
let maxLineLength = 200

type PlaceId = private PlaceId of string

module PlaceId =
    let value (PlaceId id) = id

    let parse (text: string) : PlaceId option =
        let candidate = text.Trim().ToUpperInvariant()
        let hex (c: char) = (c >= '0' && c <= '9') || (c >= 'A' && c <= 'F')
        let fits i c = if i = 8 || i = 13 || i = 18 || i = 23 then c = '-' else hex c
        if candidate.Length = 36 && (candidate |> Seq.mapi fits |> Seq.forall ((=) true)) then Some(PlaceId candidate) else None

type Place =
    { Id: PlaceId
      Name: string
      AddressLines: string list }

let private parsePlace (index: int) (json: Json) : Result<Place, string> =
    let at = sprintf "places[%d]" index
    let lines =
        match field "address_lines" json with
        | JArray values ->
            values
            |> List.map (function
                | JString line -> Some(line.Trim())
                | _ -> None)
            |> fun parsed -> if List.forall Option.isSome parsed then Some(List.choose id parsed |> List.filter ((<>) "")) else None
        | _ -> None
    match text (field "id" json) |> Option.bind PlaceId.parse, text (field "name" json), lines with
    | None, _, _ -> Error(at + ".id must be a UUID")
    | _, None, _ -> Error(at + ".name is required")
    | _, Some name, _ when name.Length > maxNameLength -> Error(sprintf "%s.name must be at most %d characters" at maxNameLength)
    | _, _, None -> Error(at + ".address_lines must be an array of strings")
    | _, _, Some lines when lines.Length > maxAddressLines -> Error(sprintf "%s.address_lines must have at most %d lines" at maxAddressLines)
    | _, _, Some lines when lines |> List.exists (fun line -> line.Length > maxLineLength) ->
        Error(sprintf "%s.address_lines must each be at most %d characters" at maxLineLength)
    | Some id, Some name, Some lines -> Ok { Id = id; Name = name; AddressLines = lines }

let parsePlaces (body: string) : Result<Place list, string> =
    match parse body with
    | Error _ -> Error "body is not JSON"
    | Ok json ->
        match field "places" json with
        | JArray values when values.Length > maxPlaces -> Error(sprintf "places must have at most %d entries" maxPlaces)
        | JArray values ->
            let parsed = values |> List.mapi parsePlace
            match parsed |> List.tryPick (function Error message -> Some message | Ok _ -> None) with
            | Some message -> Error message
            | None ->
                let places = parsed |> List.choose (function Ok place -> Some place | Error _ -> None)
                if (places |> List.distinctBy _.Id).Length <> places.Length then Error "places must have distinct ids"
                else Ok places
        | _ -> Error "places must be an array"

let placeJson (place: Place) : Json =
    JObject
        [ "id", JString(PlaceId.value place.Id)
          "name", JString place.Name
          "address_lines", JArray(List.map JString place.AddressLines) ]

let addressLinesJson (lines: string list) : string = JArray(List.map JString lines) |> serialize

let parseStoredAddressLines (stored: string) : string list =
    match parse stored with
    | Ok(JArray values) -> values |> List.choose text
    | _ -> []

let listJson (places: Place list) : string =
    JObject [ "places", JArray(List.map placeJson places) ] |> serialize
