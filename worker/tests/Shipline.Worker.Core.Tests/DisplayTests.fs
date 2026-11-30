module Shipline.Worker.Core.Tests.DisplayTests

open Xunit
open Shipline.Worker.Core

[<Theory>]
[<InlineData("DELIVERED", "Delivered")>]
[<InlineData("DELIVERED ", "Delivered")>]
[<InlineData("ARRIVED AT UPS FACILITY", "Arrived at UPS facility")>]
[<InlineData("PICKED UP BY FEDEX", "Picked up by FedEx")>]
[<InlineData("Out For Delivery Today", "Out For Delivery Today")>]
[<InlineData("Shipper created a label, UPS has not received the package yet. ", "Shipper created a label, UPS has not received the package yet.")>]
let ``summaries leave shouting behind`` (raw: string, expected: string) =
    Assert.Equal(expected, Display.summary raw)

[<Theory>]
[<InlineData("NEW YORK, NY, US", "New York, NY")>]
[<InlineData("New York, NY, United States", "New York, NY")>]
[<InlineData("NEW YORK, NY 00000", "New York, NY")>]
[<InlineData("TILDEN TWP, PA", "Tilden Twp, PA")>]
[<InlineData("MOBILE AL DISTRIBUTION CENTER", "Mobile AL Distribution Center")>]
[<InlineData("Gaithersburg, MD, United States", "Gaithersburg, MD")>]
let ``US locations read as City, ST`` (raw: string, expected: string) =
    Assert.Equal(Some expected, Display.location raw)

[<Theory>]
[<InlineData("United States")>]
[<InlineData("US")>]
[<InlineData(" , ")>]
let ``a country alone is no location`` (raw: string) =
    Assert.Equal(None, Display.location raw)
