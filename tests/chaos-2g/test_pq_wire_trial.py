import json
import unittest

from pq_wire_trial import observed_delivery


class WireTrialEvidence(unittest.TestCase):
    def setUp(self):
        self.sample = dict(
            received_a_ms=[10, 20], received_b_ms=[30, 40],
            frames_each_way=1, max_batch=2, mls_bytes=500, group_suite_a=82, group_suite_b=82,
        )

    def read(self, **fields):
        line = "LINK_RESULT " + json.dumps(self.sample | fields)
        return observed_delivery(line, count=2, batch=2, suite=82)

    def test_summarizes_both_directions_and_preserves_driver_metadata(self):
        sample = self.read(driver_commit="unexpected", p95_ms=1)
        self.assertEqual((sample["p50_ms"], sample["p95_ms"], sample["p99_ms"]), (20, 40, 40))
        self.assertNotIn("driver_commit", sample)

    def test_requires_both_observed_group_suites(self):
        for field in ("group_suite_a", "group_suite_b"):
            for value in (32, "82", None):
                with self.subTest(field=field, value=value), self.assertRaises(ValueError):
                    self.read(**{field: value})
            missing = self.sample.copy()
            del missing[field]
            with self.assertRaises(KeyError):
                observed_delivery("LINK_RESULT " + json.dumps(missing), 2, 2, 82)

    def test_requires_exactly_one_complete_trial(self):
        line = "LINK_RESULT " + json.dumps(self.sample)
        for text in ["", line + "\n" + line]:
            with self.assertRaises(ValueError):
                observed_delivery(text, 2, 2, 82)
        for fields in [dict(received_a_ms=[10], received_b_ms=[20, 30, 40]),
                       dict(received_a_ms=[False, 20]), dict(received_b_ms=[-1, 0]),
                       dict(max_batch=1), dict(frames_each_way=0), dict(mls_bytes=0)]:
            with self.subTest(fields=fields), self.assertRaises(ValueError):
                self.read(**fields)


if __name__ == "__main__":
    unittest.main()
