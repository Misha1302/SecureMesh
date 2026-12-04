"""Count completed long diagnostic writes in an isolated emulator's H4 btsnoop capture.

Only aggregate counts are printed. Run on a recording from the disposable radio pair.
"""
import argparse
import hashlib
import struct
from pathlib import Path


def att_packets(stream):
    if stream.read(16) != b"btsnoop\x00" + struct.pack(">II", 1, 1002):
        raise ValueError("Expected an H4 btsnoop capture")
    while header := stream.read(24):
        _, length, flags, _, _ = struct.unpack(">IIIIQ", header)
        if length > 65540:
            raise ValueError("Invalid H4 record length")
        packet = stream.read(length)
        if len(packet) != length:
            raise ValueError("Truncated capture")
        if len(packet) < 10 or packet[0] != 2:
            continue
        handle, acl_size, l2_size, cid = struct.unpack_from("<HHHH", packet, 1)
        if (handle >> 12) & 3 == 1:  # ACL continuation has no L2CAP header
            continue
        if cid == 4 and len(packet) == 5 + acl_size == 9 + l2_size:
            yield handle & 0x0fff, flags & 1, packet[9:]


def completed_probes(stream):
    transfers = {}
    seen = set()
    for handle, direction, att in att_packets(stream):
        if att[0] == 0x0b and len(att) == 17:  # Read Response: 16-byte challenge
            transfers[handle, 1 - direction] = (att[1:], bytearray(), None, False)
        elif att[0] == 0x12 and (handle, direction) in transfers:  # Write Request
            key = handle, direction
            nonce, data, attribute, awaiting_ack = transfers[key]
            count = min(19, 64 - len(data))
            if (awaiting_ack or not count or len(att) != count + 4 or att[3] != len(data)
                    or attribute not in (None, att[1:3])):
                del transfers[key]
                continue
            data.extend(att[4:])
            transfers[key] = nonce, data, att[1:3], True
        elif att == b"\x13" and (handle, 1 - direction) in transfers:  # Write Response
            key = handle, 1 - direction
            nonce, data, attribute, awaiting_ack = transfers[key]
            if not awaiting_ack:
                del transfers[key]
                continue
            transfers[key] = nonce, data, attribute, False
            if len(data) == 64:
                if data == hashlib.sha512(nonce).digest():
                    seen.add(nonce)
                del transfers[key]
        elif att[0] == 0x01:  # Error Response
            transfers.pop((handle, 1 - direction), None)
    return len(seen)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("capture", type=Path)
    args = parser.parse_args()
    with args.capture.open("rb") as recording:
        count = completed_probes(recording)
    print(f"Distinct challenges with a complete SHA-512 response across four ATT writes: {count}")
    raise SystemExit(0 if count else 1)
