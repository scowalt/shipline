import json
import re
import unittest
from pathlib import Path

import record_tracking

FIXTURES = Path(__file__).resolve().parent.parent / "fixtures" / "tracking"
DETECTION = json.loads((FIXTURES.parent / "carrier-detection.json").read_text())
SCRUBBED_CARRIERS = {"ups", "usps", "fedex", "ontrac", "lasership"}
REAL_TOKEN = "usps-session-token-from-the-live-page"


def fixture(path):
    return (FIXTURES / path).read_text()


class Placeholder(unittest.TestCase):
    def test_core_detects_the_same_carriers_for_the_placeholder(self):
        carriers = {case["number"]: case["carriers"] for case in DETECTION}
        for case in DETECTION:
            if not set(case["carriers"]) & SCRUBBED_CARRIERS:
                continue
            with self.subTest(number=case["number"]):
                self.assertEqual(case["carriers"], carriers.get(record_tracking.placeholder(case["number"])))

    def test_keeps_length_prefix_and_check_digit(self):
        cases = {
            "1Z5R89390357567127": "1Z999AA10123456784",
            "9405 5036 9930 0123 4567 89": "9400000000000000000009",
            "420100019361289697090109355766": "420000000000000000000000000006",
            "96119120380900129893": "96100000000000000004",
            "GFUS01234567890123": "GFUS00000000000000",
            "1LSCXQ12345ABCD": "1LS000000000000",
            "C11031500001879": "C00000000000000",
        }
        for real, expected in cases.items():
            with self.subTest(real=real):
                self.assertEqual(expected, record_tracking.placeholder(real))

    def test_never_returns_the_real_number(self):
        for real in ["9205590164917312751089", "449044304137821", "1Z5R89390357567127", "1LSCXQ12345ABCD"]:
            with self.subTest(real=real):
                self.assertNotEqual(real, record_tracking.placeholder(real))


def realistic(text, placeholder, real):
    return text.replace(placeholder, real).replace(record_tracking.FIXTURE_TOKEN, REAL_TOKEN)


class JsonRecordings(unittest.TestCase):
    def assert_scrubbed(self, recorded, real, fixture_text, fixture_number):
        self.assertNotIn(real, recorded)
        self.assertEqual(fixture_text.rstrip("\n"), recorded.replace(record_tracking.placeholder(real), fixture_number).rstrip("\n"))

    def test_ups_replaces_the_tracking_number(self):
        real = "1Z5R89390357567127"
        text = fixture("ups/delivered.json")
        number = json.loads(text)["trackDetails"][0]["trackingNumber"]
        recorded = record_tracking.ups(json.loads(realistic(text, number, real)), real)
        self.assertEqual("1Z999AA10123456784", json.loads(recorded)["trackDetails"][0]["trackingNumber"])
        self.assert_scrubbed(recorded, real, text, number)

    def test_fedex_replaces_the_tracking_number(self):
        for path, real in [
            ("fedex/delivered.json", "394827561034"),
            ("fedex/ground-economy-out-for-delivery.json", "9205590164917312751089"),
            ("fedex/out-for-delivery-window.json", "9205590164917312751089"),
        ]:
            with self.subTest(path=path):
                text = fixture(path)
                number = json.loads(text)["output"]["packages"][0]["trackingNbr"]
                recorded = record_tracking.fedex({"output": {"packages": [json.loads(realistic(text, number, real))["output"]["packages"][0]]}}, real)
                self.assertEqual(record_tracking.placeholder(real), json.loads(recorded)["output"]["packages"][0]["trackingNbr"])
                self.assert_scrubbed(recorded, real, text, number)

    def test_fedex_replaces_a_tracking_number_fedex_rewrote(self):
        real = "394827561034"
        body = json.loads(fixture("fedex/in-transit.json"))
        body["output"]["packages"][0]["trackingNbr"] = "777777777777"
        recorded = json.loads(record_tracking.fedex(body, real))
        self.assertEqual(record_tracking.placeholder(real), recorded["output"]["packages"][0]["trackingNbr"])

    def test_ontrac_replaces_the_tracking_number(self):
        real = "1LSCXQ12345ABCD"
        for path in ["ontrac/delivered.json", "ontrac/weather-delay.json"]:
            with self.subTest(path=path):
                text = fixture(path)
                number = json.loads(text)["Packages"][0]["Tracking"]
                recorded = record_tracking.ontrac(json.loads(realistic(text, number, real)), real)
                self.assertEqual("1LS000000000000", json.loads(recorded)["Packages"][0]["Tracking"])
                self.assert_scrubbed(recorded, real, text, number)

    def test_ontrac_keeps_only_the_consignee_city_and_state(self):
        body = {"Packages": [{
            "Tracking": "1LSCXQ12345ABCD",
            "Consignee": {"Name": "Recipient Name", "Address1": "1 Main St", "City": "NEW YORK", "State": "NY", "PostalCode": "10004"},
            "SignatureImageString": "signature",
            "VpodImageUrl": "https://example.com/photo.jpg",
            "Reference1": "order",
            "Events": [{"EventCode": "DLVD", "City": "NEW YORK", "State": "NY", "PostalCode": "10004", "Country": "US"}],
        }]}
        recorded = record_tracking.ontrac(body, "1LSCXQ12345ABCD")
        for private in ["Recipient Name", "1 Main St", "10004", "signature", "photo.jpg", "order"]:
            self.assertNotIn(private, recorded)
        self.assertEqual({"City": "NEW YORK", "State": "NY"}, json.loads(recorded)["Packages"][0]["Consignee"])

    def test_ups_and_fedex_keep_only_the_destination_city_state_and_country(self):
        ups = {"trackDetails": [{
            "trackingNumber": "1Z5R89390357567127",
            "shipToAddress": {"streetAddress1": "1 Main St", "city": "NEW YORK", "state": "NY", "country": "US", "zipCode": "10004", "isAddressCorrected": False},
            "consigneeAddress": {"streetAddress1": "1 Main St"},
            "shipmentProgressActivities": [],
        }]}
        fedex = {"output": {"packages": [{
            "trackingNbr": "394827561034",
            "recipientName": "Recipient Name",
            "recipientAddress": {"streetLines": ["1 Main St"], "city": "New York", "stateOrProvinceCode": "NY", "postalCode": "10004", "countryCode": "US", "countryName": "United States"},
            "scanEventList": [],
        }]}}
        recorded_ups = record_tracking.ups(ups, "1Z5R89390357567127")
        recorded_fedex = record_tracking.fedex(fedex, "394827561034")
        for private in ["1 Main St", "10004", "Recipient Name"]:
            self.assertNotIn(private, recorded_ups)
            self.assertNotIn(private, recorded_fedex)
        self.assertEqual({"city": "NEW YORK", "state": "NY", "country": "US"}, json.loads(recorded_ups)["trackDetails"][0]["shipToAddress"])
        self.assertEqual({"city": "New York", "stateOrProvinceCode": "NY", "countryCode": "US"}, json.loads(recorded_fedex)["output"]["packages"][0]["recipientAddress"])

    def test_ups_keeps_the_scheduled_delivery_window_and_nothing_else_about_it(self):
        body = {"trackDetails": [{
            "trackingNumber": "1Z5R89390357567127",
            "scheduledDeliveryDate": "10/08/2026",
            "sdd": "20261008",
            "sdst": "12:00:00",
            "sdt": "16:00:00",
            "sddMsg": "Friday between 12:00 P.M. and 4:00 P.M.",
            "scheduledDeliveryDateDetail": {"dayNum": "8"},
            "packageStatusTime": "12:00 - 16:00",
            "shipmentGMTInfo": {"shipToGMTOffset": "-05:00"},
            "shipmentProgressActivities": [],
        }]}
        package = json.loads(record_tracking.ups(body, "1Z5R89390357567127"))["trackDetails"][0]
        self.assertEqual(("20261008", "12:00:00", "16:00:00"), (package["sdd"], package["sdst"], package["sdt"]))
        for dropped in ["sddMsg", "scheduledDeliveryDateDetail", "packageStatusTime", "shipmentGMTInfo"]:
            self.assertNotIn(dropped, package)

    def test_ups_recording_of_an_out_for_delivery_package_keeps_its_window(self):
        package = json.loads(fixture("ups/out-for-delivery-window.json"))["trackDetails"][0]
        self.assertEqual(("20261008", "12:00:00", "16:00:00"), (package["sdd"], package["sdst"], package["sdt"]))

    def test_fedex_keeps_only_the_start_and_end_of_the_delivery_window(self):
        body = {"output": {"packages": [{
            "trackingNbr": "394827561034",
            "estDelTimeWindow": {
                "estDelTmWindowStart": "2026-12-02T09:30:00-05:00",
                "estDelTmWindowEnd": "2026-12-02T13:30:00-05:00",
                "displayEstDelTmWindowTmStart": "9:30 am",
                "displayEstDelTmWindowTmEnd": "1:30 pm",
                "preDeliveryConfirmationAvailable": False,
            },
            "scanEventList": [],
        }]}}
        recorded = json.loads(record_tracking.fedex(body, "394827561034"))["output"]["packages"][0]
        self.assertEqual({"estDelTmWindowStart": "2026-12-02T09:30:00-05:00", "estDelTmWindowEnd": "2026-12-02T13:30:00-05:00"}, recorded["estDelTimeWindow"])

    def test_ontrac_not_found_keeps_only_the_status(self):
        recorded = record_tracking.ontrac({"Type": "https://tools.ietf.org/html/rfc9110#section-15.5.5", "Title": "Not Found", "Status": 404, "traceId": "00-abc"}, "1LSCXQ12345ABCD")
        self.assertEqual(fixture("ontrac/not-found.json"), recorded)


class UspsRecordings(unittest.TestCase):
    def test_replaces_every_tracking_number_and_the_hidden_token(self):
        real = "9205590164917312751089"
        for path in sorted((FIXTURES / "usps").glob("*.html")):
            with self.subTest(path=path.name):
                text = path.read_text()
                number = re.search(r'id="(\d+)-token"', text).group(1)
                recorded = record_tracking.usps_scrub(realistic(text, number, real).removesuffix("\n"), real)
                self.assertNotIn(real, recorded)
                self.assertNotIn(REAL_TOKEN, recorded)
                self.assertIn(f'id="{record_tracking.placeholder(real)}-token" value="fixture-token"', recorded)
                self.assertEqual(text, recorded.replace(record_tracking.placeholder(real), number))

    def test_replaces_a_spaced_tracking_number(self):
        recorded = record_tracking.usps_scrub("<span>9205 5901 6491 7312 7510 89</span>", "9205590164917312751089")
        self.assertEqual("<span>9200000000000000000001</span>\n", recorded)

    def test_replaces_the_token_whatever_the_attribute_order(self):
        recorded = record_tracking.scrub_tokens(f'<input value="{REAL_TOKEN}" type="hidden" id="9200-token"><input id="other" value="keep">')
        self.assertEqual('<input value="fixture-token" type="hidden" id="9200-token"><input id="other" value="keep">', recorded)

    def test_still_hides_zip_codes(self):
        self.assertEqual("NEW YORK, NY 00000\n", record_tracking.usps_scrub("NEW YORK, NY 10001-1234", "9205590164917312751089"))


class UspsPageWithoutTrackingResult(unittest.TestCase):
    def test_is_reported_as_unavailable_so_the_poll_retries(self):
        page = fixture("usps-unreadable/tracking-form.html")
        with self.assertRaises(record_tracking.TrackingUnavailable) as raised:
            record_tracking.usps(page, "9400130109355802657970")
        self.assertIn("no tracking result", str(raised.exception))
        self.assertIn("USPS Tracking", str(raised.exception))
        self.assertEqual(1, len(str(raised.exception).splitlines()))

    def test_blocked_or_empty_pages_are_unavailable_too(self):
        for page in ["", "<html><head><title>Access Denied</title></head><body>Reference #18.abc</body></html>"]:
            with self.subTest(page=page[:30]):
                with self.assertRaises(record_tracking.TrackingUnavailable):
                    record_tracking.usps(page, "9400130109355802657970")

    def test_a_page_with_a_tracking_result_still_scrubs(self):
        self.assertIn("track-bar-container", record_tracking.usps(fixture("usps/in-transit.html"), "9205590164917312751089"))


if __name__ == "__main__":
    unittest.main()
