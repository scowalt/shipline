import json
import re
import unittest
from pathlib import Path

import record_tracking

FIXTURES = Path(__file__).resolve().parent.parent / "fixtures" / "tracking"
DETECTION = json.loads((FIXTURES.parent / "carrier-detection.json").read_text())
SCRUBBED_CARRIERS = {"ups", "usps", "fedex"}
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
        }
        for real, expected in cases.items():
            with self.subTest(real=real):
                self.assertEqual(expected, record_tracking.placeholder(real))

    def test_never_returns_the_real_number(self):
        for real in ["9205590164917312751089", "449044304137821", "1Z5R89390357567127"]:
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
        for path, real in [("fedex/delivered.json", "394827561034"), ("fedex/ground-economy-out-for-delivery.json", "9205590164917312751089")]:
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


if __name__ == "__main__":
    unittest.main()
