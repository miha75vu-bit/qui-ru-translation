#!/usr/bin/env python3
import argparse
import json
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path


PLACEHOLDER = re.compile(r"\{\{.*?\}\}|%n|%[1-9]\d*")
TAG = re.compile(r"</?[A-Za-z][^>]*>")


def fail(message: str) -> None:
    raise SystemExit(message)


def load_json(path: Path):
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        fail(f"Не удалось прочитать {path}: {error}")


def load_qbittorrent_terms(path: Path) -> dict[str, str]:
    try:
        root = ET.parse(path).getroot()
    except (OSError, ET.ParseError) as error:
        fail(f"Не удалось прочитать официальную локализацию qBittorrent {path}: {error}")

    candidates: dict[str, set[str]] = {}
    for message in root.iter("message"):
        source = message.findtext("source")
        translation = message.find("translation")
        if not source or translation is None:
            continue
        if translation.get("type") in {"unfinished", "vanished", "obsolete"}:
            continue
        if list(translation):
            continue
        translated = translation.text
        if not translated:
            continue
        candidates.setdefault(source, set()).add(translated)

    return {
        source: next(iter(values))
        for source, values in candidates.items()
        if len(values) == 1
    }


def same_markup(source: str, translated: str) -> bool:
    return (
        sorted(PLACEHOLDER.findall(source)) == sorted(PLACEHOLDER.findall(translated))
        and sorted(TAG.findall(source)) == sorted(TAG.findall(translated))
    )


def translate_tree(
    source,
    previous,
    terms: dict[str, str],
    counts: dict[str, int],
):
    if isinstance(source, dict):
        previous = previous if isinstance(previous, dict) else {}
        translated = {
            key: translate_tree(value, previous.get(key), terms, counts)
            for key, value in source.items()
        }
        for key, value in source.items():
            if not key.endswith("_other") or not isinstance(value, str):
                continue
            base = key[: -len("_other")]
            if f"{base}_one" not in source:
                continue
            for category in ("few", "many"):
                plural_key = f"{base}_{category}"
                if plural_key in translated:
                    continue
                old_translation = previous.get(plural_key)
                translated[plural_key] = (
                    old_translation
                    if isinstance(old_translation, str)
                    and same_markup(value, old_translation)
                    else translated[key]
                )
        return translated
    if isinstance(source, list):
        previous = previous if isinstance(previous, list) else []
        return [
            translate_tree(
                value,
                previous[index] if index < len(previous) else None,
                terms,
                counts,
            )
            for index, value in enumerate(source)
        ]
    if not isinstance(source, str):
        return source

    counts["keys"] += 1
    official = terms.get(source)
    if official is not None and same_markup(source, official):
        counts["qbt"] += 1
        return official
    if isinstance(previous, str) and same_markup(source, previous):
        counts["existing"] += 1
        return previous
    counts["english"] += 1
    return source


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Синхронизировать русский QUI с upstream и терминами из qBittorrent."
    )
    parser.add_argument("qui_source", type=Path)
    parser.add_argument("--qbt-locale", required=True, type=Path)
    args = parser.parse_args()

    source_root = args.qui_source.resolve()
    english_dir = source_root / "web" / "src" / "i18n" / "locales" / "en"
    output_dir = source_root / "web" / "src" / "i18n" / "locales" / "ru"
    previous_dir = Path(__file__).resolve().parents[1] / "locales" / "ru"
    if not english_dir.is_dir():
        fail(f"Не найдена английская локаль upstream QUI: {english_dir}")
    if not previous_dir.is_dir():
        fail(f"Не найдены исходные русские переводы: {previous_dir}")
    if not args.qbt_locale.is_file():
        fail(f"Не найдена официальная локаль qBittorrent: {args.qbt_locale}")

    english_files = {path.name for path in english_dir.glob("*.json")}
    if not english_files:
        fail(f"В {english_dir} нет JSON-файлов локализации.")

    terms = load_qbittorrent_terms(args.qbt_locale)
    counts = {"keys": 0, "qbt": 0, "existing": 0, "english": 0}
    output_dir.mkdir(parents=True, exist_ok=True)
    for filename in sorted(english_files):
        source = load_json(english_dir / filename)
        previous_path = previous_dir / filename
        previous = load_json(previous_path) if previous_path.is_file() else {}
        translated = translate_tree(source, previous, terms, counts)
        (output_dir / filename).write_text(
            json.dumps(translated, ensure_ascii=False, indent=2) + "\n",
            encoding="utf-8",
        )

    print(
        f"Синхронизировано ключей: {counts['keys']}; "
        f"по локали qBittorrent: {counts['qbt']}; "
        f"из перевода QUI: {counts['existing']}; "
        f"пока на английском: {counts['english']}."
    )


if __name__ == "__main__":
    main()
