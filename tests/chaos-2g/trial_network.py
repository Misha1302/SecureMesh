"""Configure the two loopback proxies and API from their Compose bridge."""
import ipaddress
import json
import os


def bind_trial_api(docker):
    # Compose resolves both .env and exported subnet overrides. Pass the same
    # address to Kestrel and the proxies before creating either process.
    config = json.loads(docker("config", "--format", "json"))
    pool, = config["networks"]["default"]["ipam"]["config"]
    network = ipaddress.IPv4Network(pool["subnet"])
    gateway = ipaddress.IPv4Address(pool.get("gateway") or network.network_address + 1)
    if gateway not in network or gateway in (network.network_address, network.broadcast_address):
        raise ValueError("Invalid trial bridge gateway")
    os.environ["SECUREMESH_NETEM_GATEWAY"] = str(gateway)
    os.environ["SECUREMESH_TEST_URLS"] = f"https://127.0.0.1:5090;https://{gateway}:5090"
