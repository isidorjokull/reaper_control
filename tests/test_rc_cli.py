"""Unit tests for the rc CLI. Run with:  python3 -m unittest discover -s tests

These exercise everything that does not need a live REAPER: the spool protocol,
OSC encoding, result handling, and web-response parsing. Integration against a
running REAPER lives in tests/integration.sh.
"""

import importlib.util
import json
import os
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path


def load_rc(root: Path):
    """Import bin/rc (which has no .py extension) with the spool pointed at a
    temp directory, so tests never touch the real ~/.reaper_control."""
    os.environ["REAPER_CONTROL_ROOT"] = str(root)
    path = Path(__file__).resolve().parent.parent / "bin" / "rc"
    spec = importlib.util.spec_from_loader(
        "rc_cli", importlib.machinery.SourceFileLoader("rc_cli", str(path))
    )
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class SpoolTestCase(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.rc = load_rc(self.root)

    def tearDown(self):
        self.tmp.cleanup()


class TestJobIds(SpoolTestCase):
    def test_ids_are_unique(self):
        ids = {self.rc.new_job_id() for _ in range(500)}
        self.assertEqual(len(ids), 500)

    def test_ids_sort_chronologically(self):
        first = self.rc.new_job_id()
        time.sleep(0.01)
        second = self.rc.new_job_id()
        # The bridge relies on plain filename sort being FIFO order.
        self.assertLess(first, second)


class TestSubmit(SpoolTestCase):
    def test_job_lands_as_visible_lua_file(self):
        job_id = self.rc.submit("return 1")
        path = self.rc.JOBS / f"{job_id}.lua"
        self.assertTrue(path.exists())
        self.assertEqual(path.read_text(), "return 1")

    def test_no_temp_files_left_behind(self):
        self.rc.submit("return 1")
        leftovers = [p.name for p in self.rc.JOBS.iterdir() if p.name.startswith(".")]
        self.assertEqual(leftovers, [])

    def test_headers_are_prepended(self):
        job_id = self.rc.submit("return 1", desc="Rename stuff", readonly=True, backup=False)
        body = (self.rc.JOBS / f"{job_id}.lua").read_text()
        self.assertIn("-- @desc: Rename stuff", body)
        self.assertIn("-- @readonly: true", body)
        self.assertIn("-- @backup: false", body)
        self.assertTrue(body.rstrip().endswith("return 1"))

    def test_no_headers_when_defaults(self):
        job_id = self.rc.submit("return 1")
        self.assertEqual((self.rc.JOBS / f"{job_id}.lua").read_text(), "return 1")

    def test_utf8_survives_round_trip(self):
        job_id = self.rc.submit('return "Spøgelse"')
        body = (self.rc.JOBS / f"{job_id}.lua").read_text(encoding="utf-8")
        self.assertIn("Spøgelse", body)


class TestAwaitResult(SpoolTestCase):
    def _fake_bridge(self, job_id, envelope, delay=0.05):
        def worker():
            time.sleep(delay)
            self.rc.RESULTS.mkdir(parents=True, exist_ok=True)
            (self.rc.RESULTS / f"{job_id}.json").write_text(json.dumps(envelope))
        threading.Thread(target=worker, daemon=True).start()

    def test_returns_envelope(self):
        job_id = self.rc.submit("return 1")
        self._fake_bridge(job_id, {"ok": True, "value": 42})
        self.assertEqual(self.rc.await_result(job_id, timeout=3)["value"], 42)

    def test_consumes_the_result_file(self):
        job_id = self.rc.submit("return 1")
        self._fake_bridge(job_id, {"ok": True, "value": 1})
        self.rc.await_result(job_id, timeout=3)
        # Leaving results on disk would grow without bound over a long session.
        self.assertFalse((self.rc.RESULTS / f"{job_id}.json").exists())

    def test_timeout_mentions_missing_bridge(self):
        job_id = self.rc.submit("return 1")
        with self.assertRaises(self.rc.RcError) as ctx:
            self.rc.await_result(job_id, timeout=0.2)
        self.assertIn("not running", str(ctx.exception))

    def test_timeout_withdraws_the_job(self):
        job_id = self.rc.submit("return 1")
        with self.assertRaises(self.rc.RcError):
            self.rc.await_result(job_id, timeout=0.2)
        # An abandoned job must not execute later against a changed project.
        self.assertFalse((self.rc.JOBS / f"{job_id}.lua").exists())

    def test_corrupt_result_is_reported(self):
        job_id = self.rc.submit("return 1")
        self.rc.RESULTS.mkdir(parents=True, exist_ok=True)
        (self.rc.RESULTS / f"{job_id}.json").write_text("{not json")
        with self.assertRaises(self.rc.RcError) as ctx:
            self.rc.await_result(job_id, timeout=1)
        self.assertIn("unreadable", str(ctx.exception))


class TestStatus(SpoolTestCase):
    def _write_status(self, ts):
        self.rc.ROOT.mkdir(parents=True, exist_ok=True)
        self.rc.STATUS.write_text(json.dumps({"ok": True, "ts": ts, "project": "x"}))

    def test_missing_status(self):
        self.assertIsNone(self.rc.read_status())

    def test_fresh_status_is_alive(self):
        self._write_status(time.time())
        self.assertTrue(self.rc.read_status()["alive"])

    def test_old_status_is_dead(self):
        self._write_status(time.time() - 3600)
        self.assertFalse(self.rc.read_status()["alive"])

    def test_require_bridge_raises_when_absent(self):
        with self.assertRaises(self.rc.RcError):
            self.rc.require_bridge()

    def test_require_bridge_distinguishes_stale(self):
        self._write_status(time.time() - 3600)
        with self.assertRaises(self.rc.RcError) as ctx:
            self.rc.require_bridge()
        self.assertIn("stale", str(ctx.exception))


class TestOsc(SpoolTestCase):
    def test_padding_always_adds_a_null(self):
        # OSC requires at least one trailing null even at an exact boundary.
        self.assertEqual(self.rc.osc_pad(b"abcd"), b"abcd\0\0\0\0")
        self.assertEqual(self.rc.osc_pad(b"abc"), b"abc\0")

    def test_address_only_message(self):
        msg = self.rc.osc_message("/play", [])
        self.assertEqual(msg, b"/play\0\0\0" + b",\0\0\0")
        self.assertEqual(len(msg) % 4, 0)

    def test_int_argument(self):
        msg = self.rc.osc_message("/action", [40044])
        self.assertIn(b",i", msg)
        self.assertTrue(msg.endswith((40044).to_bytes(4, "big")))

    def test_float_argument(self):
        msg = self.rc.osc_message("/track/1/volume", [0.5])
        self.assertIn(b",f", msg)
        self.assertEqual(len(msg) % 4, 0)

    def test_string_argument(self):
        msg = self.rc.osc_message("/track/1/name", ["RK"])
        self.assertIn(b",s", msg)
        self.assertIn(b"RK", msg)
        self.assertEqual(len(msg) % 4, 0)

    def test_bool_uses_type_tag_only(self):
        # T and F carry no payload; the message must not grow.
        self.assertEqual(len(self.rc.osc_message("/x", [True])), len(b"/x\0\0" + b",T\0\0"))

    def test_arg_coercion(self):
        self.assertEqual(self.rc.coerce_osc_arg("5"), 5)
        self.assertEqual(self.rc.coerce_osc_arg("1.5"), 1.5)
        self.assertEqual(self.rc.coerce_osc_arg("true"), True)
        self.assertEqual(self.rc.coerce_osc_arg("hello"), "hello")


class TestWebParsing(SpoolTestCase):
    def test_parses_tab_separated_rows(self):
        rows = self.rc.parse_web_table("TRACK\t1\tRK\t132\n\nTRACK\t2\tSynge\t4\n")
        self.assertEqual(len(rows), 2)
        self.assertEqual(rows[0][2], "RK")

    def test_handles_empty_response(self):
        self.assertEqual(self.rc.parse_web_table(""), [])


class TestEmit(SpoolTestCase):
    def test_success_exit_code(self):
        self.assertEqual(self.rc.emit({"ok": True, "value": [1, 2]}), 0)

    def test_failure_exit_code(self):
        self.assertEqual(self.rc.emit({"ok": False, "error": "boom"}), 1)


class TestParser(SpoolTestCase):
    def test_eval_defaults(self):
        args = self.rc.build_parser().parse_args(["eval", "return 1"])
        self.assertEqual(args.source, "return 1")
        self.assertFalse(args.readonly)

    def test_readonly_flag(self):
        args = self.rc.build_parser().parse_args(["eval", "return 1", "--readonly"])
        self.assertTrue(args.readonly)

    def test_command_required(self):
        with self.assertRaises(SystemExit):
            self.rc.build_parser().parse_args([])


if __name__ == "__main__":
    unittest.main()
