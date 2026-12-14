"""Only interpolate the validated release coordinates into the POSIX commands."""

import re
from pathlib import Path

# The QR image and the extracted-file manifest are specific to this build.
# Keep these together so a new release cannot reuse them accidentally.
TAG = "v0.1.0-alpha.2003.1"
BUILD = "2003"
TREE_HASH = "d40398c85154a830e7be0041c60ea6fdbe78fdc0d51f98596f679ef434bb0b2e"
ANDROID_QR_URL = "https://github.com/Misha1302/SecureMesh/releases/download/v0.1.0-alpha.2003.1/SecureMesh-0.1.0-2003-android.apk"


def release_files(data):
    root = "https://github.com/Misha1302/SecureMesh/releases/"
    base = root + "download/" + TAG + "/"
    if (
        data["releaseUrl"] != root + "tag/" + TAG
        or data["checksums"] != base + "SHA256SUMS"
    ):
        raise ValueError(
            "Update the verified release, QR code and AppImage manifest together"
        )
    files = {}
    for platform in data["platforms"]:
        if platform["name"] not in ["Android", "Linux"]:
            continue
        for asset in platform["links"]:
            url = asset["url"]
            if not url.startswith(base):
                raise ValueError("Unexpected asset URL")
            name = url.removeprefix(base)
            digest = asset["sha256"]
            if not re.fullmatch(
                r"SecureMesh-0[.]1[.]0-2003-(?:android[.]apk|amd64[.]deb|x86_64[.]AppImage)",
                name,
            ) or not re.fullmatch("[a-f0-9]{64}", digest):
                raise ValueError("Unexpected asset name or SHA-256")
            ext = Path(name).suffix
            if (platform["name"] == "Android") != (ext == ".apk") or ext in files:
                raise ValueError("Duplicate or misplaced asset")
            files[ext] = (url, digest)
    if (
        set(files) != {".AppImage", ".apk", ".deb"}
        or files[".apk"][0] != ANDROID_QR_URL
    ):
        raise ValueError("Missing or unexpected asset")
    return files


def installers(files):
    tree_hash = TREE_HASH
    result = {}
    for ext, method in [(".deb", "deb"), (".AppImage", "portable")]:
        url, digest = files[ext]
        folder = "/tmp" if method == "deb" else "$HOME/Applications"
        archive = "securemesh" + ext
        checks = (
            """. /etc/os-release
[ "$ID" = ubuntu ] && [ "$VERSION_ID" = 24.04 ] || {
  echo "Для этой команды нужна Ubuntu 24.04"; exit 1
}"""
            if method == "deb"
            else f'''mkdir -p "$HOME/Applications"
app="$HOME/Applications/{url.split("/")[-1]}"
launch() {{
  export TMPDIR="$HOME/.cache/securemesh-tmp"
  (umask 077; mkdir -p "$TMPDIR")
  run=$(mktemp -d "$TMPDIR/run.XXXXXXXX")
  trap remove_run EXIT
  cd "$run" || exit 1
  "$app" --appimage-extract >/dev/null
  tree=$(find squashfs-root -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum | sha256sum)
  if [ "${{tree%% *}}" != "{tree_hash}" ]; then
    echo "Ошибка распаковки. Проверьте свободное место и квоту в домашнем каталоге." >&2
    exit 1
  fi
  "$run/squashfs-root/AppRun"
}}
remove_run() {{ rm -rf -- "$run"; }}
if [ -f "$app" ]; then
  echo "{digest}  $app" | sha256sum -c -
  launch
  exit
fi'''
        )
        action = (
            '''chmod 711 "$tmp"
chmod 644 "$pkg"
sudo apt install "$pkg"'''
            if method == "deb"
            else """chmod 755 "$pkg"
ln -T "$pkg" "$app"
echo "Сохранено в $app"
cleanup
trap - EXIT
launch"""
        )
        command = f"""sh -eu -c '
[ "$(uname -sm)" = "Linux x86_64" ] || {{
  echo "Нужен Linux x86-64"; exit 1
}}
{checks}
tmp=$(mktemp -d "{folder}/securemesh.XXXXXXXX")
pkg="$tmp/{archive}"
cleanup() {{ rm -f "$pkg"; rmdir "$tmp"; }}
trap cleanup EXIT
url="{url}"
if command -v curl >/dev/null; then
  curl -q --proto =https --proto-redir =https -fL --retry 2 -o "$pkg" "$url"
elif command -v wget >/dev/null; then
  wget --no-config --https-only -O "$pkg" "$url"
else
  echo "Установите curl или wget и повторите команду."; exit 1
fi
echo "{digest}  $pkg" | sha256sum -c -
{action}
'"""
        if command.count("'") != 2:
            raise ValueError("Unexpected quotes in installer")
        result[method] = command
    return result
