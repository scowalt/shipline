module Shipline.Worker.Core.Zones

open System
open System.Text.RegularExpressions

type Zone =
    | Observing of standardHours: int
    | Fixed of hours: int

let eastern = Observing -5

let private zones =
    [ eastern, [ "CT"; "DE"; "DC"; "FL"; "GA"; "IN"; "KY"; "ME"; "MD"; "MA"; "MI"; "NH"; "NJ"; "NY"; "NC"; "OH"; "PA"; "RI"; "SC"; "VT"; "VA"; "WV" ]
      Observing -6, [ "AL"; "AR"; "IL"; "IA"; "KS"; "LA"; "MN"; "MS"; "MO"; "NE"; "ND"; "OK"; "SD"; "TN"; "TX"; "WI" ]
      Observing -7, [ "CO"; "ID"; "MT"; "NM"; "UT"; "WY" ]
      Fixed -7, [ "AZ" ]
      Observing -8, [ "CA"; "NV"; "OR"; "WA" ]
      Observing -9, [ "AK" ]
      Fixed -10, [ "HI"; "AS" ]
      Fixed -4, [ "PR"; "VI" ]
      Fixed 10, [ "GU"; "MP" ] ]
    |> List.collect (fun (zone, states) -> states |> List.map (fun state -> state, zone))
    |> Map.ofList

let ofLocation (location: string option) : Zone =
    location
    |> Option.map (fun l -> Regex.Match(l, @",\s*([A-Z]{2})$"))
    |> Option.filter (fun m -> m.Success)
    |> Option.bind (fun m -> zones.TryFind m.Groups.[1].Value)
    |> Option.defaultValue eastern

let private nthSunday year month n =
    let first = DateTime(year, month, 1)
    first.AddDays(float ((7 - int first.DayOfWeek) % 7 + 7 * (n - 1)))

let private observesDaylight (local: DateTime) =
    let starts = (nthSunday local.Year 3 2).AddHours 2.0
    let ends = (nthSunday local.Year 11 1).AddHours 2.0
    local >= starts && local < ends

let private hoursAt zone (local: DateTime) =
    match zone with
    | Fixed hours -> hours
    | Observing standard -> if observesDaylight local then standard + 1 else standard

let private offsetText hours =
    sprintf "%s%s:00" (if hours < 0 then "-" else "+") ((abs hours).ToString().PadLeft(2, '0'))

let private local = @"^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.\d+)?$"

let anchor (location: string option) (occurredAt: string) : string =
    let m = Regex.Match(occurredAt, local)
    if not m.Success then occurredAt
    else
        let part (i: int) = int m.Groups.[i].Value
        let wallClock = DateTime(part 1, part 2, part 3, part 4, part 5, part 6)
        occurredAt + offsetText (hoursAt (ofLocation location) wallClock)
