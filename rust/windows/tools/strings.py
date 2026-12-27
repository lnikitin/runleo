#!/usr/bin/env python3
"""Makes src/texts.rs, the translations of the program for Windows.

Most of them come from design/texts.json, ios/tools/strings.py and android/tools/strings.py, so that all apps use the
same words. Texts that exist only here are below. Run it after changing a text; with --check it only reports what is missing
or outdated.
"""
import importlib.util
import json
import re
import sys
from pathlib import Path

HERE = Path(__file__).parents[1]
ROOT = HERE.parents[1]
sys.dont_write_bytecode = True


def module(path: str):
    spec = importlib.util.spec_from_file_location(path.replace("/", "_"), ROOT / path)
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


# English: (Russian, Uzbek)
OWN = {
    "Hours": ("Часы", "Soat"),
    "Minutes": ("Минуты", "Daqiqa"),
    "Previous month": ("Предыдущий месяц", "Oldingi oy"),
    "Next month": ("Следующий месяц", "Keyingi oy"),
    "Finish signing in in the browser": ("Завершите вход в браузере", "Kirishni brauzerda yakunlang"),
    "Loading your tasks…": ("Загружаются задачи…", "Vazifalar yuklanmoqda…"),
    "Cut": ("Вырезать", "Kesib olish"),
    "Paste": ("Вставить", "Qo‘yish"),
    "Remove": ("Убрать", "Olib tashlash"),
    "Import": ("Импортировать", "Ko‘chirish"),
    "System": ("Как в системе", "Tizimdagidek"),
    "Start with Windows": ("Запускать вместе с Windows", "Windows bilan birga ishga tushirish"),
    "Reminders set on another device appear on this computer only while Asterleo is running.": (
        "Напоминания с других устройств появляются на этом компьютере, только пока Asterleo запущен.",
        "Boshqa qurilmalardagi eslatmalar bu kompyuterda faqat Asterleo ishlab turganda chiqadi."),
    "Move to group": ("Переместить в группу", "Guruhga ko‘chirish"),
    "Appearance": ("Оформление", "Ko‘rinish"),
    "Done": ("Готово", "Tayyor"),
    "Loading the new version: {0}%": ("Загружается новая версия: {0}%", "Yangi versiya yuklanmoqda: {0}%"),
    "The new version could not be loaded. Please try again later.": ("Не удалось загрузить новую версию. Попробуйте позже.", "Yangi versiyani yuklab bo‘lmadi. Keyinroq yana urinib ko‘ring."),
}


def texts() -> dict:
    ios, android = module("ios/tools/strings.py"), module("android/tools/strings.py")
    return {**android.OWN, **ios.shared(), **ios.OWN, **OWN}


def used(known: dict) -> set:
    string = r'"((?:[^"\\]|\\.)*)"'
    found = set()
    for f in [*HERE.glob("ui/*.slint"), *HERE.glob("src/*.rs")]:
        if f.name != "texts.rs":
            text = f.read_text(encoding="utf-8")
            found |= set(re.findall(rf"(?:\bT\.t|\btr|\btrf|\bkey)\(\s*{string}", text))
            if f.suffix == ".rs":  # titles that are translated later
                found |= set(re.findall(string, text)) & known.keys()
    return found


def main() -> int:
    known = texts()
    needed = used(known)
    missing = sorted(needed - known.keys())
    for k in missing:
        print("Not translated:", k)
    for k in sorted(OWN.keys() - needed):
        print("Not used:", k)
    quote = lambda s: json.dumps(s, ensure_ascii=False)
    out = "//! Made by tools/strings.py. English, Russian, Uzbek, sorted by the English text.\n\n#[rustfmt::skip]\npub const TEXTS: &[(&str, &str, &str)] = &[\n"
    out += "".join(f"    ({quote(k)}, {quote(known[k][0])}, {quote(known[k][1])}),\n" for k in sorted(needed & known.keys(), key=lambda k: k.encode())) + "];\n"
    path = HERE / "src/texts.rs"
    old = path.read_text(encoding="utf-8") if path.exists() else ""
    if "--check" in sys.argv:
        if old != out:
            print("Outdated, run rust/windows/tools/strings.py")
        return bool(missing or old != out)
    if old != out:
        path.write_text(out, encoding="utf-8")
    return bool(missing)


if __name__ == "__main__":
    sys.exit(main())
