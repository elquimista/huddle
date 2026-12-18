#!/usr/bin/env python3
"""Lowers ES2022 class static initialization blocks (`static { ... }`) in Element Call's bundled
JS assets to ES2021 static class fields (`static __sbN = (() => { ... })();`) so macOS 12
Monterey's system WKWebView (Safari 15.6 / WebKit 17613, which predates Safari 16.4's class
static block support) can parse and run Element Call cleanly.

  Scripts/element-call-monterey.py <the app's ElementCall/assets directory>
"""
import glob
import os
import re
import sys


def lower_static_blocks(src: str) -> tuple[str, int]:
    out = []
    pos = 0
    idx = 0
    for match in re.finditer(r"static\s*\{", src):
        if match.start() < pos:
            continue
        out.append(src[pos:match.start()])
        depth = 0
        i = match.end() - 1
        in_str = None
        escaped = False
        while i < len(src):
            ch = src[i]
            if in_str:
                if escaped:
                    escaped = False
                elif ch == "\\":
                    escaped = True
                elif ch == in_str:
                    in_str = None
            else:
                if ch in ("'", '"', "`"):
                    in_str = ch
                elif ch == "{":
                    depth += 1
                elif ch == "}":
                    depth -= 1
                    if depth == 0:
                        break
            i += 1
        if depth != 0:
            sys.exit(f"error: unmatched brace in static block at offset {match.start()}")
        body = src[match.end():i]
        out.append(f"static __sb{idx}=(()=>{{{body}}})();")
        idx += 1
        pos = i + 1
    out.append(src[pos:])
    return "".join(out), idx


def main() -> None:
    assets_dir = sys.argv[1]
    total = 0
    files = 0
    for path in sorted(glob.glob(os.path.join(assets_dir, "*.js"))):
        with open(path, encoding="utf-8") as fh:
            src = fh.read()
        lowered, count = lower_static_blocks(src)
        if count:
            with open(path, "w", encoding="utf-8") as fh:
                fh.write(lowered)
            total += count
            files += 1
    print(f"Element Call: lowered {total} ES2022 static block(s) across {files} JS file(s) for macOS 12 WebKit")


if __name__ == "__main__":
    main()
