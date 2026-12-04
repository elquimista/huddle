#!/usr/bin/env python3
"""Builds Huddle's website, with the newest release's version and download written in.

  site/build.py [--appcast <appcast.xml>] [--out <folder>]

The version comes from the appcast the app itself checks for updates (appcast.xml in the releases
repository, read through GitHub's API so a release published a moment ago is already there), or
from a local copy with --appcast. Of its releases, the site offers:

  - the newest one for current Macs: not in the beta channel, and with no maximumSystemVersion (the
    macOS 13 line's releases have one, 13.99, and are made after main's, so the appcast's first item
    is no guide);
  - and, for older Macs, the newest release that has a maximumSystemVersion.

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

HERE = os.path.dirname(os.path.abspath(__file__))
SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
TEXT_FILES = (".html", ".css", ".txt", ".xml", ".json", ".webmanifest")
MACOS_NAMES = {11: "Big Sur", 12: "Monterey", 13: "Ventura", 14: "Sonoma", 15: "Sequoia", 26: "Tahoe"}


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
    """The stable releases for current Macs and for older ones, each newest first."""
    items = ET.fromstring(appcast).find("channel").findall("item")
    releases = [Release(item, repo) for item in items]
    stable = [r for r in releases if r.valid and not r.channel]
    current = [r for r in stable if r.maximum is None or r.maximum[0] >= 14]
    older = [r for r in stable if r.maximum is not None and r.maximum[0] < 14]
    if not current:
        fail("the appcast has no stable release for current macOS")
    newest_first = lambda found: sorted(found, key=lambda r: r.build, reverse=True)
    return newest_first(current), newest_first(older)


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
    major = version[0]
    name = MACOS_NAMES.get(major)
    return f"macOS {major} {name}" if name else f"macOS {major}"


def release_values(prefix, release):
    major = release.minimum[0]
    return {
        f"{prefix}version": release.version,
        f"{prefix}url": release.url,
        f"{prefix}release_page": release.release_page,
        f"{prefix}size": f"{round(release.length / 1_000_000)}\u00a0MB",
        f"{prefix}date": f"{release.date:%B} {release.date.day}, {release.date.year}" if release.date else "",
        f"{prefix}date_iso": f"{release.date:%Y-%m-%d}" if release.date else "",
        f"{prefix}macos": macos(release.minimum),
        f"{prefix}macos_major": str(major),
        f"{prefix}notes_html": notes_html(release.notes),
    }


def release_history_html(releases, titles, limit=None):
    """The release notes page's list: each release with its date, title, notes and links."""
    parts = []
    for release in releases[:limit]:
        anchor = "v" + release.version.replace(".", "-")
        date = f"{release.date:%B} {release.date.day}, {release.date.year}" if release.date else ""
        iso = f"{release.date:%Y-%m-%d}" if release.date else ""
        heading = subtitle(titles.get(release.tag, ""))
        notes = notes_html(release.notes) or "<p>Fixes and improvements.</p>"
        parts.append(
            f'<article class="release" id="{anchor}">'
            f'<div class="release-meta"><h3><a href="#{anchor}">{html.escape(release.version)}</a></h3>'
            f'<p><time datetime="{iso}">{html.escape(date)}</time></p></div>'
            f'<div class="release-body">'
            + (f'<p class="release-title">{html.escape(heading)}</p>' if heading else "")
            + f'<div class="notes">{notes}</div>'
            f'<p class="release-links"><a href="{html.escape(release.release_page)}">On GitHub</a>'
            f'<a href="{html.escape(release.url)}">Download {html.escape(release.version)}'
            f' ({round(release.length / 1_000_000)}\u00a0MB)</a></p>'
            f'</div></article>')
    return "\n".join(parts)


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
    currents, olders = pick_releases(read_appcast(args.appcast, repo), repo)
    current, older = currents[0], (olders[0] if olders else None)
    titles = read_titles(repo)

    src = os.path.join(HERE, "src")
    with open(os.path.join(src, "style.css"), "rb") as f:
        style_hash = hashlib.sha256(f.read()).hexdigest()[:10]
    values = {
        "base_url": config["base_url"],
        "description": config["description"],
        "source_url": f"https://github.com/{config['source_repo']}",
        "releases_url": f"https://github.com/{repo}/releases",
        "style_hash": style_hash,
        "year": f"{current.date.year}" if current.date else "",
        "structured_data_html": structured_data(config, current),
        "older_path": f"download/macos-{older.minimum[0]}/" if older else "",
        "version_short": ".".join(current.version.split(".")[:2]),
        "release_title": subtitle(titles.get(current.tag, "")),
        "release_history_html": release_history_html(currents, titles),
        "older_history_html": release_history_html(olders, titles, limit=6) if older else "",
        **release_values("", current),
        **(release_values("older_", older) if older else {}),
    }
    flags = {"older": older is not None, "notarized": config["notarized"],
             "release_title": bool(values["release_title"])}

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
    # The download page, once for each release offered.
    template = os.path.join(src, "download", "_page.html")
    pages.append((template, "download/index.html", {**values, **release_values("dl_", current), "dl_older": ""}))
    if older:
        pages.append((template, f"{values['older_path']}index.html",
                      {**values, **release_values("dl_", older), "dl_older": "true"}))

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
        page_flags = {**flags, "dl_older": bool(page_values.get("dl_older")),
                      **{f"in_{name}": section == name for name in SECTIONS}}
        with open(target, "w", encoding="utf-8") as f:
            f.write(render(text, {**page_values, "root": root}, page_flags, relative))

    summary = f"Huddle {current.version} ({macos(current.minimum)} or later)"
    if older:
        summary += f", and {older.version} for {macos(older.minimum)}"
    print(f"Built the site in {out}: {summary}")


if __name__ == "__main__":
    main()
