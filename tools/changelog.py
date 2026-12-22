#!/usr/bin/env python3
"""CHANGELOG.md is the one place release notes are written. This makes the rest from it.

    tools/changelog.py notes VERSION             # print VERSION's notes (for the GitHub release)
    tools/changelog.py theme VERSION             # print VERSION's theme (for its title)
    tools/changelog.py release VERSION [THEME]   # move Unreleased under VERSION, dated today
    tools/changelog.py check                     # fail if the file is malformed

The website's changelog is made from the same file, as it is on main.

The file is a title, a paragraph or two, then sections, newest first:

    ## Unreleased
    - One plain sentence per change.

    ## 0.1.0-alpha.2 (2026-12-20)

    Theme: Neutral shadows, and more cameras

    - ...

Every release has a theme: one line, in plain words, naming the two or three things in it
that people will care about most. It's in the release's title on GitHub and on the website.
Unreleased may have one too, while it's being decided; `release` takes that one unless
it's given another.

Entries may use `code`, **bold** and [links](https://...). Nothing else is parsed.
"""
import datetime
import os
import re
import sys

ROOT = os.path.normpath(os.path.join(os.path.dirname(__file__), ".."))
CHANGELOG = os.path.join(ROOT, "CHANGELOG.md")
HEADING = re.compile(r"^## (Unreleased|(\d+\.\d+\.\d+(?:-[0-9A-Za-z.]+)?) \((\d{4}-\d{2}-\d{2})\))$")

THEME = "Theme:"
THEME_LENGTH = 80  # what fits on a line of a release's title


class Malformed(Exception):
    pass


def theme_problem(theme):
    """What's wrong with a theme, or None."""
    if not theme.strip():
        return "the theme is empty"
    if "\n" in theme:
        return "a theme is one line"
    if len(theme) > THEME_LENGTH:
        return f"a theme is at most {THEME_LENGTH} characters, and this has {len(theme)}: {theme!r}"
    if theme.endswith("."):
        return f"a theme is a title, without a period at the end: {theme!r}"
    return None


def parse(text):
    """(preamble lines, [{"version": str|None, "date": str|None, "theme": str|None, "entries": [str]}])."""
    preamble, sections = [], []
    for n, line in enumerate(text.splitlines(), 1):
        if line.startswith("## "):
            m = HEADING.match(line)
            if not m:
                raise Malformed(f"line {n}: a section is '## Unreleased' or '## 1.2.3 (YYYY-MM-DD)': {line!r}")
            sections.append({"version": m.group(2), "date": m.group(3), "theme": None, "entries": []})
        elif not sections:
            preamble.append(line)
        elif line.startswith(THEME):
            if sections[-1]["theme"] is not None or sections[-1]["entries"]:
                raise Malformed(f"line {n}: a section has one theme, before its entries")
            theme = line[len(THEME):].strip()
            if problem := theme_problem(theme):
                raise Malformed(f"line {n}: {problem}")
            sections[-1]["theme"] = theme
        elif line.startswith("- "):
            sections[-1]["entries"].append(line[2:].strip())
        elif line.startswith("  ") and sections[-1]["entries"]:
            sections[-1]["entries"][-1] += " " + line.strip()  # a wrapped entry
        elif line.strip():
            raise Malformed(f"line {n}: entries are '- ' lines: {line!r}")
    versions = [s["version"] for s in sections]
    if versions.count(None) > 1 or (None in versions and versions[0] is not None):
        raise Malformed("Unreleased comes once, first")
    if len(set(versions)) != len(versions):
        raise Malformed("a version appears twice")
    for s in sections:
        if s["version"] and not s["theme"]:
            raise Malformed(f"{s['version']} has no theme (a '{THEME} ...' line under its heading)")
    return preamble, sections


def load():
    with open(CHANGELOG) as f:
        return parse(f.read())


def write(preamble, sections):
    out = list(preamble)
    while out and not out[-1].strip():
        out.pop()
    for s in sections:
        out += ["", "## Unreleased" if s["version"] is None else f"## {s['version']} ({s['date']})", ""]
        if s["theme"]:
            out += [f"{THEME} {s['theme']}", ""]
        out += [f"- {e}" for e in s["entries"]]
    with open(CHANGELOG, "w") as f:
        f.write("\n".join(out) + "\n")


def main(argv):
    if len(argv) < 2:
        sys.exit(__doc__)
    command = argv[1]
    try:
        preamble, sections = load()
        if command == "notes" and len(argv) == 3:
            section = next((s for s in sections if s["version"] == argv[2]), None)
            if not section or not section["entries"]:
                sys.exit(f"CHANGELOG.md has no notes for {argv[2]}.")
            print("\n".join(f"- {e}" for e in section["entries"]))
        elif command == "theme" and len(argv) == 3:
            section = next((s for s in sections if s["version"] == argv[2]), None)
            if not section:
                sys.exit(f"CHANGELOG.md has no {argv[2]}.")
            print(section["theme"])
        elif command == "release" and len(argv) in (3, 4):
            version = argv[2]
            if not re.fullmatch(r"\d+\.\d+\.\d+(?:-[0-9A-Za-z.]+)?", version):
                sys.exit(f"Not a version: {version}")
            if any(s["version"] == version for s in sections):
                sys.exit(f"{version} is already in CHANGELOG.md.")
            if not sections or sections[0]["version"] is not None or not sections[0]["entries"]:
                sys.exit("Nothing under Unreleased to release.")
            theme = argv[3].strip() if len(argv) == 4 else sections[0]["theme"]
            if theme is None:
                sys.exit(f"{version} needs a theme: tools/changelog.py release {version} \"Its theme\"")
            if problem := theme_problem(theme):
                sys.exit(f"Not a theme: {problem}")
            sections[0].update(version=version, date=datetime.date.today().isoformat(), theme=theme)
            write(preamble, [{"version": None, "date": None, "theme": None, "entries": []}] + sections)
            print(f"Moved Unreleased to {version} in CHANGELOG.md: {theme}")
        elif command == "check":
            pass  # loading it checked it
        else:
            sys.exit(__doc__)
    except Malformed as e:
        sys.exit(f"CHANGELOG.md: {e}")


if __name__ == "__main__":
    main(sys.argv)
