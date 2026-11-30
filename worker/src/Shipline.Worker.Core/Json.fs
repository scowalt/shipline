module Shipline.Worker.Core.Json

open System
open System.Text

type Json =
    | JNull
    | JBool of bool
    | JNumber of float
    | JString of string
    | JArray of Json list
    | JObject of (string * Json) list

let field name json =
    match json with
    | JObject fields -> fields |> List.tryFind (fst >> (=) name) |> Option.map snd |> Option.defaultValue JNull
    | _ -> JNull

let text json =
    match json with
    | JString s when not (String.IsNullOrWhiteSpace s) -> Some(s.Trim())
    | _ -> None

let items json =
    match json with
    | JArray xs -> xs
    | _ -> []

let flag json =
    match json with
    | JBool b -> b
    | _ -> false

let parse (source: string) : Result<Json, string> =
    let mutable i = 0
    let fail message = failwithf "%s at %d" message i
    let skip () =
        while i < source.Length && Char.IsWhiteSpace source.[i] do
            i <- i + 1
    let expect (word: string) =
        if i + word.Length <= source.Length && source.Substring(i, word.Length) = word then i <- i + word.Length
        else fail ("expected " + word)
    let readString () =
        i <- i + 1
        let out = StringBuilder()
        let mutable fin = false
        while not fin do
            if i >= source.Length then fail "unterminated string"
            let c = source.[i]
            i <- i + 1
            if c = '"' then fin <- true
            elif c = '\\' then
                let e = source.[i]
                i <- i + 1
                match e with
                | 'n' -> out.Append('\n') |> ignore
                | 't' -> out.Append('\t') |> ignore
                | 'r' -> out.Append('\r') |> ignore
                | 'b' -> out.Append('\b') |> ignore
                | 'f' -> out.Append('\f') |> ignore
                | 'u' ->
                    out.Append(char (Convert.ToInt32(source.Substring(i, 4), 16))) |> ignore
                    i <- i + 4
                | other -> out.Append(other) |> ignore
            else out.Append(c) |> ignore
        out.ToString()
    let rec value () =
        skip ()
        if i >= source.Length then fail "unexpected end"
        match source.[i] with
        | '{' ->
            i <- i + 1
            skip ()
            let fields = ResizeArray()
            if source.[i] = '}' then i <- i + 1
            else
                let mutable go = true
                while go do
                    skip ()
                    if source.[i] <> '"' then fail "expected key"
                    let key = readString ()
                    skip ()
                    expect ":"
                    fields.Add((key, value ()))
                    skip ()
                    if source.[i] = ',' then i <- i + 1
                    else
                        expect "}"
                        go <- false
            JObject(List.ofSeq fields)
        | '[' ->
            i <- i + 1
            skip ()
            let values = ResizeArray()
            if source.[i] = ']' then i <- i + 1
            else
                let mutable go = true
                while go do
                    values.Add(value ())
                    skip ()
                    if source.[i] = ',' then i <- i + 1
                    else
                        expect "]"
                        go <- false
            JArray(List.ofSeq values)
        | '"' -> JString(readString ())
        | 't' -> expect "true"; JBool true
        | 'f' -> expect "false"; JBool false
        | 'n' -> expect "null"; JNull
        | _ ->
            let start = i
            while i < source.Length && "+-0123456789.eE".IndexOf(source.[i]) >= 0 do
                i <- i + 1
            if i = start then fail "unexpected character"
            JNumber(float (source.Substring(start, i - start)))
    try
        let result = value ()
        skip ()
        if i <> source.Length then fail "trailing data"
        Ok result
    with ex -> Error ex.Message

let rec serialize (json: Json) : string =
    match json with
    | JNull -> "null"
    | JBool b -> if b then "true" else "false"
    | JNumber n -> if not (Double.IsNaN n || Double.IsInfinity n) then (if n = Math.Floor n && abs n < 1e15 then string (int64 n) else string n) else "null"
    | JString s -> Reply.quoted s
    | JArray xs -> "[" + (xs |> List.map serialize |> String.concat ",") + "]"
    | JObject fields -> "{" + (fields |> List.map (fun (k, v) -> Reply.quoted k + ":" + serialize v) |> String.concat ",") + "}"

let optional (value: string option) : Json =
    value |> Option.map JString |> Option.defaultValue JNull
