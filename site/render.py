#!/usr/bin/env python3
"""Render the public guide. Only the bundled, hash-pinned UI script may run."""

import base64
import hashlib
import math
import random
import html
import json
import re
import sys
from pathlib import Path
from urllib.parse import urlsplit

from install import BUILD, installers, release_files

ROOT = Path(__file__).resolve().parent

ASSETS = (
    ".nojekyll",
    "style.css",
    "landing.css",
    "logo.svg",
    "android-2018.png",
    "chat.webp",
    "regular.woff2",
    "bold.woff2",
    "inter-license.txt",
)
LABELS = {
    "available": "Доступно",
    "experimental": "Экспериментально",
    "development": "В разработке",
    "planned": "Запланировано",
}


def e(value):
    return html.escape(str(value), quote=True)


def link(value):
    if value.startswith("#") and re.fullmatch(r"#[a-z][a-z0-9-]*", value):
        return e(value)
    u = urlsplit(value)
    if (
        u.scheme != "https"
        or u.netloc != "github.com"
        or not u.path.startswith("/Misha1302/SecureMesh/")
    ):
        raise ValueError("Unapproved registry URL: " + value)
    return e(value)


def label(item):
    return LABELS[item["status"]]


DOCUMENTS = {
    "guide": "Руководство",
    "security": "Безопасность",
    "architecture": "Архитектура",
    "network": "Слабая сеть",
    "status": "Версии",
}


def download_cards(d):
    rows = []
    by_name = {item["name"]: item for item in d["platforms"]}
    for name in ("Android", "Linux"):
        platform = by_name[name]
        if not platform["links"]:
            raise ValueError(f"No downloads configured for {name}")
        buttons = "".join(
            f'<a class="btn" href="{link(asset["url"])}"><svg width="19" height="19" aria-hidden="true"><use href="#download"/></svg>{e(asset["label"])}</a>'
            for asset in platform["links"]
        )
        icon = (
            '<rect x="5" y="2" width="14" height="20" rx="3"/><path d="M11 18h2"/>'
            if name == "Android"
            else '<rect x="3" y="4" width="18" height="13" rx="2"/><path d="M1 20h22M8 8l2 2-2 2m5 0h3"/>'
        )
        rows.append(f"""<article class="package">
<svg width="27" height="27" aria-hidden="true" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round">{icon}</svg>
<div><h3>{e(platform["label"])}</h3>
<p>{e(platform["detail"])}</p><div class="actions">{buttons}</div></div></article>""")
    return f'<details id="packages"><summary>Android и Linux</summary>{"".join(rows)}<a href="#install">Как установить ↑</a></details>'


def render(d):
    approved = d.get("productionApproved")
    note = d.get("productionApprovalNote")
    if not isinstance(approved, bool):
        raise ValueError("Expected a boolean release decision")
    if note is not None and (not isinstance(note, str) or not note.strip()):
        raise ValueError("Expected a non-empty production approval note when provided")
    if approved and (note is None or not note.strip()):
        raise ValueError("Expected a documented owner decision when production is approved")
    approval = f"PRODUCTION_APPROVED={json.dumps(approved)}."
    if note:
        approval += " " + e(note)
    features = "".join(
        f'<article class="card"><span class="stage-label">{label(f)}</span><h3>{e(f["name"])}</h3><p>{e(f["detail"])}</p></article>'
        for f in d["features"]
    )
    platforms = []
    for f in d["platforms"]:
        if f["name"] in ("Android", "Linux"):
            continue
        buttons = "".join(
            f'<a class="btn{"" if i == 0 else " secondary"}" href="{link(entry["url"])}">{e(entry["label"])}</a>'
            for i, entry in enumerate(f["links"])
        )
        actions = f'<div class="actions">{buttons}</div>' if buttons else ""
        platforms.append(
            f'<article class="card"><span class="stage-label">{label(f)}</span><h3>{e(f["name"])}</h3><p><strong>{e(f["label"])}</strong></p><p>{e(f["detail"])}</p>{actions}</article>'
        )
    changes = "".join(
        f'<article class="card"><span class="stage-label">{e(f["date"])}</span><h3>{e(f["title"])}</h3><p>{e(f["detail"])}</p></article>'
        for f in d["changes"]
    )
    return f"""<aside class="notice">{approval}</aside>
<details id="updates"><summary>Что нового</summary>
<div class="timeline">{changes}</div>
<p class="quiet">Обновлено {e(d["updated"])}. <a href="https://github.com/Misha1302/SecureMesh/blob/main/STATUS.md">Технический статус проекта</a></p></details>
{download_cards(d)}
<details id="other-platforms"><summary>Другие платформы</summary>{"".join(platforms)}</details>
<details id="features"><summary>Возможности приложения</summary>{features}</details>"""


def landscape():
    # A repeatable set of silhouettes rendered at build time.
    rng = random.Random(23)
    forest = ""
    for n, (start, end, y0, y1, color, scale) in enumerate(
        [
            (0, 545, 311, 390, "#176864", 1.2),
            (1100, 1600, 345, 118, "#176864", 1.2),
            (0, 438, 351, 454, "#073e40", 2.4),
            (1080, 1600, 448, 220, "#073e40", 2.7),
        ]
    ):
        forest += f'<g fill="{color}">'
        x = start
        line = ""
        while x < end:
            t = (x - start) / (end - start)
            y = round(y0 + (y1 - y0) * t + 4 * math.sin(t * 12) + 7 * math.sin(t * 4))
            line += f"{x},{y} "
            fac = round(
                rng.uniform(0.36, 1.3) * scale * (1 - t if not n % 2 else t) ** 0.55
                + 0.16,
                2,
            )
            forest += (
                f'<use href="#fir" transform="translate({x} {y + 6}) scale({fac})"/>'
            )
            x += rng.randrange(4, 9)
        edge = (
            f"{end},{y} 680,437 745,470 759,483 661,503 0,603"
            if n == 0
            else f"{end},{y} {end},470"
        )
        origin = (
            "1600,615 943,497 886,489 805,470 934,421" if n == 1 else f"{start},470"
        )
        forest += f'<polygon points="{origin} {line}{edge}"/></g>'
    return forest


def compose(d):
    files = release_files(d)
    commands = installers(files)
    home = (ROOT / "index.html").read_text(encoding="utf-8")
    # Keep the chapters independently editable. Only index.html is a full page.
    for slug in DOCUMENTS:
        chapter = (ROOT / f"{slug}.html").read_text(encoding="utf-8")
        home = home.replace("{{" + slug + "}}", chapter)
    latest = d["changes"][0]
    fields = {
        "forest": landscape(),
        "registry": render(d),
        "latest": f"<h3>{e(latest['title'])}</h3><p>{e(latest['detail'])}</p>",
        "build": BUILD,
        "release": link(d["releaseUrl"]),
        "apk": link(files[".apk"][0]),
        "appimage": link(files[".AppImage"][0]),
        "deb": link(files[".deb"][0]),
        "debName": e(Path(files[".deb"][0]).name),
        "hashes": link(d["checksums"]),
        "debCommand": e(commands["deb"]),
        "portableCommand": e(commands["portable"]),
    }
    return re.sub(r"{{(\w+)}}", lambda m: fields[m[1]], home)


def bookmark(slug, title):
    # The script preserves old deep links. Without JS the link still opens the chapter.
    return f"""<!doctype html>
<html lang="ru" data-bookmark="{slug}"><head>
<meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>{e(title)} · SecureMesh</title><link rel="canonical" href="index.html">
<link rel="stylesheet" href="landing.css?v=valley1">
</head><body><p class="wrap"><a href="index.html#{slug}">SecureMesh · {e(title)} →</a></p></body></html>"""


def enhance(page):
    # Templates and registry content cannot add scripts. Embed this single local
    # script after markup validation and restrict execution to its exact digest.
    script = (ROOT / "site.js").read_text(encoding="utf-8")
    digest = base64.b64encode(hashlib.sha256(script.encode()).digest()).decode()
    policy = (
        f"default-src 'none'; script-src 'sha256-{digest}'; "
        "style-src 'self'; img-src 'self' data:; font-src 'self'; "
        "base-uri 'none'; form-action 'none'"
    )
    head = f'<meta http-equiv="Content-Security-Policy" content="{policy}">'
    return page.replace("<head>", "<head>" + head, 1).replace(
        "</head>", f"<script>{script}</script></head>", 1
    )


def main():
    d = json.loads((ROOT / "product-status.json").read_text(encoding="utf-8"))
    output = Path(sys.argv[1])
    output.mkdir(parents=True, exist_ok=True)
    pages = {"index.html": compose(d)}
    for slug, title in DOCUMENTS.items():
        pages[f"{slug}.html"] = bookmark(slug, title)
    # Keep the published site static and validate all cross-page fragment links.
    ids = {}
    for name, result in pages.items():
        found = re.findall(r'\bid="([^"]+)"', result)
        if len(found) != len(set(found)):
            raise ValueError(f"Duplicate ID in {name}")
        ids[name] = set(found)
        if re.search(r"<(?:script|form|iframe)\b|\son[a-z]+\s*=", result, re.I):
            raise ValueError(f"Active content is not allowed in {name}")
    for name, result in pages.items():
        for href in re.findall(r'\bhref="([^"]+)"', result):
            parsed = urlsplit(html.unescape(href))
            if parsed.scheme or parsed.netloc:
                if parsed.scheme not in ("https", "data"):
                    raise ValueError(f"Unexpected URL scheme: {href}")
                continue
            target = parsed.path or name
            if target in ASSETS and not parsed.fragment:
                continue
            if target not in ids or (
                parsed.fragment and parsed.fragment not in ids[target]
            ):
                raise ValueError(f"Broken link in {name}: {href}")
        (output / name).write_text(enhance(result), encoding="utf-8")
    for name in ASSETS:
        (output / name).write_bytes((ROOT / name).read_bytes())


if __name__ == "__main__":
    main()
