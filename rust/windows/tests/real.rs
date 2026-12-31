//! The real program on real Windows: it starts, shows its window, talks to a server, to other processes and to Windows.
//! ASTERLEO_TEST_SERVER is the address of server/tests/chaos.py, ASTERLEO_EXE the program (the one built for tests without it).
#![cfg(windows)]

use asterleo_app::system;
use asterleo_core::*;
use serde_json::{Value, json};
use std::ffi::c_void;
use std::io::{BufRead, BufReader, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::{Arc, Mutex};
use std::thread::sleep;
use std::time::{Duration, Instant};
use windows::Win32::Foundation::*;
use windows::Win32::Graphics::Gdi::*;
use windows::Win32::Storage::Xps::{PRINT_WINDOW_FLAGS, PrintWindow};
use windows::Win32::System::ProcessStatus::*;
use windows::Win32::System::Threading::*;
use windows::Win32::UI::Input::KeyboardAndMouse::*;
use windows::Win32::UI::WindowsAndMessaging::*;
use windows::core::BOOL;

fn program(folder: &Path) -> Command {
    let mut c = Command::new(std::env::var_os("ASTERLEO_EXE").unwrap_or(env!("CARGO_BIN_EXE_Asterleo").into()));
    c.env("ASTERLEO_FOLDER", folder).env("ASTERLEO_MEASURE", "1");
    c
}

fn until(what: &str, seconds: u64, mut done: impl FnMut() -> bool) -> Duration {
    let start = Instant::now();
    while !done() {
        assert!(start.elapsed().as_secs() < seconds, "{what}");
        sleep(Duration::from_millis(5));
    }
    start.elapsed()
}

/// The window of a process
fn window_of(process: u32) -> Option<HWND> {
    unsafe extern "system" fn look(window: HWND, found: LPARAM) -> BOOL {
        unsafe {
            let (process, result) = &mut *(found.0 as *mut (u32, Option<HWND>));
            let mut owner = 0;
            GetWindowThreadProcessId(window, Some(&mut owner));
            let mut title = [0; 16];
            let length = GetWindowTextW(window, &mut title) as usize;
            if owner == *process && IsWindowVisible(window).as_bool() && String::from_utf16_lossy(&title[..length]) == "Asterleo" {
                *result = Some(window);
            }
            BOOL::from(result.is_none())
        }
    }
    let mut found = (process, None);
    unsafe { let _ = EnumWindows(Some(look), LPARAM(&raw mut found as isize)); }
    found.1
}

/// What Task Manager shows, in megabytes: the private working set is not available this way, so these are the memory that only
/// the process has asked for and everything that it uses.
fn memory(process: u32) -> (u64, u64) {
    unsafe {
        let handle = OpenProcess(PROCESS_QUERY_INFORMATION | PROCESS_VM_READ, false, process).unwrap();
        let mut m = PROCESS_MEMORY_COUNTERS_EX::default();
        GetProcessMemoryInfo(handle, (&raw mut m).cast(), size_of::<PROCESS_MEMORY_COUNTERS_EX>() as u32).unwrap();
        let _ = CloseHandle(handle);
        (m.PrivateUsage as u64 >> 20, m.WorkingSetSize as u64 >> 20)
    }
}

fn busy_time(process: u32) -> Duration {
    unsafe {
        let handle = OpenProcess(PROCESS_QUERY_INFORMATION, false, process).unwrap();
        let mut t = [FILETIME::default(); 4];
        let [a, b, c, d] = &mut t;
        GetProcessTimes(handle, a, b, c, d).unwrap();
        let _ = CloseHandle(handle);
        Duration::from_nanos(t[2..].iter().map(|x| (u64::from(x.dwHighDateTime) << 32 | u64::from(x.dwLowDateTime)) * 100).sum())
    }
}

fn picture(window: HWND, name: &str) {
    let Some(folder) = std::env::var_os("ASTERLEO_SHOTS").map(PathBuf::from) else { return };
    unsafe {
        let mut r = RECT::default();
        GetWindowRect(window, &mut r).unwrap();
        let (width, height) = (r.right - r.left, r.bottom - r.top);
        let screen = GetDC(None);
        let (copy, map) = (CreateCompatibleDC(Some(screen)), CreateCompatibleBitmap(screen, width, height));
        SelectObject(copy, map.into());
        if cfg!(target_env = "gnu") {
            let _ = BitBlt(copy, 0, 0, width, height, Some(screen), r.left, r.top, SRCCOPY); // Wine only knows the screen.
        } else {
            let _ = PrintWindow(window, copy, PRINT_WINDOW_FLAGS(2)); // with what the program draws itself
        }
        let mut about = BITMAPINFO { bmiHeader: BITMAPINFOHEADER { biSize: size_of::<BITMAPINFOHEADER>() as u32, biWidth: width, biHeight: -height, biPlanes: 1, biBitCount: 32, ..Default::default() }, ..Default::default() };
        let mut pixels = vec![0u8; (width * height * 4) as usize];
        GetDIBits(copy, map, 0, height as u32, Some(pixels.as_mut_ptr().cast::<c_void>()), &mut about, DIB_RGB_COLORS);
        let _ = (DeleteObject(map.into()), DeleteDC(copy), ReleaseDC(None, screen));
        let rgb: Vec<u8> = pixels.chunks(4).flat_map(|p| [p[2], p[1], p[0]]).collect();
        image::RgbImage::from_raw(width as u32, height as u32, rgb).unwrap().save(folder.join(format!("{name}.png"))).unwrap();
    }
}

/// The field for notes in the window, if it is seen
fn field_of(window: HWND) -> Option<HWND> {
    unsafe extern "system" fn look(window: HWND, found: LPARAM) -> BOOL {
        let mut class = [0; 32];
        let length = unsafe { GetClassNameW(window, &mut class) } as usize;
        if String::from_utf16_lossy(&class[..length]).eq_ignore_ascii_case("RICHEDIT50W") && unsafe { IsWindowVisible(window) }.as_bool() {
            unsafe { *(found.0 as *mut Option<HWND>) = Some(window) };
        }
        true.into()
    }
    let mut found = None;
    unsafe { let _ = EnumChildWindows(Some(window), Some(look), LPARAM(&raw mut found as isize)); }
    found
}

/// Presses keys like a person: letters, and keys together with Ctrl
fn keys(control: bool, text: &str) {
    let key = |k: VIRTUAL_KEY, letter: u16, flags| INPUT { r#type: INPUT_KEYBOARD, Anonymous: INPUT_0 { ki: KEYBDINPUT { wVk: k, wScan: letter, dwFlags: flags, ..Default::default() } } };
    let mut all = Vec::new();
    let both = |k, letter, flags: KEYBD_EVENT_FLAGS| [key(k, letter, flags), key(k, letter, flags | KEYEVENTF_KEYUP)];
    if control {
        all.push(key(VK_CONTROL, 0, KEYBD_EVENT_FLAGS(0)));
    }
    for c in text.encode_utf16() {
        all.extend(match c {
            10 => both(VK_RETURN, 0, KEYBD_EVENT_FLAGS(0)),
            27 => both(VK_ESCAPE, 0, KEYBD_EVENT_FLAGS(0)),
            _ if control => both(VIRTUAL_KEY(c), 0, KEYBD_EVENT_FLAGS(0)),
            _ => both(VIRTUAL_KEY(0), c, KEYEVENTF_UNICODE),
        });
    }
    if control {
        all.push(key(VK_CONTROL, 0, KEYEVENTF_KEYUP));
    }
    for one in all {
        unsafe { SendInput(&[one], size_of::<INPUT>() as i32) };
        sleep(Duration::from_millis(4));
    }
    sleep(Duration::from_millis(150));
}

struct Running(Child);

impl Drop for Running {
    fn drop(&mut self) {
        let _ = self.0.kill();
    }
}

fn start(folder: &Path, args: &[&str]) -> Running {
    Running(program(folder).args(args).stdout(Stdio::piped()).spawn().unwrap())
}

fn second(server: &str, name: &str, keys: &Keys) -> Syncer {
    let folder = std::env::temp_dir().join(format!("asterleo-{}", random_id()));
    let phone = Syncer::new(Storage::new(&folder), system::tokens(&folder), true);
    phone.sign_in(&phone.api(server).login(name, "test-password", "phone").unwrap());
    assert!(phone.unlock(keys).unwrap());
    phone
}

#[test]
fn real() {
    let Ok(server) = std::env::var("ASTERLEO_TEST_SERVER") else { return };
    let (name, folder) = (format!("r{}", now() % 1_000_000_000), std::env::temp_dir().join(format!("asterleo-{}", random_id())));
    let agent = ureq::Agent::new_with_defaults();
    agent.get(format!("{server}/chaos?rate=0&user={name}")).call().unwrap();

    // The protected store of Windows
    let tokens = system::tokens(&folder);
    assert_eq!((tokens.token(), tokens.secret("a")), (None, None));
    tokens.set_token(Some("Ключ 🔑"));
    tokens.set_secret(Some(&[7; 16]), "a");
    assert_eq!((system::tokens(&folder).token().as_deref(), tokens.secret("a"), tokens.secret("b")), (Some("Ключ 🔑"), Some([7; 16]), None));
    tokens.set_token(None);
    tokens.set_secret(None, "a");
    assert_eq!((tokens.token(), tokens.secret("a")), (None, None));

    let syncer = Syncer::new(Storage::new(&folder), system::tokens(&folder), true);
    syncer.storage.edit(|db| {
        db.set("lang", "ru");
        db.set("mode", 1);
    });
    syncer.sign_in(&syncer.api(&server).login(&name, "test-password", "computer").unwrap());
    syncer.sync(false).unwrap();
    syncer.storage.edit(|db| db.set(CODE_SAVED, true));
    let phone = second(&server, &name, &syncer.keys().unwrap());
    phone.sync(false).unwrap();
    let id = phone.storage.edit(|db| {
        db.set_theme(&View::MyDay, Some("mountains"));
        let list = db.add_list("Поездка в Ташкент", None);
        db.set_theme(&View::List(list.clone()), Some("uzbekistan"));
        for i in 0..200 {
            db.add_task(NewTask { title: &format!("Задача {i}"), list: Some(&list), ..NewTask::default() });
        }
        db.add_task(NewTask { title: "Купить билеты", list: Some(&list), my_day: true, important: true, ..NewTask::default() });
        db.add_task(NewTask { title: "Позвонить маме", my_day: true, reminder: Some(now() + 86_400_000), ..NewTask::default() }).unwrap()
    });
    phone.sync(false).unwrap();
    syncer.sync(false).unwrap();
    let data = Arc::new(Storage::new(&folder));

    // The window
    let begin = Instant::now();
    let mut main = start(&folder, &[]);
    let process = main.0.id();
    let mut lines = BufReader::new(main.0.stdout.take().unwrap()).lines();
    until("There is no window", 30, || window_of(process).is_some());
    println!("RESULT the window is there after {} ms", begin.elapsed().as_millis());
    println!("RESULT {}", lines.next().unwrap().unwrap());
    let (said, mut failures) = (Arc::new(Mutex::new(Vec::new())), Vec::new());
    let ears = said.clone();
    std::thread::spawn(move || lines.map_while(Result::ok).for_each(|l| ears.lock().unwrap().push(l)));
    let window = window_of(process).unwrap();
    sleep(Duration::from_secs(3));
    picture(window, "real-1-my-day");
    let (private, all) = memory(process);
    println!("RESULT memory with a window: {private} MB private, {all} MB in all");
    let before = busy_time(process);
    sleep(Duration::from_secs(5));
    println!("RESULT processor in 5 s without work: {} ms", (busy_time(process) - before).as_millis());

    // Edits of another device arrive at once.
    phone.storage.edit(|db| db.change(Table::Tasks, &id, [("title", "Позвонить маме вечером".into())]));
    phone.sync(false).unwrap();
    let time = until("The change does not arrive", 10, || data.read().task(&id).unwrap().title() == "Позвонить маме вечером");
    println!("RESULT a change of another device is here after {} ms", time.as_millis());

    // Windows shows the reminder at its time.
    let begin = Instant::now();
    let (mut planned, mut there) = (system::planned(), false);
    while !there && begin.elapsed().as_secs() < 10 {
        sleep(Duration::from_millis(20));
        planned = system::planned();
        there = planned.as_ref().is_ok_and(|p| p.iter().any(|(task, title)| *task == id && title.contains("Позвонить маме вечером")));
    }
    println!("RESULT reminders: {there} after {} ms, {planned:?}", begin.elapsed().as_millis());
    if !there {
        println!("RESULT the program says: {:?}", said.lock().unwrap());
        println!("RESULT {}", system::reminders_state());
        failures.push("The reminder is not planned");
    }

    // A notice about a shared list appears at once.
    let said_now = system::announce(&[system::News { title: "Анна · Ремонт <1>".into(), body: "Новая задача: краска & кисти".into(), list: "l".into(), task: "t".into() }]);
    sleep(Duration::from_millis(500));
    let shown = system::announced();
    println!("RESULT news: {said_now:?}, {shown:?}");
    if cfg!(target_env = "msvc") && !shown.is_ok_and(|s| s.iter().any(|x| x.contains("краска") && x.contains("asterleo://list/l/t"))) {
        failures.push("The news of a shared list is not shown");
    }

    // A second start passes the link on and ends.
    let begin = Instant::now();
    let list = data.read().lists().iter().find(|l| !l.is_default()).unwrap().id().to_string();
    assert!(start(&folder, &[&format!("asterleo://list/{list}")]).0.wait().unwrap().success());
    println!("RESULT a second start took {} ms", begin.elapsed().as_millis());
    sleep(Duration::from_millis(700));
    picture(window, "real-2-list");
    start(&folder, &[&format!("asterleo://done/{id}")]).0.wait().unwrap();
    until("The button of the reminder does nothing", 5, || data.read().task(&id).unwrap().is_done());
    until("The other device does not see it", 10, || phone.sync(false).is_ok() && phone.storage.read().task(&id).unwrap().is_done());

    // The connector for Claude and ChatGPT
    let mut connector = program(&folder).arg("--mcp").stdin(Stdio::piped()).stdout(Stdio::piped()).spawn().unwrap();
    let (mut input, mut output) = (connector.stdin.take().unwrap(), BufReader::new(connector.stdout.take().unwrap()).lines());
    let mut ask = |tool: &str, arguments: Value| -> Value {
        writeln!(input, "{}", json!({"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": tool, "arguments": arguments}})).unwrap();
        serde_json::from_str::<Value>(&output.next().unwrap().unwrap()).unwrap()["result"].clone()
    };
    assert_eq!(ask("add_task", json!({"title": "Из Claude"}))["isError"], true);
    let mut access = Access::load(&folder);
    access.enabled = true;
    access.save(&folder);
    assert_eq!(ask("add_task", json!({"title": "Из Claude", "my_day": true}))["isError"], false);
    let time = until("The task of the connector does not reach the other device", 10, || phone.sync(false).is_ok() && phone.storage.read().tasks().iter().any(|t| t.title() == "Из Claude"));
    println!("RESULT a task of the connector is on another device after {} ms", time.as_millis());
    drop(input);
    assert!(connector.wait().unwrap().success());
    start(&folder, &["asterleo://myday"]).0.wait().unwrap();
    sleep(Duration::from_millis(700));
    picture(window, "real-3-connector");

    // The note in a field of Windows
    let ticket = data.read().tasks().iter().find(|t| t.title() == "Купить билеты").unwrap().id().to_string();
    phone.storage.edit(|db| db.set_note(&ticket, "# Поезд\n- «Афросиаб», **утром**\n- места у окна, см. https://example.com/seats_1\nИ [гостиница](https://example.com/hotel) рядом", ""));
    phone.sync(false).unwrap();
    until("The note does not arrive", 10, || !data.read().task(&ticket).unwrap().note().is_empty());
    start(&folder, &[&format!("asterleo://note/{ticket}")]).0.wait().unwrap();
    until("There is no field for the note", 10, || field_of(window).is_some());
    let field = field_of(window).unwrap();
    sleep(Duration::from_millis(500));
    picture(window, "real-4-note");
    let note = || data.read().task(&ticket).unwrap().note().to_string();
    let before = note();
    unsafe {
        let _ = SetForegroundWindow(window);
        SendMessageW(field, 0x00B1, Some(WPARAM(100_000)), Some(LPARAM(100_000))); // EM_SETSEL: the cursor goes to the end.
    }
    sleep(Duration::from_millis(300));
    keys(false, "\n- паспорт\nбилеты\n\n");
    keys(true, "B");
    keys(false, "Всего 2");
    keys(true, "B");
    keys(false, " места");
    picture(window, "real-5-written");
    let end = Instant::now() + Duration::from_secs(5);
    while note() == before && Instant::now() < end {
        sleep(Duration::from_millis(20));
    }
    sleep(Duration::from_millis(900));
    println!("RESULT the note: {:?}", note());
    if note() != format!("{before}\n- паспорт\n- билеты\n**Всего 2** места") {
        failures.push("The note is not written as it should be");
    }
    // Another device changes the first line, and the letters go on where the cursor is.
    phone.sync(false).unwrap();
    phone.storage.edit(|db| db.set_note(&ticket, &note().replace("# Поезд", "# Поезд в *Самарканд*"), &note()));
    phone.sync(false).unwrap();
    until("The change of the note does not arrive", 10, || note().starts_with("# Поезд в *Самарканд*"));
    sleep(Duration::from_millis(300));
    keys(false, "!");
    sleep(Duration::from_millis(1200));
    if !(note().starts_with("# Поезд в *Самарканд*") && note().ends_with("**Всего 2** места!")) {
        println!("RESULT the note at the end: {:?}", note());
        failures.push("The field does not follow the other device");
    }
    picture(window, "real-6-followed");
    keys(false, "\u{1b}");
    sleep(Duration::from_millis(500));
    if field_of(window).is_some() {
        failures.push("Esc does not close the note");
    }
    picture(window, "real-7-closed");

    // Closing the window ends the program, unless it starts with Windows.
    unsafe { PostMessageW(Some(window), WM_CLOSE, WPARAM(0), LPARAM(0)).unwrap() };
    until("The program does not end", 10, || main.0.try_wait().unwrap().is_some());
    assert!(!system::autostart());
    system::set_autostart(true);
    assert!(system::autostart());
    let mut main = start(&folder, &["--minimized"]);
    let process = main.0.id();
    sleep(Duration::from_secs(3));
    assert!(window_of(process).is_none(), "the window is not hidden");
    let (private, all) = memory(process);
    println!("RESULT memory without a window: {private} MB private, {all} MB in all");
    let begin = Instant::now();
    start(&folder, &[]).0.wait().unwrap();
    until("The hidden window does not open", 5, || window_of(process).is_some());
    println!("RESULT the hidden window opens in {} ms", begin.elapsed().as_millis());
    unsafe { PostMessageW(window_of(process), WM_CLOSE, WPARAM(0), LPARAM(0)).unwrap() };
    until("The window does not close", 5, || window_of(process).is_none());
    sleep(Duration::from_secs(1));
    let (private, all) = memory(process);
    println!("RESULT memory after the window has been closed: {private} MB private, {all} MB in all");
    assert!(main.0.try_wait().unwrap().is_none(), "the program has to stay near the clock");
    system::set_autostart(false);
    start(&folder, &["--quit"]).0.wait().unwrap();
    until("The program does not quit", 5, || main.0.try_wait().unwrap().is_some());

    // The button of a reminder while the program does not run
    let id = phone.storage.edit(|db| db.add_task(NewTask { title: "Ещё одна", reminder: Some(now() + 60_000), ..NewTask::default() })).unwrap();
    phone.sync(false).unwrap();
    syncer.sync(false).unwrap();
    let begin = Instant::now();
    start(&folder, &[&format!("asterleo://done/{id}")]).0.wait().unwrap();
    println!("RESULT the button of a reminder took {} ms", begin.elapsed().as_millis());
    phone.sync(false).unwrap();
    assert!(phone.storage.read().task(&id).unwrap().is_done());
    start(&folder, &["--uninstall"]).0.wait().unwrap();
    syncer.sign_out(true);
    phone.sign_out(true);
    assert!(failures.is_empty(), "{failures:?}");
}
