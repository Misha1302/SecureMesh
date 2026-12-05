import hashlib
import io
import struct
import unittest
from unittest.mock import patch

from nearby_capture import att_packets, completed_probes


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

    def test_h4_capture_formats_require_an_att_header(self):
        value = bytes([0x0b, 45])
        h4 = b"\x02" + struct.pack("<HHHH", 0x2005, 6, 2, 4) + value
        continuation = h4[:2] + b"\x10" + h4[3:]
        pcap = struct.pack("<IHHIIII", 0xa1b2c3d4, 2, 4, 0, 0, 65535, 201)
        snoop = b"btsnoop\x00" + struct.pack(">II", 1, 1002)
        for packet in (h4, continuation):
            payload = struct.pack(">I", 1) + packet
            pcap += struct.pack("<IIII", 1, 0, len(payload), len(payload)) + payload
            snoop += struct.pack(">IIIIQ", len(packet), len(packet), 1, 0, 0) + packet
        for stream in (pcap, snoop):
            self.assertEqual(list(att_packets(io.BytesIO(stream))), [(5, 1, value)])
            with self.assertRaises(ValueError):
                list(att_packets(io.BytesIO(stream[:-1])))

    def test_requires_matching_digest_and_one_attribute(self):
        for index in (1, 3, 5, 7):
            handle, direction, att = self.packets[index]
            for field in (1, -1):
                damaged = bytearray(att)
                damaged[field] ^= 0x80
                rewritten = self.packets.copy()
                rewritten[index] = (handle, direction, damaged)
                self.assertEqual(self.count(rewritten), 0)
