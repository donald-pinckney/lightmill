#!/usr/bin/env python3
"""Tests for tools/changelog.py:  python3 tools/test_changelog.py"""
import datetime
import importlib.util
import io
import os
import tempfile
import unittest
from contextlib import redirect_stdout

spec = importlib.util.spec_from_file_location("changelog", os.path.join(os.path.dirname(__file__), "changelog.py"))
changelog = importlib.util.module_from_spec(spec)
spec.loader.exec_module(changelog)

FILE = """# Changelog

Intro.

## Unreleased

- New icon.
- A long entry that
  wraps onto a second line.

## 0.1.0-alpha.1 (2026-12-10)

- First build with `code`, **bold** and [a link](https://example.com).
- <script> stays text.
"""


class ChangelogTests(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        changelog.CHANGELOG = os.path.join(self.dir.name, "CHANGELOG.md")
        with open(changelog.CHANGELOG, "w") as f:
            f.write(FILE)

    def tearDown(self):
        self.dir.cleanup()

    def run_tool(self, *args):
        out = io.StringIO()
        with redirect_stdout(out):
            changelog.main(["changelog.py", *args])
        return out.getvalue()

    def test_parse_sections_and_wrapped_entries(self):
        _, sections = changelog.load()
        self.assertEqual([s["version"] for s in sections], [None, "0.1.0-alpha.1"])
        self.assertEqual(sections[0]["entries"], ["New icon.", "A long entry that wraps onto a second line."])
        self.assertEqual(sections[1]["date"], "2026-12-10")

    def test_notes(self):
        notes = self.run_tool("notes", "0.1.0-alpha.1")
        self.assertTrue(notes.startswith("- First build with `code`"))
        with self.assertRaises(SystemExit):
            self.run_tool("notes", "9.9.9")

    def test_release_moves_unreleased_and_keeps_an_empty_unreleased(self):
        self.run_tool("release", "0.1.0-alpha.2")
        _, sections = changelog.load()
        self.assertEqual([s["version"] for s in sections], [None, "0.1.0-alpha.2", "0.1.0-alpha.1"])
        self.assertEqual(sections[0]["entries"], [])
        self.assertEqual(sections[1]["date"], datetime.date.today().isoformat())
        self.assertIn("New icon.", self.run_tool("notes", "0.1.0-alpha.2"))
        self.run_tool("check")

    def test_release_refuses_nothing_to_release_and_duplicates(self):
        with self.assertRaises(SystemExit):
            self.run_tool("release", "0.1.0-alpha.1")
        self.run_tool("release", "0.1.0-alpha.2")
        with self.assertRaises(SystemExit):
            self.run_tool("release", "0.1.0-alpha.3")

    def test_malformed_files_are_refused(self):
        for bad in ["# C\n\n## 1.0\n- x\n",                          # no date
                    "# C\n\n## Unreleased\nnot a list item\n",         # stray text
                    "# C\n\n## 1.0.0 (2026-01-01)\n- x\n\n## Unreleased\n- y\n"]:  # Unreleased not first
            with self.subTest(bad=bad):
                with self.assertRaises(changelog.Malformed):
                    changelog.parse(bad)

    def test_the_real_changelog_parses(self):
        changelog.CHANGELOG = os.path.join(os.path.dirname(__file__), "..", "CHANGELOG.md")
        self.run_tool("check")


if __name__ == "__main__":
    unittest.main()
