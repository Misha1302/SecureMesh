#!/usr/bin/env python3
"""Render the public product registry into the static guide; no browser scripts."""
import html
import json
import re
import sys
from pathlib import Path
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parent
START = "<!-- PRODUCT_STATUS_START -->"
END = "<!-- PRODUCT_STATUS_END -->"
IMAGES = ("android-chat.png", "linux-chat.png", "welcome.png")
LABELS = {"available": "Доступно", "experimental": "Экспериментально", "development": "В разработке", "planned": "Запланировано"}
def e(value):
    return html.escape(str(value), quote=True)
def link(value):
    if value.startswith("#") and re.fullmatch(r"#[a-z][a-z0-9-]*", value):
        return e(value)
    u = urlsplit(value)
    if u.scheme != "https" or u.netloc != "github.com" or not u.path.startswith("/Misha1302/SecureMesh/"):
        raise ValueError("Unapproved registry URL: " + value)
    return e(value)
def label(item):
    return LABELS[item["status"]]
def download_cards(d):
    cards = []
    by_name = {item["name"]: item for item in d["platforms"]}
    for name in ("Android", "Linux"):
        platform = by_name[name]
        if not platform["links"]:
            raise ValueError(f"No downloads configured for {name}")
        buttons = "".join(
            f'<a class="btn{"" if i == 0 else " secondary"}" href="{link(asset["url"])}">{e(asset["label"])}</a>'
            for i, asset in enumerate(platform["links"])
        )
        cards.append(f"""<article class="card">
<span class="tag">{e(platform["label"])}</span><h3>{e(platform["name"])}</h3>
<p>{e(platform["detail"])}</p><div class="actions">{buttons}</div></article>""")
    return f"""<section id="downloads"><div class="eyebrow">{e(d["version"])}</div>
<h2>Скачать SecureMesh</h2>
<p class="intro">Это тестовые сборки. Используйте отдельный аккаунт без личных данных.</p>
<div class="grid download-options">{"".join(cards)}</div>
<div class="actions download-more"><a href="guide.html#install">Как установить</a>
<a href="{link(d["checksums"])}">Контрольные суммы SHA-256</a>
<a href="{link(d["releaseUrl"])}">Описание выпуска на GitHub</a>
<a href="status.html#other-platforms">Другие платформы</a></div></section>"""

def render(d):
    approved = d.get("productionApproved")
    note = d.get("productionApprovalNote")
    if not isinstance(approved, bool) or not isinstance(note, str) or not note.strip():
        raise ValueError("Expected a boolean release decision and a non-empty note")
    approval = f"PRODUCTION_APPROVED={json.dumps(approved)}. {e(note)}"
    features = "".join(f'<article class="card"><span class="stage-label">{label(f)}</span><h3>{e(f["name"])}</h3><p>{e(f["detail"])}</p></article>' for f in d["features"])
    platforms = []
    for f in d["platforms"]:
        if f["name"] in ("Android", "Linux"):
            continue
        buttons = "".join(f'<a class="btn{"" if i == 0 else " secondary"}" href="{link(l["url"])}">{e(l["label"])}</a>' for i,l in enumerate(f["links"]))
        actions = f'<div class="actions">{buttons}</div>' if buttons else ""
        platforms.append(f'<article class="card"><span class="stage-label">{label(f)}</span><h3>{e(f["name"])}</h3><p><strong>{e(f["label"])}</strong></p><p>{e(f["detail"])}</p>{actions}</article>')
    changes = "".join(f'<article class="card"><span class="stage-label">{e(f["date"])}</span><h3>{e(f["title"])}</h3><p>{e(f["detail"])}</p></article>' for f in d["changes"])
    return f'''{download_cards(d)}<aside class="notice">{approval}</aside><section id="features"><div class="eyebrow">Возможности</div><h2>Что уже умеет SecureMesh</h2><p class="intro">Статус тестовой версии: функции не означают готовность к использованию с чувствительными данными.</p><div class="grid">{features}</div></section>
<section id="other-platforms"><h2>Другие платформы</h2><div class="grid product-grid">{"".join(platforms)}</div></section>
<section id="updates"><div class="eyebrow">Журнал обновлений</div><h2>Что нового</h2><div class="grid">{changes}</div><p class="quiet">Реестр обновлён: {e(d["updated"])}. <a href="{link(d["releaseUrl"])}">Последний релиз</a> · <a href="https://github.com/Misha1302/SecureMesh/blob/main/STATUS.md">Технический статус проекта</a>.</p></section>'''
def main():
    d = json.loads((ROOT / "product-status.json").read_text(encoding="utf-8"))
    output = Path(sys.argv[1])
    output.mkdir(parents=True, exist_ok=True)
    names = ("index.html", "guide.html", "security.html", "architecture.html", "network.html", "status.html")
    pages = {name: (ROOT / name).read_text(encoding="utf-8") for name in names}
    marker = "<!-- PRODUCT_DOWNLOADS -->"
    if pages["index.html"].count(marker) != 1:
        raise ValueError("Expected one download block")
    pages["index.html"] = pages["index.html"].replace(marker, download_cards(d))
    page = pages["status.html"]
    if page.count(START) != 1 or page.count(END) != 1:
        raise ValueError("Expected one registry block")
    before, rest = page.split(START, 1)
    _, after = rest.split(END, 1)
    pages["status.html"] = before + START + "\n" + render(d) + "\n" + END + after
    # Keep the published site static and validate all cross-page fragment links.
    ids = {}
    for name, result in pages.items():
        found = re.findall(r'\bid="([^"]+)"', result)
        if len(found) != len(set(found)):
            raise ValueError(f"Duplicate ID in {name}")
        ids[name] = set(found)
        if re.search(r'<(?:script|form|iframe)\b|\son[a-z]+\s*=', result, re.I):
            raise ValueError(f"Active content is not allowed in {name}")
    for name, result in pages.items():
        for src in re.findall(r'\bsrc="([^"]+)"', result):
            if html.unescape(src) not in IMAGES:
                raise ValueError(f"Unapproved asset in {name}: {src}")
        for href in re.findall(r'\bhref="([^"]+)"', result):
            parsed = urlsplit(html.unescape(href))
            if parsed.scheme or parsed.netloc:
                if parsed.scheme not in ("https", "data"):
                    raise ValueError(f"Unexpected URL scheme: {href}")
                continue
            target = parsed.path or name
            if target in ("style.css", *IMAGES) and not parsed.fragment and not parsed.query:
                continue
            if target not in ids or (parsed.fragment and parsed.fragment not in ids[target]):
                raise ValueError(f"Broken link in {name}: {href}")
        (output / name).write_text(result, encoding="utf-8")
    for name in ("style.css", ".nojekyll", *IMAGES):
        (output / name).write_bytes((ROOT / name).read_bytes())
if __name__ == "__main__":
    main()
