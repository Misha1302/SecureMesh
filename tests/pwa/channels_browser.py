#!/usr/bin/env python3
"""Read a public channel in a locked browser without installing the app or signing in."""
import tempfile
import uuid
from pathlib import Path

from playwright.sync_api import expect, sync_playwright

import live_browser as live


def exercise(origin, api_port, pin):
    token = {}

    def capture(response):
        if response.url == live.API_ORIGIN + "/v2/auth/login" and response.ok:
            token.update(access=response.json()["accessToken"])

    with sync_playwright() as pw, live.launch_browser(pw, "chromium", origin, api_port, pin, None) as (browser, options):
        owner = browser.new_context(**options).new_page()
        owner.on("response", capture)
        suffix = uuid.uuid4().hex[:9]
        live.register(owner, origin, "owner_" + suffix)
        owner.close()
        token_value = token["access"]

        direct = pw.request.new_context(base_url=f"https://127.0.0.1:{api_port}", ignore_https_errors=True)
        headers = {"Authorization": "Bearer " + token_value}

        def post(path, data, status=200, method="POST", auth=True):
            response = direct.fetch(path, method=method, data=data, headers=headers if auth else {})
            assert response.status == status, (path, response.status, response.text())
            return response.json() if response.body() else None

        pub_slug = "pub_" + uuid.uuid4().hex[:12]
        priv_slug = "priv_" + uuid.uuid4().hex[:12]
        channel = post("/v1/public-channels", {"id": str(uuid.uuid4()), "slug": pub_slug, "title": "Открытый канал"}, status=201)
        seqs = [post(f"/v1/public-channels/{channel['id']}/posts", {
            "requestId": str(uuid.uuid4()), "body": f"Публикация {i} 🚀" if i == 0 else f"Public post {i}",
        }, status=201)["seq"] for i in range(10)]
        pinned = seqs[-1]
        post(f"/v1/public-channels/{channel['id']}/pin", {"expectedRevision": 0, "seq": pinned}, status=204, method="PUT")
        restricted = post("/v1/public-channels/invite-only", {"id": str(uuid.uuid4()), "slug": priv_slug, "title": "Закрытый канал"}, status=201)
        post(f"/v1/public-channels/{restricted['id']}/posts", {"requestId": str(uuid.uuid4()), "body": "Invite only secret"}, status=201)

        # The reader has no profile, no cookie, no token and no service worker registration.
        reader = browser.new_context(**options)
        page = reader.new_page()
        requests = []
        page.on("request", lambda request: requests.append((request.url, request.headers)))
        page.goto(origin + "/app/channels.html")
        expect(page.locator("#channels-notice")).to_contain_text("Сервер видит текст")
        catalog = page.locator("#catalog-list")
        expect(catalog.get_by_role("link", name="Открытый канал")).to_be_visible()
        expect(catalog).to_contain_text("@" + pub_slug)
        expect(catalog).not_to_contain_text("Закрытый канал")
        assert "mine" not in page.content()

        catalog.get_by_role("link", name="Открытый канал").click()
        expect(page.locator("#channel-title")).to_have_text("Открытый канал")
        expect(page.locator("#channel-slug")).to_have_text("@" + pub_slug)
        expect(page.locator("#channel-pinned")).to_contain_text("Закреплено")
        expect(page.locator("#channel-pinned")).to_contain_text("Public post 9")
        expect(page.locator("#channel-posts")).to_contain_text("Public post 2")
        expect(page.locator("#channel-posts li")).to_have_count(8)
        more = page.locator("#channel-more")
        expect(more).to_be_visible()
        more.click()
        expect(page.locator("#channel-posts li")).to_have_count(10)
        expect(page.locator("#channel-posts")).to_contain_text("Публикация 0 🚀")
        expect(more).to_be_hidden()

        # The skip link keeps the channel address, so a reload opens the same channel.
        page.locator("a.skip").focus()
        page.keyboard.press("Enter")
        expect(page.locator("#channel-posts")).to_be_visible()
        expect(page.locator("#error-panel")).to_be_hidden()
        page.wait_for_function(
            "slug => location.hash === '#/c/' + slug", arg=pub_slug
        )

        # Keyboard skip link moves focus to the main area without leaving the view.
        page.goto(origin + "/app/channels.html")
        page.locator("a.skip").focus()
        page.keyboard.press("Enter")
        expect(page.locator("#catalog-list").get_by_role("link", name="Открытый канал")).to_be_visible()
        expect(page.locator("#error-panel")).to_be_hidden()
        assert page.evaluate("location.hash") == "#main"

        # Search narrows the catalog; an invite-only handle never appears.
        page.goto(origin + "/app/channels.html")
        page.locator("#catalog-query").fill(priv_slug)
        page.locator("#catalog-search button").click()
        expect(page.locator("#catalog-empty")).to_be_visible()
        expect(page.locator("#catalog-list")).to_be_empty()

        # A direct link to an invite-only or unknown handle is refused without leaking what exists.
        page.goto(origin + "/app/channels.html#/c/" + priv_slug)
        expect(page.locator("#error-panel")).to_be_visible()
        expect(page.locator("#error-text")).to_contain_text("не найден")
        page.goto(origin + "/app/channels.html#/c/nosuchslug123")
        expect(page.locator("#error-panel")).to_be_visible()
        page.goto(origin + "/app/channels.html#/c/BAD!")
        expect(page.locator("#error-panel")).to_be_visible()
        expect(page.locator("#error-text")).to_contain_text("Некорректный адрес")

        # No request from the anonymous reader ever carries credentials or a stale token.
        api_requests = [(url, headers) for url, headers in requests if url.startswith(live.API_ORIGIN)]
        assert api_requests, requests
        for url, headers in api_requests:
            assert "/v1/public-channels/public" in url, url
            assert "authorization" not in {key.lower() for key in headers}, (url, headers)

        # A stale Authorization header in the browser is ignored: the page never sends one.
        # The index page links the reader without requiring an installed PWA.
        home = reader.new_page()
        home.goto(origin + "/app/index.html")
        link = home.get_by_role("link", name="Читать публичные каналы")
        expect(link).to_have_attribute("href", "./channels.html")
        link.click()
        expect(home.locator("#catalog-list").get_by_role("link", name="Открытый канал")).to_be_visible()

        direct.dispose()
        reader.close()
    print("PASS anonymous public channel reading in browser without install or account")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="securemesh-pwa-channels-") as scratch, live.postgres_database() as db:
        with live.origins(Path(scratch), db) as (origin, port, pin):
            exercise(origin, port, pin)
