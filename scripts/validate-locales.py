#!/usr/bin/env python3
import json
import re
import sys
from pathlib import Path


PLACEHOLDER = re.compile(r"\{\{.*?\}\}")
TAG = re.compile(r"</?[A-Za-z][^>]*>")


def flatten(value, prefix=""):
    if isinstance(value, dict):
        result = {}
        for key, child in value.items():
            path = f"{prefix}.{key}" if prefix else key
            result.update(flatten(child, path))
        return result
    if isinstance(value, list):
        result = {}
        for index, child in enumerate(value):
            path = f"{prefix}[{index}]"
            result.update(flatten(child, path))
        return result
    return {prefix: value}


def load_locale(directory: Path):
    locale = {}
    for path in directory.glob("*.json"):
        locale[path.name] = flatten(json.loads(path.read_text(encoding="utf-8")))
    return locale


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit("Usage: validate-locales.py <qui-source-dir>")
    root = Path(sys.argv[1])
    english_dir = root / "web" / "src" / "i18n" / "locales" / "en"
    russian_dir = root / "web" / "src" / "i18n" / "locales" / "ru"
    english = load_locale(english_dir)
    russian = load_locale(russian_dir)

    if set(english) != set(russian):
        raise SystemExit(
            f"Набор namespace-файлов отличается: missing={sorted(set(english) - set(russian))}, "
            f"extra={sorted(set(russian) - set(english))}"
        )

    errors = []
    for filename in sorted(english):
        source = english[filename]
        translated = russian[filename]
        missing = set(source) - set(translated)
        extra = set(translated) - set(source)
        extra_plural = {}
        for key in extra.copy():
            match = re.fullmatch(r"(.+)_(few|many)", key)
            if match and f"{match.group(1)}_other" in source:
                extra_plural[key] = f"{match.group(1)}_other"
                extra.remove(key)
        if missing or extra:
            errors.append(f"{filename}: missing={len(missing)}, extra={len(extra)}")

        plural_bases = {
            key[: -len("_one")]
            for key in source
            if key.endswith("_one") and f"{key[: -len('_one')]}_other" in source
        }
        missing_forms = [
            f"{base}_{category}"
            for base in plural_bases
            for category in ("few", "many")
            if f"{base}_{category}" not in translated
        ]
        if missing_forms:
            errors.append(
                f"{filename}: missing Russian plural forms={sorted(missing_forms)}"
            )

        pairs = [
            (key, source[key], translated[key])
            for key in set(source) & set(translated)
        ]
        pairs.extend(
            (key, source[reference], translated[key])
            for key, reference in extra_plural.items()
        )
        for key, source_value, translated_value in pairs:
            if not isinstance(source_value, str) or not isinstance(translated_value, str):
                continue
            if sorted(PLACEHOLDER.findall(source_value)) != sorted(PLACEHOLDER.findall(translated_value)):
                errors.append(f"{filename}:{key}: placeholders differ")
            if sorted(TAG.findall(source_value)) != sorted(TAG.findall(translated_value)):
                errors.append(f"{filename}:{key}: tags differ")
    if errors:
        raise SystemExit("\n".join(errors[:50]))

    untranslated = sum(
        1
        for filename, values in english.items()
        for key, value in values.items()
        if isinstance(value, str) and value == russian[filename].get(key)
    )
    print(
        f"OK: {sum(len(values) for values in russian.values())} ключей; "
        f"плейсхолдеры и теги сохранены; "
        f"непереведённых строк: {untranslated}."
    )


if __name__ == "__main__":
    main()
