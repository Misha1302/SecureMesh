"""Generate the private owner report from the checked-out evidence and GitHub."""
import csv
import json
import re
import subprocess
from collections import Counter
from datetime import datetime, timezone
from html import escape
from pathlib import Path
from urllib.parse import quote

ROOT = Path(__file__).resolve().parents[1]
REPO = "Misha1302/SecureMesh"
WEB = f"https://github.com/{REPO}"


def run(*args):
    return subprocess.check_output(args, cwd=ROOT, text=True, timeout=30).strip()


def github(*args):
    try:
        return json.loads(run("gh", *args, "--repo", REPO))
    except (OSError, subprocess.SubprocessError, ValueError):
        return None


def link(url, label):
    return f'<a href="{escape(url, quote=True)}">{escape(label)}</a>'


def table(headings, rows):
    head = "".join(f'<th scope="col">{escape(h)}</th>' for h in headings)
    body = "".join("<tr>" + "".join(f"<td>{c}</td>" for c in row) + "</tr>" for row in rows)
    return f'<div class="scroll"><table><thead><tr>{head}</tr></thead><tbody>{body}</tbody></table></div>'


def records(path):
    with (ROOT / path).open(newline="", encoding="utf-8") as file:
        return [{k.lower(): v for k, v in row.items()} for row in csv.DictReader(file)]


def render():
    head = run("git", "rev-parse", "HEAD")
    def source(path, label):
        return link(f"{WEB}/blob/{head}/{quote(path)}", label)

    def evidence(row, matrix):
        # A matrix cell may contain several paths, prose or historic CI URLs.
        value = row.get("evidence", "")
        if value and len(value.encode()) < 250:
            for base in (ROOT, (ROOT / matrix).parent):
                candidate = (base / value).resolve()
                if candidate.is_relative_to(ROOT) and candidate.is_file():
                    return source(candidate.relative_to(ROOT).as_posix(), "Доказательство")
        return escape(value) or "—"

    def revision(row):
        sha = row.get("commit", "")
        if re.fullmatch(r"[a-f0-9]{7,40}", sha):
            return link(f"{WEB}/commit/{sha}", sha[:9])
        return escape(sha) or "—"

    content = []
    def section(title, markup):
        content.append(f"<section><h2>{escape(title)}</h2>{markup}</section>")

    matrices = []
    counts = []
    for path in ["reports/ACCEPTANCE_MATRIX.csv", "reports/V2_ACCEPTANCE_MATRIX.csv", "reports/V3_ACCEPTANCE_MATRIX.csv"]:
        rows = records(path)
        family = rows[0]["id"].split("-")[0]
        statuses = Counter(r["status"] for r in rows)
        counts.append([source(path, family), str(len(rows)), str(statuses["PASS"]),
                       ", ".join(f"{escape(k)} · {v}" for k, v in sorted(statuses.items()) if k != "PASS") or "—"])
        details = table(["ID", "Приоритет", "Сценарий", "Испытания", "Проверенная ревизия", "Доказательства"],
                        ([escape(r["id"]), escape(r["priority"]), escape(r["scenario"]),
                          escape(r["status"]), revision(r), evidence(r, path)] for r in rows))
        matrices.append(f"<details><summary>{family} · {len(rows)} сценариев</summary>{details}</details>")
    section("Приёмка", table(["Матрица", "Требований", "PASS", "Остальные статусы"], counts) + "".join(matrices))

    product = json.loads((ROOT / "site/product-status.json").read_text())
    labels = {"available":"Доступно", "experimental":"Экспериментально", "development":"В разработке", "planned":"Запланировано"}
    section("Реализация", "<p>Продуктовый реестр от " + escape(product["updated"]) + " · " +
            source("reports/PRODUCT_HANDOFF_RU.md", "Результаты интеграции и открытые задачи") + "</p>" +
            table(["Функция", "Статус реализации", "Область"], ([escape(f["name"]), escape(labels[f["status"]]),
                  escape(f["detail"])] for f in product["features"])))

    profiles = json.loads((ROOT / "docs/quality/profiles/RELEASE_MATRIX.json").read_text())["platforms"]
    platforms = records("reports/PLATFORM_MATRIX.csv")
    section("Платформы и выпуск", table(["Клиент", "Сборка", "Запуск", "Интеграция", "Физическое устройство", "Источник"],
            ([escape(r[k]) for k in ("platform", "build", "launch", "integration", "physical_device")] + [evidence(r, "reports/PLATFORM_MATRIX.csv")]
             for r in platforms)) + table(["Платформа", "Standard", "High", "Maximum"],
            ([escape(name)] + [escape(data["profiles"][mode]["qualification"]) for mode in ("standard", "high", "maximum")]
             for name, data in profiles.items())) + source("docs/quality/profiles/RELEASE_MATRIX_RU.md", "Условия допуска"))

    perf = []
    for path in sorted((ROOT / "reports/evidence").glob("native-netem-*-200.json")):
        d = json.loads(path.read_text())
        perf.append([source(path.relative_to(ROOT).as_posix(), f'{d["profile"]} / {d["seed"]}'),
                     escape(str(d["source_head_at_start"])[:9]), f'{d["delivery_p95"]:.2f}',
                     str(d["duplicates"]), str(d["missing_ids"])])
    section("Доставка при плохой связи", table(["Профиль / seed", "Ревизия", "p95, с", "Дубли", "Пропуски"], perf))

    audit_file = max((ROOT / "reports/evidence").glob("rustsec-locks-????????.json"))
    audit = json.loads(audit_file.read_text())
    section("Безопасность", "<p>RustSec · " + escape(audit["rustsec_commit"][:9]) + " · исходники " +
            escape(audit["source_commit"][:9]) + "</p>" + table(["Зависимости", "Известные уязвимости", "Предупреждения"],
            ([escape(r["path"]), str(r["vulnerability_count"]), ", ".join(escape(w["advisory"] + " · " + w["package"])
             for w in r["warnings"]) or "—"] for r in audit["results"])) + "<p>" +
            source("reports/evidence/pub-osv.txt", "Результат OSV для Pub") + " · " +
            source("reports/evidence/nuget-audit.txt", "Результат NuGet") + "</p>")
    section("Открытые вопросы", "<ul>" + "".join("<li>" + source(p, title) + "</li>" for p,title in [
        ("docs/quality/IMPROVEMENT_BACKLOG.md","Приоритеты дефектов и архитектурный долг"),
        ("docs/quality/RELEASE_READINESS.md","Препятствия для релиза"),
        ("docs/ux/TELEGRAM_DESKTOP_RU.md","Сравнение настольного клиента с Telegram"),
        ("reports/UI_REVIEW.md","Испытания интерфейса"),
        ("docs/quality/PERFORMANCE_REPORT.md","Измерения производительности")]) + "</ul>")

    pulls = github("pr", "list", "--state", "open", "--limit", "100", "--json", "number,title,headRefOid")
    prs = "<p>Список PR недоступен.</p>" if pulls is None else table(["PR", "Изменение", "Ревизия", "CI"],
          ([link(f'{WEB}/pull/{p["number"]}', f'#{p["number"]}'), escape(p["title"]), escape(p["headRefOid"][:9]),
            link(f'{WEB}/pull/{p["number"]}/checks', "Проверки")] for p in pulls))
    jobs = github("run", "list", "--commit", head, "--limit", "40", "--json",
                  "databaseId,workflowName,status,conclusion")
    if jobs:
        checks = table(["Проверка", "Состояние"], ([link(f'{WEB}/actions/runs/{j["databaseId"]}', j["workflowName"]),
                       escape(j["conclusion"] or j["status"])] for j in jobs))
    else:
        checks = "<p>Для этой ревизии нет доступных результатов CI.</p>"
    commits = []
    for line in run("git", "log", "-6", "--format=%H%x09%s").splitlines():
        sha, subject = line.split("\t", 1)
        commits.append([link(f"{WEB}/commit/{sha}", sha[:9]), escape(subject)])
    section("Git и CI", checks + prs + table(["Коммит", "Изменение"], commits) +
            link(f"{WEB}/commits/{head}", "История кандидата"))
    issues = github("issue", "list", "--state", "open", "--limit", "100", "--json", "number,title,labels")
    if issues is None:
        issues_html = "<p>Трекер недоступен.</p>"
    elif issues:
        issues_html = table(["Задача", "Метки в трекере"], ([link(f'{WEB}/issues/{i["number"]}', i["title"]),
                            ", ".join(escape(tag["name"]) for tag in i["labels"]) or "Без метки"] for i in issues))
    else:
        issues_html = "<p>Открытых записей в GitHub Issues нет.</p>"
    section("Трекер", issues_html + link(f"{WEB}/issues", "Все задачи"))
    template = (ROOT / "tools/owner_dashboard.html").read_text()
    stamp = datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M UTC")
    approval = "Выпуск не разрешён" if product["productionApproved"] is False else escape(product["productionApprovalNote"])
    return template.replace("{{revision}}", link(f"{WEB}/commit/{head}", head[:9])).replace(
        "{{generated}}", stamp).replace("{{approval}}", approval).replace("{{sections}}", "".join(content))


if __name__ == "__main__":
    output = ROOT / ".local/quality/dashboard.html"
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(render(), encoding="utf-8")
    print(output)
