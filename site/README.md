# Huddle's website

The site at [huddle4matrix.com](https://huddle4matrix.com). Plain HTML and CSS, with no scripts, no web fonts, no cookies and nothing loaded from anywhere else.

- **Overview** (`index.html`): what Huddle is, its highlights, threads, search, the keyboard, working with Element, privacy, what's new, and the download.
- **Features** (`features/`): everything Huddle does, in detail, with every keyboard shortcut.
- **Privacy** (`privacy/`): encryption, exactly what Huddle connects to, what it keeps on the Mac, and how it guards against misleading links, names and files.
- **Release Notes** (`releases/`): every release's notes, newest first, and the macOS 13 line's latest.
- **Download** (`download/`, `download/macos-13/`): starts the download and says how to install, for each release offered.

```
site/build.py          writes the site, with the newest release filled in, to build/site
site/site.json         its address, the repositories, and whether releases are notarized
site/src/              the pages, the stylesheet and the pictures; _head, _nav, _footer and
                       _icons.html are the parts every page shares ({{> nav}} and so on)
site/screenshots/      how the pictures are made: seed.py, capture.sh, crops.sh, window.swift, og.swift
```

Everything a claim on the pages rests on is in this repository: the features in the main README, the privacy details in the code (no analytics or crash reporting, and the servers Huddle connects to). Check a claim there before changing it.

## The version on the site

A release's version, notes and downloads need no edit: `build.py` reads the appcast the app itself checks for updates (`appcast.xml` in `huddle-releases`, through GitHub's API, so a release published a moment ago is there), and writes into the pages main's newest release: its version, date, size, the macOS it needs and the link to its archive, plus its release notes under What's new, and every release's notes on Release Notes (with the titles their tags gave them on GitHub, when GitHub says). It also writes the macOS 13 line's newest release, offered on its own download page (`download/macos-13/`).

What Huddle does is written by hand: a release that adds something worth showing adds it to the Features page (`src/features/index.html`), and to the home page if it's a big one, in a commit before its tag, so the site published after the release has it. The screenshots are retaken only when Huddle's look changes.

It tells the two lines apart by the macOS versions each release lists, not by their numbers or their order. The macOS 13 line's releases carry a maximum (13.99) and are published after main's, so the appcast's first item is often a 0.13 release. Releases in the beta channel are skipped.

`.github/workflows/site.yml` builds the site and publishes it on GitHub Pages:

- **After every release:** each Release run that succeeds for a pushed tag, of either line, starts it once the release and the appcast are published. The site then shows the new version about a minute later.
- **By hand,** to publish changes to the site itself: Actions › Site › Run workflow.

Nothing else starts it, not pushes and not pull requests. It runs on Linux, not on the macOS runners that releases need.

## Building and previewing

```bash
site/build.py                                    # the live appcast
site/build.py --appcast path/to/appcast.xml      # or a copy
python3 -m http.server 8765 --bind 127.0.0.1 --directory build/site
```

The download pages start the download a second after they open. To look at one without downloading, delete its `http-equiv="refresh"` line from the copy in `build/site`.

## Setting up GitHub Pages (once)

1. **Settings › Pages › Build and deployment › Source:** GitHub Actions.
2. **The domain's DNS records** (huddle4matrix.com's DNS is at Cloudflare). Set each record to **DNS only** (grey cloud), not proxied, so GitHub can get the domain its HTTPS certificate:
   - `huddle4matrix.com` A: `185.199.108.153`, `185.199.109.153`, `185.199.110.153` and `185.199.111.153`
   - `huddle4matrix.com` AAAA: `2606:50c0:8000::153`, `2606:50c0:8001::153`, `2606:50c0:8002::153` and `2606:50c0:8003::153`
   - `www.huddle4matrix.com` CNAME: `elquimista.github.io`

   These replace the A records already on the domain.
3. **Verify the domain** for your GitHub account, so no one else's Pages site can claim it: your profile's **Settings › Pages › Add a domain**, then add the TXT record it shows.
4. **Settings › Pages › Custom domain:** `huddle4matrix.com`. Once the DNS check passes, tick **Enforce HTTPS**. The certificate can take a few minutes, up to an hour. `www` then redirects to the domain.
5. **Actions › Site › Run workflow** publishes the first build. After that, releases publish it.

## Notarization

Releases aren't notarized yet, so the download pages say how to open Huddle the first time (System Settings › Privacy & Security › Open Anyway). Once releases are signed with a Developer ID and notarized, set `"notarized": true` in `site.json` and the note goes away.

## Screenshots

The screenshots come from Huddle Dev, signed in to the local Synapse (`dev/synapse`) as Maya Lindqvist (`@mlindqvist`), whose spaces, rooms and colleagues `screenshots/seed.py` makes up. None of them is real, and no real account is involved. To take them again, after the UI changes:

```bash
site/screenshots/seed.py              # once: the people and rooms (seed.py's docstring has the one-time user registration)
site/screenshots/capture.sh           # main, thread and search, light and dark, into site/src/images, and the close-ups
```

`capture.sh` opens Dev in the background, its window clear of the pointer, and captures it with its shadow. macOS draws a window as the one in use (coloured traffic lights, the selection in the accent colour) only while its app is in front. So for each shot Dev comes forward for about a second, once the keyboard and mouse have been idle for a few seconds, and whatever was in front goes back. A shot is taken again if you type or move the mouse meanwhile. Maya stays signed in to Dev between runs, beside the test accounts. Her first session there set up her cross-signing, so it's verified; a new one wouldn't be, and Dev would show "This Mac isn't verified" in the shots. If a capture's size changes (another window size, say), update the `width`, `height` and `srcset` widths in `src/index.html`. `images/og.jpg`, the picture shown when a link to the site is shared, is drawn by `screenshots/og.swift` from the light main screenshot.
