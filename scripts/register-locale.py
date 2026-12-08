#!/usr/bin/env python3
import re
import sys
from pathlib import Path


def fail(message: str) -> None:
    raise SystemExit(message)


def register_locale(source_dir: Path) -> None:
    i18n_dir = source_dir / "web" / "src" / "i18n"
    index_path = i18n_dir / "index.ts"
    text = index_path.read_text(encoding="utf-8")

    match = re.search(r"(export const supportedLanguages\s*=\s*\[)([^\]]*)(\]\s*as const)", text)
    if not match:
        fail(f"Не найден supportedLanguages в {index_path}")
    languages = match.group(2)
    if not re.search(r"""['"]ru['"]""", languages):
        updated = match.group(1) + languages.rstrip() + ', "ru"' + match.group(3)
        text = text[: match.start()] + updated + text[match.end() :]

    if not re.search(r"""^\s*ru\s*:""", text, re.MULTILINE):
        names = re.search(
            r"(export const languageNames:\s*Record<AppLanguage,\s*string>\s*=\s*\{)",
            text,
        )
        if not names:
            fail(f"Не найден languageNames в {index_path}")
        text = text[: names.end()] + '\n  ru: "Русский",' + text[names.end() :]
    index_path.write_text(text, encoding="utf-8")

    coverage_path = source_dir / "web" / "scripts" / "check-locale-coverage.mjs"
    if coverage_path.is_file():
        coverage = coverage_path.read_text(encoding="utf-8")
        if not re.search(r"""^\s*ru\s*:""", coverage, re.MULTILINE):
            rules = re.search(r"(const localeRules\s*=\s*\{)", coverage)
            if not rules:
                fail(f"Не найден localeRules в {coverage_path}")
            coverage = (
                coverage[: rules.end()]
                + '\n  ru: { pluralForms: { few: "required", many: "required" } },'
                + coverage[rules.end() :]
            )
            coverage_path.write_text(coverage, encoding="utf-8")

    coverage_test_path = source_dir / "web" / "scripts" / "check-locale-coverage.test.mjs"
    if coverage_test_path.is_file():
        coverage_test = coverage_test_path.read_text(encoding="utf-8")
        locales = re.search(r"(const allLocales\s*=\s*\[)([^\]]*)(\])", coverage_test)
        if locales and not re.search(r"""['"]ru['"]""", locales.group(2)):
            coverage_test = (
                coverage_test[: locales.start()]
                + locales.group(1)
                + locales.group(2).rstrip()
                + ', "ru"'
                + locales.group(3)
                + coverage_test[locales.end() :]
            )
            coverage_test_path.write_text(coverage_test, encoding="utf-8")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        fail("Usage: register-locale.py <qui-source-dir>")
    register_locale(Path(sys.argv[1]).resolve())
