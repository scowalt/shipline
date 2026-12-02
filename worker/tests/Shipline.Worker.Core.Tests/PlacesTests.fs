module Shipline.Worker.Core.Tests.PlacesTests

open Xunit
open Shipline.Worker.Core
open Shipline.Worker.Core.Places

let private soma = "6F9619FF-8B86-D011-B42D-00C04FC964FF"

let private body (places: string) = sprintf """{"places":[%s]}""" places

[<Fact>]
let ``a place list keeps order, trims lines and drops blank ones`` () =
    let parsed =
        parsePlaces (body (sprintf """{"id":"%s","name":" SoMA ","address_lines":["1 Main St ", "", "New York, NY 10001"]},{"id":"%s","name":"Parents","address_lines":[]}""" (soma.ToLowerInvariant()) "00000000-0000-0000-0000-000000000001"))
    match parsed with
    | Ok [ first; second ] ->
        Assert.Equal(soma, PlaceId.value first.Id)
        Assert.Equal("SoMA", first.Name)
        Assert.Equal<string list>([ "1 Main St"; "New York, NY 10001" ], first.AddressLines)
        Assert.Equal("Parents", second.Name)
    | other -> failwithf "unexpected %A" other

[<Fact>]
let ``an empty list is a valid list`` () =
    Assert.Equal(Ok [], parsePlaces """{"places":[]}""")

[<Fact>]
let ``bad place lists are refused with the reason`` () =
    let place id name lines = sprintf """{"id":"%s","name":%s,"address_lines":%s}""" id name lines
    let refused body = match parsePlaces body with Error message -> message | Ok _ -> "accepted"
    Assert.Equal("body is not JSON", refused "nope")
    Assert.Equal("places must be an array", refused """{"places":{}}""")
    Assert.Equal("places[0].id must be a UUID", refused (body (place "home" "\"Home\"" "[]")))
    Assert.Equal("places[0].name is required", refused (body (place soma "\" \"" "[]")))
    Assert.Equal("places[0].name must be at most 60 characters", refused (body (place soma (sprintf "\"%s\"" (String.replicate 61 "a")) "[]")))
    Assert.Equal("places[0].address_lines must be an array of strings", refused (body (place soma "\"Home\"" "[1]")))
    Assert.Equal("places must have distinct ids", refused (body (place soma "\"A\"" "[]" + "," + place (soma.ToLowerInvariant()) "\"B\"" "[]")))
    Assert.Equal("places must have at most 50 entries", refused (body (List.replicate 51 (place soma "\"A\"" "[]") |> String.concat ",")))

[<Fact>]
let ``stored lines round-trip through the list reply`` () =
    let stored = addressLinesJson [ "1 \"Main\" St"; "New York, NY 10001" ]
    Assert.Equal<string list>([ "1 \"Main\" St"; "New York, NY 10001" ], parseStoredAddressLines stored)
    let place = { Id = (PlaceId.parse soma).Value; Name = "SoMA"; AddressLines = [ "1 Main St" ] }
    Assert.Equal(sprintf """{"places":[{"id":"%s","name":"SoMA","address_lines":["1 Main St"]}]}""" soma, listJson [ place ])

[<Fact>]
let ``place routes need the token`` () =
    Assert.Equal(Routing.ListPlaces, Routing.route "GET" "/v1/places")
    Assert.Equal(Routing.ReplacePlaces, Routing.route "PUT" "/v1/places")
    Assert.Equal(Routing.MethodNotAllowed "GET, PUT", Routing.route "POST" "/v1/places")
    Assert.True(Routing.needsToken Routing.ListPlaces)
    Assert.True(Routing.needsToken Routing.ReplacePlaces)
