import 'dart:io';

/// Interface languages. English strings in the code are the keys of the table below.
const languages = {'ru': 'Русский', 'en': 'English', 'uz': 'O‘zbekcha'};

String _language = _system();
String get language => _language;

String _system() {
  final code = Platform.localeName.split(RegExp('[-_.]')).first.toLowerCase();
  return languages.containsKey(code) ? code : 'en';
}

/// [code] is ru, en or uz; anything else means the system language.
void setLanguage(Object? code) => _language = languages.containsKey(code) ? code as String : _system();

/// Translates [text] and fills in {0}, {1} with [args].
String tr(String text, [List<Object> args = const []]) {
  final row = translations[text];
  var s = switch (_language) { 'ru' => row?.$1, 'uz' => row?.$2, _ => null } ?? text;
  for (final (i, a) in args.indexed) {
    s = s.replaceAll('{$i}', '$a');
  }
  return s;
}

const _weekdays = {
  'ru': ['пн', 'вт', 'ср', 'чт', 'пт', 'сб', 'вс'],
  'en': ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'],
  'uz': ['Dush', 'Sesh', 'Chor', 'Pay', 'Jum', 'Shan', 'Yak'],
};

/// Short name of a weekday, 1 = Monday.
String weekdayShort(int day) => _weekdays[_language]![day - 1];

/// Lowercases the first letter where the language calls for it in the middle of a phrase.
String inPhrase(String s) => _language == 'en' || s.isEmpty ? s : s[0].toLowerCase() + s.substring(1);

/// Date pattern with the day and month in the order used by the language.
String get dayMonth => _language == 'uz' ? 'd-MMMM' : 'd MMMM';
String get dayMonthYear => _language == 'uz' ? 'd-MMMM, y' : 'd MMMM y';

/// English: (Russian, Uzbek).
const translations = <String, (String, String)>{
  'Open RunLeo': ('Открыть RunLeo', 'RunLeo’ni ochish'),
  'Quit': ('Выход', 'Chiqish'),
  'Weekdays': ('По рабочим дням', 'Ish kunlari'),
  'Daily': ('Ежедневно', 'Har kuni'),
  'Weekly': ('Еженедельно', 'Har hafta'),
  'Monthly': ('Ежемесячно', 'Har oy'),
  'Yearly': ('Ежегодно', 'Har yili'),
  'Every {0} days': ('Каждые {0} дн.', 'Har {0} kunda'),
  'Every {0} weeks': ('Каждые {0} нед.', 'Har {0} haftada'),
  'Every {0} months': ('Каждые {0} мес.', 'Har {0} oyda'),
  'Every {0} years': ('Каждые {0} г.', 'Har {0} yilda'),
  'Reminders': ('Напоминания', 'Eslatmalar'),
  'Task reminders': ('Напоминания о задачах', 'Vazifalar haqida eslatmalar'),
  'Cannot reach the server': ('Нет связи с сервером', 'Server bilan aloqa yo‘q'),
  'There is no RunLeo server at this address': ('По этому адресу нет сервера RunLeo', 'Bu manzilda RunLeo serveri yo‘q'),
  'Wrong username or password': ('Неверное имя или пароль', 'Foydalanuvchi nomi yoki parol noto‘g‘ri'),
  'Sign-in required': ('Требуется вход', 'Tizimga kirish kerak'),
  'Too many attempts, try again in 15 minutes': ('Слишком много попыток, повторите через 15 минут', 'Urinishlar juda ko‘p, 15 daqiqadan keyin qayta urinib ko‘ring'),
  'Error {0}': ('Ошибка {0}', 'Xatolik {0}'),
  'Try again': ('Повторить', 'Qayta urinish'),
  'Sign out': ('Выйти', 'Chiqish'),
  'Sign in to your server': ('Войдите на свой сервер', 'Serveringizga kiring'),
  'Server address': ('Адрес сервера', 'Server manzili'),
  'Username': ('Имя пользователя', 'Foydalanuvchi nomi'),
  'Password': ('Пароль', 'Parol'),
  'Connecting…': ('Подключение…', 'Ulanmoqda…'),
  'Sign in': ('Войти', 'Kirish'),
  'Settings': ('Настройки', 'Sozlamalar'),
  'Language': ('Язык', 'Til'),
  'Theme': ('Тема', 'Mavzu'),
  'Same as system': ('Как в системе', 'Tizimdagidek'),
  'Light': ('Светлая', 'Yorug‘'),
  'Dark': ('Тёмная', 'Qorong‘i'),
  'Start with Windows': ('Запускать вместе с Windows', 'Windows bilan birga ishga tushirish'),
  'Reminders arrive while RunLeo is running, even minimized to the tray': ('Напоминания приходят, пока RunLeo работает, в том числе свёрнутым в трей', 'Eslatmalar RunLeo ishlab turganda, jumladan treyga yig‘ilganda ham keladi'),
  'Sign out?': ('Выйти?', 'Chiqasizmi?'),
  'Your data stays on the server.': ('Данные останутся на сервере.', 'Ma’lumotlaringiz serverda qoladi.'),
  'Changes not sent yet: {0}. They will be lost if you sign out.': ('Не отправлено изменений: {0}. При выходе они будут потеряны.', 'Hali yuborilmagan o‘zgarishlar: {0}. Chiqsangiz, ular yo‘qoladi.'),
  'My Day': ('Мой день', 'Mening kunim'),
  'Important': ('Важно', 'Muhim'),
  'Planned': ('Запланировано', 'Rejalashtirilgan'),
  'All': ('Все', 'Barchasi'),
  'Completed': ('Завершённые', 'Bajarilgan'),
  'Tasks': ('Задачи', 'Vazifalar'),
  'Today': ('Сегодня', 'Bugun'),
  'Tomorrow': ('Завтра', 'Ertaga'),
  'Yesterday': ('Вчера', 'Kecha'),
  'Save': ('Сохранить', 'Saqlash'),
  'Cancel': ('Отмена', 'Bekor qilish'),
  'Next week': ('Следующая неделя', 'Keyingi hafta'),
  'Pick a date': ('Выбрать дату', 'Sanani tanlash'),
  'Remove due date': ('Удалить срок', 'Muddatni olib tashlash'),
  'Later today': ('Позже сегодня', 'Bugun kechroq'),
  'Pick a date and time': ('Выбрать дату и время', 'Sana va vaqtni tanlash'),
  'Remove reminder': ('Удалить напоминание', 'Eslatmani olib tashlash'),
  'Custom': ('Настроить', 'Moslash'),
  'Do not repeat': ('Не повторять', 'Takrorlanmasin'),
  'Repeat every': ('Повторять каждые', 'Takrorlash oralig‘i'),
  'days': ('дней', 'kun'),
  'weeks': ('недель', 'hafta'),
  'months': ('месяцев', 'oy'),
  'years': ('лет', 'yil'),
  'Mark as not completed': ('Вернуть в работу', 'Bajarilmagan deb belgilash'),
  'Mark as completed': ('Завершить', 'Bajarilgan deb belgilash'),
  'Task deleted': ('Задача удалена', 'Vazifa o‘chirildi'),
  'Undo': ('Отменить', 'Qaytarish'),
  'Remove': ('Убрать', 'Olib tashlash'),
  'Back': ('Назад', 'Orqaga'),
  'Move to another list': ('Переместить в другой список', 'Boshqa ro‘yxatga ko‘chirish'),
  'Close': ('Закрыть', 'Yopish'),
  'Added to My Day': ('Добавлено в «Мой день»', '«Mening kunim»ga qo‘shilgan'),
  'Add to My Day': ('Добавить в «Мой день»', '«Mening kunim»ga qo‘shish'),
  'Remind me': ('Напомнить', 'Eslatish'),
  'Remind me at {0}': ('Напомнить в {0}', 'Eslatish vaqti: {0}'),
  'Add due date': ('Добавить срок', 'Muddat qo‘shish'),
  'Due: {0}': ('Срок: {0}', 'Muddat: {0}'),
  'Repeat': ('Повтор', 'Takrorlash'),
  'Add note': ('Добавить заметку', 'Izoh qo‘shish'),
  'Completed: {0}': ('Завершено: {0}', 'Bajarilgan: {0}'),
  'Created: {0}': ('Создано: {0}', 'Yaratilgan: {0}'),
  'Delete task': ('Удалить задачу', 'Vazifani o‘chirish'),
  'Step actions': ('Действия с шагом', 'Bosqich amallari'),
  'Turn into a task': ('Превратить в задачу', 'Vazifaga aylantirish'),
  'Delete step': ('Удалить шаг', 'Bosqichni o‘chirish'),
  'Add step': ('Добавить шаг', 'Bosqich qo‘shish'),
  'Search': ('Поиск', 'Qidiruv'),
  'New list': ('Новый список', 'Yangi ro‘yxat'),
  'Create': ('Создать', 'Yaratish'),
  'Create list': ('Создать список', 'Ro‘yxat yaratish'),
  'Create group': ('Создать группу', 'Guruh yaratish'),
  'New group': ('Новая группа', 'Yangi guruh'),
  'Sign in again to sync': ('Войдите заново, чтобы синхронизировать', 'Sinxronlash uchun qayta kiring'),
  'Waiting to be sent: {0}': ('Ждут отправки: {0}', 'Yuborilishini kutmoqda: {0}'),
  'New list in group': ('Новый список в группе', 'Guruhda yangi ro‘yxat'),
  'Rename': ('Переименовать', 'Nomini o‘zgartirish'),
  'Group name': ('Название группы', 'Guruh nomi'),
  'Ungroup': ('Разгруппировать', 'Guruhni tarqatish'),
  'Group options': ('Параметры группы', 'Guruh parametrlari'),
  'Earlier': ('Ранее', 'Avvalroq'),
  'Next 7 days': ('В ближайшие 7 дней', 'Yaqin 7 kunda'),
  'Later': ('Позже', 'Keyinroq'),
  'Sorted: {0}': ('Сортировка: {0}', 'Saralash: {0}'),
  'Clear sorting': ('Убрать сортировку', 'Saralashni bekor qilish'),
  'By importance': ('По важности', 'Muhimligi bo‘yicha'),
  'By due date': ('По сроку', 'Muddati bo‘yicha'),
  'Alphabetically': ('По алфавиту', 'Alifbo bo‘yicha'),
  'By creation date': ('По дате создания', 'Yaratilgan sanasi bo‘yicha'),
  'Plan your day': ('Планы на сегодня', 'Bugungi rejalar'),
  'Add the tasks you want to work on today. Tomorrow the list starts fresh.': ('Добавьте задачи, которыми займётесь сегодня. Завтра список начнётся с чистого листа.', 'Bugun bajarmoqchi bo‘lgan vazifalaringizni qo‘shing. Ertaga ro‘yxat yangidan boshlanadi.'),
  'No important tasks': ('Важных задач нет', 'Muhim vazifalar yo‘q'),
  'Star a task and it will appear here.': ('Отметьте задачу звёздочкой, и она появится здесь.', 'Vazifani yulduzcha bilan belgilang, u shu yerda paydo bo‘ladi.'),
  'Nothing planned': ('Ничего не запланировано', 'Hech narsa rejalashtirilmagan'),
  'Tasks with a due date appear here.': ('Здесь появятся задачи со сроком.', 'Muddati bor vazifalar shu yerda ko‘rinadi.'),
  'Nothing completed yet': ('Пока ничего не завершено', 'Hali hech narsa bajarilmagan'),
  'Completed tasks appear here.': ('Здесь появятся завершённые задачи.', 'Bajarilgan vazifalar shu yerda ko‘rinadi.'),
  'The list is empty': ('Список пуст', 'Ro‘yxat bo‘sh'),
  'Add your first task in the field below.': ('Добавьте первую задачу в поле внизу.', 'Birinchi vazifani pastdagi maydonga yozing.'),
  'Suggestions': ('Предложения', 'Takliflar'),
  'Sort': ('Сортировка', 'Saralash'),
  'Custom order': ('Свой порядок', 'O‘z tartibim'),
  'List options': ('Параметры списка', 'Ro‘yxat parametrlari'),
  'List name': ('Название списка', 'Ro‘yxat nomi'),
  'Color': ('Цвет', 'Rang'),
  'List color': ('Цвет списка', 'Ro‘yxat rangi'),
  'Hide completed': ('Скрыть завершённые', 'Bajarilganlarni yashirish'),
  'Show completed': ('Показать завершённые', 'Bajarilganlarni ko‘rsatish'),
  'Move to group “{0}”': ('В группу «{0}»', '«{0}» guruhiga ko‘chirish'),
  'Remove from group': ('Убрать из группы', 'Guruhdan chiqarish'),
  'Delete list': ('Удалить список', 'Ro‘yxatni o‘chirish'),
  'Delete list?': ('Удалить список?', 'Ro‘yxat o‘chirilsinmi?'),
  '“{0}” and all its tasks will be deleted permanently.': ('«{0}» и все его задачи будут удалены навсегда.', '«{0}» va undagi barcha vazifalar butunlay o‘chiriladi.'),
  'Delete': ('Удалить', 'O‘chirish'),
  'No suggestions': ('Предложений нет', 'Takliflar yo‘q'),
  'Due today or earlier': ('Срок сегодня или раньше', 'Muddati bugun yoki avvalroq'),
  'Not finished on previous days': ('Не завершено из прошлых дней', 'Oldingi kunlarda bajarilmagan'),
  'Recently added': ('Недавно добавленные', 'Yaqinda qo‘shilgan'),
  '{0} of {1}': ('{0} из {1}', '{0}/{1}'),
  'Note': ('Заметка', 'Izoh'),
  'Remove importance': ('Снять отметку «Важно»', '«Muhim» belgisini olib tashlash'),
  'Mark as important': ('Отметить как важное', 'Muhim deb belgilash'),
  'Remove from My Day': ('Убрать из «Моего дня»', '«Mening kunim»dan olib tashlash'),
  'Due today': ('Срок — сегодня', 'Muddat: bugun'),
  'Due tomorrow': ('Срок — завтра', 'Muddat: ertaga'),
  'Move to…': ('Переместить в…', 'Ko‘chirish…'),
  'Due date': ('Срок', 'Muddat'),
  'Reminder': ('Напоминание', 'Eslatma'),
  'Add a task': ('Добавить задачу', 'Vazifa qo‘shish'),
  'Add': ('Добавить', 'Qo‘shish'),
  'Search tasks, steps and notes': ('Поиск по задачам, шагам и заметкам', 'Vazifa, bosqich va izohlardan qidirish'),
  'Close search': ('Закрыть поиск', 'Qidiruvni yopish'),
  'Nothing found': ('Ничего не найдено', 'Hech narsa topilmadi'),
  'Continue': ('Продолжить', 'Davom etish'),
  'Change': ('Изменить', 'O‘zgartirish'),
  'Continue with Google': ('Войти через Google', 'Google orqali kirish'),
  'Continue with Microsoft': ('Войти через Microsoft', 'Microsoft orqali kirish'),
  'Sign in with a password': ('Войти с паролем', 'Parol bilan kirish'),
  'Finish signing in in the browser, then return here.': ('Завершите вход в браузере и вернитесь сюда.', 'Brauzerda kirishni yakunlang va shu yerga qayting.'),
  'Return to RunLeo. You can close this page.': ('Вернитесь в RunLeo. Эту страницу можно закрыть.', 'RunLeo’ga qayting. Bu sahifani yopishingiz mumkin.'),
  'Could not open the browser': ('Не удалось открыть браузер', 'Brauzerni ochib bo‘lmadi'),
  'Sign-in failed. Please try again.': ('Войти не удалось. Попробуйте ещё раз.', 'Kirib bo‘lmadi. Qayta urinib ko‘ring.'),
  'Sign-in was cancelled': ('Вход отменён', 'Kirish bekor qilindi'),
  'This account has no access. Ask the server administrator to add it.': ('У этой учётной записи нет доступа. Попросите администратора сервера добавить её.', 'Bu hisobga ruxsat berilmagan. Server administratoridan uni qo‘shishni so‘rang.'),
  'The provider did not confirm the email address of this account': ('Почта этой учётной записи не подтверждена', 'Bu hisobning elektron pochtasi tasdiqlanmagan'),
  'Your access has been turned off by the server administrator': ('Администратор сервера отключил вам доступ', 'Server administratori sizning ruxsatingizni o‘chirib qo‘ygan'),
};
