import Foundation
import ShiplineCore
import Testing

private let chicago: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/Chicago")!
    return calendar
}()

private let tuesday = chicago.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 9))!

private func trackPage(_ name: String) throws -> String {
    try String(contentsOf: Fixtures.directory.appending(path: "amazon/\(name).html"), encoding: .utf8)
}

private let historyCard = #"""
<div class="delivery-carousel-element"><a class="active-delivery__link" aria-label="Arriving today 7 AM – 11 AM: track package" href="/progress-tracker/package?orderId=111-0000000-0000011&shipmentId=FixtureWindow"></a>
<img alt="Banana Bunch (4-5 Count)" src="https://m.media-amazon.com/images/I/61nAPWWeGLL._SS118_.jpg" data-a-hires="https://m.media-amazon.com/images/I/61nAPWWeGLL._SS118_.jpg">
<img alt="Amazon Grocery, Tropical Fruit Mix, 16 Oz, Frozen (Previously Happy Belly, Packaging May Vary)" src="https://m.media-amazon.com/images/I/71FCa74Zs2L._SS118_.jpg" data-a-hires="https://m.media-amazon.com/images/I/71FCa74Zs2L._SS118_.jpg">
<img alt="Bob's Red Mill Steel Cut Oats, 24oz" src="https://m.media-amazon.com/images/I/71dxhyMHGpL._SS118_.jpg" data-a-hires="https://m.media-amazon.com/images/I/71dxhyMHGpL._SS118_.jpg">
<span class="od-active-delivery__not-shown-text">+3</span></div>
"""#

private func groceryStep(existing: [TrackedShipment] = []) throws -> (AmazonDelivery, AmazonPackage, AmazonSyncStep) {
    let card = try #require(AmazonOrders.deliveries(inOrderHistory: historyCard).first)
    let package = AmazonOrders.package(inTrackPage: try trackPage("track-grocery-window"), now: tuesday, calendar: chicago)
    return (card, package, AmazonSync.step(for: package, delivery: card, existing: existing, timeZone: chicago.timeZone))
}

@Test func theOrderCardShowsThreeOfTheSixItems() throws {
    let (card, package, _) = try groceryStep()
    #expect(card.titles.count == 3)
    #expect(package.titles.count == 6)
}

@Test func aGroceryOrderIsReportedWithAllItsItemsAndWindowEvenFromAThreeItemCard() throws {
    let (_, package, step) = try groceryStep()
    guard case .report(nil, let request, let update) = step else {
        Issue.record("expected a report")
        return
    }
    #expect(request.items == package.titles)
    #expect(request.label == "Banana Bunch + 5 more")
    #expect(update.items == package.titles)
    #expect(Set(update.itemImages.keys) == Set(package.titles))
    #expect(request.orderID == "111-0000000-0000011")

    let sent = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(update)) as? [String: Any])
    #expect(sent["items"] as? [String] == package.titles)
    #expect(sent["label"] as? String == "Banana Bunch + 5 more")
    #expect(sent["estimated_delivery"] as? String == "2026-12-08")
    #expect(sent["estimated_window"] as? [String: String] == ["start": "2026-12-08T07:00:00-06:00", "end": "2026-12-08T11:00:00-06:00"])
}

@Test func theCardKeepsItsOwnPictureAndTheTrackPageFillsTheRest() throws {
    let (card, package, step) = try groceryStep()
    guard case .report(_, _, let update) = step else {
        Issue.record("expected a report")
        return
    }
    let banana = "Banana Bunch (4-5 Count)"
    #expect(update.itemImages[banana] == card.images[banana])
    #expect(update.itemImages[banana] != package.images[banana])
    #expect(update.itemImages["Amazon Grocery, Distilled Water, 1 Gallon"] == package.images["Amazon Grocery, Distilled Water, 1 Gallon"])
}

@Test func aCardWithATitleTheTrackPageLacksKeepsTheCardsItems() throws {
    let (card, package, _) = try groceryStep()
    var other = card
    other.titles = ["Something Only The Card Lists"] + card.titles
    guard case .report(_, let request, _) = AmazonSync.step(for: package, delivery: other, existing: []) else {
        Issue.record("expected a report")
        return
    }
    #expect(request.items == other.titles)
}

@Test func anOrderCardWithoutItemsTakesTheTrackPagesItems() throws {
    let (card, package, _) = try groceryStep()
    var bare = card
    bare.titles = []
    bare.images = [:]
    guard case .report(_, let request, _) = AmazonSync.step(for: package, delivery: bare, existing: []) else {
        Issue.record("expected a report")
        return
    }
    #expect(request.items == package.titles)
    #expect(request.itemImages.count == 6)
}

@Test func aHouseBrandPrefixDoesNotMakeTheLabel() {
    #expect(AmazonOrders.label(for: ["Amazon Grocery, Enriched White Long Grain Rice, 5 Lb"]) == "Enriched White Long Grain Rice")
    #expect(AmazonOrders.label(for: ["Amazon Saver, Sliced Oven Roasted Turkey Breast, 16 Oz"]) == "Sliced Oven Roasted Turkey Breast")
    #expect(AmazonOrders.label(for: ["Amazon Basic Care, Daily Moisturizing Lotion, 16 Fl Oz", "Other"]) == "Daily Moisturizing Lotion + 1 more")
    #expect(AmazonOrders.label(for: ["Amazon Fresh, Organic Bananas"]) == "Organic Bananas")
    #expect(AmazonOrders.label(for: ["Amazon Basics, Heavy Duty Zip Ties, 100 Pack"]) == "Heavy Duty Zip Ties")
    #expect(AmazonOrders.label(for: ["Amazon Essentials, Cotton Swabs, 500 Count"]) == "Cotton Swabs")
}

@Test func otherTitlesKeepTheirOwnWords() {
    #expect(AmazonOrders.label(for: ["Banana Bunch (4-5 Count)"]) == "Banana Bunch")
    #expect(AmazonOrders.label(for: ["Bob's Red Mill Steel Cut Oats, 24oz"]) == "Bob's Red Mill Steel Cut Oats")
    #expect(AmazonOrders.label(for: ["Amazon Echo Dot, 5th Gen Smart Speaker"]) == "Amazon Echo Dot")
    #expect(AmazonOrders.label(for: ["Amazon Grocery, Rice"]) == "Rice")
}

@Test func pictureAltTextNeverReplacesTheCardsItems() throws {
    let card = try #require(AmazonOrders.deliveries(inOrderHistory: historyCard).first)
    let page = try trackPage("track-grocery-window")
        .replacingOccurrences(of: "a-truncate-full", with: "a-truncate-gone")
        + #"<img alt="App Icon" src="https://m.media-amazon.com/icon.png"><img alt="Pur Luv Chicken Jerky Dog Treats" src="https://m.media-amazon.com/ad.jpg">"#
    let package = AmazonOrders.package(inTrackPage: page, now: tuesday, calendar: chicago)
    guard case .report(_, let request, _) = AmazonSync.step(for: package, delivery: card, existing: [], timeZone: chicago.timeZone) else {
        Issue.record("expected a report")
        return
    }
    #expect(request.items == card.titles)
    #expect(request.label == "Banana Bunch + 2 more")
}
