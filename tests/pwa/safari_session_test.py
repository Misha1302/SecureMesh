"""Regression controls for pre-navigation Mobile Safari WebDriver startup."""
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


if __name__ == "__main__":
    main()
