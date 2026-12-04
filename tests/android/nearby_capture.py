"""Count completed long diagnostic writes in an isolated emulator's H4 btsnoop or netsim PCAP.

Only aggregate counts are printed. Run on a recording from the disposable radio pair.
"""
import argparse
import hashlib
import struct
from pathlib import Path


def snoop_packets(stream):
    if stream.read(16) != b"btsnoop\x00" + struct.pack(">II", 1, 1002):
        raise ValueError("Expected an H4 btsnoop capture")
    while header := stream.read(24):
        _, length, flags, _, _ = struct.unpack(">IIIIQ", header)
        if length > 65540:
            raise ValueError("Invalid H4 record length")
        packet = stream.read(length)
        if len(packet) != length:
            raise ValueError("Truncated capture")
        yield flags & 1, packet


def netsim_packets(stream):
    header = stream.read(24)
    if len(header) != 24 or struct.unpack("<IHH", header[:8]) != (0xa1b2c3d4, 2, 4):
        raise ValueError("Expected a little-endian libpcap 2.4 capture")
    if struct.unpack_from("<I", header, 20)[0] != 201:  # LINKTYPE_BLUETOOTH_HCI_H4_WITH_PHDR
        raise ValueError("Expected H4 with direction pseudo-header")
    while record := stream.read(16):
        _, _, captured, original = struct.unpack("<IIII", record)
        if captured != original or not 5 <= captured <= 65544:
            raise ValueError("Truncated or oversized H4 record")
        direction = struct.unpack(">I", stream.read(4))[0]
        packet = stream.read(captured - 4)
        if len(packet) != captured - 4 or direction not in (0, 1):
            raise ValueError("Invalid H4 record")
        yield direction, packet


def att_packets(stream):
    magic = stream.read(4)
    stream.seek(0)
    records = netsim_packets(stream) if magic == bytes.fromhex("d4c3b2a1") else snoop_packets(stream)
    for direction, packet in records:
        if len(packet) < 10 or packet[0] != 2:
            continue
        handle, acl_size, l2_size, cid = struct.unpack_from("<HHHH", packet, 1)
        if (handle >> 12) & 3 == 1:  # ACL continuation has no L2CAP header
            continue
        if cid == 4 and len(packet) == 5 + acl_size == 9 + l2_size:
            yield handle & 0x0fff, direction, packet[9:]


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
