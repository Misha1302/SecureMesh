#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mode=${1:---debug}
if (( $# > 1 )) || [[ $mode != --debug && $mode != --release ]]; then
  echo 'Usage: build-linux.sh [--debug|--release]' >&2
  exit 2
fi

flutter=$(realpath "${FLUTTER_ROOT:-.local/flutter}")
[[ -x $flutter/bin/flutter ]] || { echo 'Install Flutter with scripts/install-flutter.sh or set FLUTTER_ROOT.' >&2; exit 1; }
pub_cache=${PUB_CACHE:-$PWD/.local/pub-cache}
mkdir -p "$pub_cache"
pub_cache=$(realpath "$pub_cache")
mounts=(-v "$PWD:$PWD" -v "$flutter:$flutter" -v "$pub_cache:$pub_cache")
if [[ $mode == --release ]]; then
  # CMake builds the locked key-directory crate and bundles its native FFI library.
  rust=$(rustc --print sysroot)
  mounts+=(-v "$rust:/opt/securemesh-rust:ro" -e CARGO_HOME="$PWD/.local/linux-cargo")
fi

docker build -t securemesh-linux-builder:local -f tests/linux-builder.Dockerfile tests
docker run --rm --security-opt label=disable --user "$(id -u):$(id -g)" \
  "${mounts[@]}" -w "$PWD/apps/client_flutter" -e HOME=/tmp/build-home \
  -e CI=true -e FLUTTER_SUPPRESS_ANALYTICS=true -e PUB_CACHE="$pub_cache" \
  -e SECUREMESH_API_ORIGIN="${SECUREMESH_API_ORIGIN:-}" \
  securemesh-linux-builder:local bash -ec '
    mkdir -p "$HOME"
    export PATH="/opt/securemesh-rust/bin:$PATH"
    if ! "$1" --no-version-check pub get --offline --enforce-lockfile; then
      "$1" --no-version-check pub get --enforce-lockfile
    fi
    options=()
    if [[ -n $SECUREMESH_API_ORIGIN ]]; then
      options+=("--dart-define=SECUREMESH_API_ORIGIN=$SECUREMESH_API_ORIGIN")
    fi
    exec "$1" --no-version-check build linux "$2" --no-pub "${options[@]}"
  ' bash "$flutter/bin/flutter" "$mode"
