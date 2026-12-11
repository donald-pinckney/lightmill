#!/usr/bin/env python3
"""CHANGELOG.md is the one place release notes are written. This makes the rest from it.

    tools/changelog.py notes VERSION     # print VERSION's notes (for the GitHub release)
    tools/changelog.py release VERSION   # move Unreleased under VERSION, dated today
    tools/changelog.py check             # fail if the file is malformed

The website's changelog is made from the same file, as it is on main.

The file is a title, a paragraph or two, then sections, newest first:

    ## Unreleased
    - One plain sentence per change.

    ## 0.1.0-alpha.2 (2026-12-20)
    - ...

Entries may use `code`, **bold** and [links](https://...). Nothing else is parsed.
"""
import datetime
import os
import re
import sys

ROOT = os.path.normpath(os.path.join(os.path.dirname(__file__), ".."))
CHANGELOG = os.path.join(ROOT, "CHANGELOG.md")
HEADING = re.compile(r"^## (Unreleased|(\d+\.\d+\.\d+(?:-[0-9A-Za-z.]+)?) \((\d{4}-\d{2}-\d{2})\))$")


class Malformed(Exception):
    pass


def parse(text):
    """(preamble lines, [{"version": str|None, "date": str|None, "entries": [str]}])."""
    preamble, sections = [], []
    for n, line in enumerate(text.splitlines(), 1):
        if line.startswith("## "):
            m = HEADING.match(line)
            if not m:
                raise Malformed(f"line {n}: a section is '## Unreleased' or '## 1.2.3 (YYYY-MM-DD)': {line!r}")
            sections.append({"version": m.group(2), "date": m.group(3), "entries": []})
        elif not sections:
            preamble.append(line)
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
        elif command == "release" and len(argv) == 3:
            version = argv[2]
            if not re.fullmatch(r"\d+\.\d+\.\d+(?:-[0-9A-Za-z.]+)?", version):
                sys.exit(f"Not a version: {version}")
            if any(s["version"] == version for s in sections):
                sys.exit(f"{version} is already in CHANGELOG.md.")
            if not sections or sections[0]["version"] is not None or not sections[0]["entries"]:
                sys.exit("Nothing under Unreleased to release.")
            sections[0].update(version=version, date=datetime.date.today().isoformat())
            write(preamble, [{"version": None, "date": None, "entries": []}] + sections)
            print(f"Moved Unreleased to {version} in CHANGELOG.md.")
        elif command == "check":
            pass  # loading it checked it
        else:
            sys.exit(__doc__)
    except Malformed as e:
        sys.exit(f"CHANGELOG.md: {e}")


if __name__ == "__main__":
    main(sys.argv)
