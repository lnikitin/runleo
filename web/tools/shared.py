#!/usr/bin/env python3
"""Makes src/texts.ts and src/icons.ts from what all apps share.

The texts come from design/texts.json and the tools of the other apps, so that all of them use the same words. Texts that
exist only here are below. Run it after changing a text; with --check it only reports what is missing or outdated.
"""
import importlib.util
import json
import re
import sys
from pathlib import Path

HERE = Path(__file__).parents[1]
ROOT = HERE.parent
sys.dont_write_bytecode = True


def module(path: str):
    spec = importlib.util.spec_from_file_location(path.replace("/", "_"), ROOT / path)
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


# English: (Russian, Uzbek)
OWN = {
    "Time": ("Время", "Vaqt"),
    "Step options": ("Действия с шагом", "Bosqich amallari"),
    "Create task from step": ("Создать задачу из шага", "Bosqichdan vazifa yaratish"),
    "Install the app": ("Установить приложение", "Ilovani o‘rnatish"),
    "Asterleo opens in its own window and works without a connection.": ("Asterleo откроется в своём окне и будет работать без интернета.", "Asterleo o‘z oynasida ochiladi va internetsiz ishlaydi."),
    "Install": ("Установить", "O‘rnatish"),
    "Reminders": ("Напоминания", "Eslatmalar"),
    "They appear while Asterleo is open in this browser.": ("Они появляются, пока Asterleo открыт в этом браузере.", "Ular Asterleo shu brauzerda ochiq turganda chiqadi."),
    "The browser does not allow notifications. You can change this in its settings for this site.": (
        "Браузер запрещает уведомления. Это можно изменить в его настройках для этого сайта.",
        "Brauzer bildirishnomalarga ruxsat bermayapti. Buni brauzerning shu sayt sozlamalarida o‘zgartirish mumkin."),
    "The browser keeps the key and gives it to nobody, not even to this page. You will find the code in Asterleo on your phone or computer.": (
        "Браузер хранит ключ и никому его не выдаёт, даже этой странице. Код можно посмотреть в Asterleo на телефоне или компьютере.",
        "Brauzer kalitni saqlaydi va hech kimga, hatto shu sahifaga ham bermaydi. Kodni telefon yoki kompyuterdagi Asterleo’da ko‘rish mumkin."),
    "Save the recovery code before you sign out: this browser is the only place that still has it.": (
        "Сначала сохраните код восстановления: он есть только в этом браузере.",
        "Avval tiklash kodini saqlang: u faqat shu brauzerda bor."),
    "The tasks and the key will be erased from this browser. To come back you will need the recovery code.": (
        "Задачи и ключ будут стёрты из этого браузера. Чтобы вернуться, понадобится код восстановления.",
        "Vazifalar va kalit shu brauzerdan o‘chiriladi. Qaytish uchun tiklash kodi kerak bo‘ladi."),
    "A new version is ready": ("Готова новая версия", "Yangi versiya tayyor"),
    "Update": ("Обновить", "Yangilash"),
    "The browser has no room left for your tasks. Free some space.": ("В браузере не осталось места для задач. Освободите его.", "Brauzerda vazifalar uchun joy qolmadi. Joy bo‘shating."),
    "A browser encrypts only on pages with HTTPS. Open this page with https:// or use an app.": ("Браузер шифрует только на страницах с HTTPS. Откройте эту страницу через https:// или воспользуйтесь приложением.", "Brauzer faqat HTTPS sahifalarda shifrlaydi. Bu sahifani https:// orqali oching yoki ilovadan foydalaning."),
    "This browser is too old for Asterleo. Please update it.": ("Этот браузер слишком старый для Asterleo. Обновите его.", "Bu brauzer Asterleo uchun juda eski. Uni yangilang."),
}


def texts() -> dict:
    windows = module("rust/windows/tools/strings.py")
    return {**windows.texts(), **OWN}


def used(known: dict) -> set:
    string = r'"((?:[^"\\]|\\.)*)"'
    found = set()
    for f in [*HERE.glob("src/*.ts"), *HERE.glob("src/*.tsx"), *HERE.glob("src/ui/*.tsx")]:
        if f.name not in ("texts.ts", "icons.ts"):
            text = f.read_text(encoding="utf-8")
            found |= set(re.findall(rf"\b(?:tr|key)\(\s*{string}", text))
            found |= set(re.findall(string, text)) & known.keys()  # titles that are translated later
    return found


def icons() -> str:
    lines = []
    for f in sorted((ROOT / "rust/windows/ui/icons").glob("*.svg")):
        paths = re.findall(r' d="([^"]+)"', f.read_text())
        lines.append(f"  {json.dumps(f.stem)}: {json.dumps(' '.join(paths))},\n")
    return "/** Made by tools/shared.py: Fluent icons from Microsoft (MIT), drawn on 20 by 20. */\nexport const ICONS = {\n" + "".join(lines) + "} as const;\n"


def main() -> int:
    known = texts()
    needed = used(known)
    missing = sorted(needed - known.keys())
    for k in missing:
        print("Not translated:", k)
    for k in sorted(OWN.keys() - needed):
        print("Not used:", k)
    quote = lambda s: json.dumps(s, ensure_ascii=False)
    out = "/** Made by tools/shared.py: English, then Russian and Uzbek. */\nexport const TEXTS: Record<string, readonly [string, string]> = {\n"
    out += "".join(f"  {quote(k)}: [{quote(known[k][0])}, {quote(known[k][1])}],\n" for k in sorted(needed & known.keys())) + "};\n"
    outdated = False
    for name, new in {"src/texts.ts": out, "src/icons.ts": icons()}.items():
        path = HERE / name
        if path.exists() and path.read_text(encoding="utf-8") == new:
            continue
        outdated = True
        if "--check" in sys.argv:
            print(f"Outdated: {name}, run web/tools/shared.py")
        else:
            path.write_text(new, encoding="utf-8")
    return bool(missing or outdated and "--check" in sys.argv)


if __name__ == "__main__":
    sys.exit(main())
