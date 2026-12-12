#!/usr/bin/env bash
# Build the same runtime image using the project's locked local SDKs.
set -Eeuo pipefail
umask 077
cd "$(dirname "$0")/.."
[[ $(uname -sm) == 'Linux x86_64' ]] || { echo 'linux/amd64 builder required' >&2; exit 1; }
image=${1:-securemesh-api:local}
stage=$(mktemp -d)
trap 'rm -rf -- "$stage"' EXIT
mkdir -p "$stage/src/SecureMesh.Api" "$stage/contracts/runtime" "$stage/payload"
cp -- global.json "$stage/"
cp -- src/SecureMesh.Api/*.cs src/SecureMesh.Api/SecureMesh.Api.csproj src/SecureMesh.Api/packages.lock.json "$stage/src/SecureMesh.Api/"
cp -- contracts/runtime/wire.proto "$stage/contracts/runtime/"
(cd "$stage"
    dotnet restore --locked-mode src/SecureMesh.Api
    dotnet publish --no-restore -c Release -o "$stage/payload" src/SecureMesh.Api
)
cargo +1.94.1 build --locked --release --jobs "${CARGO_BUILD_JOBS:-1}" --bin securemesh-crypto --manifest-path src/crypto_core/Cargo.toml
# Cargo metadata resolves both the default and an operator-provided target directory.
target=$(cargo +1.94.1 metadata --no-deps --format-version 1 --manifest-path src/crypto_core/Cargo.toml |
    python3 -c 'import json,sys; print(json.load(sys.stdin)["target_directory"])')
install -m 0555 "$target/release/securemesh-crypto" "$stage/payload/securemesh-crypto"
# The API's public founding verifier is a required runtime executable.
# These are separate Cargo graphs. The core exposes cdylib/rlib artifacts with
# stable filenames; sharing one target directory can reuse an rlib linked to a
# different rusqlite instance after building the standalone CLI.
directory_target="$target/api-key-directory"
CARGO_TARGET_DIR="$directory_target" cargo +1.94.1 build --locked --release --jobs "${CARGO_BUILD_JOBS:-1}" --bin founding_public --manifest-path src/key_directory/Cargo.toml
install -m 0555 "$directory_target/release/founding_public" "$stage/payload/founding_public"
# The runtime UID only needs read/execute access to the release payload.
chmod -R a+rX "$stage/payload"
docker buildx build --load --platform linux/amd64 --target prebuilt \
    --build-context "provided=$stage/payload" -f deploy/api.Dockerfile -t "$image" .
