"""Regression controls for pre-navigation Mobile Safari WebDriver startup."""
import json
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Thread
from subprocess import TimeoutExpired
from unittest import TestCase, main
from unittest.mock import patch

from safari import SafariSession, SafariWebDriverError


def inspector_timeout():
    return SafariWebDriverError("session not created", "waiting for its RWIApplication to appear")


class StartupTest(TestCase):
    @patch("safari.run", side_effect=TimeoutExpired(["xcrun", "simctl", "launch"], 60))
    @patch.object(SafariSession, "command")
    def test_timed_out_launch_still_attempts_one_webdriver_session(self, command, launch):
        command.side_effect = [inspector_timeout(), {"sessionId": "ready"}]
        session = SafariSession("fixture", "simulator-id")
        self.assertEqual(session.identifier, "ready")
        self.assertEqual(command.call_count, 2)
        self.assertEqual(command.call_args_list[0], command.call_args_list[1])
        launch.assert_called_once_with(["xcrun", "simctl", "launch", "--terminate-running-process",
                                        "simulator-id", "com.apple.mobilesafari"], check=True, timeout=60)

    @patch("safari.run", side_effect=TimeoutExpired(["xcrun", "simctl", "launch"], 60))
    @patch.object(SafariSession, "command")
    def test_repeated_inspector_timeout_fails(self, command, launch):
        command.side_effect = [inspector_timeout(), inspector_timeout()]
        with self.assertRaises(SafariWebDriverError):
            SafariSession("fixture", "simulator-id")
        self.assertEqual(command.call_count, 2)
        launch.assert_called_once()

    @patch("safari.run")
    @patch.object(SafariSession, "command")
    def test_other_session_error_fails_without_relaunch(self, command, launch):
        command.side_effect = SafariWebDriverError("invalid argument", "invalid capabilities")
        with self.assertRaises(SafariWebDriverError):
            SafariSession("fixture", "simulator-id")
        command.assert_called_once()
        launch.assert_not_called()


@contextmanager
def webdriver_script(replies):
    requests = []

    class Handler(BaseHTTPRequestHandler):
        def handle_command(self):
            body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
            requests.append((self.command, self.path, json.loads(body) if body else None))
            status, value = replies[len(requests) - 1]
            data = json.dumps({"value": value}).encode()
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        do_GET = do_POST = do_DELETE = handle_command

        def log_message(self, *_):
            pass

    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        thread = Thread(target=server.serve_forever)
        thread.start()
        try:
            yield f"http://127.0.0.1:{server.server_port}", requests
        finally:
            server.shutdown()
            thread.join()


class InitialNavigationTest(TestCase):
    created = (200, {"sessionId": "first"})
    failed = (500, {"error": "unknown error", "message": "navigation failed"})
    gone = (404, {"error": "invalid session id", "message": ""})

    def test_confirmed_lost_session_repeats_only_initial_navigation(self):
        with webdriver_script([self.created, self.failed, self.gone, (200, {"sessionId": "next"}),
                               (200, None), (200, None)]) as (url, requests):
            session = SafariSession(url, "device")
            session.open_guide("https://127.0.0.1:1234/app/")
            session.close()
        self.assertEqual([(m, p) for m, p, _ in requests], [
            ("POST", "/session"), ("POST", "/session/first/url"), ("GET", "/session/first/url"),
            ("POST", "/session"), ("POST", "/session/next/url"), ("DELETE", "/session/next")])
        self.assertEqual(requests[0][2], requests[3][2])
        self.assertEqual(requests[1][2], requests[4][2])

    def test_live_session_preserves_navigation_failure(self):
        with webdriver_script([self.created, self.failed, (200, "about:blank")]) as (url, requests):
            with self.assertRaisesRegex(SafariWebDriverError, "navigation failed"):
                SafariSession(url, "device").open_guide("https://localhost/app/")
            self.assertEqual(len(requests), 3)

    def test_second_failure_propagates_even_if_cleanup_reports_missing_session(self):
        with webdriver_script([self.created, self.gone, (200, {"sessionId": "next"}),
                               self.failed, self.gone]) as (url, requests):
            session = SafariSession(url, "device")
            with self.assertRaisesRegex(SafariWebDriverError, "navigation failed"):
                try:
                    session.open_guide("https://localhost/app/")
                finally:
                    session.close()
            self.assertEqual(len(requests), 5)


if __name__ == "__main__":
    main()
