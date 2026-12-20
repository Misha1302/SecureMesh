#!/usr/bin/env python3
"""Move the public site to a freshly published alpha build.

The release workflow builds and uploads the packages, then calls this script with
the verified coordinates. It rewrites the same files that were updated by hand
for alpha 2005 and alpha 2006, so a merge to main needs no manual site edit.
"""

import argparse
import datetime
import hashlib
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
REPO = "https://github.com/Misha1302/SecureMesh"
RELEASE_ROOT = REPO + "/releases/"
APK = "SecureMesh-{version}-{build}-android.apk"
DEB = "SecureMesh-{version}-{build}-amd64.deb"
APPIMAGE = "SecureMesh-{version}-{build}-x86_64.AppImage"


def current_build(site):
    match = re.search(r'^BUILD = "(\d+)"$', (site / "install.py").read_text(), re.M)
    if not match:
        raise SystemExit("install.py has no BUILD constant")
    return int(match.group(1))


def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def qr_image(url, target):
    import qrcode

    code = qrcode.QRCode(
        error_correction=qrcode.constants.ERROR_CORRECT_M, box_size=10, border=4
    )
    code.add_data(url)
    code.make(fit=True)
    code.make_image().save(target)


def release_notes(version, build, tag, previous_build, commits):
    download = RELEASE_ROOT + "download/" + tag + "/"
    apk = download + APK.format(version=version, build=build)
    deb = download + DEB.format(version=version, build=build)
    image = download + APPIMAGE.format(version=version, build=build)
    changes = "\n".join(f"- {line}" for line in commits) if commits else "- Обновление клиента."
    return f"""[Установка и команды Linux](https://misha1302.github.io/SecureMesh/#downloads) · [Руководство](https://misha1302.github.io/SecureMesh/guide.html#install) · [Контрольные суммы]({download}SHA256SUMS)

### Что изменилось с {previous_build or "предыдущей сборки"}

{changes}

Это тестовая версия. Полная приёмка и независимый аудит ещё не завершены. Используйте тестовый аккаунт без чувствительных данных. Перед обновлением сохраните копию профиля и пароль к ней.

### Как установить

- **Android 7.0 и новее** — [скачать универсальный APK]({apk}). Поддерживаются ARM64, ARMv7 и x86-64. Подпись тестовая; для обновления установленного приложения нужен тот же сертификат. При несовпадении подписи не удаляйте прежнюю установку без проверенной копии данных.
- **Ubuntu 24.04 x86-64** — [скачать DEB]({deb}) и выполнить в папке загрузки `sudo apt install ./{DEB.format(version=version, build=build)}`.
- **Linux x86-64** — [скачать AppImage]({image}) или скопировать команду на сайте. Она проверяет файл и распаковывает его в домашней папке без FUSE. Нужны GTK 3, GStreamer и glibc 2.39 или новее.

Для проверки в Linux сохраните SHA256SUMS рядом с установщиком и выполните `sha256sum --ignore-missing -c SHA256SUMS`. При несовпадении суммы не запускайте файл.

По умолчанию выбран сервер `https://nodata-messenger.online`.
"""


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--site", type=Path, default=ROOT / "site")
    parser.add_argument("--version", default=None, help="pubspec version, e.g. 0.1.0")
    parser.add_argument("--build", type=int, default=None)
    parser.add_argument("--commit", default=None, help="release commit SHA")
    parser.add_argument("--apk", type=Path, default=None)
    parser.add_argument("--deb", type=Path, default=None)
    parser.add_argument("--appimage", type=Path, default=None)
    parser.add_argument("--tree-hash", default=None)
    parser.add_argument("--previous-build", default=None)
    parser.add_argument("--commits-file", type=Path, default=None)
    parser.add_argument("--notes-out", type=Path, default=None)
    parser.add_argument("--print-build", action="store_true", help="print the next build number")
    parser.add_argument("--print-current", action="store_true", help="print the build number currently on the site")
    args = parser.parse_args()
    site = args.site
    if args.print_current:
        print(current_build(site))
        return
    if args.print_build:
        print(current_build(site) + 1)
        return

    build = args.build or current_build(site) + 1
    version = args.version or re.search(
        r"^version:\s*([0-9]+\.[0-9]+\.[0-9]+)\+",
        (site.resolve().parent / "apps/client_flutter/pubspec.yaml").read_text(),
        re.M,
    )[1]
    tag = f"v{version}-alpha.{build}"
    base = RELEASE_ROOT + "tag/" + tag
    download = RELEASE_ROOT + "download/" + tag + "/"

    install = site / "install.py"
    text = install.read_text(encoding="utf-8")
    old_build = re.search(r'^BUILD = "(\d+)"$', text, re.M)[1]
    old_tree = re.search(r'^TREE_HASH = "([0-9a-f]{64})"$', text, re.M)[1]
    tree_hash = args.tree_hash or old_tree
    if not re.fullmatch(r"[0-9a-f]{64}", tree_hash):
        raise SystemExit("TREE_HASH must be a SHA-256 hex digest")
    text = text.replace(f"v{version}-alpha.{old_build}", tag)
    text = text.replace(f'BUILD = "{old_build}"', f'BUILD = "{build}"')
    text = text.replace(old_tree, tree_hash)
    text = re.sub(r'ANDROID_QR_URL = "[^"]+"',
                  f'ANDROID_QR_URL = "{download}{APK.format(version=version, build=build)}"', text)
    text = re.sub(r"SecureMesh-0\[\.]1\[\.]0-\d+-", f"SecureMesh-0[.]1[.]0-{build}-", text)
    install.write_text(text, encoding="utf-8")

    render = site / "render.py"
    render.write_text(
        re.sub(r'"android-\d+\.png"', f'"android-{build}.png"', render.read_text(encoding="utf-8")),
        encoding="utf-8",
    )
    guide = site / "guide.html"
    guide.write_text(
        re.sub(r'src="android-\d+\.png"', f'src="android-{build}.png"', guide.read_text(encoding="utf-8")),
        encoding="utf-8",
    )
    pages = site.resolve().parent / ".github/workflows/pages.yml"
    pages.write_text(
        re.sub(r"android-\d+\.png", f"android-{build}.png", pages.read_text(encoding="utf-8")),
        encoding="utf-8",
    )
    for old in site.glob("android-*.png"):
        if old.name != f"android-{build}.png":
            old.unlink()

    status_path = site / "product-status.json"
    data = json.loads(status_path.read_text(encoding="utf-8"))
    if args.apk and args.deb and args.appimage:
        if not args.commit:
            raise SystemExit("--commit is required together with the packages")
        data["version"] = f"{version} · alpha {build}"
        data["releaseUrl"] = base
        data["releaseCommit"] = args.commit
        data["checksums"] = download + "SHA256SUMS"
        for platform in data["platforms"]:
            if platform["name"] == "Android":
                name = APK.format(version=version, build=build)
                platform["links"][0].update(url=download + name, sha256=sha256(args.apk))
            elif platform["name"] == "Linux":
                deb = DEB.format(version=version, build=build)
                image = APPIMAGE.format(version=version, build=build)
                platform["links"][0].update(url=download + deb, sha256=sha256(args.deb))
                platform["links"][1].update(url=download + image, sha256=sha256(args.appimage))
        commits = []
        if args.commits_file and args.commits_file.exists():
            commits = [
                line.strip()
                for line in args.commits_file.read_text(encoding="utf-8").splitlines()
                if line.strip()
            ]
        today = datetime.datetime.now(datetime.timezone.utc).strftime("%d.%m.%Y")
        data["updated"] = today
        data["changes"].insert(0, {
            "date": today,
            "title": f"Android и Linux · alpha {build}",
            "detail": "; ".join(commits[:6]) if commits else "Обновление клиента.",
        })
        status_path.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        url = data["platforms"][0]["links"][0]["url"]
        qr_image(url, site / f"android-{build}.png")
        if args.notes_out:
            args.notes_out.write_text(
                release_notes(version, build, tag, args.previous_build or old_build, commits),
                encoding="utf-8",
            )

    if f"alpha {build}" not in status_path.read_text(encoding="utf-8"):
        raise SystemExit("product-status.json was not updated")
    print(f"site points to alpha {build}, tag {tag}")


if __name__ == "__main__":
    sys.exit(main())
