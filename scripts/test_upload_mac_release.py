#!/usr/bin/env python3
"""Tests for scripts/upload_mac_release.py (#1221).

Stdlib unittest, no network, no authenticated gh calls:
    python3 scripts/test_upload_mac_release.py
"""

import io
import subprocess
import unittest
from contextlib import redirect_stderr, redirect_stdout
from unittest import mock

import upload_mac_release


def _completed(args, returncode=0, stdout="", stderr=""):
    return subprocess.CompletedProcess(args=args, returncode=returncode, stdout=stdout, stderr=stderr)


class UploadMacReleaseTests(unittest.TestCase):
    def test_immediate_upload_when_release_exists(self):
        calls = []

        def fake_run(args, **kwargs):
            calls.append(args)
            return _completed(args, returncode=0)

        sleep_mock = mock.Mock()
        with mock.patch.object(upload_mac_release.subprocess, "run", side_effect=fake_run), \
             mock.patch.object(upload_mac_release.time, "sleep", sleep_mock):
            rc = upload_mac_release.upload_with_wait("v0.109", "CouchTourBeta-v0.109.zip", timeout=60, interval=15)

        self.assertEqual(rc, 0)
        sleep_mock.assert_not_called()
        self.assertEqual(calls, [
            ["gh", "release", "view", "v0.109"],
            ["gh", "release", "upload", "v0.109", "CouchTourBeta-v0.109.zip", "--clobber"],
        ])

    def test_retry_then_upload_when_release_appears(self):
        calls = []
        view_attempts = {"count": 0}

        def fake_run(args, **kwargs):
            calls.append(args)
            if args[:3] == ["gh", "release", "view"]:
                view_attempts["count"] += 1
                if view_attempts["count"] < 3:
                    return _completed(args, returncode=1, stderr="release not found")
                return _completed(args, returncode=0)
            return _completed(args, returncode=0)

        clock = {"now": 0.0}

        def fake_monotonic():
            return clock["now"]

        def fake_sleep(secs):
            clock["now"] += secs

        sleep_mock = mock.Mock(side_effect=fake_sleep)
        with mock.patch.object(upload_mac_release.subprocess, "run", side_effect=fake_run), \
             mock.patch.object(upload_mac_release.time, "monotonic", side_effect=fake_monotonic), \
             mock.patch.object(upload_mac_release.time, "sleep", sleep_mock), \
             redirect_stdout(io.StringIO()):
            rc = upload_mac_release.upload_with_wait("v0.109", "CouchTourBeta-v0.109.zip", timeout=60, interval=15)

        self.assertEqual(rc, 0)
        self.assertEqual(view_attempts["count"], 3)
        self.assertEqual(sleep_mock.call_count, 2)
        self.assertEqual(calls[-1], ["gh", "release", "upload", "v0.109", "CouchTourBeta-v0.109.zip", "--clobber"])

    def test_timeout_exits_nonzero_with_error(self):
        calls = []

        def fake_run(args, **kwargs):
            calls.append(args)
            return _completed(args, returncode=1, stderr="release not found")

        clock = {"now": 0.0}

        def fake_monotonic():
            return clock["now"]

        def fake_sleep(secs):
            clock["now"] += secs

        err_buf = io.StringIO()
        with mock.patch.object(upload_mac_release.subprocess, "run", side_effect=fake_run), \
             mock.patch.object(upload_mac_release.time, "monotonic", side_effect=fake_monotonic), \
             mock.patch.object(upload_mac_release.time, "sleep", side_effect=fake_sleep), \
             redirect_stdout(io.StringIO()), \
             redirect_stderr(err_buf):
            rc = upload_mac_release.upload_with_wait("v0.109", "CouchTourBeta-v0.109.zip", timeout=30, interval=15)

        self.assertNotEqual(rc, 0)
        self.assertIn("v0.109", err_buf.getvalue())
        self.assertIn("release not found", err_buf.getvalue())
        self.assertFalse(any(c[:3] == ["gh", "release", "upload"] for c in calls))

    def test_upload_failure_exits_nonzero_with_error(self):
        def fake_run(args, **kwargs):
            if args[:3] == ["gh", "release", "view"]:
                return _completed(args, returncode=0)
            return _completed(args, returncode=1, stderr="HTTP 500: upload failed")

        err_buf = io.StringIO()
        with mock.patch.object(upload_mac_release.subprocess, "run", side_effect=fake_run), \
             redirect_stderr(err_buf):
            rc = upload_mac_release.upload_with_wait("v0.109", "CouchTourBeta-v0.109.zip", timeout=60, interval=15)

        self.assertNotEqual(rc, 0)
        self.assertIn("upload failed", err_buf.getvalue())


if __name__ == "__main__":
    unittest.main()
