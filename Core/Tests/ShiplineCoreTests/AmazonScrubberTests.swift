import Foundation
import ShiplineCore
import Testing

private let orderHistory = """
<html><head><script>var customer = {"name":"Jordan Example"};</script><style>.a{}</style></head>
<body>
<div id="nav-global-location-slot"><span id="glow-ingress-line1">Deliver to Jordan</span><span id="glow-ingress-line2">Springfield 62704</span></div>
<span id="nav-link-accountList-nav-line-1">Hello, Jordan</span>
<form><input type="hidden" name="csrf" value="secret-token-123"><input name="q" value="lamp"></form>
<div class="order-card">
  <span class="a-color-secondary">Order placed</span><span>November 20, 2026</span>
  <div class="yohtmlc-recipient"><span class="a-declarative">Jordan Example</span></div>
  <div class="a-popover-preload"><div class="a-row"><h5>Jordan Example</h5>
    <div class="displayAddressDiv"><ul class="displayAddressUL">
      <li class="displayAddressLI displayAddressFullName">Jordan Example</li>
      <li class="displayAddressLI displayAddressAddressLine1">742 Evergreen Terrace Apt 3B</li>
      <li class="displayAddressLI displayAddressCityStateOrRegionPostalCode">Springfield, IL 62704</li>
    </ul></div></div></div>
  <a href="/gp/your-account/ship-track?orderId=111-2223334-5556667">Track package</a>
  <p>Gift note for Jordan Example, call (217) 555-0142 or jordan.example@mail.test</p>
  <p>Arriving to 742 Evergreen   Terrace Apt 3B in Springfield, IL 62704</p>
  <noscript>enable js</noscript><svg><path d="M0"/></svg>
</div>
</body></html>
"""

@Test func identifiersComeFromTheShipToSection() {
    let found = AmazonScrubber.identifiers(in: orderHistory)
    #expect(found.isSuperset(of: ["Jordan Example", "Jordan", "Example", "742 Evergreen Terrace Apt 3B", "62704", "742", "Springfield, IL 62704"]))
    #expect(!found.contains("Hello"))
    #expect(!found.contains("Deliver"))
    #expect(!found.contains("Track package"))
}

@Test func scrubbingRemovesPersonalDataAndKeepsOrderStructure() {
    let scrubbed = AmazonScrubber.scrub(orderHistory, identifiers: AmazonScrubber.identifiers(in: orderHistory))
    for leaked in ["Jordan", "Example", "Evergreen", "62704", "742", "555-0142", "jordan.example@mail.test", "secret-token-123", "lamp", "<script", "<style", "<noscript", "<svg", "<input"] {
        #expect(!scrubbed.contains(leaked), "leaked \(leaked)")
    }
    for kept in ["Order placed", "November 20, 2026", "ship-track?orderId=111-2223334-5556667", "Track package", "order-card"] {
        #expect(scrubbed.contains(kept), "lost \(kept)")
    }
}

@Test func phoneRedactionLeavesOrderNumbersAlone() {
    let scrubbed = AmazonScrubber.scrub("<p>Order # 111-2223334-5556667 · 217.555.0142 · +1 217 555 0142</p>", identifiers: [])
    #expect(scrubbed == "<p>Order # 111-2223334-5556667 · [redacted] · [redacted]</p>")
}

@Test func anUnclosedAddressBlockIsCutToTheEnd() {
    #expect(AmazonScrubber.scrub("<p>ok</p><div class=\"shipping-address\">Jordan <div>more", identifiers: []) == "<p>ok</p>[redacted]")
}

@Test func followUpsPickTrackingAndOrderPages() {
    let pages = AmazonPage.followUps(fromLinks: [
        "https://www.amazon.com/gp/your-account/ship-track?orderId=1",
        "https://www.amazon.com/gp/your-account/ship-track?orderId=1",
        "https://www.amazon.com/gp/your-account/order-details?orderID=1",
        "https://www.amazon.com/progress-tracker/package?orderId=2",
        "https://www.amazon.com/gp/your-account/ship-track?orderId=3",
        "https://www.amazon.com/gp/your-account/ship-track?orderId=4",
        "https://evil.test/ship-track",
        "https://www.amazon.com/dp/B000",
    ])
    #expect(pages.map(\.kind) == [.trackPackage, .trackPackage, .trackPackage, .orderDetails])
    #expect(pages.first?.url.absoluteString == "https://www.amazon.com/gp/your-account/ship-track?orderId=1")
    #expect(AmazonPage.isSignIn(URL(string: "https://www.amazon.com/ap/signin?openid=x")!))
    #expect(!AmazonPage.isSignIn(AmazonPage.orderHistory.url))
}

@Test func uploadingACapturePostsTheHTMLWithItsKindAndURL() throws {
    let page = AmazonPage(kind: .trackPackage, url: URL(string: "https://www.amazon.com/ship-track?a=1&b=x+y")!)
    let request = ShiplineAPI(token: "t").uploadCapture(page, html: "<p>é</p>")
    #expect(request.method == .post)
    let items = try #require(URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems)
    #expect(items == [URLQueryItem(name: "kind", value: "track-package"), URLQueryItem(name: "url", value: "https://www.amazon.com/ship-track?a=1&b=x+y")])
    #expect(request.url.path() == "/v1/captures")
    #expect(request.headers["Authorization"] == "Bearer t")
    #expect(request.body == Data("<p>é</p>".utf8))
}

private let mobileHeader = """
<div id="nav-progressive-greeting"><span class="nav-greeting-recognized"><a href="/gp/aw/ya?ref_=navm_hdr_hello" id="nav-greeting-name"> <b>Jordan</b> › </a></span></div>
<a id="mobile-account-menu-header-title" href="/gp/aw/ya?ref_=navm_accountmenu_account"><div id="mobile-account-menu-header-title-line1">Hello, Jordan</div></a>
<p>Thanks, Jordan</p>
<a href="/gp/css/order-history">Your Orders</a>
"""

@Test func scrubbingRemovesTheMobileHeaderGreeting() {
    let identifiers = AmazonScrubber.identifiers(in: mobileHeader)
    #expect(identifiers.contains("Jordan"))
    #expect(!identifiers.contains("Hello"))
    let scrubbed = AmazonScrubber.scrub(mobileHeader, identifiers: identifiers)
    #expect(!scrubbed.contains("Jordan"))
    #expect(scrubbed.contains("Your Orders"))
}
