module Shipline.Worker.Core.Tests.HealthTests

open System.Text.Json
open Xunit
open Shipline.Worker.Core

[<Fact>]
let ``health reports ok with the serving version`` () =
    Assert.Equal("""{"status":"ok","version":"5e2b6a0c"}""", Health.body (Some "5e2b6a0c"))

[<Fact>]
let ``health omits the version when the binding is absent`` () =
    Assert.Equal("""{"status":"ok"}""", Health.body None)

[<Fact>]
let ``a version with JSON metacharacters stays valid JSON`` () =
    let parsed = JsonDocument.Parse(Health.body (Some "v\"1\\\n\u0001"))
    Assert.Equal("v\"1\\\n\u0001", parsed.RootElement.GetProperty("version").GetString())
