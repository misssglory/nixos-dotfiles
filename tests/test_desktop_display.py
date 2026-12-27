"""Run with python3 -m unittest discover -s tests -p test_desktop_display.py."""
import importlib.util
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch

spec = importlib.util.spec_from_file_location(
    "desktop_display", Path(__file__).resolve().parents[1] / "scripts/desktop-display.py"
)
display = importlib.util.module_from_spec(spec)
spec.loader.exec_module(display)


class TemperatureTests(unittest.TestCase):
    def setUp(self):
        self.tempdir = tempfile.TemporaryDirectory()
        self.addCleanup(self.tempdir.cleanup)
        self.directory = Path(self.tempdir.name)
        self.apply = Mock()

    def test_existing_state_is_preserved_and_adjusted(self):
        display.persist_temperature(self.directory, 3200)
        self.assertEqual(display.change_temperature(
            self.directory, "warmer", apply=self.apply), 3100)
        self.apply.assert_called_once_with(3100)
        self.assertEqual(display.read_temperature(self.directory), 3100)

    def test_bounds_and_identity(self):
        display.change_temperature(self.directory, "set", 200, apply=self.apply)
        self.assertEqual(display.read_temperature(self.directory), 1000)
        display.change_temperature(self.directory, "reset", apply=self.apply)
        self.assertEqual(display.read_temperature(self.directory), 6500)
        self.assertEqual(display.ipc_command(6500),
                         ["hyprctl", "hyprsunset", "identity"])
        self.assertEqual(display.ipc_command(3000),
                         ["hyprctl", "hyprsunset", "temperature", "3000"])

    def test_repeated_reset_reapplies_identity(self):
        display.persist_temperature(self.directory, 6500)
        display.change_temperature(self.directory, "reset", apply=self.apply)
        self.apply.assert_called_once_with(6500)

    def test_failed_ipc_does_not_save_requested_temperature(self):
        display.persist_temperature(self.directory, 3200)
        self.apply.side_effect = RuntimeError("IPC rejected")
        with self.assertRaises(RuntimeError):
            display.change_temperature(self.directory, "warmer", apply=self.apply)
        self.assertEqual(display.read_temperature(self.directory), 3200)

    def test_no_state_defaults_to_3000(self):
        self.assertEqual(display.read_temperature(self.directory), 3000)

    def test_hyprctl_zero_status_error_is_not_success(self):
        with patch.object(display.subprocess, "run") as run, \
                patch.object(display.time, "sleep"):
            run.return_value.returncode = 0
            run.return_value.stdout = "unknown request"
            run.return_value.stderr = ""
            with self.assertRaises(RuntimeError):
                display.apply_temperature(3200)


class GestureTests(unittest.TestCase):
    def test_first_event_is_accepted(self):
        self.assertTrue(display.accepts_scroll(None, "temperature", "up", 10))

    def test_other_field_is_blocked_until_quiet(self):
        last = {"control": "brightness", "direction": "up",
                "at": 10.0, "applied_at": 10.0}
        self.assertFalse(display.accepts_scroll(last, "temperature", "up", 10.2))
        self.assertTrue(display.accepts_scroll(last, "temperature", "up", 10.4))

    def test_fast_repeat_and_reverse_are_throttled(self):
        last = {"control": "temperature", "direction": "up",
                "at": 10.0, "applied_at": 10.0}
        self.assertFalse(display.accepts_scroll(last, "temperature", "up", 10.02))
        self.assertTrue(display.accepts_scroll(last, "temperature", "up", 10.1))
        self.assertFalse(display.accepts_scroll(last, "temperature", "down", 10.1))
        self.assertTrue(display.accepts_scroll(last, "temperature", "down", 10.2))

    def test_cross_field_input_extends_gesture_ownership(self):
        with tempfile.TemporaryDirectory() as runtime, tempfile.TemporaryDirectory() as state:
            runtime, state = Path(runtime), Path(state)
            # One hardware brightness action, then multiple attempts to cross
            # over into the Kelvin field in the same gesture.
            with patch.object(display.subprocess, "run") as run, \
                    patch.object(display, "change_temperature") as change, \
                    patch.object(display.time, "monotonic",
                                 side_effect=[10.0, 10.0, 10.2, 10.4, 10.8, 10.8]):
                display.scroll(runtime, state, "brightness", "up")
                display.scroll(runtime, state, "temperature", "up")
                display.scroll(runtime, state, "temperature", "up")
                display.scroll(runtime, state, "temperature", "up")
                run.assert_called_once()
                change.assert_called_once_with(state, "cooler")
                self.assertEqual(run.call_args.args[0],
                                 ["brightnessctl", "-c", "backlight", "-n1", "set", "1%+"])


if __name__ == "__main__":
    unittest.main()
