#!/usr/bin/env python3
"""Server-rendered public channel pages, robots.txt and sitemap.xml over HTTPS."""
import tempfile
import time
import urllib.error
import urllib.request
import uuid
import xml.etree.ElementTree as ET
from pathlib import Path

import delivery as d
from private_blobs import database


CSP = "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
ORIGIN = 'https://127.0.0.1:5126'


def page(path, token=None):
    headers = {'Authorization': 'Bearer ' + token} if token else {}
    req = urllib.request.Request(d.BASE + path, headers=headers, method='GET')
    for attempt in range(4):
        try:
            with urllib.request.urlopen(req, context=d.TLS, timeout=10) as r:
                status, raw, response_headers = r.status, r.read(), r.headers
        except urllib.error.HTTPError as e:
            status, raw, response_headers = e.code, e.read(), e.headers
        if status != 429 or attempt == 3:
            return status, response_headers, raw.decode('utf-8')
        time.sleep(10)
    raise AssertionError(f'{path}: still rate limited')


def call(path, data=None, token=None, method=None, expected=200):
    for attempt in range(4):
        try:
            return d.request(path, data, token=token, method=method, expected=expected)
        except AssertionError as error:
            if 'got 429' not in str(error) or expected == 429 or attempt == 3:
                raise
            time.sleep(10)


def assert_html_headers(headers):
    assert headers.get('X-Content-Type-Options') == 'nosniff', headers
    assert headers.get('Referrer-Policy') == 'no-referrer', headers
    assert headers.get('Cache-Control') == 'no-store', headers
    assert headers.get('Content-Security-Policy') == CSP, headers.get('Content-Security-Policy')
    assert headers.get('Set-Cookie') is None, headers.get('Set-Cookie')


def main():
    d.BASE = ORIGIN
    with database() as db, d.Server(db) as server, tempfile.TemporaryDirectory(dir=d.ROOT/'.local') as tmp:
        owner = d.account(Path(tmp))
        token = owner['session']['accessToken']

        pub_slug = 'pub_' + uuid.uuid4().hex[:12]
        public = {'id': str(uuid.uuid4()), 'slug': pub_slug, 'title': 'Открытый канал'}
        call('/v1/public-channels', public, token=token, expected=201)
        root = '/v1/public-channels/' + public['id']
        for body in ('Публичный пост 1', 'Текст <script>alert(1)</script> & "кавычки"', 'Публичный пост 3'):
            call(root + '/posts', {'requestId': str(uuid.uuid4()), 'body': body}, token=token, expected=201)

        priv_slug = 'priv_' + uuid.uuid4().hex[:12]
        private = {'id': str(uuid.uuid4()), 'slug': priv_slug, 'title': 'Закрытый канал'}
        call('/v1/public-channels/invite-only', private, token=token, expected=201)
        call('/v1/public-channels/' + private['id'] + '/posts',
             {'requestId': str(uuid.uuid4()), 'body': 'Invite only secret'}, token=token, expected=201)

        status, headers, robots = page('/robots.txt')
        assert status == 200, status
        assert headers.get('Content-Type', '').startswith('text/plain'), headers.get('Content-Type')
        for line in ('User-agent: *', 'Allow: /public/', 'Disallow: /v1/', 'Disallow: /v2/',
                     'Disallow: /app/', 'Disallow: /health/', f'Sitemap: {ORIGIN}/sitemap.xml'):
            assert line in robots, line

        status, headers, sitemap = page('/sitemap.xml')
        assert status == 200, status
        assert headers.get('Content-Type', '').startswith('application/xml'), headers.get('Content-Type')
        root_element = ET.fromstring(sitemap)
        assert root_element.tag == '{http://www.sitemaps.org/schemas/sitemap/0.9}urlset', root_element.tag
        ns = '{http://www.sitemaps.org/schemas/sitemap/0.9}'
        urls = {url.find(ns + 'loc').text: url for url in root_element.findall(ns + 'url')}
        assert f'{ORIGIN}/public/channels' in urls, urls
        channel_url = urls.get(f'{ORIGIN}/public/channels/{pub_slug}')
        assert channel_url is not None, urls
        lastmod = channel_url.find(ns + 'lastmod')
        assert lastmod is not None and lastmod.text, 'missing lastmod'
        assert priv_slug not in sitemap and 'Invite only secret' not in sitemap
        assert 'Закрытый канал' not in sitemap

        status, headers, catalog = page('/public/channels')
        assert status == 200 and 'text/html' in headers.get('Content-Type', ''), (status, headers.get('Content-Type'))
        assert pub_slug in catalog and 'Открытый канал' in catalog and '/app/channels.html' in catalog
        assert priv_slug not in catalog and 'Закрытый канал' not in catalog and 'Invite only secret' not in catalog
        assert_html_headers(headers)

        status, headers, channel = page(f'/public/channels/{pub_slug}')
        assert status == 200 and 'text/html' in headers.get('Content-Type', ''), (status, headers.get('Content-Type'))
        for fragment in ('Открытый канал', pub_slug, 'Публичный пост 1', 'Публичный пост 3',
                         '&lt;script&gt;alert(1)&lt;/script&gt;', '&amp;', '&quot;кавычки&quot;',
                         f'/app/channels.html#/c/{pub_slug}', '/public/channels', 'сквозного шифрования'):
            assert fragment in channel, fragment
        assert '<script' not in channel, 'raw script tag in channel page'
        assert_html_headers(headers)

        status, headers, missing_private = page(f'/public/channels/{priv_slug}')
        assert status == 404 and 'text/html' in headers.get('Content-Type', ''), (status, headers.get('Content-Type'))
        for fragment in ('Invite only secret', 'Закрытый канал', priv_slug):
            assert fragment not in missing_private, fragment
        assert 'noindex' in missing_private
        assert_html_headers(headers)

        status, headers, missing_unknown = page('/public/channels/nosuchslug123')
        assert status == 404, status
        assert missing_unknown == missing_private, '404 bodies differ for invite-only and unknown slug'

        status, headers, bad = page('/public/channels/BAD!')
        assert status == 400 and 'text/html' in headers.get('Content-Type', ''), (status, headers.get('Content-Type'))
        assert 'noindex' in bad
        assert_html_headers(headers)

        # A stale Authorization header is ignored by all four anonymous routes.
        for path, expected_anonymous in (('/public/channels', (200, catalog)),
                                         (f'/public/channels/{pub_slug}', (200, channel)),
                                         (f'/public/channels/{priv_slug}', (404, missing_private)),
                                         ('/sitemap.xml', (200, sitemap))):
            status, _, text = page(path, token='deadbeef')
            assert status == expected_anonymous[0] and text == expected_anonymous[1], path
            assert status == page(path)[0] and text == page(path)[2], path

    print('PASS crawlable public channel pages: robots.txt, sitemap.xml, HTML catalog and channel, '
          'invite-only hidden, escaped HTML.')


if __name__ == '__main__':
    main()
