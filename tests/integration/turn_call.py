"""Local coturn + authenticated HTTPS issuance + actual MLS + decoded WebRTC media.

Requires the explicitly built securemesh-turn-lab:local image. No external service,
physical capture, network handover, or Flutter media qualification is implied.
"""
import asyncio
from contextlib import ExitStack
import base64
import hmac
import json
import os
from pathlib import Path
import re
import secrets
import subprocess
import tempfile
import time
from unittest.mock import patch

from aiortc import RTCConfiguration, RTCIceServer, RTCPeerConnection
from aiortc.rtcconfiguration import RTCIceTransportPolicy
from aioice import stun
from aioice.turn import TurnClientUdpProtocol
import delivery as d
from directory import establish
from local_services import database
import direct_call
from call_relay import issue_relay
from process_spike import PersistentDevice

IMAGE = os.getenv('SECUREMESH_TURN_LAB_IMAGE', 'securemesh-turn-lab:local')
PORT = 34783


def docker(*args):
    return subprocess.check_output(['docker', *args], text=True, stderr=subprocess.STDOUT).strip()


def config(server):
    return RTCConfiguration(iceServers=[RTCIceServer(**server)],
                            iceTransportPolicy=RTCIceTransportPolicy.RELAY)


async def credential_control(server, accepted):
    pc = RTCPeerConnection(config(server))
    try:
        pc.addTransceiver('audio')
        await asyncio.wait_for(pc.setLocalDescription(await pc.createOffer()), 15)
        candidates = [line for line in pc.localDescription.sdp.splitlines() if line.startswith('a=candidate:')]
        if accepted:
            assert candidates and all(re.search(r' typ relay(?: |$)', line) for line in candidates), 'Valid TURN capability must still allocate relay candidates'
        else:
            assert not candidates, 'Invalid TURN credential must yield no host fallback or relay candidate'
            assert pc.connectionState != 'connected'
    finally:
        await pc.close()


async def observe_refresh_after_expiry(secret):
    # Separate short-lived operator-issued lab capability. Production API TTL
    # remains unchanged. This measures a limitation, not a hard expiry guarantee.
    expiry = int(time.time()) + 5
    username = f'{expiry}:{secrets.token_hex(16)}'
    password = base64.b64encode(hmac.digest(secret.encode(), username.encode(), 'sha1')).decode()
    endpoint = ('127.0.0.1', PORT)
    transport, protocol = await asyncio.get_running_loop().create_datagram_endpoint(
        lambda: TurnClientUdpProtocol(endpoint, username, password, lifetime=600, channel_refresh_time=500),
        local_addr=('127.0.0.1', 0), remote_addr=endpoint)
    try:
        await asyncio.wait_for(protocol.connect(), 10)
        await asyncio.sleep(max(0, expiry + 1 - time.time()))
        request = stun.Message(message_method=stun.Method.REFRESH, message_class=stun.Class.REQUEST)
        request.attributes['LIFETIME'] = 600
        try:
            response, _ = await asyncio.wait_for(protocol.request_with_retry(request), 10)
            lifetime = response.attributes.get('LIFETIME', 0)
        except stun.TransactionError:
            lifetime = 0
        await credential_control({'urls': [f'turn:127.0.0.1:{PORT}?transport=udp'],
                                  'username': username, 'credential': password}, False)
        return {'existingAllocationRefreshedAfterCredentialExpiry': lifetime > 0,
                'refreshLifetimeSeconds': lifetime, 'expiredNewAllocationDenied': True,
                'hardServerSessionDeadlineQualified': False}
    finally:
        await protocol.delete()
        transport.close()


def assert_loopback_sockets(name):
    info = json.loads(docker('inspect', name))[0]
    assert info['State']['Running'], 'TURN exited before the local trial'
    pid = info['State']['Pid']
    sockets = set()
    for fd in Path(f'/proc/{pid}/fd').iterdir():
        try:
            link = os.readlink(fd)
        except FileNotFoundError:
            continue
        if link.startswith('socket:['):
            sockets.add(link[8:-1])
    listeners = []
    for protocol in ['udp', 'udp6', 'tcp', 'tcp6']:
        for line in Path(f'/proc/{pid}/net/{protocol}').read_text().splitlines()[1:]:
            fields = line.split()
            if fields[9] not in sockets:
                continue
            host, port = fields[1].split(':')
            if int(port, 16) == 0:
                continue
            assert host in ['0100007F', '00000000000000000000000001000000'], 'TURN lab bound a nonloopback socket'
            listeners.append((protocol, int(port, 16)))
    assert ('udp', PORT) in listeners, 'Expected authenticated loopback TURN listener absent'


class ApiPeer:
    def __init__(self, account):
        self.device = PersistentDevice.wrap(account['device'])
        self.token = account['session']['accessToken']
        self.identity = self.device.identity
        self.cursor = 0

    def command(self, **request):
        return self.device.call(**request)


def api_exchange(sender, recipient, group, call, signal):
    import uuid
    envelope = sender.command(op='call_queue', id=str(uuid.uuid4()), group=group,
                              call=call, peer=recipient.identity, signal=signal, confirmed=True)
    saved = d.request('/v1/messages', d.envelope(envelope, group), token=sender.token)
    sender.command(op='saved', group=group, id=envelope['id'], seq=saved['serverSequence'])
    d.sync(recipient.device, recipient.token, group)
    events = recipient.command(op='call_events', group=group, after=recipient.cursor)['events']
    assert len(events) == 1, 'Expected one authenticated MLS call event after HTTPS sync'
    recipient.cursor = events[0]['seq']
    return events[0]['event']['signal']


def run():
    d.BASE = 'https://127.0.0.1:35259'
    image_id = docker('image', 'inspect', IMAGE, '--format', '{{.Id}}')
    name = 'securemesh-turn-lab-' + secrets.token_hex(4)
    with tempfile.TemporaryDirectory(dir=d.ROOT / '.local') as tmp, database() as db:
        folder = Path(tmp)
        # The image must never fall back to distro defaults when the private
        # runtime config is absent or unreadable. Run negative controls without networking.
        for unreadable in [False, True]:
            args = ['docker', 'run', '--rm', '--network', 'none', '--read-only',
                    '--cap-drop', 'ALL', '--user', f'{os.getuid()}:{os.getgid()}']
            if unreadable:
                denied = folder / 'unreadable'
                denied.write_text('# unreadable negative control\n'); denied.chmod(0)
                args += ['-v', f'{denied}:/run/securemesh-turn.conf:ro']
            rejected = subprocess.run([*args, IMAGE], capture_output=True, text=True, timeout=15)
            assert rejected.returncode == 1, 'Missing/unreadable lab config must fail before turnserver starts'
        secret = secrets.token_hex(32)
        secret_file = folder / 'secret'
        secret_file.write_text(secret); secret_file.chmod(0o600)
        configuration = folder / 'turn.conf'
        configuration.write_text('\n'.join([
            'listening-ip=127.0.0.1', 'relay-ip=127.0.0.1', f'listening-port={PORT}',
            'min-port=55300', 'max-port=55320', 'realm=securemesh.local', 'fingerprint',
            'use-auth-secret', f'static-auth-secret={secret}', 'allow-loopback-peers',
            'allowed-peer-ip=127.0.0.1', 'userdb=/tmp/turn.sqlite',
            'denied-peer-ip=0.0.0.0-126.255.255.255',
            'denied-peer-ip=128.0.0.0-255.255.255.255', 'denied-peer-ip=::-ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff',
            'no-multicast-peers', 'no-cli', 'no-tls', 'no-dtls', 'no-tcp', 'no-tcp-relay',
            'relay-threads=1', 'user-quota=4', 'total-quota=8', 'max-allocate-lifetime=1800',
            'pidfile=/tmp/turn.pid', 'log-file=stdout', 'simple-log', 'no-software-attribute',
        ]) + '\n')
        configuration.chmod(0o600)
        os.environ['CallRelay__SecretFile'] = str(secret_file)
        os.environ['CallRelay__Urls__0'] = f'turn:127.0.0.1:{PORT}?transport=udp'
        started = False
        try:
            docker('run', '-d', '--name', name, '--network', 'host', '--read-only',
                   '--cap-drop', 'ALL', '--user', f'{os.getuid()}:{os.getgid()}', '--memory', '128m', '--cpus', '1',
                   '--tmpfs', '/tmp:rw,noexec,nosuid,size=16m',
                   '-v', f'{configuration}:/run/securemesh-turn.conf:ro', IMAGE)
            started = True
            with d.Server(db, legacy_bootstrap=False):
                assert_loopback_sockets(name)
                alice, bob = [d.account(folder) for _ in range(2)]
                alice['device'].pin(bob['device']); bob['device'].pin(alice['device'])
                group = establish(alice, bob)
                leases = [issue_relay(group, who['session']['accessToken']) for who in [alice, bob]]
                servers = [lease['iceServers'][0] for lease in leases]
                with patch('aioice.ice.get_host_addresses', return_value=['127.0.0.1']):
                    # No filtering of valid candidates: the real ICE transport must
                    # gather and select relay-only pairs in both directions.
                    with ExitStack() as cleanup:
                        peers = []
                        for account in [alice, bob]:
                            peer = ApiPeer(account)
                            cleanup.callback(peer.device.close)
                            peers.append(peer)
                        # Call signaling intentionally lives in connection-local TEMP
                        # tables, so real clients keep their native stores open.
                        with patch('direct_call.exchange', side_effect=api_exchange):
                            asyncio.run(direct_call.run([config(server) for server in servers], 'relay', peers, group))
                    invalid = {**servers[0], 'credential': base64.b64encode(bytes(20)).decode()}
                    asyncio.run(credential_control(invalid, False))
                    username = f'{int(time.time()) - 60}:{secrets.token_hex(16)}'
                    expired = {**servers[0], 'username': username,
                               'credential': base64.b64encode(hmac.digest(secret.encode(), username.encode(), 'sha1')).decode()}
                    asyncio.run(credential_control(expired, False))
                    asyncio.run(credential_control(servers[0], True))
                    refresh_observation = asyncio.run(observe_refresh_after_expiry(secret))
                    assert_loopback_sockets(name)
            version = docker('exec', name, 'dpkg-query', '-W', '-f=${Version}', 'coturn')
            print(json.dumps({'coturnImage': image_id, 'coturnPackageVersion': version,
                              'authenticatedApiCredentials': True, 'selectedPairs': 'relay-only',
                              'sameAccountMlsSignalingViaHttps': True, 'refreshObservation': refresh_observation, 'missingUnreadableConfigFailsClosed': True,
                              'incorrectAndExpiredCredentialsDenied': True, 'positiveAllocationAfterNegatives': True,
                              'scope': 'loopback synthetic aiortc media with OpenMLS signaling',
                              'flutterPhysicalMediaQualified': False, 'productionApproved': False}))
        finally:
            os.environ.pop('CallRelay__SecretFile', None)
            os.environ.pop('CallRelay__Urls__0', None)
            if started:
                docker('stop', '--time', '3', name)
                raw = docker('logs', name)
                safe = raw.replace(secret, '[REDACTED_SECRET]')
                safe = re.sub(r'\b[0-9]{10}:[0-9a-f]{32}\b', '[EPHEMERAL_USER]', safe)
                output = d.ROOT / 'reports/mass-launch/20261211/turn-coturn.log'
                output.write_text(safe + '\n')
                docker('rm', name)


if __name__ == '__main__':
    run()
