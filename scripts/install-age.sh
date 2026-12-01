#!/usr/bin/env bash
# Install the pinned upstream age CLI used by the Linux backup drill.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
version=v1.3.2
case "$(uname -s)-$(uname -m)" in
  Linux-x86_64) arch=amd64; digest=cbe24006683f8eb669266162894b9a522a1af52f2665fbc63a4bb032ed26ac10 ;;
  Linux-aarch64) arch=arm64; digest=6b8dc4333c53a5a57c9e5834e3a48f92605d7154014cd07269ff3327db5d37f4 ;;
  *) echo 'Use a supported Linux backup runner (amd64 or arm64).' >&2; exit 1 ;;
esac
dest=".local/age-$version"
mkdir -p .local
exec 8>".local/install-age.lock"
flock 8
if [[ -x "$dest/age" && -x "$dest/age-keygen" ]]; then exit 0; fi
stage=$(mktemp -d .local/install-age-XXXXXXXX)
trap 'rm -rf -- "$stage"' EXIT
curl -fsSL --retry 2 -o "$stage/release" "https://github.com/FiloSottile/age/releases/download/$version/age-$version-linux-$arch.tar.gz"
echo "$digest  $stage/release" | sha256sum --check --status
tar -xzf "$stage/release" -C "$stage" age/age age/age-keygen
mv -T "$stage/age" "$dest"
