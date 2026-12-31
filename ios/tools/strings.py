#!/usr/bin/env python3
"""Makes the String Catalogs of the apps for the iPhone and the Mac.

Most translations come from design/texts.json, so that all apps use the same words. Texts that exist only
in these apps are below. Run it after changing a text; with --check it only reports what is missing or outdated.
"""
import json
import re
import sys
from pathlib import Path

IOS = Path(__file__).parents[1]
TEXTS = IOS.parent / "design/texts.json"

# English: (Russian, Uzbek)
OWN = {
    # The connector for Claude and ChatGPT
    "Add to Claude": ("Добавить в Claude", "Claude’ga qo‘shish"),
    "Claude and ChatGPT on this computer": ("Claude и ChatGPT на этом компьютере", "Shu kompyuterdagi Claude va ChatGPT"),
    "Copy the command": ("Скопировать команду", "Buyruqni nusxalash"),
    "Claude is not installed on this computer.": ("Claude не установлен на этом компьютере.", "Bu kompyuterga Claude o‘rnatilmagan."),
    "Claude opens a window: confirm the installation there.": ("Откроется окно Claude: подтвердите в нём установку.", "Claude oynasi ochiladi: o‘rnatishni o‘sha yerda tasdiqlang."),
    "Copied. Paste it where the other program asks for the command of an MCP server.": (
        "Скопировано. Вставьте команду там, где другая программа просит указать сервер MCP.",
        "Nusxalandi. Uni boshqa dastur MCP serveri buyrug‘ini so‘ragan joyga qo‘ying."),
    "Lists that they can see": ("Списки, которые им видны", "Ularga ko‘rinadigan ro‘yxatlar"),
    "They can read, add and change tasks when you ask them. What they read goes to Anthropic or OpenAI.": (
        "Они смогут читать, добавлять и менять задачи, когда вы их об этом попросите. Прочитанное попадает к Anthropic или OpenAI.",
        "Siz so‘raganingizda ular vazifalarni o‘qiy, qo‘sha va o‘zgartira oladi. O‘qilgan narsalar Anthropic yoki OpenAI’ga yuboriladi."),
    # The screens
    "Plans": ("Планы", "Rejalar"),
    "Lists": ("Списки", "Ro‘yxatlar"),
    "List": ("Список", "Ro‘yxat"),
    "Add your first task with the button below.": ("Добавьте первую задачу кнопкой внизу.", "Pastdagi tugma bilan birinchi vazifani qo‘shing."),
    "No tasks": ("Задач нет", "Vazifalar yo‘q"),
    "Overdue": ("Просрочено", "Muddati o‘tgan"),
    "Show a month": ("Показать месяц", "Oyni ko‘rsatish"),
    "Remind in an hour": ("Отложить на час", "Bir soatdan keyin eslatish"),
    "Move to tomorrow": ("Перенести на завтра", "Ertaga ko‘chirish"),
    "Open Asterleo and sign in, then share again.": ("Откройте Asterleo и войдите, а потом поделитесь ещё раз.", "Asterleo’ni ochib kiring, keyin yana ulashing."),
    "Next step": ("Следующий шаг", "Keyingi bosqich"),
    "None": ("Нет", "Yo‘q"),
    "Important tasks": ("Важные", "Muhim"),
    "With a due date": ("Со сроком", "Muddatli"),
    "With a note": ("С заметкой", "Izohli"),
    "In steps and notes": ("В шагах и заметках", "Bosqich va izohlarda"),
    "Your photo": ("Своё фото", "O‘z rasmim"),
    "No picture": ("Без картинки", "Rasmsiz"),
    "The photo stays on this device. Other devices show the theme chosen before it.": (
        "Фото остаётся на этом устройстве. На других устройствах видна тема, выбранная до него.",
        "Rasm shu qurilmada qoladi. Boshqa qurilmalarda undan oldin tanlangan mavzu ko‘rinadi."),
    "Apple account": ("Учётная запись Apple", "Apple hisobi"),
    "Notifications are off": ("Уведомления выключены", "Bildirishnomalar o‘chirilgan"),
    "Reminders will not appear. Tap to turn notifications on.": (
        "Напоминания не появятся. Нажмите, чтобы включить уведомления.", "Eslatmalar chiqmaydi. Bildirishnomalarni yoqish uchun bosing."),
    "Reminders set on another device reach this iPhone when Asterleo syncs. iOS decides how often that happens in the background.": (
        "Напоминания с других устройств попадают на этот iPhone при синхронизации. Как часто она идёт в фоне, решает iOS.",
        "Boshqa qurilmalardagi eslatmalar bu iPhone’ga sinxronlash paytida keladi. Fonda u qanchalik tez-tez bo‘lishini iOS hal qiladi."),
    "The server needs an update to sync with this version of the app": (
        "Серверу нужно обновление, чтобы синхронизироваться с этой версией приложения", "Ilovaning bu versiyasi bilan sinxronlash uchun serverni yangilash kerak"),
    "Source code": ("Исходный код", "Manba kodi"),
    "Tasks, lists and reminders on your phone and computer": (
        "Дела, списки и напоминания на телефоне и компьютере", "Vazifalar, ro‘yxatlar va eslatmalar telefon va kompyuteringizda"),
    "I have my own server": ("У меня свой сервер", "O‘z serverim bor"),
    "Another server": ("Другой сервер", "Boshqa server"),
    "By signing in, you accept the [terms of service]({0}/terms) and the [privacy policy]({0}/privacy).": (
        "Продолжая, вы принимаете [условия использования]({0}/terms) и [политику конфиденциальности]({0}/privacy).",
        "Davom etib, siz [foydalanish shartlari]({0}/terms) va [maxfiylik siyosatini]({0}/privacy) qabul qilasiz."),
    "Choose a list in the widget settings": ("Выберите список в настройках виджета", "Vidjet sozlamalarida ro‘yxatni tanlang"),
    "Tasks for today with check marks.": ("Задачи на сегодня с отметками.", "Bugungi vazifalar va belgilar."),
    "One of your lists with its theme.": ("Один из ваших списков с его темой.", "Ro‘yxatlaringizdan biri o‘z mavzusi bilan."),
    "This week and the nearest tasks with a due date.": ("Неделя и ближайшие задачи со сроком.", "Shu hafta va muddati yaqin vazifalar."),
    "Opens the entry of a new task.": ("Открывает ввод новой задачи.", "Yangi vazifa kiritishni ochadi."),
    "Import from Microsoft To Do": ("Импорт из Microsoft To Do", "Microsoft To Do’dan ko‘chirish"),
    "Lists, tasks, steps, notes, files, due dates, reminders and recurrences are copied. Nothing changes in Microsoft To Do.": (
        "Копируются списки, задачи, шаги, заметки, файлы, сроки, напоминания и повторы. В самом Microsoft To Do ничего не меняется.",
        "Ro‘yxatlar, vazifalar, bosqichlar, izohlar, fayllar, muddatlar, eslatmalar va takrorlashlar nusxalanadi. Microsoft To Do’da hech narsa o‘zgarmaydi."),
    "This device gets the tasks directly from Microsoft and encrypts them. The Asterleo server sees neither the tasks nor the permission to read them.": (
        "Устройство получает задачи прямо от Microsoft и шифрует их. Сервер Asterleo не видит ни задач, ни разрешения на их чтение.",
        "Qurilma vazifalarni to‘g‘ridan-to‘g‘ri Microsoft’dan oladi va shifrlaydi. Asterleo serveri vazifalarni ham, ularni o‘qish ruxsatini ham ko‘rmaydi."),
    "You can repeat the import at any time: there will be no duplicates, and what you have changed in Asterleo stays.": (
        "Импорт можно повторить в любой момент: дубликатов не будет, а ваши изменения в Asterleo сохранятся.",
        "Ko‘chirishni istalgan vaqtda takrorlash mumkin: nusxalar ko‘paymaydi, Asterleo’dagi o‘zgarishlaringiz saqlanadi."),
    "Groups of lists, My Day and themes are not copied.": (
        "Не копируются группы списков, «Мой день» и темы.", "Ro‘yxatlar guruhlari, «Mening kunim» va mavzular nusxalanmaydi."),
    "This server is not set up for the import. Its administrator can turn it on.": (
        "Импорт на этом сервере не настроен. Включить его может администратор.",
        "Bu serverda ko‘chirish sozlanmagan. Uni administrator yoqishi mumkin."),
    "Instructions": ("Инструкция", "Yo‘riqnoma"),
    "Reading your tasks…": ("Загружаются задачи…", "Vazifalar yuklanmoqda…"),
    "Lists: {0} of {1}": ("Списки: {0} из {1}", "Ro‘yxatlar: {0}/{1}"),
    "Tasks: {0}": ("Задачи: {0}", "Vazifalar: {0}"),
    "Import finished": ("Импорт завершён", "Ko‘chirish tugadi"),
    "Copying the files…": ("Копируются файлы…", "Fayllar nusxalanmoqda…"),
    "Tasks with files: {0} of {1}": ("Задачи с файлами: {0} из {1}", "Faylli vazifalar: {0}/{1}"),
    "Skip the files": ("Пропустить файлы", "Fayllarni o‘tkazib yuborish"),
    "Files added: {0}": ("Добавлено файлов: {0}", "Qo‘shilgan fayllar: {0}"),
    "Tasks added: {0}": ("Добавлено задач: {0}", "Qo‘shilgan vazifalar: {0}"),
    "Tasks updated: {0}": ("Обновлено задач: {0}", "Yangilangan vazifalar: {0}"),
    "Already up to date: {0}": ("Без изменений: {0}", "O‘zgarishsiz: {0}"),
    "Deleted in Asterleo and not brought back: {0}": ("Удалены в Asterleo и не возвращены: {0}", "Asterleo’da o‘chirilgan va qaytarilmagan: {0}"),
    "Bring back": ("Вернуть", "Qaytarish"),
    "Check the recurrence of these tasks: Asterleo repeats them in a simpler way.": (
        "Проверьте повтор этих задач: в Asterleo он проще.", "Bu vazifalarning takrorlanishini tekshiring: Asterleo’da u soddaroq."),
    "Not all files of these tasks were copied. They are still in Microsoft To Do.": (
        "Не все файлы этих задач удалось скопировать. Они остались в Microsoft To Do.", "Bu vazifalarning hamma fayllari nusxalanmadi. Ular Microsoft To Do’da qoldi."),
    "Cannot reach Microsoft": ("Нет связи с Microsoft", "Microsoft bilan aloqa yo‘q"),
    "Microsoft did not allow access to the tasks. A work or school account may need the permission of its administrator.": (
        "Microsoft не разрешил доступ к задачам. Для рабочей или учебной учётной записи может понадобиться разрешение администратора.",
        "Microsoft vazifalarga ruxsat bermadi. Ish yoki o‘quv hisobi uchun administrator ruxsati kerak bo‘lishi mumkin."),
    "Microsoft answered with an error: {0}. Please try again later.": (
        "Microsoft ответил ошибкой {0}. Попробуйте позже.", "Microsoft xatolik qaytardi: {0}. Keyinroq urinib ko‘ring."),
    "Recovery code": ("Код восстановления", "Tiklash kodi"),
    "Needed to connect a new device": ("Нужен, чтобы подключить новое устройство", "Yangi qurilmani ulash uchun kerak"),
    "Save your recovery code": ("Сохраните код восстановления", "Tiklash kodini saqlang"),
    "Your tasks are encrypted on this device before they are sent. Nobody else can read them, not even the server.": (
        "Задачи шифруются на этом устройстве до отправки. Прочитать их не может никто другой, даже сервер.",
        "Vazifalar yuborilishidan oldin shu qurilmada shifrlanadi. Ularni boshqa hech kim, hatto server ham o‘qiy olmaydi."),
    "If you lose all your devices, only this code brings your tasks back. Keep it in a password manager or on paper.": (
        "Если вы потеряете все устройства, вернуть задачи можно только этим кодом. Храните его в менеджере паролей или на бумаге.",
        "Barcha qurilmalaringizni yo‘qotsangiz, vazifalarni faqat shu kod qaytaradi. Uni parollar menejerida yoki qog‘ozda saqlang."),
    "To connect a new device, sign in on it and scan this QR code or type the code.": (
        "Чтобы подключить новое устройство, войдите на нём и отсканируйте этот QR-код или введите код.",
        "Yangi qurilmani ulash uchun unda tizimga kiring va shu QR kodni skanerlang yoki kodni kiriting."),
    "Do not show this code to anyone: it opens all your tasks.": (
        "Никому не показывайте этот код: он открывает все ваши задачи.", "Bu kodni hech kimga ko‘rsatmang: u barcha vazifalaringizni ochadi."),
    "Copy": ("Скопировать", "Nusxalash"),
    "Copied": ("Скопировано", "Nusxalandi"),
    "Save to…": ("Сохранить в…", "Saqlash…"),
    "I have saved the code": ("Код сохранён", "Kodni saqladim"),
    "Enter the recovery code": ("Введите код восстановления", "Tiklash kodini kiriting"),
    "Your tasks are encrypted, and only your devices have the key. On a device where you are already signed in, open Settings → Recovery code.": (
        "Задачи зашифрованы, ключ есть только на ваших устройствах. На устройстве, где вы уже вошли, откройте «Настройки» → «Код восстановления».",
        "Vazifalaringiz shifrlangan, kalit faqat sizning qurilmalaringizda bor. Avval kirgan qurilmangizda «Sozlamalar» → «Tiklash kodi» bo‘limini oching."),
    "Scan the QR code": ("Сканировать QR-код", "QR kodni skanerlash"),
    "Point the camera at the QR code on your other device": ("Наведите камеру на QR-код на другом устройстве", "Kamerani boshqa qurilmangizdagi QR kodga qarating"),
    "There is a mistake in the code. Check the characters.": ("В коде ошибка. Проверьте символы.", "Kodda xato bor. Belgilarni tekshiring."),
    "This is the code of another account": ("Это код другой учётной записи", "Bu boshqa hisobning kodi"),
    "I do not have the code": ("У меня нет кода", "Menda kod yo‘q"),
    "Start over?": ("Начать заново?", "Qaytadan boshlaysizmi?"),
    "Without the code nobody can read the tasks on the server. They will be deleted, and you will get a new code. Tasks that are still on your other devices will come back when you enter the new code there.": (
        "Без кода задачи на сервере не прочитает никто. Они будут удалены, а вы получите новый код. Задачи, которые остались на других ваших устройствах, вернутся, когда вы введёте там новый код.",
        "Kodsiz serverdagi vazifalarni hech kim o‘qiy olmaydi. Ular o‘chiriladi va siz yangi kod olasiz. Boshqa qurilmalaringizda qolgan vazifalar u yerda yangi kod kiritilganda qaytadi."),
    "Delete and start over": ("Удалить и начать заново", "O‘chirish va qaytadan boshlash"),
    "The data is encrypted with a new key. Enter the recovery code.": (
        "Данные зашифрованы новым ключом. Введите код восстановления.", "Ma’lumotlar yangi kalit bilan shifrlangan. Tiklash kodini kiriting."),
    "Save the recovery code: without it you may lose your tasks": (
        "Сохраните код восстановления: без него задачи можно потерять", "Tiklash kodini saqlang: usiz vazifalarni yo‘qotishingiz mumkin"),
    "Update the app to keep syncing": ("Обновите приложение, чтобы синхронизация продолжилась", "Sinxronlash davom etishi uchun ilovani yangilang"),
    "Your other Apple devices get the key through iCloud Keychain.": (
        "Другие ваши устройства Apple получают ключ через Связку ключей iCloud.", "Boshqa Apple qurilmalaringiz kalitni iCloud Keychain orqali oladi."),
    "Add your first task below.": ("Добавьте первую задачу внизу.", "Birinchi vazifani pastda qo‘shing."),
    "Choose a task in the list": ("Выберите задачу в списке", "Ro‘yxatdan vazifani tanlang"),
    "Task": ("Задача", "Vazifa"),
    "Step": ("Шаг", "Bosqich"),
    "Move up": ("Переместить выше", "Yuqoriga ko‘chirish"),
    "Move down": ("Переместить ниже", "Pastga ko‘chirish"),
    "Sync now": ("Синхронизировать", "Sinxronlash"),
    "Account": ("Учётная запись", "Hisob"),
    "General": ("Основные", "Umumiy"),
    "Show": ("Показать", "Ko‘rsatish"),
    "Open at login": ("Открывать при входе", "Kirishda ochish"),
    "Reminders set on another device appear on this Mac only while Asterleo is running.": (
        "Напоминания с других устройств появляются на этом Mac, только пока Asterleo запущен.",
        "Boshqa qurilmalardagi eslatmalar bu Mac’da faqat Asterleo ishlab turganda chiqadi."),
    "Turn on": ("Включить", "Yoqish"),
    "Confirm that it is you": ("Подтвердите, что это вы", "Bu siz ekaningizni tasdiqlang"),
}

# English: one, other; Russian: one, few, many, other; Uzbek does not change the noun.
PLURALS = {
    "%lld tasks": (("%lld task", "%lld tasks"), ("%lld задача", "%lld задачи", "%lld задач", "%lld задачи"), "%lld ta vazifa"),
    "%lld completed": (("%lld completed", "%lld completed"), ("%lld завершена", "%lld завершены", "%lld завершено", "%lld завершено"), "%lld tasi bajarilgan"),
}

INFO = {
    "NSCameraUsageDescription": (
        "Asterleo uses the camera to scan the QR code of your other device and to add photos to tasks.",
        "Asterleo использует камеру, чтобы сканировать QR-код с другого вашего устройства и добавлять фото к задачам.",
        "Asterleo boshqa qurilmangizdagi QR kodni skanerlash va vazifalarga surat qo‘shish uchun kameradan foydalanadi."),
    "NSFaceIDUsageDescription": (
        "Asterleo checks that it is you before it shows the recovery code.",
        "Asterleo проверяет, что это вы, перед показом кода восстановления.",
        "Asterleo tiklash kodini ko‘rsatishdan oldin bu siz ekaningizni tekshiradi."),
    "NSLocalNetworkUsageDescription": (
        "Asterleo connects to your own server if it is on your local network.",
        "Asterleo подключается к вашему серверу, если он находится в локальной сети.",
        "Serveringiz mahalliy tarmoqda bo‘lsa, Asterleo unga ulanadi."),
}


def shared() -> dict:
    return {k: tuple(v) for k, v in json.loads(TEXTS.read_text(encoding="utf-8")).items()}


def used(*folders: str) -> set:
    """Texts in the code: tr("…"), titles of widgets and intents, names of themes."""
    found = set()
    for f in [x for folder in folders for x in IOS.glob(f"{folder}/*.swift")]:
        s = f.read_text(encoding="utf-8")
        string = r'"((?:[^"\\]|\\.)*)"'
        for p in (rf"\btr\({string}", rf"(?:configurationDisplayName|description)\({string}", rf"(?:LocalizedStringResource|TypeDisplayRepresentation) = {string}",
                  rf"@Parameter\(title: {string}", rf"\.init\(id: \"[a-z_]*\", name: {string}"):
            found |= {x.replace('\\"', '"') for x in re.findall(p, s)}
    return found


def unit(value: str) -> dict:
    return {"stringUnit": {"state": "translated", "value": value}}


def forms(names, values) -> dict:
    return {"variations": {"plural": {n: unit(v) for n, v in zip(names, values)}}}


def catalog(strings: dict) -> str:
    return json.dumps({"sourceLanguage": "en", "strings": dict(sorted(strings.items())), "version": "1.0"}, ensure_ascii=False, indent=2) + "\n"


def main() -> int:
    known = {**shared(), **OWN}
    files, missing, needed = {}, set(), set()
    for folder, *parts in (("App", "Common", "Shared"), ("Mac", "Common", "Shared"), ("Widgets", "Shared"), ("Share", "Shared"), ("Push", "Shared")):
        keys = used(folder, *parts)
        needed |= keys
        missing |= keys - known.keys()
        strings = {k: {"extractionState": "manual", "localizations": {"en": unit(k), "ru": unit(known[k][0]), "uz": unit(known[k][1])}} for k in keys & known.keys()}
        for k, (en, ru, uz) in PLURALS.items():
            strings[k] = {"extractionState": "manual", "localizations": {
                "en": forms(("one", "other"), en), "ru": forms(("one", "few", "many", "other"), ru), "uz": unit(uz)}}
        files[IOS / folder / "Localizable.xcstrings"] = catalog(strings)
    for folder, names in (("App", INFO), ("Mac", ["NSLocalNetworkUsageDescription"])):
        files[IOS / folder / "InfoPlist.xcstrings"] = catalog(
            {k: {"extractionState": "manual", "localizations": {lang: unit(v) for lang, v in zip(("en", "ru", "uz"), INFO[k])}} for k in names})

    for k in sorted(missing):
        print("Not translated:", k)
    for k in sorted(OWN.keys() - needed):
        print("Not used:", k)
    for k in sorted(OWN.keys() & shared().keys()):
        print("Already in design/texts.json:", k)
    old = [p for p, text in files.items() if not p.exists() or p.read_text(encoding="utf-8") != text]
    if "--check" in sys.argv:
        for p in old:
            print("Outdated, run ios/tools/strings.py:", p.relative_to(IOS))
        return bool(missing or old)
    for p in old:
        p.write_text(files[p], encoding="utf-8")
    return bool(missing)


if __name__ == "__main__":
    sys.exit(main())
