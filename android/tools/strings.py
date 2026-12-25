#!/usr/bin/env python3
"""Makes Texts.kt and the string resources of the Android app.

Most translations come from client/lib/i18n.dart and ios/tools/strings.py, so that all apps use the same words. Texts
that exist only on Android are below. Run it after changing a text; with --check it only reports what is missing.
"""
import re
import sys
from pathlib import Path
from xml.sax.saxutils import escape

ANDROID = Path(__file__).parents[1]
MAIN = ANDROID / "app/src/main"
KOTLIN = MAIN / "kotlin/io/github/lnikitin/runleo"
sys.dont_write_bytecode = True
sys.path.insert(0, str(ANDROID.parent / "ios/tools"))
import importlib.util  # noqa: E402

spec = importlib.util.spec_from_file_location("ios_strings", ANDROID.parent / "ios/tools/strings.py")
ios = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ios)

# English: (Russian, Uzbek)
OWN = {
    "The server needs an update to sync with this version of the app": (
        "Серверу нужно обновление, чтобы синхронизироваться с этой версией приложения", "Ilovaning bu versiyasi bilan sinxronlash uchun serverni yangilash kerak"),
    "In an hour": ("Через час", "Bir soatdan keyin"),
    "Choose a task": ("Выберите задачу", "Vazifani tanlang"),
    "Group of lists": ("Группа списков", "Ro‘yxatlar guruhi"),
    "Task": ("Задача", "Vazifa"),
    "Create a task, a list or a group": ("Создать задачу, список или группу", "Vazifa, ro‘yxat yoki guruh yaratish"),
    "Search tasks": ("Поиск по задачам", "Vazifalardan qidirish"),
    "Account and settings": ("Учётная запись и настройки", "Hisob va sozlamalar"),
    "Clear": ("Очистить", "Tozalash"),
    "Open": ("Открыть", "Ochish"),
    "Week": ("Неделя", "Hafta"),
    "Month": ("Месяц", "Oy"),
    "Done: {0} of {1}": ("Сделано {0} из {1}", "Bajarildi: {0}/{1}"),
    "Left: {0}": ("Осталось {0}", "Qoldi: {0}"),
    "All done": ("Всё сделано", "Hammasi bajarildi"),
    "Does not repeat": ("Не повторяется", "Takrorlanmaydi"),
    "Less": ("Меньше", "Kamroq"),
    "More": ("Больше", "Ko‘proq"),
    "Wallpaper colors": ("Цвета обоев", "Fon ranglari"),
    "Choose a photo": ("Выбрать фото", "Rasm tanlash"),
    "Choose another photo": ("Выбрать другое фото", "Boshqa rasm tanlash"),
    "Remove the photo": ("Убрать фото", "Rasmni olib tashlash"),
    "The photo stays on this phone. Other devices show the theme chosen before it.": (
        "Фото остаётся на этом телефоне. На других устройствах видна тема, выбранная до него.",
        "Rasm shu telefonda qoladi. Boshqa qurilmalarda undan oldin tanlangan mavzu ko‘rinadi."),
}

# Resources that Android itself shows, in the choice of widgets.
RESOURCES = {
    "widget_day": "My Day", "widget_day_about": "Tasks for today with check marks.",
    "widget_list": "List", "widget_list_about": "One of your lists with its theme.",
    "widget_plans": "Plans", "widget_plans_about": "This week and the nearest tasks with a due date.",
    "widget_add": "Add a task", "widget_add_about": "Opens the entry of a new task.",
}


def used() -> set:
    found = set()
    for f in KOTLIN.rglob("*.kt"):
        s = f.read_text(encoding="utf-8")
        text = r'"((?:[^"\\$]|\\.)*)"'
        for p in (rf"\btr\({text}", rf"\baction\(\"\w+\", {text}", rf"(?:picture|color|light)\(\"\w+\", {text}", rf"[A-Z]+\({text}, {{ Icons",
                  rf"Frequency\.\w+ to {text}"):
            found |= set(re.findall(p, s))
        # Branches of a condition inside tr(…).
        if 'tr("Continue with $name")' in s:
            found |= {f"Continue with {x}" for x in ("Google", "Microsoft", "Apple")}
    return found | {"Default"}


def main() -> int:
    known = {**ios.dart(), **ios.OWN, **OWN}
    keys = used()
    quote = lambda s: '"' + s.replace("\\", "\\\\").replace('"', '\\"').replace("$", "\\$").replace("\n", "\\n") + '"'
    rows = "\n".join(f"    {quote(k)} to ({quote(known[k][0])} to {quote(known[k][1])})," for k in sorted(keys & known.keys()))
    files = {KOTLIN / "Texts.kt": f"""package io.github.lnikitin.runleo

/** English to Russian and Uzbek. Made by android/tools/strings.py. */
internal val texts = mapOf(
{rows}
)
"""}
    for folder, at in (("values", None), ("values-ru", 0), ("values-uz", 1)):
        items = "\n".join(f'    <string name="{name}">{escape(k if at is None else known[k][at])}</string>' for name, k in RESOURCES.items())
        files[MAIN / f"res/{folder}/strings.xml"] = f'<?xml version="1.0" encoding="utf-8"?>\n<!-- Made by android/tools/strings.py. -->\n<resources>\n{items}\n</resources>\n'

    missing = sorted(keys - known.keys())
    for k in missing:
        print("Not translated:", k)
    for k in sorted(OWN.keys() - keys):
        print("Not used:", k)
    for k in sorted(OWN.keys() & {**ios.dart(), **ios.OWN}.keys()):
        print("Already in another table:", k)
    old = [p for p, text in files.items() if not p.exists() or p.read_text(encoding="utf-8") != text]
    if "--check" in sys.argv:
        for p in old:
            print("Outdated, run android/tools/strings.py:", p.relative_to(ANDROID))
        return bool(missing or old)
    for p in old:
        p.write_text(files[p], encoding="utf-8")
    return bool(missing)


if __name__ == "__main__":
    sys.exit(main())
