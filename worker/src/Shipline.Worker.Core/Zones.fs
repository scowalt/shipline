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

let tryOfLocation (location: string option) : Zone option =
    location
    |> Option.map (fun l -> Regex.Match(l, @",\s*([A-Z]{2})$"))
    |> Option.filter (fun m -> m.Success)
    |> Option.bind (fun m -> zones.TryFind m.Groups.[1].Value)

let ofLocation (location: string option) : Zone =
    tryOfLocation location |> Option.defaultValue eastern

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

let private epoch = DateTime(1970, 1, 1)

let private stamped = @"^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(?::(\d{2}))?(?:\.\d+)?(Z|[+-]\d{2}:\d{2})$"

let unixOf (stamp: string) : int option =
    let m = Regex.Match(anchor None stamp, stamped)
    if not m.Success then None
    else
        let part (i: int) = if m.Groups.[i].Success then int m.Groups.[i].Value else 0
        let zone = m.Groups.[7].Value
        let offsetMinutes =
            if zone = "Z" then 0
            else (if zone.[0] = '-' then -1 else 1) * (int (zone.Substring(1, 2)) * 60 + int (zone.Substring(4, 2)))
        let valid = part 2 >= 1 && part 2 <= 12 && part 3 >= 1 && part 3 <= DateTime.DaysInMonth(part 1, part 2) && part 4 <= 23 && part 5 <= 59 && part 6 <= 59
        if not valid then None
        else Some(int (DateTime(part 1, part 2, part 3, part 4, part 5, part 6) - epoch).TotalSeconds - offsetMinutes * 60)

let wallClock (zone: Zone) (unix: int) : DateTime =
    let utc = epoch.AddSeconds(float unix)
    let standard =
        match zone with
        | Observing hours
        | Fixed hours -> hours
    utc.AddHours(float (hoursAt zone (utc.AddHours(float standard))))

let unixAt (zone: Zone) (wall: DateTime) : int =
    int (wall.AddHours(float -(hoursAt zone wall)) - epoch).TotalSeconds

let dayOf (zone: Zone) (unix: int) : string =
    let wall = wallClock zone unix
    sprintf "%d-%s-%s" wall.Year (wall.Month.ToString().PadLeft(2, '0')) (wall.Day.ToString().PadLeft(2, '0'))
