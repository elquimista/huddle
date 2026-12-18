#!/usr/bin/env python3
"""Tests for the release and build scripts in Scripts/, which run on CI where a mistake ships.

  python3 -I -B Tests/scripts/test_scripts.py
"""
import base64
import hashlib
import importlib.util
import os
import re
import subprocess
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET

sys.dont_write_bytecode = True
SCRIPTS = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "Scripts")
SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


def load(name):
    """A script as a module (their names have hyphens, so not by import)."""
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), os.path.join(SCRIPTS, name))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


release_notes = load("release-notes.py")
appcast = load("appcast.py")
csp = load("element-call-csp.py")


class ReleaseNotesTests(unittest.TestCase):
    def test_title_and_notes(self):
        title, notes = release_notes.parse(
            "Huddle 1.4.4: faster and safer\n\nThis update makes long\nconversations quicker.\n\n"
            "- Pictures too large\n  wait for a click.\n- Drafts are encrypted.\n")
        self.assertEqual(title, "Huddle 1.4.4: faster and safer")
        self.assertEqual(notes, "This update makes long conversations quicker.\n\n"
                                "- Pictures too large wait for a click.\n- Drafts are encrypted.")

    def test_trailers_and_signatures_are_left_out(self):
        _, notes = release_notes.parse(
            "Title\n\nWhat's new.\n\nCo-Authored-By: Claude <noreply@anthropic.com>\nSigned-off-by: Someone <a@b.c>\n"
            "-----BEGIN PGP SIGNATURE-----\nabc\n-----END PGP SIGNATURE-----\n")
        self.assertEqual(notes, "What's new.")

    def test_a_closing_paragraph_that_isnt_a_trailer_stays(self):
        _, notes = release_notes.parse("Title\n\nWhat's new.\n\nNote: macOS 14 or later.\n")
        self.assertEqual(notes, "What's new.\n\nNote: macOS 14 or later.")

    def test_no_message(self):
        self.assertEqual(release_notes.parse(""), ("", ""))
        self.assertEqual(release_notes.parse("Only a title\n"), ("Only a title", ""))


class AppcastTests(unittest.TestCase):
    def test_notes_as_html(self):
        self.assertEqual(appcast.notes_html("Intro <with> & stuff.\n\n- One\n- Two's"),
                         "<p>Intro &lt;with&gt; &amp; stuff.</p><ul><li>One</li><li>Two&#x27;s</li></ul>")

    def test_an_entry_for_one_line_of_releases(self):
        with tempfile.TemporaryDirectory() as folder:
            path = os.path.join(folder, "appcast.xml")
            common = ["--url", "https://example.org/Huddle.zip", "--length", "123", "--signature", "c2ln"]

            def notes(text):
                file = os.path.join(folder, f"notes-{len(text)}.md")
                with open(file, "w", encoding="utf-8") as f:
                    f.write(text)
                return file

            subprocess.run([sys.executable, "-I", "-B", os.path.join(SCRIPTS, "appcast.py"), path, "--version", "1.4.4",
                            "--build", "1150", "--notes", notes("Faster.\n\n- One")] + common, check=True, capture_output=True)
            subprocess.run([sys.executable, "-I", "-B", os.path.join(SCRIPTS, "appcast.py"), path, "--version", "0.13.14",
                            "--build", "150", "--minimum-system", "13.0", "--maximum-system", "13.99",
                            "--notes", notes("For macOS 13.")] + common, check=True, capture_output=True)
            items = {item.findtext("title"): item for item in ET.parse(path).getroot().iter("item")}
            main, legacy = items["Huddle 1.4.4"], items["Huddle 0.13.14"]
            self.assertEqual(main.findtext(SPARKLE + "version"), "1150")
            self.assertEqual(main.findtext(SPARKLE + "minimumSystemVersion"), "14.0")
            self.assertIsNone(main.find(SPARKLE + "maximumSystemVersion"))
            self.assertEqual(main.findtext("description"), "<p>Faster.</p><ul><li>One</li></ul>")
            self.assertEqual(legacy.findtext(SPARKLE + "minimumSystemVersion"), "13.0")
            self.assertEqual(legacy.findtext(SPARKLE + "maximumSystemVersion"), "13.99")
            self.assertEqual(main.find("enclosure").get(SPARKLE + "edSignature"), "c2ln")


class ElementCallPolicyTests(unittest.TestCase):
    PAGE = ('<!doctype html><html lang="en"><head><meta charset="UTF-8"><title>Element Call</title>'
            '<script>window.global = window;</script><script>if (!x) { y(); }</script>'
            '<script type="module" crossorigin src="./assets/index.js"></script></head><body></body></html>')

    def run_on(self, page):
        with tempfile.NamedTemporaryFile("w", suffix=".html", delete=False, encoding="utf-8") as f:
            f.write(page)
        try:
            result = subprocess.run([sys.executable, "-I", "-B", os.path.join(SCRIPTS, "element-call-csp.py"), f.name],
                                    capture_output=True, text=True)
            return result, open(f.name, encoding="utf-8").read()
        finally:
            os.unlink(f.name)

    def policy(self, page):
        return re.search(r'http-equiv="Content-Security-Policy" content="([^"]*)"', page).group(1)

    def test_the_policy_comes_before_any_script(self):
        result, page = self.run_on(self.PAGE)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertLess(page.index("Content-Security-Policy"), page.index("<script"))
        self.assertLess(page.index('<meta charset="UTF-8">'), page.index("Content-Security-Policy"))

    def test_only_the_pages_own_scripts_run(self):
        _, page = self.run_on(self.PAGE)
        directives = dict(part.strip().split(" ", 1) for part in self.policy(page).split(";"))
        self.assertEqual(directives["default-src"], "'none'")
        for inline in ("window.global = window;", "if (!x) { y(); }"):
            digest = base64.b64encode(hashlib.sha256(inline.encode()).digest()).decode()
            self.assertIn(f"'sha256-{digest}'", directives["script-src"])
        self.assertNotIn("https:", directives["script-src"])
        self.assertNotIn("'unsafe-inline'", directives["script-src"])
        self.assertNotIn("'unsafe-eval'", directives["script-src"])
        for none in ("frame-src", "object-src", "base-uri", "form-action"):
            self.assertEqual(directives[none], "'none'", none)
        # HTTPS anywhere; plain HTTP only to this Mac.
        connect = directives["connect-src"].split()
        self.assertIn("https:", connect)
        self.assertNotIn("http:", connect)
        self.assertTrue(all(s.startswith(("http://localhost", "ws://localhost", "http://127.0.0.1", "ws://127.0.0.1"))
                            for s in connect if s.startswith(("http://", "ws://"))))

    def test_a_page_with_a_policy_already_stops_the_build(self):
        _, once = self.run_on(self.PAGE)
        result, _ = self.run_on(once)
        self.assertNotEqual(result.returncode, 0)

    def test_a_page_without_a_head_stops_the_build(self):
        result, _ = self.run_on("<html><body><script>x()</script></body></html>")
        self.assertNotEqual(result.returncode, 0)


class SiteBuildTests(unittest.TestCase):
    def _load_site_build(self):
        path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "site", "build.py")
        spec = importlib.util.spec_from_file_location("site_build", path)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        return module

    def test_multiple_older_macos_lines_and_release_navigation(self):
        site_build = self._load_site_build()
        repo = "elquimista/huddle-releases"
        items = []
        # 8 main-line releases (macOS 14+) so both expanded and compact earlier rows are exercised
        for i in range(8):
            ver = f"1.{10 - i}.0"
            bld = 1245 - i
            items.append(
                f"<item><title>Huddle {ver}</title>"
                f"<pubDate>Thu, 17 Dec 2026 12:00:00 +0000</pubDate>"
                f"<sparkle:version>{bld}</sparkle:version>"
                f"<sparkle:shortVersionString>{ver}</sparkle:shortVersionString>"
                f"<sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>"
                f"<description>&lt;p&gt;Changes in {ver}.&lt;/p&gt;</description>"
                f'<enclosure url="https://github.com/{repo}/releases/download/v{ver}/Huddle-{ver}.zip" length="50000000" type="application/octet-stream"/></item>'
            )
        # macOS 13 Ventura (build 238) and macOS 12 Monterey (higher build 239)
        items.append(
            f"<item><title>Huddle 0.13.21</title>"
            f"<pubDate>Thu, 17 Dec 2026 12:00:00 +0000</pubDate>"
            f"<sparkle:version>238</sparkle:version>"
            f"<sparkle:shortVersionString>0.13.21</sparkle:shortVersionString>"
            f"<sparkle:minimumSystemVersion>13.0</sparkle:minimumSystemVersion>"
            f"<sparkle:maximumSystemVersion>13.99</sparkle:maximumSystemVersion>"
            f"<description>&lt;p&gt;Ventura build.&lt;/p&gt;</description>"
            f'<enclosure url="https://github.com/{repo}/releases/download/v0.13.21/Huddle-0.13.21.zip" length="50000000" type="application/octet-stream"/></item>'
        )
        items.append(
            f"<item><title>Huddle 0.12.1</title>"
            f"<pubDate>Thu, 17 Dec 2026 12:00:00 +0000</pubDate>"
            f"<sparkle:version>239</sparkle:version>"
            f"<sparkle:shortVersionString>0.12.1</sparkle:shortVersionString>"
            f"<sparkle:minimumSystemVersion>12.0</sparkle:minimumSystemVersion>"
            f"<sparkle:maximumSystemVersion>12.99</sparkle:maximumSystemVersion>"
            f"<description>&lt;p&gt;Monterey build.&lt;/p&gt;</description>"
            f'<enclosure url="https://github.com/{repo}/releases/download/v0.12.1/Huddle-0.12.1.zip" length="50000000" type="application/octet-stream"/></item>'
        )
        xml_bytes = (
            '<?xml version="1.0" encoding="utf-8"?>'
            '<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">'
            f"<channel>{''.join(items)}</channel></rss>"
        ).encode("utf-8")

        currents, older_lines = site_build.pick_releases(xml_bytes, repo)
        self.assertEqual(currents[0].version, "1.10.0")
        self.assertEqual([m for m, _ in older_lines], [13, 12])
        self.assertEqual(older_lines[0][1][0].version, "0.13.21")
        self.assertEqual(older_lines[1][1][0].version, "0.12.1")

        chips, toc, history, older_html = site_build.build_releases_page_parts(
            currents, older_lines, {}, f"https://github.com/{repo}/releases"
        )
        self.assertIn("#macos-13", chips)
        self.assertIn("#macos-12", chips)
        self.assertIn("#earlier", chips)
        self.assertIn("macOS 13 Ventura", older_html)
        self.assertIn("macOS 12 Monterey", older_html)
        self.assertIn('id="earlier"', history)
        self.assertIn('class="release-compact"', history)
        self.assertIn("#macos-13", toc)
        self.assertIn("#macos-12", toc)


if __name__ == "__main__":
    unittest.main()
