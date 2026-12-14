#!/usr/bin/env bash
# Package the release bundle from scripts/build-linux.sh, using an independently
# downloaded AppImage/type2-runtime runtime-x86_64. No root privileges required.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# != 4 || ! $4 =~ ^[1-9][0-9]*$ ]]; then
  echo 'Usage: package-linux-alpha.sh BUNDLE RUNTIME_X86_64 OUTPUT_DIR BUILD_NUMBER' >&2
  exit 2
fi
bundle=$(realpath "$1")
runtime=$(realpath "$2")
mkdir -p "$3"
dest=$(realpath "$3")
version=$(sed -nE 's/^version: ([0-9]+\.[0-9]+\.[0-9]+)\+.*/\1/p' apps/client_flutter/pubspec.yaml)
test -n "$version"
deb="SecureMesh-${version}-$4-amd64.deb"
image="SecureMesh-${version}-$4-x86_64.AppImage"
test ! -e "$dest/$deb" && test ! -e "$dest/$image" || { echo 'Output already exists' >&2; exit 1; }
test -x "$bundle/securemesh_client"
for asset in lib/{libflutter_linux_gtk,libapp,libsecuremesh_crypto}.so data/icudtl.dat data/flutter_assets/AssetManifest.bin; do
  test -s "$bundle/$asset"
done
test -z "$(find "$bundle" -type l -print -quit)"
readelf -h "$bundle/securemesh_client" | grep -q 'X86-64'
# https://github.com/AppImage/type2-runtime/releases/download/continuous/runtime-x86_64
echo "617aa77314d57c8b8e4fae9c3f0b35af7b30d5529cb69e98f64f92510ed98a46  $runtime" | sha256sum --check
export SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-$(git log -1 --format=%ct)}"
stage=$(mktemp -d)
trap 'rm -rf -- "$stage"' EXIT
base=$stage/Package
app=$base/opt/securemesh
mkdir -p "$app" "$base/usr/bin" "$base/DEBIAN"
cp -a "$bundle"/. "$app/"
ln -s /opt/securemesh/securemesh_client "$base/usr/bin/securemesh"
install -Dm644 site/app/icon-512.png "$base/usr/share/icons/hicolor/512x512/apps/securemesh.png"
mkdir -p "$base/usr/share/applications"
cat > "$base/usr/share/applications/securemesh.desktop" <<DESKTOP
[Desktop Entry]
Type=Application
Name=SecureMesh
Comment=Encrypted messenger (test build $4)
Comment[ru]=Мессенджер со сквозным шифрованием (тестовая сборка $4)
Exec=securemesh
Icon=securemesh
Terminal=false
Categories=Network;InstantMessaging;
StartupWMClass=securemesh_client
DESKTOP
cp -r third_party/licenses "$app/licenses"
install -m644 "${PUB_CACHE:-$PWD/.local/pub-cache}/hosted/pub.dev/flutter_webrtc-1.7.0/third_party/libwebrtc/LICENSE" "$app/licenses/libwebrtc.txt"
cat > "$base/DEBIAN/control" <<CONTROL
Package: securemesh
Version: ${version}~alpha.$4
Section: net
Priority: optional
Architecture: amd64
Maintainer: SecureMesh <Misha1302@users.noreply.github.com>
Homepage: https://misha1302.github.io/SecureMesh/
Installed-Size: $(du -sk "$base/opt" "$base/usr" | awk '{sum+=$1}END{print sum}')
Depends: libc6 (>= 2.39), libstdc++6, libgtk-3-0t64, libglib2.0-bin, libgl1, libegl1, libgles2, libgbm1, libdrm2, libxcomposite1, libxdamage1, libxrandr2, libpulse0, libgstreamer1.0-0, libgstreamer-plugins-base1.0-0, gstreamer1.0-plugins-good, pulseaudio-utils, ca-certificates
Description: SecureMesh encrypted messaging client (alpha)
 Experimental Flutter client with native encrypted storage.
 Use test accounts only. Independent review is pending.
CONTROL
chmod -R u=rwX,go=rX "$base"
dpkg-deb --root-owner-group -Zxz -z6 --threads-max=3 --build "$base" "$stage/$deb"
dir=$stage/AppDir
mkdir "$dir"
mv "$base/opt" "$dir/"
# Flutter loads GLES at startup with dlopen. For the portable image include
# the Ubuntu 24.04 dispatch stub with its copyright, not the GPU driver.
# SECUREMESH_GLES_DIR may contain both files copied from the build image.
gles="${SECUREMESH_GLES_DIR:-/usr/lib/x86_64-linux-gnu}"
docs="${SECUREMESH_GLES_DIR:-/usr/share/doc/libgles2}"
install -Dm644 "$gles/libGLESv2.so.2" "$dir/usr/lib/libGLESv2.so.2"
install -m644 "$docs/copyright" "$dir/opt/securemesh/licenses/libgles2.txt"
cp "$base/usr/share/applications/securemesh.desktop" "$dir/"
cp "$base/usr/share/icons/hicolor/512x512/apps/securemesh.png" "$dir/"
ln -s securemesh.png "$dir/.DirIcon"
cat > "$dir/AppRun" <<'RUN'
#!/bin/sh
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
export LD_LIBRARY_PATH="$here/usr/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
exec "$here/opt/securemesh/securemesh_client" "$@"
RUN
chmod 755 "$dir/AppRun" "$dir"
mksquashfs "$dir" "$stage/fs" -noappend -all-root -no-xattrs -processors 3 -comp zstd -Xcompression-level 15 -no-progress
cat "$runtime" "$stage/fs" > "$stage/$image"
chmod 755 "$stage/$image"
# Validate extraction with the embedded reader. Host unsquashfs can accept
# compression formats the selected runtime does not support.
(cd "$stage" && "./$image" --appimage-extract > /dev/null)
test -x "$stage/squashfs-root/AppRun"
cmp "$bundle/lib/libsecuremesh_crypto.so" "$stage/squashfs-root/opt/securemesh/lib/libsecuremesh_crypto.so"
mv "$stage/$deb" "$stage/$image" "$dest/"
