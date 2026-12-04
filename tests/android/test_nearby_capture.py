import hashlib
import unittest
from unittest.mock import patch

from nearby_capture import completed_probes


class NearbyCaptureTests(unittest.TestCase):
    def setUp(self):
        challenge = bytes(range(16))
        reply = hashlib.sha512(challenge).digest()
        self.packets = [(5, 0, bytes([0x0b]) + challenge)]
        for offset in range(0, len(reply), 19):
            value = bytes([0x12, 8, 0, offset]) + reply[offset:offset + 19]
            self.packets.extend([(5, 1, value), (5, 0, bytes([0x13]))])

    def count(self, packets):
        with patch("nearby_capture.att_packets", return_value=packets):
            return completed_probes(None)

    def test_counts_only_distinct_accepted_challenges(self):
        self.assertEqual(self.count(self.packets * 2), 1)
        for i in range(len(self.packets)):
            self.assertEqual(self.count(self.packets[:i] + self.packets[i+1:]), 0)

    def test_requires_matching_digest_and_one_attribute(self):
        for index in (1, 3, 5, 7):
            handle, direction, att = self.packets[index]
            for field in (1, -1):
                damaged = bytearray(att)
                damaged[field] ^= 0x80
                rewritten = self.packets.copy()
                rewritten[index] = (handle, direction, damaged)
                self.assertEqual(self.count(rewritten), 0)
