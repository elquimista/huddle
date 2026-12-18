#!/usr/bin/env python3
"""Builds Huddle's website, with the newest releases' versions and downloads written in.

  site/build.py [--appcast <appcast.xml>] [--out <folder>]

The versions come from the appcast the app itself checks for updates (appcast.xml in the releases
repository, read through GitHub's API so a release published a moment ago is already there), or
from a local copy with --appcast. Of its releases, the site offers:

  - the newest one for current Macs: not in the beta channel, and with no maximumSystemVersion (the
    macOS 13 and macOS 12 lines' releases have one, 13.99 and 12.99, and are made after main's, so
    the appcast's first item is no guide);
  - and, for each older macOS line (grouped by minimumSystemVersion major, newest macOS first — e.g.
    macOS 13 Ventura, then macOS 12 Monterey), its newest stable release and recent history.

Every file in site/src is copied to the output folder (build/site by default). Text files have their
{{name}} placeholders filled in, HTML-escaped (a name ending in _html is put in as it is), and
{{#flag}}…{{/flag}} blocks kept only when the flag is set ({{^flag}} when it isn't), {{> part}}
replaced by src/_part.html (the navigation and footer every page shares), and {{root}} by the way
from the page to the top of the site. Files whose name starts with "_" aren't pages themselves:
parts, and the download page's template, written once for each release offered.

The release workflow's site job (.github/workflows/site.yml) runs this after every release.
"""
import argparse
import email.utils
import hashlib
import html
import html.parser
import json
import os
import re
import shutil
import sys
import urllib.error
import urllib.request
import xml.etree.ElementTree as ET
from collections import defaultdict

HERE = os.path.dirname(os.path.abspath(__file__))
SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
TEXT_FILES = (".html", ".css", ".txt", ".xml", ".json", ".webmanifest")
MACOS_NAMES = {11: "Big Sur", 12: "Monterey", 13: "Ventura", 14: "Sonoma", 15: "Sequoia", 26: "Tahoe"}
EXPANDED_CURRENT_RELEASES = 6
OLDER_LINE_HISTORY_LIMIT = 6


def fail(message):
    sys.exit(f"build.py: {message}")


def read_appcast(path, repo):
    if path:
        with open(path, "rb") as f:
            return f.read()
    # The API rather than raw.githubusercontent.com, whose copies can be minutes old.
    request = urllib.request.Request(
        f"https://api.github.com/repos/{repo}/contents/appcast.xml?ref=main",
        headers={"Accept": "application/vnd.github.raw", "User-Agent": "huddle-site-build"})
    # With the workflow's token where there is one, for its higher rate limit; without, if GitHub
    # won't take that token for another repository.
    token = os.environ.get("GITHUB_TOKEN")
    if token:
        authorized = urllib.request.Request(request.full_url, headers=dict(request.header_items()))
        authorized.add_header("Authorization", f"Bearer {token}")
        try:
            with urllib.request.urlopen(authorized, timeout=30) as response:
                return response.read()
        except urllib.error.HTTPError as error:
            if error.code not in (401, 403, 404):
                raise
    with urllib.request.urlopen(request, timeout=30) as response:
        return response.read()


def system_version(text):
    """"14.0" → (14, 0); None or junk → None."""
    try:
        return tuple(int(part) for part in text.split("."))
    except (AttributeError, ValueError):
        return None


class Release:
    def __init__(self, item, repo):
        self.version = item.findtext(f"{SPARKLE}shortVersionString") or ""
        self.build = int(item.findtext(f"{SPARKLE}version") or 0)
        self.channel = item.findtext(f"{SPARKLE}channel")
        self.minimum = system_version(item.findtext(f"{SPARKLE}minimumSystemVersion")) or (14, 0)
        self.maximum = system_version(item.findtext(f"{SPARKLE}maximumSystemVersion"))
        self.notes = item.findtext("description") or ""
        enclosure = item.find("enclosure")
        self.url = enclosure.get("url", "") if enclosure is not None else ""
        self.length = int(enclosure.get("length", 0)) if enclosure is not None else 0
        date = item.findtext("pubDate")
        self.date = email.utils.parsedate_to_datetime(date) if date else None
        # Only an archive of a release in the releases repository: the appcast is trusted to say
        # which version is newest, not to send people anywhere.
        match = re.fullmatch(rf"https://github\.com/{re.escape(repo)}/releases/download/([^/]+)/[^/]+\.zip", self.url)
        self.tag = match.group(1) if match else None
        self.valid = bool(re.fullmatch(r"\d+(\.\d+){1,3}", self.version) and self.tag and self.length > 0)

    @property
    def release_page(self):
        return self.url.split("/releases/download/")[0] + f"/releases/tag/{self.tag}"


def pick_releases(appcast, repo):
    """The stable releases for current Macs, and each older macOS line (newest macOS first)."""
    items = ET.fromstring(appcast).find("channel").findall("item")
    releases = [Release(item, repo) for item in items]
    stable = [r for r in releases if r.valid and not r.channel]
    current = [r for r in stable if r.maximum is None or r.maximum[0] >= 14]
    older_by_major = defaultdict(list)
    for r in stable:
        if r.maximum is not None and r.maximum[0] < 14:
            older_by_major[r.minimum[0]].append(r)
    if not current:
        fail("the appcast has no stable release for current macOS")
    newest_first = lambda found: sorted(found, key=lambda r: r.build, reverse=True)
    older_lines = [
        (major, newest_first(group))
        for major, group in sorted(older_by_major.items(), key=lambda pair: pair[0], reverse=True)
    ]
    return newest_first(current), older_lines


def read_titles(repo):
    """Each release's title on GitHub (its tag's first line: "Huddle 1.5.0: threads that stay
    unread, …"), by tag, for the release notes page. Only a nicety: none if GitHub won't say."""
    titles = {}
    headers = {"Accept": "application/vnd.github+json", "User-Agent": "huddle-site-build"}
    token = os.environ.get("GITHUB_TOKEN")
    if token:
        headers["Authorization"] = f"Bearer {token}"
    try:
        for page in (1, 2, 3):
            request = urllib.request.Request(
                f"https://api.github.com/repos/{repo}/releases?per_page=100&page={page}", headers=headers)
            with urllib.request.urlopen(request, timeout=30) as response:
                found = json.load(response)
            for release in found:
                if isinstance(release, dict) and release.get("tag_name"):
                    titles[release["tag_name"]] = release.get("name") or ""
            if len(found) < 100:
                break
    except (OSError, ValueError) as error:
        print(f"build.py: no release titles from GitHub ({error}); the notes go without them", file=sys.stderr)
    return titles


def subtitle(title):
    """"Huddle 1.5.0: threads that stay unread" → "Threads that stay unread"; "Huddle 1.4.2" → ""."""
    if ":" not in title:
        return ""
    rest = title.split(":", 1)[1].strip()
    return rest[:1].upper() + rest[1:]


class NotesFilter(html.parser.HTMLParser):
    """The release notes as the appcast has them (paragraphs and lists, Scripts/appcast.py), with
    nothing else let through."""
    ALLOWED = {"p", "ul", "ol", "li", "code", "em", "strong"}

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.out = []

    def handle_starttag(self, tag, attrs):
        if tag in self.ALLOWED:
            self.out.append(f"<{tag}>")

    def handle_endtag(self, tag):
        if tag in self.ALLOWED:
            self.out.append(f"</{tag}>")

    def handle_data(self, data):
        self.out.append(html.escape(data, quote=False))


def notes_html(notes):
    parser = NotesFilter()
    parser.feed(notes)
    parser.close()
    return "".join(parser.out)


def macos(version):
    major = version[0] if isinstance(version, tuple) else version
    name = MACOS_NAMES.get(major)
    return f"macOS {major} {name}" if name else f"macOS {major}"


def format_date(date):
    return f"{date:%B} {date.day}, {date.year}" if date else ""


def format_short_date(date):
    return f"{date:%b} {date.day}" if date else ""


def release_values(prefix, release):
    major = release.minimum[0]
    return {
        f"{prefix}version": release.version,
        f"{prefix}url": release.url,
        f"{prefix}release_page": release.release_page,
        f"{prefix}size": f"{round(release.length / 1_000_000)}\u00a0MB",
        f"{prefix}date": format_date(release.date),
        f"{prefix}date_iso": f"{release.date:%Y-%m-%d}" if release.date else "",
        f"{prefix}macos": macos(release.minimum),
        f"{prefix}macos_major": str(major),
        f"{prefix}notes_html": notes_html(release.notes),
    }


def unique_anchor(version, seen, fallback_prefix=None):
    base = "v" + version.replace(".", "-")
    anchor = base
    if anchor in seen and fallback_prefix:
        anchor = f"{fallback_prefix}-{base}"
    suffix = 2
    while anchor in seen:
        anchor = f"{base}-{suffix}"
        suffix += 1
    seen.add(anchor)
    return anchor


def render_release_article(release, anchor, titles):
    date = format_date(release.date)
    iso = f"{release.date:%Y-%m-%d}" if release.date else ""
    heading = subtitle(titles.get(release.tag, ""))
    notes = notes_html(release.notes) or "<p>Fixes and improvements.</p>"
    return (
        f'<article class="release" id="{anchor}">'
        f'<div class="release-meta"><h3><a href="#{anchor}">{html.escape(release.version)}</a></h3>'
        f'<p><time datetime="{iso}">{html.escape(date)}</time></p></div>'
        f'<div class="release-body">'
        + (f'<p class="release-title">{html.escape(heading)}</p>' if heading else "")
        + f'<div class="notes">{notes}</div>'
        f'<p class="release-links"><a href="{html.escape(release.release_page)}">On GitHub</a>'
        f'<a href="{html.escape(release.url)}">Download {html.escape(release.version)}'
        f' ({round(release.length / 1_000_000)}\u00a0MB)</a></p>'
        f'</div></article>'
    )


def render_release_compact(release, anchor, titles):
    """A scannable, one-line expandable release row so long histories stay easy to browse."""
    date = format_date(release.date)
    iso = f"{release.date:%Y-%m-%d}" if release.date else ""
    heading = subtitle(titles.get(release.tag, ""))
    notes = notes_html(release.notes) or "<p>Fixes and improvements.</p>"
    summary_title = f'<span class="release-compact-title">{html.escape(heading)}</span>' if heading else ""
    return (
        f'<details class="release-compact" id="{anchor}">'
        f'<summary>'
        f'<span class="release-compact-ver">{html.escape(release.version)}</span>'
        f'{summary_title}'
        f'<time class="release-compact-date" datetime="{iso}">{html.escape(date)}</time>'
        f'</summary>'
        f'<div class="release-compact-body">'
        f'<div class="notes">{notes}</div>'
        f'<p class="release-links"><a href="#{anchor}">Link</a>'
        f'<a href="{html.escape(release.release_page)}">On GitHub</a>'
        f'<a href="{html.escape(release.url)}">Download {html.escape(release.version)}'
        f' ({round(release.length / 1_000_000)}\u00a0MB)</a></p>'
        f'</div></details>'
    )


def build_releases_page_parts(currents, older_lines, titles, releases_url):
    """Builds the chips, sticky TOC, expanded current releases, compact earlier releases,
    and per-macOS older-line sections for site/src/releases/index.html."""
    seen_anchors = set()
    current_latest = currents[0]

    # Assign unique anchors up front so TOC and body match 1-to-1.
    current_entries = [(r, unique_anchor(r.version, seen_anchors)) for r in currents]
    older_entries = []
    for major, line_releases in older_lines:
        shown = line_releases[:OLDER_LINE_HISTORY_LIMIT]
        entries = [(r, unique_anchor(r.version, seen_anchors, fallback_prefix=f"macos-{major}")) for r in shown]
        older_entries.append((major, line_releases, entries))

    # 1. Hero quick-jump chips
    chips = [f'<a href="#current">{html.escape(macos(current_latest.minimum))}+ ({html.escape(current_latest.version)})</a>']
    for major, line_releases, _ in older_entries:
        newest = line_releases[0]
        chips.append(f'<a href="#macos-{major}">{html.escape(macos(major))} ({html.escape(newest.version)})</a>')
    if len(current_entries) > EXPANDED_CURRENT_RELEASES:
        chips.append('<a href="#earlier">Earlier versions</a>')
    chips_html = "\n      ".join(chips)

    # 2. Main current-line section (first N expanded, rest compact <details>)
    recent = current_entries[:EXPANDED_CURRENT_RELEASES]
    earlier = current_entries[EXPANDED_CURRENT_RELEASES:]
    current_parts = [render_release_article(r, anchor, titles) for r, anchor in recent]
    if earlier:
        count = len(earlier)
        label = "1 earlier release" if count == 1 else f"{count} earlier releases"
        compact_rows = "\n".join(render_release_compact(r, anchor, titles) for r, anchor in earlier)
        current_parts.append(
            f'<div class="earlier-releases" id="earlier">'
            f'<div class="earlier-head"><h3>Earlier versions</h3>'
            f'<p>{label} — select any version to expand its notes.</p></div>'
            f'<div class="release-compact-list">{compact_rows}</div>'
            f'</div>'
        )
    current_history_html = "\n".join(current_parts)

    # 3. Older macOS lines (each with its own section, Download CTA, newest expanded + prior compact)
    older_sections = []
    for major, line_releases, entries in older_entries:
        newest = line_releases[0]
        path = f"download/macos-{major}/"
        first_html = render_release_article(entries[0][0], entries[0][1], titles)
        rest_html = ""
        if len(entries) > 1:
            rows = "\n".join(render_release_compact(r, anchor, titles) for r, anchor in entries[1:])
            rest_html = f'<div class="release-compact-list">{rows}</div>'
        older_sections.append(
            f'<section class="older-line" id="macos-{major}" aria-labelledby="older-title-{major}">'
            f'<div class="older-line-head">'
            f'<div><p class="eyebrow eyebrow-accent">{html.escape(macos(major))}</p>'
            f'<h2 id="older-title-{major}">Huddle for {html.escape(macos(major))}.</h2>'
            f'<p class="older-line-copy">A version of Huddle for Macs that can’t run {html.escape(macos(current_latest.minimum))}, updated alongside the main line.</p></div>'
            f'<a class="button" href="../{path}">Download {html.escape(newest.version)}</a>'
            f'</div>'
            f'{first_html}'
            f'{rest_html}'
            f'<p class="release-links"><a href="{html.escape(releases_url)}">All {html.escape(macos(major))} releases, on GitHub</a></p>'
            f'</section>'
        )
    older_lines_html = "\n".join(older_sections)

    # 4. Version index (used in sticky sidebar on desktop and collapsible jumper on mobile)
    toc_groups = []
    recent_links = "\n".join(
        f'<li><a href="#{anchor}"><span>{html.escape(r.version)}</span>'
        f'<span class="toc-date">{html.escape(format_short_date(r.date))}</span></a></li>'
        for r, anchor in recent
    )
    earlier_toc = ""
    if earlier:
        earlier_links = "\n".join(
            f'<li><a href="#{anchor}"><span>{html.escape(r.version)}</span>'
            f'<span class="toc-date">{html.escape(format_short_date(r.date))}</span></a></li>'
            for r, anchor in earlier
        )
        earlier_toc = (
            f'<details class="toc-more">'
            f'<summary>Earlier ({len(earlier)})</summary>'
            f'<ul>{earlier_links}</ul>'
            f'</details>'
        )
    toc_groups.append(
        f'<div class="toc-group">'
        f'<a class="toc-heading" href="#current">{html.escape(macos(current_latest.minimum))}+</a>'
        f'<ul>{recent_links}</ul>'
        f'{earlier_toc}'
        f'</div>'
    )
    for major, _, entries in older_entries:
        links = "\n".join(
            f'<li><a href="#{anchor}"><span>{html.escape(r.version)}</span>'
            f'<span class="toc-date">{html.escape(format_short_date(r.date))}</span></a></li>'
            for r, anchor in entries
        )
        toc_groups.append(
            f'<div class="toc-group">'
            f'<a class="toc-heading" href="#macos-{major}">{html.escape(macos(major))}</a>'
            f'<ul>{links}</ul>'
            f'</div>'
        )
    toc_inner_html = "\n".join(toc_groups) + '\n<a class="toc-top" href="#top">Back to top ↑</a>'

    return chips_html, toc_inner_html, current_history_html, older_lines_html


def join_prose(items):
    if len(items) <= 1:
        return "".join(items)
    if len(items) == 2:
        return f"{items[0]} or {items[1]}"
    return ", ".join(items[:-1]) + f", or {items[-1]}"


def hero_older_links_html(older_lines):
    parts = []
    for major, line_releases in older_lines:
        newest = line_releases[0]
        parts.append(
            f'<a href="download/macos-{major}/">{html.escape(macos(major))} ({html.escape(newest.version)})</a>'
        )
    return " · ".join(parts)


def get_older_links_html(older_lines):
    parts = []
    for major, line_releases in older_lines:
        newest = line_releases[0]
        parts.append(
            f'<a href="download/macos-{major}/">Huddle {html.escape(newest.version)}</a> for {html.escape(macos(major))}'
        )
    return join_prose(parts)


def footer_older_links_html(older_lines, root):
    return "\n          ".join(
        f'<li><a href="{root}download/macos-{major}/">For {html.escape(macos(major))}</a></li>'
        for major, _ in older_lines
    )


def structured_data(config, current):
    data = {
        "@context": "https://schema.org",
        "@type": "SoftwareApplication",
        "name": "Huddle",
        "description": config["description"],
        "url": config["base_url"],
        "applicationCategory": "CommunicationApplication",
        "operatingSystem": f"{macos(current.minimum)} or later",
        "softwareVersion": current.version,
        "downloadUrl": current.url,
        "fileSize": f"{round(current.length / 1_000_000)}MB",
        "image": config["base_url"] + "images/icon-512.png",
        "offers": {"@type": "Offer", "price": "0", "priceCurrency": "USD"},
    }
    # In a <script> element: "</" can't end it early.
    return json.dumps(data, indent=2, ensure_ascii=False).replace("</", "<\\/")


def include(text, src, name, depth=0):
    """{{> part}}: the file src/_part.html, put in as it is (its own placeholders filled in with the
    page's), for what every page shares: the navigation and the footer."""
    if depth > 4:
        fail(f"{name}: parts within parts, too deep")

    def part(match):
        path = os.path.join(src, f"_{match.group(1)}.html")
        if not os.path.exists(path):
            fail(f"{name}: no part called {match.group(1)}")
        with open(path, encoding="utf-8") as f:
            return include(f.read(), src, name, depth + 1)

    return re.sub(r"\{\{>\s*([\w-]+)\s*\}\}", part, text)


def render(text, values, flags, name):
    def block(match):
        flag, inverted, body = match.group(2), match.group(1) == "^", match.group(3)
        if flag not in flags:
            fail(f"{name}: unknown flag {flag}")
        return body if bool(flags[flag]) != inverted else ""

    previous = None
    while previous != text:  # blocks inside blocks
        previous = text
        text = re.sub(r"\{\{([#^])(\w+)\}\}(.*?)\{\{/\2\}\}", block, text, flags=re.S)

    def value(match):
        key = match.group(1)
        if key not in values:
            fail(f"{name}: unknown placeholder {key}")
        return values[key] if key.endswith("_html") else html.escape(values[key])

    return re.sub(r"\{\{\s*(\w+)\s*\}\}", value, text)


# The site's sections, as the navigation marks the one a page is in: by the page's first folder.
SECTIONS = ("home", "features", "privacy", "releases", "download")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--appcast", help="a local appcast.xml, instead of the releases repository's")
    parser.add_argument("--out", default=os.path.join(HERE, "..", "build", "site"))
    args = parser.parse_args()

    with open(os.path.join(HERE, "site.json"), encoding="utf-8") as f:
        config = json.load(f)
    # As the release workflow has it: the UPDATES_REPO variable, else the configured one.
    repo = os.environ.get("UPDATES_REPO") or config["releases_repo"]
    currents, older_lines = pick_releases(read_appcast(args.appcast, repo), repo)
    current = currents[0]
    titles = read_titles(repo)
    releases_url = f"https://github.com/{repo}/releases"

    chips_html, toc_html, current_history_html, older_lines_html = build_releases_page_parts(
        currents, older_lines, titles, releases_url
    )

    src = os.path.join(HERE, "src")
    with open(os.path.join(src, "style.css"), "rb") as f:
        style_hash = hashlib.sha256(f.read()).hexdigest()[:10]
    values = {
        "base_url": config["base_url"],
        "description": config["description"],
        "source_url": f"https://github.com/{config['source_repo']}",
        "releases_url": releases_url,
        "style_hash": style_hash,
        "year": f"{current.date.year}" if current.date else "",
        "structured_data_html": structured_data(config, current),
        "version_short": ".".join(current.version.split(".")[:2]),
        "release_title": subtitle(titles.get(current.tag, "")),
        "releases_chips_html": chips_html,
        "releases_toc_html": toc_html,
        "release_history_html": current_history_html,
        "older_lines_html": older_lines_html,
        "hero_older_links_html": hero_older_links_html(older_lines),
        "get_older_links_html": get_older_links_html(older_lines),
        **release_values("", current),
    }
    flags = {
        "older": bool(older_lines),
        "notarized": config["notarized"],
        "release_title": bool(values["release_title"]),
    }

    out = os.path.abspath(args.out)
    if os.path.exists(out):
        shutil.rmtree(out)
    pages = []
    for folder, _, files in os.walk(src):
        for file in files:
            if file == ".DS_Store" or file.startswith("_"):
                continue
            source = os.path.join(folder, file)
            pages.append((source, os.path.relpath(source, src), values))

    # The download page, once for the current line and once for each older macOS line.
    template = os.path.join(src, "download", "_page.html")
    pages.append((template, "download/index.html", {
        **values,
        **release_values("dl_", current),
        "dl_older": "",
        "dl_settings_path": "System Settings ▸ Privacy & Security",
        "dl_notes_anchor": "#v" + current.version.replace(".", "-"),
    }))
    for major, line_releases in older_lines:
        newest = line_releases[0]
        settings_path = "System Preferences ▸ Security & Privacy" if major <= 12 else "System Settings ▸ Privacy & Security"
        pages.append((template, f"download/macos-{major}/index.html", {
            **values,
            **release_values("dl_", newest),
            "dl_older": "true",
            "dl_settings_path": settings_path,
            "dl_notes_anchor": f"#macos-{major}",
        }))

    for source, relative, page_values in pages:
        target = os.path.join(out, relative)
        os.makedirs(os.path.dirname(target), exist_ok=True)
        if not source.endswith(TEXT_FILES):
            shutil.copyfile(source, target)
            continue
        with open(source, encoding="utf-8") as f:
            text = include(f.read(), src, relative)
        # Links from the page to the rest of the site: "./", "../" or "../../" to its top. The 404
        # page is served at any address, so its links start from the top instead.
        depth = relative.count("/")
        root = "/" if relative == "404.html" else ("../" * depth or "./")
        section = relative.split("/")[0] if depth else "home"
        page_flags = {
            **flags,
            "dl_older": bool(page_values.get("dl_older")),
            **{f"in_{name}": section == name for name in SECTIONS},
        }
        full_values = {
            **page_values,
            "root": root,
            "footer_older_links_html": footer_older_links_html(older_lines, root),
        }
        with open(target, "w", encoding="utf-8") as f:
            f.write(render(text, full_values, page_flags, relative))

    summary = f"Huddle {current.version} ({macos(current.minimum)} or later)"
    for major, line_releases in older_lines:
        summary += f", {line_releases[0].version} ({macos(major)})"
    print(f"Built the site in {out}: {summary}")


if __name__ == "__main__":
    main()
