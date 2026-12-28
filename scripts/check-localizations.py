#!/usr/bin/env python3
"""Fails if a string of the app misses a language or a translation is broken (L10N-01).

Checks both String Catalogs: every translatable key has every language with
the state "translated", the same placeholders as the English text and the
plural forms the language needs. The languages are the project's knownRegions.
Runs in CI and needs no Xcode.
"""

import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
CATALOGS = [
    ROOT / "SlidePilot/Resources/Localizable.xcstrings",
    ROOT / "SlidePilot/Resources/InfoPlist.xcstrings",
]
PROJECT = ROOT / "SlidePilot.xcodeproj/project.pbxproj"
PLACEHOLDER = re.compile(r"%(?:(\d+)\$)?([-+0-9.]*(?:lld|llu|ld|d|@|lf|f|s))")
# Languages without a singular form; all others need "one" and "other".
ONLY_OTHER = {"ja", "zh-Hans"}


def languages() -> list[str]:
    regions = re.search(r"knownRegions = \((.*?)\);", PROJECT.read_text(encoding="utf-8"), re.S)
    names = [name.strip().strip('"') for name in regions.group(1).split(",")]
    return [name for name in names if name and name not in ("en", "Base")]


def placeholders(text: str) -> list[tuple[int, str]]:
    """The arguments a text uses, as sorted (position, type)."""
    text = text.replace("%%", "")
    found = PLACEHOLDER.findall(text)
    return sorted((int(position) if position else index, kind) for index, (position, kind) in enumerate(found, 1))


def forms(localization: dict) -> dict[str, dict]:
    """Plural category → string unit; a text without plurals has the category ""."""
    plural = localization.get("variations", {}).get("plural")
    if plural:
        return {category: form.get("stringUnit", {}) for category, form in plural.items()}
    return {"": localization.get("stringUnit", {})}


def check(key: str, entry: dict, langs: list[str]) -> list[str]:
    localizations = entry.get("localizations", {})
    source = forms(localizations["en"]) if "en" in localizations else {"": {"value": key}}
    expected = placeholders(source.get("other", source.get("", {})).get("value", key))
    problems = []
    for lang in langs:
        if lang not in localizations:
            problems.append(f"{lang}: missing")
            continue
        translated = forms(localizations[lang])
        if "" not in translated:
            needed = {"other"} if lang in ONLY_OTHER else {"one", "other"}
            if needed - translated.keys():
                problems.append(f"{lang}: plural forms {sorted(needed - translated.keys())} missing")
        elif "" not in source:
            problems.append(f"{lang}: has no plural forms")
        for category, unit in translated.items():
            value = unit.get("value", "")
            if not value.strip() or unit.get("state") != "translated":
                problems.append(f"{lang}: not translated")
            # A singular may leave out the number.
            elif placeholders(value) != expected and not (category == "one" and not placeholders(value)):
                problems.append(f"{lang}: placeholders differ from English: {value!r}")
    return problems


def main() -> int:
    langs = languages()
    count = 0
    failed = False
    for catalog in CATALOGS:
        for key, entry in json.loads(catalog.read_text(encoding="utf-8"))["strings"].items():
            if entry.get("shouldTranslate") is False:
                continue
            count += 1
            for problem in check(key, entry, langs):
                failed = True
                print(f"{catalog.name}: {key!r}: {problem}", file=sys.stderr)
    if failed:
        return 1
    print(f"{count} strings are complete in {', '.join(langs)}.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
