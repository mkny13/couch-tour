#!/usr/bin/env python3
"""Headless tests for expand_in_app_report.py (no network, no SDK needed)."""
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(__file__))
import expand_in_app_report as e  # noqa: E402


class ShouldExpand(unittest.TestCase):
    def test_owner_report_expands(self):
        self.assertTrue(e.should_expand(["type:bug", "in-app:owner"], "SSIA"))

    def test_report_without_owner_label_is_left_alone(self):
        # Anyone can file through the app; only the owner's group may reach the model and Mahler.
        self.assertFalse(e.should_expand(["type:bug"], "SSIA"))

    def test_already_expanded_is_not_expanded_twice(self):
        self.assertFalse(e.should_expand(["in-app:owner"], "x\n" + e.MARKER))


class ComposeBody(unittest.TestCase):
    def test_keeps_original_report_verbatim_after_the_rewrite(self):
        original = "**Describe the bug**\nSSIA\n\n## Log\n```\nline\n```\n\n**Escape cause**\n"
        body = e.compose_body("## Problem\nFavorites fail.", original)
        self.assertTrue(body.startswith("## Problem\nFavorites fail."))
        self.assertIn("## Original in-app report\n\n" + original.strip(), body)
        self.assertIn(e.MARKER, body)
        # The rewritten body must not re-trigger itself.
        self.assertFalse(e.should_expand(["in-app:owner"], body))


class UserMessage(unittest.TestCase):
    def test_wraps_report_and_file_list(self):
        msg = e.build_user_message("t", "b", "app/src/main/Foo.kt")
        self.assertIn("<report_title>t</report_title>", msg)
        self.assertIn("<report_body>\nb\n</report_body>", msg)
        self.assertIn("app/src/main/Foo.kt", msg)


if __name__ == "__main__":
    unittest.main()
