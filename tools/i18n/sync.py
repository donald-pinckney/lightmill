#!/usr/bin/env python3
"""Keeps Lightmill's string catalogs in step with the code, and checks them.

    tools/i18n/sync.py           build both apps (and the packages) with the compiler
                                 collecting their strings, then sync every catalog:
                                 new strings are added, ones no longer used marked stale.
                                 Then check, as below. Needs a Mac with Xcode.
    tools/i18n/sync.py --check   only check the catalogs (no Xcode; CI runs this):
                                 - the text is American English (color, not colour);
                                 - a count with a plural noun ("%lld photos") has its
                                   singular form ("1 photo") as a plural variation;
                                 - no string is stale (left over from code that's gone).

Text people see is written in the code as American English and becomes the catalog's
keys (Apple's convention): `Text("Color label")`, `String(localized: "Moved \\(n) photos
to the Trash")`, `localized(...)` in LightmillCore. American English is the only language
yet; a translation is a new language column in the same catalogs.
"""
import glob
import json
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
# Each catalog, and the build folders whose strings belong in it.
CATALOGS = {
    "App/Shared/Localizable.xcstrings": ["Lightmill.build/*/Lightmill.build", "Lightmill.build/*/LightmillMac.build"],
    "LightmillCore/Sources/LightmillCore/Resources/Localizable.xcstrings": ["LightmillCore.build/*/LightmillCore-t.build"],
    "LightmillCore/Sources/LightmillApple/Resources/Localizable.xcstrings": ["LightmillCore.build/*/LightmillApple-t.build"],
}
BUILD = os.path.join(ROOT, ".build", "i18n")
# British spellings that mustn't reach the text (the stems, as they appear in words).
# (Not "analys", "cancell" or "realis": analysis, cancellation and realistic are American.)
BRITISH = ["colour", "organis", "favourit", "behaviour", "neighbour", "grey", "centre", "licence",
           "catalogue", "acknowledgement", "recognis", "customis", "prioritis", "synchronis",
           "normalis", "minimis", "maximis", "optimis", "travell", "labell", "modell",
           "apologis", "summaris", "categoris", "authoris", "visualis", "utilis"]


def build():
    # Regenerated, so a catalog added since is in the project.
    subprocess.run(["xcodegen", "-q"], cwd=ROOT, check=True)
    for scheme, destination in (("LightmillMac", "platform=macOS"), ("Lightmill", "generic/platform=iOS Simulator")):
        print(f"Building {scheme}", flush=True)
        p = subprocess.run(["xcodebuild", "build", "-project", "Lightmill.xcodeproj", "-scheme", scheme,
                            "-destination", destination, "-derivedDataPath", BUILD, "CODE_SIGNING_ALLOWED=NO",
                            # Every target, the packages' too (they don't take the project's).
                            "SWIFT_EMIT_LOC_STRINGS=YES"],
                           cwd=ROOT, capture_output=True, text=True)
        if p.returncode != 0:
            print("\n".join(l for l in p.stdout.splitlines() if "error:" in l)[-4000:])
            sys.exit(f"{scheme} didn't build")


def sync():
    intermediates = os.path.join(BUILD, "Build", "Intermediates.noindex")
    for catalog, folders in CATALOGS.items():
        data = []
        for pattern in folders:
            for folder in glob.glob(os.path.join(intermediates, pattern)):
                data += glob.glob(os.path.join(folder, "Objects-normal", "*", "*.stringsdata"))
        if not data:
            sys.exit(f"no strings collected for {catalog}")
        args = ["xcrun", "xcstringstool", "sync", os.path.join(ROOT, catalog)]
        for d in data:
            args += ["--stringsdata", d]
        subprocess.run(args, check=True)
        # As Xcode writes it, so opening the catalog in Xcode changes nothing.
        path = os.path.join(ROOT, catalog)
        catalog_data = add_plurals(path)
        with open(path, "w") as f:
            f.write(json.dumps(catalog_data, indent=2, separators=(",", " : "), ensure_ascii=False) + "\n")
        print(f"Synced {catalog} ({len(json.load(open(os.path.join(ROOT, catalog)))['strings'])} strings)")


# English plurals: a count of something ("%lld photos") needs its singular ("1 photo") as a
# plural variation, so other languages can have theirs. sync() writes them from these;
# a count it can't make singular fails the check, to be added here or in Xcode.
SINGULAR = {"photos": "photo", "Photos": "Photo", "stars": "star", "Stars": "Star", "changes": "change",
            "days": "day", "originals": "original", "files": "file", "modules": "module"}
IRREGULAR = {
    "%lld were already in your library": "%lld was already in your library",
    "%lld files weren't photos Lightmill can add": "%lld file wasn't a photo Lightmill can add",
    "%lld photos match": "%lld photo matches",
    "%lld were already in Lightmill and were left as they are.": "%lld was already in Lightmill and was left as it is.",
    "%lld weren't in the chosen folder.": "%lld wasn't in the chosen folder.",
    "Imported %lld photos with their edits.": "Imported %lld photo with its edits.",
    "%lld have a known problem, noted in Develop": "%lld has a known problem, noted in Develop",
    "%lld raws weren't added: Lightmill can't develop them yet": "%lld raw wasn't added: Lightmill can't develop it yet",
    "%lld raws from the %@ weren't added: Lightmill can't develop them yet":
        "%lld raw from the %@ wasn't added: Lightmill can't develop it yet",
    "%lld raws from the %@ and %@ weren't added: Lightmill can't develop them yet":
        "%lld raw from the %@ and %@ wasn't added: Lightmill can't develop it yet",
    "%lld raws from %lld cameras weren't added: Lightmill can't develop them yet":
        "%lld raw from %lld cameras wasn't added: Lightmill can't develop it yet",
}
SPECIFIER = re.compile(r"%(?:lld|ld|d|@|\.\d+f|f)")


def counts(key):
    """Whether the key counts something ("%lld photos"), so needs plural forms."""
    return key in IRREGULAR or bool(re.search(r"%(lld|ld|d) (?:darktable )?[A-Za-z]{3,}s\b", key))


def has_plurals(entry):
    en = entry.get("localizations", {}).get("en", {})
    return "plural" in en.get("variations", {}) or bool(en.get("substitutions"))


def unit(value):
    return {"stringUnit": {"state": "translated", "value": value}}


def english_plurals(key):
    """The catalog entry's English localization with plural forms, or None if the
    singular isn't known. The count's own variation when it's the first argument; a
    substitution for it otherwise (a variation follows the first argument)."""
    specs = list(SPECIFIER.finditer(key))
    positional = len(specs) > 1
    def numbered(text, skip=None):
        """The text with positional arguments (%1$lld, %2$@), skipping one."""
        out, pos = "", 0
        for i, m in enumerate(SPECIFIER.finditer(text)):
            out += text[pos:m.start()] + (m.group(0) if not positional or i == skip else f"%{i + 1}${m.group(0)[1:]}")
            pos = m.end()
        return out + text[pos:]
    if key in IRREGULAR:
        return {"variations": {"plural": {"one": unit(numbered(IRREGULAR[key])), "other": unit(numbered(key))}}}
    for i, m in enumerate(specs):
        noun = re.match(r" ((?:darktable )?)([A-Za-z]+)", key[m.end():])
        if m.group(0) == "%lld" and noun and noun.group(2) in SINGULAR:
            end = m.end() + noun.end()
            one_noun = " " + noun.group(1) + SINGULAR[noun.group(2)]
            if i == 0:
                one = key[:m.end()] + one_noun + key[end:]
                return {"variations": {"plural": {"one": unit(numbered(one)), "other": unit(numbered(key))}}}
            value = numbered(key[:m.start()], skip=None) + f"%#@arg{i + 1}@" + numbered_tail(key, end, i + 1, len(specs))
            return {"stringUnit": {"state": "translated", "value": value},
                    "substitutions": {f"arg{i + 1}": {"argNum": i + 1, "formatSpecifier": "lld", "variations": {"plural": {
                        "one": unit("%arg" + one_noun), "other": unit("%arg" + key[m.end():end])}}}}}
    return None


def numbered_tail(key, start, after, total):
    """Positional arguments for the specifiers after the counted one."""
    out, pos, n = "", start, after
    for m in SPECIFIER.finditer(key, start):
        n += 1
        out += key[pos:m.start()] + f"%{n}${m.group(0)[1:]}"
        pos = m.end()
    return out + key[pos:]


def add_plurals(path):
    data = json.load(open(path))
    for key, entry in data["strings"].items():
        if counts(key) and not has_plurals(entry):
            en = english_plurals(key)
            if en:
                entry["localizations"] = {"en": en}
    return data


def texts(entry, key):
    """Every English text of a catalog entry: its key, its value, and its variations."""
    out = [key]
    def walk(node):
        if isinstance(node, dict):
            unit = node.get("stringUnit")
            if unit:
                out.append(unit.get("value", ""))
            for v in node.values():
                walk(v)
    walk(entry.get("localizations", {}).get("en", {}))
    return out


def check():
    problems = []
    for catalog in CATALOGS:
        strings = json.load(open(os.path.join(ROOT, catalog)))["strings"]
        for key, entry in strings.items():
            where = f"{catalog}: {key!r}"
            if entry.get("extractionState") == "stale":
                problems.append(f"{where} is stale (the code no longer has it): run sync.py")
            for text in texts(entry, key):
                for stem in BRITISH:
                    if re.search(stem, text, re.IGNORECASE):
                        problems.append(f"{where}: British spelling ({stem}…); the text is American English")
            # "%lld photos" needs "1 photo": a plural variation.
            if counts(key):
                if not has_plurals(entry):
                    problems.append(f"{where} counts something: give it plural variations (one, other)")
    for p in sorted(set(problems)):
        print(p)
    if problems:
        sys.exit(f"{len(set(problems))} problems in the string catalogs")
    print("String catalogs OK")


def main():
    if "--check" not in sys.argv[1:]:
        build()
        sync()
    check()


if __name__ == "__main__":
    main()
