import ShiplineCore
import Testing

@Test func widgetAndAppGroupDeriveFromTheAppBundleID() {
    #expect(AppIdentity.bundleID == "com.scowalt.shipline")
    #expect(AppIdentity.widgetBundleID == "com.scowalt.shipline.widget")
    #expect(AppIdentity.appGroup == "group.com.scowalt.shipline")
}
