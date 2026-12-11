"""Migration/startup readiness checks without Docker or a shared database."""
import importlib.util
import io
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch
import urllib.error

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'tests/integration'))
spec = importlib.util.spec_from_file_location('smoke_fixture', ROOT / 'tests/integration/smoke.py')
smoke = importlib.util.module_from_spec(spec)
spec.loader.exec_module(smoke)


class Clock:
    def __init__(self):
        self.now = 0

    def monotonic(self):
        return self.now

    def sleep(self, duration):
        self.now += duration


def response(body=None, url='http://127.0.0.1:12345/health/ready'):
    result = io.StringIO(json.dumps(body if body is not None else {'status': 'ready'}))
    result.status = 200
    result.geturl = lambda: url
    return result


class ReadinessTests(unittest.TestCase):
    def setUp(self):
        self.child = Mock()
        self.child.poll.return_value = None
        self.clock = Clock()
        self.origin = 'http://127.0.0.1:12345'
        self.opener = Mock()

    def wait(self, origin=None, timeout=60):
        with patch.object(smoke, 'time', self.clock), patch.object(smoke, 'listening_origin',
                side_effect=origin or (lambda _: self.origin)), patch.object(
                    smoke.urllib.request, 'build_opener', return_value=self.opener):
            return smoke.wait_ready(self.child, Path('owned-child.log'), timeout)

    def test_migrations_can_take_more_than_old_ten_second_window(self):
        seen_timeouts = []
        def open_ready(url, timeout):
            seen_timeouts.append(timeout)
            if len(seen_timeouts) == 1:
                raise urllib.error.HTTPError(url, 503, 'starting', {}, None)
            return response()
        self.opener.open.side_effect = open_ready
        result = self.wait(lambda _: None if self.clock.now < 12 else self.origin)
        self.assertEqual(result, self.origin)
        self.assertGreater(self.clock.now, 12)
        self.assertLess(self.clock.now, 60)
        self.assertEqual(len(seen_timeouts), 2)

    def test_no_other_server_probe_before_owned_listener_announcement(self):
        with self.assertRaisesRegex(RuntimeError, 'readiness timeout'):
            self.wait(lambda _: None, timeout=.25)
        self.opener.open.assert_not_called()
        self.assertAlmostEqual(self.clock.now, .25)

    def test_child_exit_before_or_during_probe_is_rejected(self):
        self.child.poll.return_value = 1
        with self.assertRaisesRegex(RuntimeError, 'API stopped'):
            self.wait()
        self.opener.open.assert_not_called()
        self.child.poll.side_effect = [None, 1]
        self.opener.open.return_value = response()
        with self.assertRaisesRegex(RuntimeError, 'stopped during readiness'):
            self.wait()

    def test_wrong_payload_and_redirected_origin_are_rejected(self):
        for body, url in [({'status': 'wrong'}, self.origin + '/health/ready'),
                          (['ready'], self.origin + '/health/ready'),
                          ({'status': 'ready'}, 'http://127.0.0.1:54321/health/ready')]:
            with self.subTest(body=body, url=url):
                self.opener.open.return_value = response(body, url)
                with self.assertRaisesRegex(RuntimeError, 'Unexpected API readiness'):
                    self.wait()

    def test_non503_http_is_not_hidden_as_retry(self):
        for status in (301, 401, 404, 500):
            self.opener.open.side_effect = urllib.error.HTTPError(self.origin, status, 'wrong', {}, None)
            with self.subTest(status=status), self.assertRaisesRegex(RuntimeError, f'HTTP {status}'):
                self.wait()
        self.assertIsNone(smoke._NoRedirect().redirect_request(None, None, 302, '', {}, 'http://elsewhere'))

    def test_network_timeouts_are_bounded_by_remaining_budget(self):
        def timeout(url, timeout):
            self.assertLessEqual(timeout, .25)
            self.clock.now += timeout
            raise TimeoutError('not ready')
        self.opener.open.side_effect = timeout
        with self.assertRaisesRegex(RuntimeError, 'readiness timeout'):
            self.wait(timeout=.25)
        self.assertAlmostEqual(self.clock.now, .25)

    def test_only_owned_child_is_killed_after_termination_timeout(self):
        self.child.wait.side_effect = [subprocess.TimeoutExpired('fixture', .1), 0]
        smoke.stop_child(self.child, timeout=.1)
        self.child.terminate.assert_called_once_with()
        self.child.kill.assert_called_once_with()
        self.assertEqual(self.child.wait.call_count, 2)
        exited = Mock()
        exited.poll.return_value = 0
        smoke.stop_child(exited)
        exited.terminate.assert_not_called()
        exited.kill.assert_not_called()

    def test_real_owned_http_child_retries_503_then_becomes_ready(self):
        script = """
import http.server, json, time
class Handler(http.server.BaseHTTPRequestHandler):
    attempts = 0
    def do_GET(self):
        Handler.attempts += 1
        ready = Handler.attempts > 1
        self.send_response(200 if ready else 503)
        self.send_header('Content-Type', 'application/json')
        self.end_headers()
        self.wfile.write(json.dumps({'status': 'ready' if ready else 'starting'}).encode())
    def log_message(self, *args):
        pass
server = http.server.HTTPServer(('127.0.0.1', 0), Handler)
time.sleep(.05)
print(json.dumps({'Category': 'Microsoft.Hosting.Lifetime', 'EventId': 14,
                  'State': {'address': 'http://127.0.0.1:' + str(server.server_port)}}), flush=True)
server.serve_forever()
"""
        with tempfile.TemporaryDirectory() as directory:
            logpath = Path(directory) / 'child.log'
            with logpath.open('w') as log:
                child = subprocess.Popen([sys.executable, '-u', '-c', script], stdout=log, stderr=log)
                try:
                    self.assertRegex(smoke.wait_ready(child, logpath, timeout=5),
                                     r'^http://127\.0\.0\.1:[0-9]+$')
                finally:
                    smoke.stop_child(child, timeout=1)
            self.assertIsNotNone(child.poll())

    def test_origin_requires_complete_owned_loopback_listen_event(self):
        with tempfile.TemporaryDirectory() as directory:
            log = Path(directory) / 'child.log'
            entries = [
                {'Category': 'Other', 'EventId': 14, 'State': {'address': self.origin}},
                {'Category': 'Microsoft.Hosting.Lifetime', 'EventId': 14, 'State': {}},
                {'Category': 'Microsoft.Hosting.Lifetime', 'EventId': 14, 'State': {'address': 'http://127.0.0.1:99999'}},
            ]
            log.write_text('\n'.join(map(json.dumps, entries)) + '\n')
            self.assertIsNone(smoke.listening_origin(log))
            good = {'Category': 'Microsoft.Hosting.Lifetime', 'EventId': 14, 'State': {'address': self.origin}}
            with log.open('a') as stream:
                stream.write(json.dumps(good))
            self.assertIsNone(smoke.listening_origin(log))
            with log.open('a') as stream:
                stream.write('\n')
            self.assertEqual(smoke.listening_origin(log), self.origin)


if __name__ == '__main__':
    unittest.main()
