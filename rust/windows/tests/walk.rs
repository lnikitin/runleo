//! Walks through the program without a screen, against server/tests/chaos.py, and draws its windows into ASTERLEO_SHOTS.

use i_slint_backend_testing::ElementHandle;
use asterleo_app::{App, MainWindow, program::Program, system};
use asterleo_core::*;
use serde_json::{Value, json};
use slint::platform::software_renderer::{MinimalSoftwareWindow, RepaintBufferType};
use slint::platform::{EventLoopProxy, Key, Platform, PointerEventButton, WindowAdapter, WindowEvent};
use slint::{ComponentHandle, Global, LogicalPosition, Model, PhysicalSize, Rgb8Pixel, SharedPixelBuffer, SharedString};
use std::path::PathBuf;
use std::rc::Rc;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

type Job = Box<dyn FnOnce() + Send>;
static JOBS: Mutex<Vec<Job>> = Mutex::new(Vec::new());

struct Proxy;
impl EventLoopProxy for Proxy {
    fn quit_event_loop(&self) -> Result<(), slint::EventLoopError> {
        Ok(())
    }
    fn invoke_from_event_loop(&self, job: Job) -> Result<(), slint::EventLoopError> {
        JOBS.lock().unwrap().push(job);
        Ok(())
    }
}

struct Headless(Rc<MinimalSoftwareWindow>, Instant);
impl Platform for Headless {
    fn create_window_adapter(&self) -> Result<Rc<dyn WindowAdapter>, slint::PlatformError> {
        Ok(self.0.clone())
    }
    fn duration_since_start(&self) -> Duration {
        self.1.elapsed()
    }
    fn new_event_loop_proxy(&self) -> Option<Box<dyn EventLoopProxy>> {
        Some(Box::new(Proxy))
    }
}

struct Walk {
    window: Rc<MinimalSoftwareWindow>,
    ui: MainWindow,
    shots: Option<PathBuf>,
}

impl Walk {
    fn step(&self) {
        slint::platform::update_timers_and_animations();
        let jobs = std::mem::take(&mut *JOBS.lock().unwrap());
        jobs.into_iter().for_each(|j| j());
        std::thread::sleep(Duration::from_millis(5));
    }

    fn rest(&self, ms: u64) {
        let end = Instant::now() + Duration::from_millis(ms);
        while Instant::now() < end {
            self.step();
        }
    }

    fn until(&self, what: &str, mut done: impl FnMut() -> bool) {
        let end = Instant::now() + Duration::from_secs(20);
        while !done() {
            if Instant::now() > end {
                self.shot("failure");
                panic!("{what}");
            }
            self.step();
        }
    }

    fn size(&self, width: u32, height: u32, scale: f32) {
        self.window.dispatch_event(WindowEvent::ScaleFactorChanged { scale_factor: scale });
        self.window.set_size(PhysicalSize::new((width as f32 * scale) as u32, (height as f32 * scale) as u32));
        self.rest(600);
    }

    fn shot(&self, name: &str) {
        let Some(folder) = &self.shots else { return };
        self.rest(60);
        let size = self.window.window().size();
        let mut picture = SharedPixelBuffer::<Rgb8Pixel>::new(size.width, size.height);
        self.window.request_redraw();
        self.window.draw_if_needed(|r| drop(r.render(picture.make_mut_slice(), size.width as usize)));
        image::save_buffer(folder.join(format!("{name}.png")), picture.as_bytes(), size.width, size.height, image::ColorType::Rgb8).unwrap();
    }

    fn find(&self, label: &str) -> ElementHandle {
        let mut found = None;
        self.until(&format!("There is no “{label}”"), || {
            found = ElementHandle::find_by_accessible_label(&self.ui, label).last();
            found.is_some()
        });
        found.unwrap()
    }

    fn click(&self, label: &str) {
        self.rest(30);
        self.press(&self.find(label), PointerEventButton::Left);
    }

    fn press(&self, e: &ElementHandle, button: PointerEventButton) {
        let (at, size) = (e.absolute_position(), e.size());
        let position = LogicalPosition::new(at.x + size.width / 2.0, at.y + size.height / 2.0);
        self.window.dispatch_event(WindowEvent::PointerMoved { position });
        self.window.dispatch_event(WindowEvent::PointerPressed { position, button });
        self.window.dispatch_event(WindowEvent::PointerReleased { position, button });
        self.rest(30);
    }

    fn key(&self, text: impl Into<SharedString>) {
        let text = text.into();
        self.window.dispatch_event(WindowEvent::KeyPressed { text: text.clone() });
        self.window.dispatch_event(WindowEvent::KeyReleased { text });
        self.step();
    }

    fn shortcut(&self, text: &str) {
        self.window.dispatch_event(WindowEvent::KeyPressed { text: Key::Control.into() });
        self.key(text);
        self.window.dispatch_event(WindowEvent::KeyReleased { text: Key::Control.into() });
        self.rest(30);
    }

    fn write(&self, text: &str) {
        text.chars().for_each(|c| self.key(c));
    }

    fn app(&self) -> App<'_> {
        App::get(&self.ui)
    }
}

/// The user's other device
fn second(server: &str, name: &str, keys: &Keys) -> Arc<Syncer> {
    let syncer = Syncer::new(Storage::new(std::env::temp_dir().join(format!("asterleo-{}", random_id()))), system::tokens("".as_ref()), true);
    syncer.sign_in(&syncer.api(server).login(name, "test-password", "phone").unwrap());
    assert!(syncer.unlock(keys).unwrap());
    syncer.sync(false).unwrap();
    Arc::new(syncer)
}

/// The account from the design drafts
fn fill(db: &mut Database) {
    let today = Day::today();
    let [trip, islands, work] = ["Поездка в Ташкент", "Отпуск на островах", "Работа"].map(|n| db.add_list(n, None));
    let own = db.add_group("Личное");
    let [home, sport, shopping] = ["Дом", "Тренировки", "Покупки"].map(|n| db.add_list(n, Some(&own)));
    for (list, theme) in [(&trip, "uzbekistan"), (&islands, "philippines"), (&work, "city"), (&home, "autumn"), (&sport, "forest"), (&shopping, "pink")] {
        db.set_theme(&View::List(list.clone()), Some(theme));
    }
    db.set_theme(&View::MyDay, Some("mountains"));
    let tasks = db.default_list().unwrap().id().to_string();
    db.set_theme(&View::List(tasks), Some("ocean"));
    let new = |title| NewTask { title, ..NewTask::default() };
    // New tasks go to the top of a list, so the last ones here come first.
    db.add_task(NewTask { list: Some(&trip), ..new("Собрать чемодан 🧳") });
    db.add_task(NewTask { list: Some(&trip), due: Some(today + 3), ..new("Обменять деньги") });
    db.add_task(NewTask { list: Some(&trip), my_day: true, ..new("Купить билеты в Ташкент") });
    db.add_task(NewTask { list: Some(&trip), important: true, due: Some(today + 4), reminder: Some((today + 4).time(9, 30)), ..new("Регистрация на рейс") });
    for title in ["Продлить паспорт", "Выбрать даты"] {
        let id = db.add_task(NewTask { list: Some(&trip), ..new(title) }).unwrap();
        db.set_done(&id, true);
    }
    db.add_task(NewTask { list: Some(&islands), due: Some(today + 6), ..new("Забронировать билеты в музей") });
    let rent = db.add_task(NewTask { list: Some(&home), my_day: true, due: Some(today - 1), recurrence: Some(Recurrence::every(Frequency::Monthly)), ..new("Оплатить аренду") }).unwrap();
    db.set_note(&rent, "Квитанция приходит на почту", "");
    db.add_task(NewTask { list: Some(&home), due: Some(today + 1), recurrence: Some(Recurrence::new(Frequency::Weekly, 2, [])), ..new("Генеральная уборка") });
    db.add_task(NewTask { list: Some(&sport), ..new("Собрать сумку на тренировку") });
    db.add_task(NewTask { list: Some(&shopping), due: Some(today + 1), ..new("Выбрать подарки") });
    db.add_task(NewTask { due: Some(today), ..new("Забрать посылку") });
    let doctor = db.add_task(NewTask { my_day: true, ..new("Записаться к врачу") }).unwrap();
    db.set_done(&doctor, true);
    let talk = db.add_task(NewTask { list: Some(&work), important: true, my_day: true, due: Some(today), ..new("Подготовить презентацию") }).unwrap();
    db.set_note(&talk, "Начать с выводов, таблицы убрать в приложение. Уложиться в 10 слайдов.", "");
    let numbers = db.add_step("Собрать цифры за квартал", &talk);
    db.change(Table::Steps, &numbers, [("is_completed", true.into())]);
    db.add_step("Сделать слайды", &talk);
}

#[test]
fn walk() {
    let Ok(server) = std::env::var("ASTERLEO_TEST_SERVER") else { return };
    let name = format!("w{}", now() % 1_000_000_000);
    ureq_get(&format!("{server}/chaos?rate=0&user={name}"));
    let window = MinimalSoftwareWindow::new(RepaintBufferType::NewBuffer);
    slint::platform::set_platform(Box::new(Headless(window.clone(), Instant::now()))).unwrap();
    let folder = std::env::temp_dir().join(format!("asterleo-{}", random_id()));
    let storage = Storage::new(&folder);
    storage.edit(|db| {
        db.set("lang", "ru");
        db.set("mode", 1);
    });
    let mut syncer = Syncer::new(storage, system::tokens("".as_ref()), true);
    syncer.service = service();
    Program::hear_others(&mut syncer);
    let syncer = Arc::new(syncer);
    let ui = MainWindow::new().unwrap();
    let program = Program::start(&ui, syncer.clone());
    ui.show().unwrap();
    let w = Walk { window, ui, shots: std::env::var_os("ASTERLEO_SHOTS").map(Into::into) };
    w.size(1100, 720, 1.25);

    // Signing in and the recovery code
    w.shot("01-sign-in");
    w.click("Адрес сервера");
    w.write(&server);
    w.click("Продолжить");
    w.click("Имя пользователя");
    w.write(&name);
    w.click("Пароль");
    w.write("test-password");
    w.shot("02-password");
    w.key(Key::Return);
    w.until("The recovery code does not appear", || w.app().get_panel() == "code");
    w.shot("03-code");
    let keys = syncer.keys().unwrap();
    assert_eq!(w.app().get_code().as_str(), keys.recovery_code());
    w.click("Код сохранён");
    w.until("The first sync does not end", || w.app().get_panel() == "");
    w.shot("04-empty");

    // Everything that the other device does appears at once.
    let phone = second(&server, &name, &keys);
    phone.storage.edit(fill);
    let start = Instant::now();
    phone.sync(false).unwrap();
    w.until("The tasks of the other device do not appear", || w.app().get_lines().iter().any(|l| l.title == "Подготовить презентацию"));
    println!("the tasks of the other device are here after {} ms", start.elapsed().as_millis());
    w.rest(400);
    w.shot("05-my-day");

    // A new task with the keyboard
    w.shortcut("n");
    w.write("Позвонить маме");
    w.shot("06-new-task");
    w.key(Key::Return);
    let db = || syncer.storage.read();
    let find = |title: &str| db().tasks().into_iter().find(|t| t.title() == title);
    let call = find("Позвонить маме").expect("the task was not added");
    assert_eq!(call.my_day(), Some(Day::today()));
    let has = |title: &str| phone.storage.read().tasks().iter().any(|t| t.title() == title);
    w.until("The task does not reach the other device", || {
        phone.sync(false).unwrap();
        has("Позвонить маме")
    });

    // The details: title, step, note, due date
    w.click("Подготовить презентацию");
    w.rest(100);
    w.shot("07-task");
    w.click("Добавить шаг");
    w.write("Показать Ане");
    w.key(Key::Return);
    let talk = find("Подготовить презентацию").unwrap();
    assert_eq!(db().steps_of(talk.id()).last().unwrap().title(), "Показать Ане");
    w.click("Заметка");
    w.write(" И примеры.");
    w.shot("07a-note");
    // The other device changes the same note at the same moment.
    phone.storage.edit(|db| {
        let old = db.task(talk.id()).unwrap().note().to_string();
        db.set_note(talk.id(), &format!("Срок — пятница\n{old}"), &old);
    });
    phone.sync(false).unwrap();
    w.until("The two notes are not joined", || {
        let note = find("Подготовить презентацию").unwrap().note().to_string();
        note.contains("Срок — пятница") && note.contains("И примеры.")
    });
    // Formatting: a list, bold letters, a heading, a link
    let note = || find("Подготовить презентацию").unwrap().note().to_string();
    let start = note();
    w.write("\n- хлеб\n2 * 3\n\n");
    w.shortcut("b");
    w.write("итого");
    w.until("The formatting is not saved", || note() == format!("{start}\n- хлеб\n- 2 * 3\n**итого**"));
    w.click("Заголовок");
    w.until("The heading is not saved", || note().ends_with("\n# **итого**"));
    for _ in 0..5 {
        w.window.dispatch_event(WindowEvent::KeyPressed { text: Key::Shift.into() });
        w.key(Key::LeftArrow);
        w.window.dispatch_event(WindowEvent::KeyReleased { text: Key::Shift.into() });
    }
    w.click("Ссылка");
    w.shortcut("a");
    w.write("example.com/total");
    w.shot("07b-link");
    w.key(Key::Return);
    w.until("The link is not saved", || note().ends_with("\n# **[итого](https://example.com/total)**"));
    // The other device goes on with it.
    phone.sync(false).unwrap();
    phone.storage.edit(|db| {
        let old = db.task(talk.id()).unwrap().note().to_string();
        db.set_note(talk.id(), &old.replace("хлеб", "*«хлеб»*, см. https://example.com/a_b"), &old);
    });
    phone.sync(false).unwrap();
    w.until("The formatting of the other device does not appear", || w.app().get_draft().contains("см. https://example.com/a_b"));
    w.shot("07c-note");
    w.click("Назад");
    w.rest(100);
    program.open_link("asterleo://task/none");
    program.open_task(talk.id());
    w.size(1100, 1100, 1.25);
    w.shot("07d-note-in-task");
    w.size(1100, 720, 1.25);
    assert_eq!(w.app().get_note().iter().map(|l| l.kind).collect::<Vec<_>>(), [0, 0, 0, 3, 3, 1]);
    // Categories
    w.app().invoke_new_category(talk.id().into());
    w.write("Срочно");
    w.key(Key::Return);
    w.app().invoke_set_category(talk.id().into(), "Срочно".into(), true);
    w.until("The category does not reach the other device", || {
        std::thread::sleep(Duration::from_millis(60));
        phone.sync(false).unwrap();
        phone.storage.read().task(talk.id()).unwrap().categories() == ["Срочно"]
    });
    assert!(w.app().invoke_has_category(talk.id().into(), "Срочно".into(), 0));
    w.shot("07e-category");
    w.click("Срок");
    w.rest(100);
    w.shot("08-menu");
    w.key(Key::Escape);
    program.open_panel("");

    // Files: chosen here, added on the other device, opened and deleted. The window is high enough for all of them.
    w.size(1100, 960, 1.25);
    let source = std::env::temp_dir().join(format!("asterleo-{}", random_id()));
    std::fs::create_dir_all(&source).unwrap();
    let content = |size: u64| (0..size).map(|i| (i * i % 251) as u8).collect::<Vec<u8>>();
    let make = |name: &str, content: &[u8]| {
        std::fs::write(source.join(name), content).unwrap();
        source.join(name)
    };
    system::CHOSEN.lock().unwrap().extend([make("Презентация Q4.pptx", &content(3_300_000)), make("Смета.xlsx", &content(310_000))]);
    w.click("Добавить файл");
    let names = || phone.storage.read().task(talk.id()).unwrap().files().iter().map(|f| f.name.clone()).collect::<Vec<_>>();
    // The server limits how often one may ask.
    let look = || {
        std::thread::sleep(Duration::from_millis(60));
        phone.sync(false).unwrap();
    };
    w.until("The files do not reach the other device", || {
        look();
        names() == ["Презентация Q4.pptx", "Смета.xlsx"]
    });
    let there = phone.fetch_file(&phone.storage.read().task(talk.id()).unwrap().files()[0], &|_| ()).unwrap();
    assert!(std::fs::read(there).unwrap() == content(3_300_000));
    phone.add_file(talk.id(), &make("Фото зала.jpg", &content(4_800))).unwrap();
    phone.send_files(&|_, _| (), &|| ()).unwrap();
    phone.sync(false).unwrap();
    w.until("The file of the other device does not appear", || w.app().get_files().iter().any(|f| f.name == "Фото зала.jpg" && f.about == "5 КБ"));
    w.rest(200);
    w.click("Фото зала.jpg");
    let opened = || system::ASKED.lock().unwrap().iter().find_map(|x| x.strip_prefix("open ").filter(|x| x.ends_with("Фото зала.jpg")).map(PathBuf::from));
    w.until("The file is not opened", || opened().is_some());
    assert!(std::fs::read(opened().unwrap()).unwrap() == content(4_800));
    w.shot("08b-files");
    let large = make("Видео.mp4", &[]);
    std::fs::File::options().write(true).open(&large).unwrap().set_len(51 << 20).unwrap();
    system::CHOSEN.lock().unwrap().push(large);
    w.click("Добавить файл");
    w.until("Nobody says that the file is too large", || w.app().get_said() == "Файл «Видео.mp4» слишком большой. Можно добавить файл до 50 МБ.");
    w.shot("08c-too-large");
    w.app().set_said("".into());
    w.click("Удалить файл: Смета.xlsx");
    w.shot("08d-delete-file");
    w.click("Удалить");
    w.until("The file is not deleted on the other device", || {
        look();
        names() == ["Презентация Q4.pptx", "Фото зала.jpg"]
    });
    let _ = std::fs::remove_dir_all(source);
    w.size(1100, 720, 1.25);
    program.open_panel("settings");
    w.until("The settings do not say how much room there is", || w.app().get_files_room() == "Занято 3,2 МБ из 250 МБ");
    w.shot("08e-settings");
    program.open_panel("");

    // Moving a task with the mouse
    w.click("Закрыть");
    let titles = || w.app().get_lines().iter().filter(|l| l.kind == 0 && !l.done).map(|l| l.title.to_string()).collect::<Vec<_>>();
    let before = titles();
    let (from, to) = (w.find(&before[0]), w.find(&before[2]));
    let middle = |e: &ElementHandle| LogicalPosition::new(e.absolute_position().x + 200.0, e.absolute_position().y + e.size().height / 2.0);
    w.window.dispatch_event(WindowEvent::PointerPressed { position: middle(&from), button: PointerEventButton::Left });
    for part in 1..=10 {
        let (a, b) = (middle(&from), middle(&to));
        w.window.dispatch_event(WindowEvent::PointerMoved { position: LogicalPosition::new(a.x, a.y + (b.y - a.y) * part as f32 / 10.0) });
        w.step();
    }
    w.shot("09-dragging");
    w.window.dispatch_event(WindowEvent::PointerReleased { position: middle(&to), button: PointerEventButton::Left });
    w.rest(50);
    assert_eq!(titles(), [&before[1..3], &before[..1], &before[3..]].concat());

    // Other views, search, panels
    w.shortcut("3");
    assert_eq!(w.app().get_view(), "planned");
    w.rest(300);
    w.shot("10-planned");
    w.click("Поездка в Ташкент");
    w.rest(500);
    w.shot("11-list");
    w.shortcut("f");
    w.write("би");
    w.rest(100);
    assert_eq!(w.app().get_lines().iter().filter(|l| l.kind == 0).count(), 2);
    w.shot("12-search");
    w.key(Key::Escape);
    for (panel, name) in [("themes", "13-themes"), ("suggestions", "14-suggestions"), ("settings", "15-settings")] {
        program.open_panel(panel);
        w.rest(50);
        w.shot(name);
        w.key(Key::Escape);
        assert_eq!(w.app().get_panel(), "", "{panel}");
    }
    let id = find("Обменять деньги").unwrap().id().to_string();
    program.open_task(&id);
    w.app().invoke_choose("reminder".into(), id.as_str().into(), "pick".into());
    w.shot("16-calendar");
    w.click("Сохранить");
    assert!(find("Обменять деньги").unwrap().reminder().is_some());
    w.app().invoke_choose("repeat".into(), id.as_str().into(), "pick".into());
    w.shot("17-repeat");
    w.key(Key::Escape);

    // Several tasks at once: with Ctrl, with Shift, and what can be done with them
    program.show(&format!("list:{}", find("Обменять деньги").unwrap().list()));
    w.rest(100);
    let with = |key: Key, label: &str| {
        w.window.dispatch_event(WindowEvent::KeyPressed { text: key.into() });
        w.click(label);
        w.window.dispatch_event(WindowEvent::KeyReleased { text: key.into() });
        w.rest(30);
    };
    let order = titles();
    w.click(&order[0]);
    with(Key::Control, &order[2]);
    assert_eq!((w.app().get_chosen_count(), w.app().get_task().as_str()), (2, ""));
    with(Key::Control, &order[2]);
    with(Key::Control, &order[0]);
    assert!(!w.app().get_choosing());
    w.click(&order[0]);
    with(Key::Shift, &order[2]);
    assert_eq!(w.app().get_chosen_count(), 3);
    w.shot("18-chosen");
    w.click("Отметить как важное");
    let first: Vec<TaskItem> = order[..3].iter().map(|t| find(t).unwrap()).collect();
    assert!(first.iter().all(TaskItem::is_important));
    // Those that were not important yet go to the top and keep their order.
    assert_eq!(titles()[..2], order[1..3]);
    w.click("Добавить в «Мой день»");
    assert!(first.iter().all(|t| db().in_my_day(&db().task(t.id()).unwrap(), Day::today())));
    w.app().invoke_new_category("*".into());
    w.write("Поездка");
    w.key(Key::Return);
    w.until("The category is not there", || first.iter().all(|t| db().task(t.id()).unwrap().categories() == ["Поездка"]));
    w.shot("18-categories");
    w.key(Key::Delete);
    assert_eq!(w.app().get_panel(), "ask");
    w.shot("18-question");
    w.key(Key::Escape);
    assert!(first.iter().all(|t| db().task(t.id()).is_some()));
    w.key(Key::Escape);
    assert!(!w.app().get_choosing());

    // The settings are the same on the phone.
    program.open_panel("settings");
    w.click("Подтверждать удаление");
    w.app().invoke_set_smart_list("completed".into(), false);
    w.click("Новые задачи сверху");
    w.shot("18-settings");
    w.until("The settings do not reach the other device", || {
        std::thread::sleep(Duration::from_millis(60));
        phone.sync(false).unwrap();
        let there = phone.storage.read();
        !there.chosen(Habit::AskBeforeDeleting) && there.chosen(Habit::NewBelow) && there.hides(&View::Completed)
    });
    assert!(!w.app().get_sides().iter().any(|x| x.id == "completed"));
    phone.storage.edit(|db| {
        db.hide(&View::Completed, false);
        db.choose(Habit::NewBelow, false);
    });
    phone.sync(false).unwrap();
    w.key(Key::Escape);
    w.until("The smart list does not come back", || w.app().get_sides().iter().any(|x| x.id == "completed"));

    // Deleting and undoing
    w.app().invoke_delete_task(id.as_str().into());
    assert!(find("Обменять деньги").is_none());
    w.shot("18-undo");
    w.click("Отменить");
    assert!(find("Обменять деньги").is_some());

    // Links from reminders
    program.open_link(&format!("asterleo://done/{id}"));
    assert!(find("Обменять деньги").unwrap().is_done());

    // A shared list: the user shares one, a friend joins and leaves with it.
    let friend_name = format!("{name}f");
    ureq_get(&format!("{server}/chaos?user={friend_name}"));
    let friend = Syncer::new(Storage::new(std::env::temp_dir().join(format!("asterleo-{}", random_id()))), system::tokens("".as_ref()), true);
    friend.sign_in(&friend.api(&server).login(&friend_name, "test-password", "phone").unwrap());
    friend.sync(false).unwrap();
    let trip = db().lists().iter().find(|l| l.name() == "Поездка в Ташкент").unwrap().id().to_string();
    program.show(&format!("list:{trip}"));
    w.rest(300);
    w.click("Поделиться списком");
    w.click("Ваше имя");
    w.shortcut("a");
    w.write("Лев");
    w.shot("24-share");
    w.click("Создать ссылку");
    w.until("The link does not appear", || !w.app().get_share_link().is_empty());
    w.shot("25-shared");
    let link = Link::find(&w.app().get_share_link()).expect("no link");
    assert_eq!(link.list, trip);
    friend.join(&link, "Анна").unwrap();
    w.until("The friend is not among the members", || w.app().get_people().iter().any(|p| p.name == "Анна"));
    w.until("The panel is busy", || !w.app().get_busy());
    w.shot("26-members");
    friend.storage.edit(|db| db.set_done(&id, false));
    friend.sync(false).unwrap();
    w.until("The edit of the friend does not appear", || !find("Обменять 100").or(find("Обменять деньги")).unwrap().is_done());

    // A task for the friend: “@” in the field, then one for the user in the details
    w.click("Закрыть");
    assert!(w.app().get_sides().iter().any(|x| x.title == "Назначено мне"));
    w.shortcut("n");
    w.write("Забронировать отель @");
    assert_eq!(w.app().get_mentions().row_count(), 2);
    w.write("ан");
    assert_eq!(w.app().get_mentions().row_count(), 1);
    w.shot("26a-mention");
    w.key(Key::Return);
    assert_eq!((w.app().get_new_assignee().as_str(), w.app().get_mentions().row_count()), ("Анна", 0));
    w.shot("26b-chosen");
    w.write("у моря");
    w.key(Key::Return);
    let hotel = find("Забронировать отель у моря").unwrap();
    assert_eq!(db().assignee(&hotel).unwrap().1, "Анна");
    let bag = find("Собрать чемодан 🧳").unwrap().id().to_string();
    program.open_task(&bag);
    w.rest(200);
    let me = w.app().get_assign_choices().iter().find(|c| c.title == "Лев (вы)").unwrap().id;
    w.app().invoke_choose("assign".into(), bag.as_str().into(), me);
    w.find("Исполнитель: Лев");
    w.shot("26c-details");
    friend.sync(false).unwrap();
    assert_eq!(friend.storage.read().open(&View::Assigned, Day::today()).iter().map(|t| t.id().to_string()).collect::<Vec<_>>(), [hotel.id()]);
    friend.storage.edit(|db| db.set_done(hotel.id(), true));
    friend.sync(false).unwrap();
    w.until("The friend has done it, but nobody knows", || w.app().get_lines().iter().any(|l| l.who == "Завершено: Анна"));
    program.open_task(hotel.id());
    w.until("The details do not name the friend", || w.app().get_open().footer.ends_with("сегодня, Анна"));
    w.shot("26d-completed");
    let news = || system::ANNOUNCED.lock().unwrap().iter().map(|n| format!("{}: {}", n.title, n.body)).collect::<Vec<_>>();
    w.until("Nobody is told what the friend has done", || news() == ["Анна · Поездка в Ташкент: Завершено: Забронировать отель у моря"]);
    // The link of the notice leads to the task in its list. Whoever does not want to know turns the notices off.
    program.show("myday");
    program.open_link(&format!("asterleo://list/{trip}/{}", hotel.id()));
    assert_eq!((w.app().get_view().as_str(), w.app().get_task().as_str()), (format!("list:{trip}").as_str(), hotel.id()));
    w.app().invoke_set_tells_activity(false);
    friend.storage.edit(|db| db.add_task(NewTask { title: "Купить карту", list: Some(&trip), ..NewTask::default() }));
    friend.sync(false).unwrap();
    w.until("The task of the friend does not arrive", || find("Купить карту").is_some());
    w.rest(200);
    assert_eq!(news().len(), 1);
    w.app().invoke_set_tells_activity(true);
    w.click("Назначено мне");
    w.rest(200);
    assert!(w.app().get_lines().iter().map(|l| l.id.to_string()).eq([bag.clone()]) && !w.app().get_can_add());
    w.shot("26e-assigned");
    program.show(&format!("list:{trip}"));
    w.app().invoke_open_share(trip.as_str().into());
    w.until("The members do not appear again", || w.app().get_people().row_count() == 2 && !w.app().get_busy());

    w.click("Исключить из списка: Анна");
    w.shot("27-remove");
    w.click("Отмена");
    assert_eq!(w.app().get_panel(), "share");
    w.click("Исключить из списка: Анна");
    w.click("Исключить из списка");
    w.until("The friend is still a member", || w.app().get_people().row_count() == 1 && !w.app().get_busy());
    friend.sync(false).unwrap();
    assert!(friend.storage.read().shared.is_empty());
    w.click("Закрыть общий доступ");
    w.click("Закрыть общий доступ");
    w.until("The list is still shared", || w.app().get_panel() == "" && db().shared.is_empty());
    assert!(find("Обменять деньги").is_some_and(|t| t.list() == trip));

    // The friend invites the user.
    let flat = friend.storage.edit(|db| {
        let list = db.add_list("Ремонт", None);
        db.add_task(NewTask { title: "Купить краску", list: Some(&list), ..NewTask::default() });
        list
    });
    friend.share(&flat, "Анна").unwrap();
    let address = friend.link(&flat).unwrap();
    program.open_link(&format!("asterleo://share/{}", address.rsplit(['=', '/']).next().unwrap()));
    w.until("The list behind the link does not appear", || w.app().get_join_name() == "Ремонт");
    w.shot("28-join");
    w.click("Присоединиться");
    w.until("The list is not there", || w.app().get_view() == format!("list:{flat}") && w.app().get_panel() == "");
    w.rest(200);
    w.shot("29-joined");
    assert!(find("Купить краску").is_some());
    w.app().invoke_open_share(format!("list:{flat}").into());
    w.until("The members do not appear", || w.app().get_people().row_count() == 2 && !w.app().get_busy());
    w.click("Покинуть список");
    w.click("Покинуть");
    w.until("The list is still there", || w.app().get_panel() == "" && db().list(&flat).is_none());
    program.open_link("asterleo://share/damaged");
    w.until("A damaged link is not noticed", || !w.app().get_error().is_empty());
    w.click("Закрыть");

    // Import: Microsoft answers with a link that the browser gives to the program.
    if let Ok(microsoft) = std::env::var("ASTERLEO_TEST_MICROSOFT") {
        w.app().invoke_open_import();
        w.until("The import is not ready", || w.app().get_import_ready());
        w.shot("30-import");
        let import = || {
            w.app().invoke_start_import();
            let asked = system::ASKED.lock().unwrap().last().unwrap().clone();
            assert!(asked.starts_with(&format!("open {microsoft}/common/oauth2/v2.0/authorize?")), "{asked}");
            let state = asked.split('&').find_map(|x| x.strip_prefix("state=")).unwrap().to_string();
            program.open_link(&format!("asterleo://import?code=expand&state={state}"));
        };
        import();
        w.until("The files are not copied", || w.app().get_import_files_now());
        w.shot("31-import-files");
        w.until("The import does not end", || w.app().get_import_stage() == 2);
        w.shot("32-imported");
        let results: Vec<String> = w.app().get_import_results().iter().map(Into::into).collect();
        assert!(results.contains(&"Добавлено файлов: 3".to_string()) && w.app().get_import_files().iter().count() == 0, "{results:?}");
        let files = || db().tasks().iter().map(|t| t.files().len()).max().unwrap_or(0); // another task has fewer
        w.until("The files do not reach the server", || files() == 3);
        w.app().invoke_open_import();
        w.until("The import is not ready", || w.app().get_import_ready());
        import();
        w.until("The import does not end", || w.app().get_import_stage() == 2);
        assert_eq!((files(), w.app().get_import_files().iter().count()), (3, 0));
        w.key(Key::Escape);
    }

    // A newer app on another device, the end of this version, a new version, and a server that has moved
    let (token, row, later) = (syncer.tokens.token().unwrap(), format!("{:032x}", now()), "Ag".to_string() + &"A".repeat(82));
    let send = |items: Value| -> Value {
        let body = json!({"protocol": 3, "key": keys.check, "cursor": "", "items": items}).to_string();
        let mut r = ureq::post(format!("{server}/api/sync")).header("Authorization", format!("Bearer {token}")).send(&body).unwrap();
        serde_json::from_str(&r.body_mut().read_to_string().unwrap()).unwrap()
    };
    program.show("myday");
    program.open_task("");
    send(json!([{"id": row, "rev": 0, "data": later}]));
    w.until("Nobody says that another device has a newer app", || w.app().get_notice().starts_with("Часть задач изменена"));
    w.shot("33-behind");
    let rev = send(json!([]))["items"].as_array().unwrap().iter().find(|x| x["id"] == row).unwrap()["rev"].clone();
    send(json!([{"id": row, "rev": rev, "data": "AQ=="}]));
    // After a while the program looks for a new version by itself, so there may be another notice.
    w.until("The notice does not go away", || !w.app().get_notice().starts_with("Часть задач изменена"));
    let last = Day(Day::today().0 + 20);
    syncer.storage.edit(|db| db.set("ends", last.iso()));
    program.refresh();
    w.until("Nobody says that this version will end", || w.app().get_notice().starts_with("Эта версия приложения перестанет"));
    w.shot("34-ends");
    syncer.storage.edit(|db| db.set("ends", Value::Null));
    program.look_now();
    w.until("The new version is not found", || w.app().get_notice() == "Готова новая версия");
    assert_eq!(w.app().get_notice_action(), "Обновить");
    w.shot("35-update");
    w.app().invoke_notice_clicked();
    w.until("Nobody says that the new version cannot be loaded", || w.app().get_said().starts_with("Не удалось загрузить"));
    w.app().set_said("".into());
    let asked = system::ASKED.lock().unwrap().iter().filter(|x| x.starts_with("install")).count();
    assert_eq!((asked, w.app().get_notice().as_str()), (0, "Готова новая версия"));
    let old = answers(410, json!({"detail": "The server has moved", "moved": server}).to_string());
    syncer.move_to(&old);
    program.reconnect();
    w.until("Nobody says that the server has moved", || w.app().get_notice() == format!("Ваш сервер теперь по другому адресу: {server}"));
    w.app().invoke_notice_clicked();
    w.until("There is no question", || w.app().get_panel() == "ask");
    w.shot("36-moved");
    w.click("Отмена");
    assert_eq!(db().server, old);
    w.app().invoke_notice_clicked();
    w.click("Перейти");
    w.until("The program does not go over", || db().server == server && db().pending() == 0 && w.app().get_notice() == "Готова новая версия");

    // Dark, English, narrow
    w.app().invoke_set_mode(2);
    w.app().invoke_set_language(2);
    program.show("myday");
    program.open_task(talk.id());
    w.rest(500);
    w.shot("20-dark");
    w.app().invoke_open_task("".into());
    w.size(420, 700, 1.5);
    w.shot("21-narrow");
    w.click("Lists");
    w.rest(300);
    w.shot("22-narrow-lists");

    // Signing out
    w.app().invoke_leave("out".into());
    w.rest(50);
    w.shot("23-sign-out");
    w.click("Sign out");
    w.until("The program does not sign out", || w.app().get_panel() == "sign-in");
    assert!(!db().has_account() && db().tasks().is_empty());
    Program::stop();
    let _ = std::fs::remove_dir_all(folder);
}

/// A server that gives everybody the same answer
fn answers(status: u16, body: String) -> String {
    use std::io::{Read, Write};
    let server = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let address = format!("http://{}", server.local_addr().unwrap());
    std::thread::spawn(move || {
        for mut s in server.incoming().flatten() {
            let _ = s.read(&mut [0; 65536]);
            let _ = write!(s, "HTTP/1.1 {status} X\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}", body.len());
            // The rest of the request: closing before it is read would look like a broken connection.
            let _ = s.shutdown(std::net::Shutdown::Write);
            let _ = s.set_read_timeout(Some(Duration::from_millis(500)));
            while s.read(&mut [0; 65536]).is_ok_and(|n| n > 0) {}
        }
    });
    address
}

/// An operator who has signed a new version that nobody can load
fn service() -> Service {
    use p256::ecdsa::{Signature, SigningKey, signature::Signer};
    let key = SigningKey::from_slice(&[7; 32]).unwrap();
    let text = json!({"version": "99.0.0", "address": "https://127.0.0.1:1/Asterleo-Setup.exe", "size": 5, "sha256": "0".repeat(64)}).to_string();
    let signature: Signature = key.sign(format!("asterleo/update/1\n{text}").as_bytes());
    let point = key.verifying_key().to_encoded_point(false);
    let line = format!("{}.{}", url_safe(text.as_bytes()), url_safe(&signature.to_bytes()));
    Service { keys: vec![url_safe(&point.as_bytes()[1..])], update: answers(200, line), ..Service::default() }
}

fn ureq_get(address: &str) {
    assert!(std::process::Command::new("curl").args(["-sf", address]).status().unwrap().success());
}
