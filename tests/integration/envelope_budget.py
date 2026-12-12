"""AT-039: bytes for one warm TLS/WebSocket send, excluding HELLO, ACK and sync."""
import asyncio
from contextlib import closing
import json
from pathlib import Path
import tempfile
from urllib.parse import urlsplit
import uuid

import delivery as d


class MeasuredStream(d.Stream):
    """Count exactly the length-prefixed protobuf passed to the actual WebSocket."""
    async def _exchange(self, raw):
        self.app_bytes = len(raw)
        return await super()._exchange(raw)

    async def _connect(self, url, tls, token):
        self.uploaded = 0
        target = urlsplit(url)

        async def forward(reader, writer):
            upstream_reader, upstream_writer = await asyncio.open_connection(target.hostname, target.port)

            async def pipe(source, dest, upload=False):
                try:
                    while data := await source.read(16384):
                        if upload:
                            self.uploaded += len(data)
                        dest.write(data)
                        await dest.drain()
                finally:
                    dest.close()

            await asyncio.gather(pipe(reader, upstream_writer, True), pipe(upstream_reader, writer))

        self.proxy = await asyncio.start_server(forward, "127.0.0.1", 0)
        port = self.proxy.sockets[0].getsockname()[1]
        await super()._connect(f"wss://127.0.0.1:{port}{target.path}", tls, token)

    async def _close(self):
        try:
            await super()._close()
        finally:
            if hasattr(self, "proxy"):
                self.proxy.close()
                await self.proxy.wait_closed()


def main():
    with d.Server(), tempfile.TemporaryDirectory(dir=d.ROOT / ".local") as tmp:
        alice, bob = (d.account(Path(tmp)) for _ in range(2))
        sender, receiver = alice["device"], bob["device"]
        sender.pin(receiver)
        receiver.pin(sender)
        group = str(uuid.uuid4())
        sender.call("create", group=group)
        welcome = sender.call("add", group=group, keypackage=receiver.call("keypackage")["keypackage"])
        receiver.call("join", group=group, welcome=welcome["welcome"])
        d.request("/v1/conversations", dict(id=group, deviceIds=[sender.identity, receiver.identity],
                  initialEpoch=welcome["epoch"]), token=alice["session"]["accessToken"], expected=201)
        measurements = []
        texts = ["x" * 100, "я" * 50, "🌍" * 25]
        with closing(MeasuredStream(alice["session"]["accessToken"], sender)) as stream:
            for text in texts:
                assert len(text.encode("utf-8")) == 100
                message = sender.call("queue", group=group, id=str(uuid.uuid4()), text=text)
                before = stream.uploaded
                ack = stream.send(message, group)
                sent = stream.uploaded - before
                assert ack.kind == d.wire.DURABLE_ACK and ack.durable_ack.server_sequence > 0
                assert ack.durable_ack.client_message_id == uuid.UUID(message["id"]).bytes
                measurements.append({"utf8": 100, "app": stream.app_bytes, "tls_upload": sent})
        d.sync(receiver, bob["session"]["accessToken"], group)
        assert [e["text"] for e in receiver.call("history", group=group)["events"]] == texts
        print(json.dumps(measurements))
        assert all(100 < m["app"] <= 1024 and m["tls_upload"] > 0 for m in measurements), measurements


if __name__ == "__main__":
    main()
