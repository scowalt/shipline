module Shipline.Worker.D1

open System
open Fable.Core

type Rows =
    abstract results: objnull array

type Statement =
    abstract bind: [<ParamArray>] values: objnull array -> Statement
    abstract all: unit -> JS.Promise<Rows>
    abstract first: unit -> JS.Promise<objnull>
    abstract run: unit -> JS.Promise<obj>

type Database =
    abstract prepare: sql: string -> Statement
    abstract batch: statements: Statement array -> JS.Promise<obj>

let private exportRunning = "Currently processing a long-running export"
let private retryEveryMilliseconds = 250
let private giveUpAfterMilliseconds = 10_000

let private onceExportEnds (query: unit -> JS.Promise<'a>) : JS.Promise<'a> =
    let rec attempt (waited: int) =
        async {
            let! outcome = query () |> Async.AwaitPromise |> Async.Catch

            match outcome with
            | Choice1Of2 answer -> return answer
            | Choice2Of2 refusal when refusal.Message.Contains exportRunning && waited < giveUpAfterMilliseconds ->
                do! Async.Sleep retryEveryMilliseconds
                return! attempt (waited + retryEveryMilliseconds)
            | Choice2Of2 failure -> return raise failure
        }

    attempt 0 |> Async.StartAsPromise

type private PatientStatement(inner: Statement) =
    member _.Inner = inner

    interface Statement with
        member _.bind([<ParamArray>] values: objnull array) = PatientStatement(inner.bind values) :> Statement
        member _.all() = onceExportEnds (fun () -> inner.all ())
        member _.first() = onceExportEnds (fun () -> inner.first ())
        member _.run() = onceExportEnds (fun () -> inner.run ())

let private unwrapped (statement: Statement) =
    match statement with
    | :? PatientStatement as patient -> patient.Inner
    | direct -> direct

let waitingOutExports (database: Database) : Database =
    { new Database with
        member _.prepare(sql: string) = PatientStatement(database.prepare sql) :> Statement
        member _.batch(statements: Statement array) = onceExportEnds (fun () -> database.batch (Array.map unwrapped statements)) }
