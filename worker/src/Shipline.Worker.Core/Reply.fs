module Shipline.Worker.Core.Reply

type Reply =
    { Status: int
      Headers: (string * string) list
      Body: string option }

let json (status: int) (body: string) : Reply =
    { Status = status
      Headers = [ "content-type", "application/json; charset=utf-8" ]
      Body = Some body }

let private quoted (text: string) : string =
    let escaped =
        text
        |> Seq.map (fun c ->
            match c with
            | '"' -> "\\\""
            | '\\' -> "\\\\"
            | '\n' -> "\\n"
            | '\r' -> "\\r"
            | '\t' -> "\\t"
            | c when c < ' ' -> sprintf "\\u%04x" (int c)
            | c -> string c)
        |> String.concat ""

    "\"" + escaped + "\""

let jsonObject (fields: (string * string) list) : string =
    fields
    |> List.map (fun (name, value) -> quoted name + ":" + quoted value)
    |> String.concat ","
    |> sprintf "{%s}"

let error (status: int) (code: string) (message: string) : Reply =
    json status (sprintf "{\"error\":%s}" (jsonObject [ "code", code; "message", message ]))
