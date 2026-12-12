"""Loopback WSS relay for one disposable sender. Withhold its real correlated ACK."""
import asyncio
import json
import ssl
import sys
import uuid
from pathlib import Path

from google.protobuf.internal.decoder import _DecodeVarint
from websockets.asyncio.client import connect
from websockets.asyncio.server import serve
from websockets.exceptions import ConnectionClosed

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'tests/integration'))
import delivery as d


def frame(raw):
    length, offset = _DecodeVarint(raw, 0)
    if len(raw) != offset + length:
        raise ValueError('Invalid trial stream frame')
    return d.wire.Frame.FromString(raw[offset:])


async def main(fixture_path, index):
    fixture = json.loads(fixture_path.read_text())
    sender = fixture['devices'][index]
    outage = fixture['outage']
    target = uuid.UUID(outage['ack_target'] if index == 0 else outage['rekey_id']).bytes
    group = uuid.UUID(fixture['group'] if index == 0 else outage['rekey_group']).bytes
    kind = 1 if index == 0 else 3
    marker = fixture_path.parent / f'ack-withheld-{index}'
    directory = fixture_path.parent
    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    tls.load_cert_chain(fixture['cert'], ROOT / '.local/tls.key')
    token = 'Bearer ' + sender['session']['accessToken']
    async def relay(client):
        if client.request.path != '/v1/stream' or client.request.headers.get('Authorization') != token:
            await client.close(1008)
            return
        try:
            async with connect(sender['endpoint'].replace('https:', 'wss:') + '/v1/stream',
                               ssl=d.TLS, proxy=None, additional_headers={'Authorization': token},
                               compression=None, ping_interval=None, close_timeout=1) as api:
                waiting = None
                async def requests():
                    nonlocal waiting
                    async for raw in client:
                        packet = frame(raw)
                        if (not marker.exists() and packet.kind == d.wire.SEND_ENCRYPTED
                                and packet.encrypted.envelope_kind == kind and packet.encrypted.client_message_id == target and packet.encrypted.conversation_id == group):
                            waiting = packet.request_id
                        await api.send(raw)

                async def responses():
                    async for raw in api:
                        if waiting is not None:
                            packet = frame(raw)
                            if packet.request_id == waiting and packet.kind == d.wire.DURABLE_ACK:
                                ack = packet.durable_ack
                                if (ack.client_message_id != target or ack.conversation_id != group
                                        or ack.already_committed or ack.server_sequence <= 0):
                                    raise ValueError('Unexpected trial commit acknowledgement')
                                # Keep this connection silent through the API crash. A concurrent sync
                                # reply must not resolve the ambiguous write before the blackout.
                                marker.write_text(str(ack.server_sequence))
                            continue
                        await client.send(raw)

                tasks = [asyncio.create_task(run()) for run in (requests, responses)]
                try:
                    done, _ = await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
                    for task in done:
                        task.result()
                finally:
                    for task in tasks:
                        task.cancel()
                    await asyncio.gather(*tasks, return_exceptions=True)
        except (ConnectionClosed, OSError, TimeoutError):
            return
    async with serve(relay, '127.0.0.1', 0, ssl=tls, compression=None, ping_interval=None,
                     close_timeout=1, max_size=131077) as server:
        (directory / f'relay-port-{index}').write_text(str(server.sockets[0].getsockname()[1]))
        await server.serve_forever()


if __name__ == '__main__':
    asyncio.run(main(Path(sys.argv[1]), int(sys.argv[2])))
