module Shipline.Worker.Core.Display

open System
open System.Text.RegularExpressions
open Shipline.Worker.Core.Tracking

let private states =
    set [ "AL"; "AK"; "AZ"; "AR"; "CA"; "CO"; "CT"; "DE"; "DC"; "FL"; "GA"; "HI"; "ID"; "IL"; "IN"; "IA"; "KS"; "KY"; "LA"; "ME"; "MD"; "MA"; "MI"; "MN"; "MS"; "MO"; "MT"; "NE"; "NV"; "NH"; "NJ"; "NM"; "NY"; "NC"; "ND"; "OH"; "OK"; "OR"; "PA"; "RI"; "SC"; "SD"; "TN"; "TX"; "UT"; "VT"; "VA"; "WA"; "WV"; "WI"; "WY"; "PR"; "GU"; "VI"; "AS"; "MP" ]

let private acronyms =
    Map [ "UPS", "UPS"; "USPS", "USPS"; "FEDEX", "FedEx"; "US", "US"; "USA", "USA" ]

let private countries = set [ "US"; "USA"; "UNITED STATES"; "UNITED STATES OF AMERICA" ]

let private shouting (text: string) =
    text |> Seq.exists Char.IsLetter && not (text |> Seq.exists Char.IsLower)

let private capitalized (word: string) =
    if word = "" then word else string (Char.ToUpperInvariant word.[0]) + word.Substring(1).ToLowerInvariant()

let private recase (keep: string -> string option) (rest: string -> string) (text: string) =
    Regex.Split(text, @"(\s+)")
    |> Array.mapi (fun i word ->
        match keep (word.ToUpperInvariant()) with
        | Some kept -> kept
        | None -> if i = 0 then capitalized word else rest word)
    |> String.concat ""

let summary (text: string) : string =
    let trimmed = Regex.Replace(text.Trim(), @"\s+", " ")
    if shouting trimmed then recase acronyms.TryFind (fun w -> w.ToLowerInvariant()) trimmed else trimmed

let private place (part: string) =
    if shouting part then
        recase (fun w -> if states.Contains w || acronyms.ContainsKey w then Some(acronyms.TryFind w |> Option.defaultValue w) else None) capitalized part
    else part

let private stateCode (part: string) =
    let m = Regex.Match(part, @"^([A-Za-z]{2})(?:\s+\d{5}(?:-\d{4})?)?$")
    if m.Success && states.Contains(m.Groups.[1].Value.ToUpperInvariant()) then Some(m.Groups.[1].Value.ToUpperInvariant()) else None

let location (text: string) : string option =
    let parts =
        text.Split ','
        |> Array.map (fun p -> Regex.Replace(p.Trim(), @"\s+", " "))
        |> Array.filter ((<>) "")
        |> List.ofArray
    let withoutCountry =
        match List.rev parts with
        | last :: rest when countries.Contains(last.ToUpperInvariant()) -> List.rev rest
        | _ -> parts
    let cleaned =
        match List.rev withoutCountry with
        | last :: rest ->
            match stateCode last with
            | Some code -> (rest |> List.rev |> List.map place) @ [ code ]
            | None -> withoutCountry |> List.map place
        | [] -> []
    if List.isEmpty cleaned then None else Some(String.Join(", ", cleaned))

let event (e: Event) : Event =
    let place = e.Location |> Option.bind location
    { e with OccurredAt = Zones.anchor place e.OccurredAt; Summary = summary e.Summary; Location = place }
