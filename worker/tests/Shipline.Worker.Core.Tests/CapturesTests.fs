module Shipline.Worker.Core.Tests.CapturesTests

open Xunit
open Shipline.Worker.Core.Captures

let private html = "<html><body>orders</body></html>"

[<Fact>]
let ``a capture needs a kind, an https url and some HTML`` () =
    let ok = parseNewCapture (Some "order-history") (Some "https://www.amazon.com/gp/css/order-history") html html.Length
    Assert.Equal(Ok { Kind = "order-history"; Url = "https://www.amazon.com/gp/css/order-history"; Html = html }, ok)
    Assert.Equal(Error(Invalid "kind is required"), parseNewCapture None (Some "https://a") html 10)
    Assert.Equal(Error(Invalid "kind must be lowercase letters, digits and dashes"), parseNewCapture (Some "Order History") (Some "https://a") html 10)
    Assert.Equal(Error(Invalid "url must be https"), parseNewCapture (Some "track") (Some "http://a") html 10)
    Assert.Equal(Error(Invalid "body must be the page HTML"), parseNewCapture (Some "track") (Some "https://a") "  " 2)

[<Fact>]
let ``a capture over the size limit is too large`` () =
    Assert.Equal(Error TooLarge, parseNewCapture (Some "track") (Some "https://a") html (maxBytes + 1))
    Assert.True((parseNewCapture (Some "track") (Some "https://a") html maxBytes) |> Result.isOk)

[<Fact>]
let ``the list shows sizes without the HTML`` () =
    let summary = { Id = "c1"; Kind = "track"; Url = "https://a"; Bytes = 42; CreatedAt = "2026-11-30T00:00:00.000Z" }
    Assert.Equal("""{"captures":[{"id":"c1","kind":"track","url":"https://a","bytes":42,"created_at":"2026-11-30T00:00:00.000Z"}]}""", listJson [ summary ])
