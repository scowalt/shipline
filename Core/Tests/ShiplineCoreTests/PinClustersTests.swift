import Foundation
import ShiplineCore
import Testing

@Test func pinsCloserThanTheSeparationShareOneCountAtTheirMiddle() {
    let clusters = PinClusters.group([
        (id: "a", point: MapPoint(x: 0.10, y: 0.10)),
        (id: "b", point: MapPoint(x: 0.12, y: 0.10)),
        (id: "c", point: MapPoint(x: 0.50, y: 0.50)),
        (id: "d", point: MapPoint(x: 0.11, y: 0.13)),
    ], minimumSeparation: 0.05)
    #expect(clusters.map(\.members) == [["a", "b", "d"], ["c"]])
    #expect(abs(clusters[0].center.x - 0.11) < 1e-9)
    #expect(abs(clusters[0].center.y - 0.11) < 1e-9)
    #expect(clusters[1].center == MapPoint(x: 0.5, y: 0.5))
}

@Test func aPinJoinsTheNearestCluster() {
    let clusters = PinClusters.group([
        (id: 1, point: MapPoint(x: 0.0, y: 0.0)),
        (id: 2, point: MapPoint(x: 0.1, y: 0.0)),
        (id: 3, point: MapPoint(x: 0.07, y: 0.0)),
    ], minimumSeparation: 0.08)
    #expect(clusters.map(\.members) == [[1], [2, 3]])
}

@Test func theProjectionIsWebMercator() {
    #expect(MapPoint(Coordinate(latitude: 0, longitude: 0)) == MapPoint(x: 0.5, y: 0.5))
    let newYork = MapPoint(Coordinate(latitude: 40.7128, longitude: -74.0060))
    #expect(abs(newYork.coordinate.latitude - 40.7128) < 1e-9)
    #expect(abs(newYork.coordinate.longitude + 74.0060) < 1e-9)
    #expect(newYork.x < 0.5 && newYork.y < 0.5)
}

@Test func aFittedRectHoldsEveryPointAndNeverZoomsPastTheMinimum() throws {
    let brooklyn = MapPoint(Coordinate(latitude: 40.6782, longitude: -73.9442))
    let edison = MapPoint(Coordinate(latitude: 40.5187, longitude: -74.4121))
    let rect = try #require(MapRect.fitting([brooklyn, edison], padding: 0.25, minimumMeters: 2_000))
    for point in [brooklyn, edison] {
        #expect(point.x > rect.x && point.x < rect.x + rect.width)
        #expect(point.y > rect.y && point.y < rect.y + rect.height)
    }
    let single = try #require(MapRect.fitting([brooklyn], padding: 0.25, minimumMeters: 2_000))
    #expect(single.center == brooklyn)
    #expect(abs(single.width * 40_075_016.686 * cos(40.6782 * .pi / 180) - 2_000) < 1)
    #expect(MapRect.fitting([], padding: 0.25, minimumMeters: 2_000) == nil)
}

@Test func theMapCardNamesWhatIsMissing() {
    #expect(MapCardSummary.text(onMap: 7, unlocated: []) == "7 on the map")
    #expect(MapCardSummary.text(onMap: 7, unlocated: ["COSORI: Rice Cooker"]) == "7 on the map · no location yet: COSORI: Rice Cooker")
    #expect(MapCardSummary.text(onMap: 3, unlocated: ["Desk lamp", "Etsy order"]) == "3 on the map · 2 have no location yet")
}

@Test func theLastStretchKeepsTheScanBeforeOnlyWhenItIsNearby() throws {
    let edison = Coordinate(latitude: 40.5187, longitude: -74.4121)
    let brooklyn = Coordinate(latitude: 40.6782, longitude: -73.9442)
    let home = Coordinate(latitude: 40.7484, longitude: -73.9857)
    let murfreesboro = Coordinate(latitude: 35.8456, longitude: -86.3903)
    let near = try #require(LastStretch.frame(located: [murfreesboro, edison, brooklyn], home: home))
    #expect(near.x < MapPoint(edison).x && MapPoint(home).y > near.y)
    #expect(near.x > MapPoint(murfreesboro).x)
    let sacramento = Coordinate(latitude: 38.5816, longitude: -121.4944)
    let sanFrancisco = Coordinate(latitude: 37.7793, longitude: -122.4193)
    let soma = Coordinate(latitude: 37.7786, longitude: -122.3893)
    let far = try #require(LastStretch.frame(located: [sacramento, sanFrancisco], home: soma))
    #expect(far == MapRect.fitting([MapPoint(sanFrancisco), MapPoint(soma)], padding: 0.3, minimumMeters: 3_000))
    let waiting = try #require(LastStretch.frame(located: [], home: soma))
    #expect(waiting.center == MapPoint(soma))
    #expect(LastStretch.frame(located: [], home: nil) == nil)
}
