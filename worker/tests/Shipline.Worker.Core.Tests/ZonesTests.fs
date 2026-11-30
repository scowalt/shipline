module Shipline.Worker.Core.Tests.ZonesTests

open Xunit
open Shipline.Worker.Core

[<Theory>]
[<InlineData("2026-11-29T20:27:00", "Salt Lake City, UT", "2026-11-29T20:27:00-07:00")>]
[<InlineData("2026-11-30T11:25:00", "Tangent, OR", "2026-11-30T11:25:00-08:00")>]
[<InlineData("2026-07-04T09:00:00", "Tangent, OR", "2026-07-04T09:00:00-07:00")>]
[<InlineData("2026-07-04T09:00:00", "Phoenix, AZ", "2026-07-04T09:00:00-07:00")>]
[<InlineData("2026-07-04T09:00:00", "Honolulu, HI", "2026-07-04T09:00:00-10:00")>]
[<InlineData("2026-03-08T01:59:00", "Chicago, IL", "2026-03-08T01:59:00-06:00")>]
[<InlineData("2026-03-08T03:00:00", "Chicago, IL", "2026-03-08T03:00:00-05:00")>]
[<InlineData("2026-11-01T01:30:00", "Miami, FL", "2026-11-01T01:30:00-04:00")>]
[<InlineData("2026-11-01T02:30:00", "Miami, FL", "2026-11-01T02:30:00-05:00")>]
[<InlineData("2026-07-04T09:00:00", "Bayonne", "2026-07-04T09:00:00-04:00")>]
[<InlineData("2026-11-14T15:10:00-05:00", "Salt Lake City, UT", "2026-11-14T15:10:00-05:00")>]
[<InlineData("2026-11-14T20:10:00Z", "Salt Lake City, UT", "2026-11-14T20:10:00Z")>]
let ``offsetless times take the zone of their place`` (occurredAt: string, location: string, expected: string) =
    Assert.Equal(expected, Zones.anchor (Some location) occurredAt)

[<Fact>]
let ``a time with no place is Eastern`` () =
    Assert.Equal("2026-12-01T08:00:00-05:00", Zones.anchor None "2026-12-01T08:00:00")

[<Fact>]
let ``displayed USPS events always carry an offset`` () =
    let event =
        Display.event
            { OccurredAt = "2026-11-29T20:27:00"
              Status = Tracking.InTransit
              Summary = "Arrived at Facility"
              Location = Some "SALT LAKE CITY, UT 84199" }
    Assert.Equal("2026-11-29T20:27:00-07:00", event.OccurredAt)
