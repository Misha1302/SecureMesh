"""Current Linux native measurement inputs; no acceptance thresholds live here."""
from pathlib import Path
import hashlib
import re

LINUX_SOURCES = frozenset({
    'apps/client_flutter/lib/delivery_client.dart',
    'apps/client_flutter/lib/transport.dart',
    'apps/client_flutter/lib/session.dart',
    'apps/client_flutter/lib/tls_client.dart',
    'apps/client_flutter/tool/network_trial.dart',
})
LINUX_BINARIES = frozenset({
    'src/crypto_core/target/debug/libsecuremesh_crypto.so',
    'src/SecureMesh.Api/bin/Debug/net10.0/SecureMesh.Api.dll',
})


def current_linux_provenance(root: Path, sources, binaries):
    reasons = []
    for label, recorded, required in (
        ('source', sources, LINUX_SOURCES),
        ('binary', binaries, LINUX_BINARIES),
    ):
        if not isinstance(recorded, dict) or set(recorded) != required:
            reasons.append(f'Linux {label} inventory differs from measured entry point')
            continue
        for name in sorted(required):
            digest = recorded[name]
            if not isinstance(digest, str) or not re.fullmatch(r'[0-9a-f]{64}', digest):
                reasons.append(f'invalid {label} SHA256: {name}')
                continue
            try:
                with (root / name).open('rb') as artifact:
                    current = hashlib.file_digest(artifact, 'sha256').hexdigest()
            except OSError:
                reasons.append(f'current {label} artifact unavailable: {name}')
                continue
            if current != digest:
                reasons.append(f'measured {label} differs from current candidate: {name}')
    return reasons
