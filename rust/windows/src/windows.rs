//! Windows itself: one running program, the icon near the clock, reminders, the clipboard, the protected store.

use super::{Heard, News, Notice};
use crate::words::tr;
use asterleo_core::{Moment, TokenStore, sha256};
use std::ffi::c_void;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicIsize, Ordering};
use std::sync::{Arc, OnceLock};
use std::thread;
use std::time::Duration;
use windows::Data::Xml::Dom::XmlDocument;
use windows::Foundation::{DateTime, IReference, PropertyValue};
use windows::Security::Credentials::UI::{UserConsentVerificationResult, UserConsentVerifier, UserConsentVerifierAvailability};
use windows::UI::Notifications::{ScheduledToastNotification, ToastNotification, ToastNotificationManager};
use windows::Win32::Foundation::*;
use windows::Win32::Globalization::{GetUserPreferredUILanguages, MUI_LANGUAGE_NAME};
use windows::Win32::Graphics::Dwm::{DWMWA_USE_IMMERSIVE_DARK_MODE, DwmSetWindowAttribute};
use windows::Win32::Graphics::Gdi::{MONITOR_DEFAULTTONULL, MonitorFromRect};
use windows::Win32::Security::Credentials::*;
use windows::Win32::System::Com::*;
use windows::Win32::System::DataExchange::*;
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::System::Memory::{GMEM_MOVEABLE, GlobalAlloc, GlobalLock, GlobalUnlock};
use windows::Win32::System::Ole::CF_UNICODETEXT;
use windows::Win32::System::Power::RegisterSuspendResumeNotification;
use windows::Win32::System::Registry::*;
use windows::Win32::System::Threading::CreateMutexW;
use windows::Win32::System::WinRT::{IUserConsentVerifierInterop, RO_INIT_MULTITHREADED, RoInitialize};
use windows::Win32::UI::HiDpi::GetDpiForSystem;
use windows::Win32::UI::Shell::Common::COMDLG_FILTERSPEC;
use windows::Win32::UI::Shell::*;
use windows::Win32::UI::WindowsAndMessaging::*;
use windows::core::{BOOL, HSTRING, Interface, PCWSTR, PWSTR, Result, factory, w};
use windows_future::IAsyncOperation;

/// The name of the program for reminders and the taskbar. The shortcut in the Start menu has the same one.
const NAME: &str = "LNikitin.Asterleo";
const RUN: &str = r"Software\Microsoft\Windows\CurrentVersion\Run";
const LINKS: &str = r"Software\Classes\asterleo";

/// The window of the program while it is shown
static WINDOW: AtomicIsize = AtomicIsize::new(0);

fn window() -> Option<HWND> {
    Some(WINDOW.load(Ordering::Relaxed)).filter(|w| *w != 0).map(|w| HWND(w as *mut c_void))
}

fn variable(name: &str) -> String {
    std::env::var(name).unwrap_or_default()
}

fn program_path() -> String {
    std::env::current_exe().unwrap_or_default().display().to_string()
}

pub fn usual_folder() -> PathBuf {
    Path::new(&variable("LOCALAPPDATA")).join("Asterleo")
}

pub fn language() -> String {
    let (mut count, mut length) = (0, 0);
    unsafe {
        if GetUserPreferredUILanguages(MUI_LANGUAGE_NAME, &mut count, None, &mut length).is_err() {
            return String::new();
        }
        let mut names = vec![0u16; length as usize];
        let _ = GetUserPreferredUILanguages(MUI_LANGUAGE_NAME, &mut count, Some(PWSTR(names.as_mut_ptr())), &mut length);
        String::from_utf16_lossy(names.split(|c| *c == 0).next().unwrap_or_default())
    }
}

pub fn device_name() -> String {
    Some(variable("COMPUTERNAME")).filter(|n| !n.is_empty()).unwrap_or("Windows".into())
}

/// Opens a page in the browser or a file in its program.
pub fn open(address: &str) {
    let address = HSTRING::from(address);
    unsafe { ShellExecuteW(None, w!("open"), &address, None, None, SW_SHOWNORMAL) };
}

// The registry

fn write(key: &str, name: &str, value: &str) {
    if read(key, name).as_deref() == Some(value) {
        return;
    }
    let text: Vec<u16> = value.encode_utf16().chain([0]).collect();
    unsafe {
        let _ = RegSetKeyValueW(HKEY_CURRENT_USER, &HSTRING::from(key), &HSTRING::from(name), REG_SZ.0, Some(text.as_ptr().cast()), (text.len() * 2) as u32);
    }
}

fn read(key: &str, name: &str) -> Option<String> {
    let (mut text, mut size) = (vec![0u16; 1024], 2048);
    let known = unsafe { RegGetValueW(HKEY_CURRENT_USER, &HSTRING::from(key), &HSTRING::from(name), RRF_RT_REG_SZ, None, Some(text.as_mut_ptr().cast()), Some(&mut size)) };
    known.is_ok().then(|| String::from_utf16_lossy(&text[..(size as usize / 2).saturating_sub(1)]))
}

/// False for a copy that somebody has only put somewhere: the installer would then make a second one.
pub fn is_installed() -> bool {
    Path::new(&program_path()).with_file_name("unins000.exe").exists()
}

/// Starts the installer of a new version. It waits until this program has ended, and opens the new one.
/// Whether the program starts with Windows stays as the user has it now, and not as it was at the first installation.
pub fn install(setup: &Path) -> bool {
    std::process::Command::new(setup).args(["/SILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/MERGETASKS=!autostart", "/OPEN=yes"]).spawn().is_ok()
}

pub fn autostart() -> bool {
    read(RUN, "Asterleo").is_some()
}

pub fn set_autostart(on: bool) {
    if on {
        write(RUN, "Asterleo", &format!("\"{}\" --minimized", program_path()));
    } else {
        unsafe { let _ = RegDeleteKeyValueW(HKEY_CURRENT_USER, &HSTRING::from(RUN), w!("Asterleo")); }
    }
}

/// Tells Windows who shows the reminders and who opens the links asterleo://
pub fn register(folder: &Path) {
    let icon = folder.join("icon.png");
    if !icon.exists() {
        let _ = std::fs::write(&icon, include_bytes!("../ui/icon.png"));
    }
    let about = format!(r"Software\Classes\AppUserModelId\{NAME}");
    write(&about, "DisplayName", "Asterleo");
    write(&about, "IconUri", &icon.display().to_string());
    write(LINKS, "", "URL:Asterleo");
    write(LINKS, "URL Protocol", "");
    write(&format!(r"{LINKS}\shell\open\command"), "", &format!("\"{}\" \"%1\"", program_path()));
    if autostart() {
        set_autostart(true); // The program may have been moved.
    }
    unsafe { let _ = SetCurrentProcessExplicitAppUserModelID(&HSTRING::from(NAME)); }
}

/// The program is being removed. The tasks stay in their folder.
pub fn unregister() {
    set_autostart(false);
    let _ = schedule(&[], &[]);
    for key in [LINKS.into(), format!(r"Software\Classes\AppUserModelId\{NAME}")] {
        unsafe { let _ = RegDeleteTreeW(HKEY_CURRENT_USER, &HSTRING::from(key)); }
    }
}

// One running program. Its hidden window gets the messages of other processes: links and changes of the connector.

const CLASS: PCWSTR = w!("Asterleo.Messages");
const TRAY: u32 = WM_APP + 1;
const TRAY_SHOWN: u32 = WM_APP + 2;
static MESSAGES: AtomicIsize = AtomicIsize::new(0);
static HEARD: OnceLock<Box<dyn Fn(Heard) + Send + Sync>> = OnceLock::new();

/// False if the program already runs with this folder.
pub fn alone(folder: &Path) -> bool {
    let name = sha256(&folder.display().to_string().to_lowercase()).iter().take(8).map(|b| format!("{b:02x}")).collect::<String>();
    unsafe {
        // The handle stays open as long as the process lives.
        let Ok(mutex) = CreateMutexW(None, false, &HSTRING::from(format!("Local\\Asterleo-{name}"))) else { return true };
        let first = GetLastError() != ERROR_ALREADY_EXISTS;
        if !first {
            let _ = CloseHandle(mutex);
        }
        first
    }
}

/// Tells the running program something. False if there is none.
pub fn tell(folder: &Path, what: &str) -> bool {
    unsafe {
        let Ok(window) = FindWindowW(CLASS, &HSTRING::from(folder.as_os_str())) else { return false };
        let mut process = 0;
        GetWindowThreadProcessId(window, Some(&mut process));
        let _ = AllowSetForegroundWindow(process); // It may show its window above this one.
        let data = COPYDATASTRUCT { dwData: 0, cbData: what.len() as u32, lpData: what.as_ptr() as *mut c_void };
        SendMessageTimeoutW(window, WM_COPYDATA, WPARAM(0), LPARAM(&raw const data as isize), SMTO_ABORTIFHUNG, 3000, None).0 != 0
    }
}

/// Starts to listen to other processes and to Windows.
pub fn listen(folder: &Path, heard: impl Fn(Heard) + Send + Sync + 'static) {
    let _ = HEARD.set(Box::new(heard));
    let title = HSTRING::from(folder.as_os_str());
    let (ready, wait) = std::sync::mpsc::channel();
    thread::spawn(move || unsafe {
        let program = GetModuleHandleW(None).unwrap_or_default().into();
        RegisterClassW(&WNDCLASSW { lpfnWndProc: Some(message), hInstance: program, lpszClassName: CLASS, ..Default::default() });
        let made = CreateWindowExW(WINDOW_EX_STYLE(0), CLASS, &title, WS_OVERLAPPED, 0, 0, 0, 0, None, None, Some(program), None);
        if let Ok(window) = made {
            MESSAGES.store(window.0 as isize, Ordering::Relaxed);
            let _ = RegisterSuspendResumeNotification(HANDLE(window.0), DEVICE_NOTIFY_WINDOW_HANDLE);
        }
        let _ = ready.send(());
        let mut m = MSG::default();
        while GetMessageW(&mut m, None, 0, 0).as_bool() {
            DispatchMessageW(&m);
        }
    });
    let _ = wait.recv_timeout(Duration::from_secs(2));
}

fn hear(what: Heard) {
    if let Some(heard) = HEARD.get() {
        heard(what);
    }
}

unsafe extern "system" fn message(window: HWND, what: u32, w: WPARAM, l: LPARAM) -> LRESULT {
    static TASKBAR: OnceLock<u32> = OnceLock::new();
    let taskbar = *TASKBAR.get_or_init(|| unsafe { RegisterWindowMessageW(w!("TaskbarCreated")) });
    unsafe {
        match what {
            WM_COPYDATA => {
                let data = &*(l.0 as *const COPYDATASTRUCT);
                if data.cbData > 0 && data.cbData < 65536 && !data.lpData.is_null() {
                    let text = String::from_utf8_lossy(std::slice::from_raw_parts(data.lpData.cast(), data.cbData as usize));
                    hear(match &*text {
                        "changed" => Heard::Changed,
                        "quit" => Heard::Quit,
                        "show" => Heard::Show,
                        link => Heard::Link(link.into()),
                    });
                }
                return LRESULT(1);
            }
            WM_POWERBROADCAST if w.0 == PBT_APMRESUMEAUTOMATIC as usize => hear(Heard::Awake),
            WM_CLOSE => {
                hear(Heard::Quit); // The installer wants to replace the program.
                return LRESULT(0);
            }
            TRAY_SHOWN => tray_icon(window, w.0 != 0),
            TRAY if l.0 as u32 == WM_LBUTTONUP => hear(Heard::Show),
            TRAY if l.0 as u32 == WM_RBUTTONUP => tray_menu(window),
            _ if what == taskbar && TRAY_ON.load(Ordering::Relaxed) => tray_icon(window, true),
            _ => {}
        }
        DefWindowProcW(window, what, w, l)
    }
}

static TRAY_ON: AtomicBool = AtomicBool::new(false);

/// The icon near the clock. It is there while the program goes on without a window.
pub fn set_tray(on: bool) {
    let window = MESSAGES.load(Ordering::Relaxed);
    if window != 0 && TRAY_ON.swap(on, Ordering::Relaxed) != on {
        unsafe { let _ = PostMessageW(Some(HWND(window as *mut c_void)), TRAY_SHOWN, WPARAM(usize::from(on)), LPARAM(0)); }
    }
}

unsafe fn tray_icon(window: HWND, on: bool) {
    let mut icon = NOTIFYICONDATAW {
        cbSize: size_of::<NOTIFYICONDATAW>() as u32,
        hWnd: window,
        uID: 1,
        uFlags: NIF_ICON | NIF_TIP | NIF_MESSAGE,
        uCallbackMessage: TRAY,
        ..Default::default()
    };
    unsafe {
        if on {
            let program = GetModuleHandleW(None).unwrap_or_default();
            let size = GetSystemMetrics(SM_CXSMICON);
            // The icon that build.rs puts into the program
            icon.hIcon = LoadImageW(Some(program.into()), PCWSTR(1 as *const u16), IMAGE_ICON, size, size, LR_SHARED).map_or(HICON::default(), |i| HICON(i.0));
        }
        icon.szTip.iter_mut().zip("Asterleo".encode_utf16()).for_each(|(to, from)| *to = from);
        let _ = Shell_NotifyIconW(if on { NIM_ADD } else { NIM_DELETE }, &icon);
    }
}

unsafe fn tray_menu(window: HWND) {
    unsafe {
        let (Ok(menu), mut at) = (CreatePopupMenu(), POINT::default()) else { return };
        let _ = AppendMenuW(menu, MF_STRING, 1, &HSTRING::from(tr("Open Asterleo")));
        let _ = AppendMenuW(menu, MF_STRING, 2, &HSTRING::from(tr("Quit")));
        let _ = GetCursorPos(&mut at);
        let _ = SetForegroundWindow(window); // Otherwise the menu stays when the user clicks elsewhere.
        match TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON, at.x, at.y, None, window, None).0 {
            1 => hear(Heard::Show),
            2 => hear(Heard::Quit),
            _ => {}
        }
        let _ = DestroyMenu(menu);
    }
}

// The window of the program

/// `handle` is 0 when the window is closed.
pub fn window_shown(handle: isize) {
    WINDOW.store(handle, Ordering::Relaxed);
    if let Some(window) = window() {
        unsafe {
            if IsIconic(window).as_bool() {
                let _ = ShowWindow(window, SW_RESTORE);
            }
            let _ = SetForegroundWindow(window);
        }
    }
}

/// The title of the window follows the colors of the program, even if Windows has others.
pub fn set_dark_title(dark: bool) {
    if let Some(window) = window() {
        let on = BOOL::from(dark);
        unsafe { let _ = DwmSetWindowAttribute(window, DWMWA_USE_IMMERSIVE_DARK_MODE, (&raw const on).cast(), size_of::<BOOL>() as u32); }
    }
}

/// Whether a screen shows this place. The user may have taken away the second one.
pub fn is_visible(x: i32, y: i32, width: i32, height: i32) -> bool {
    let title = RECT { left: x + width / 4, top: y, right: x + width * 3 / 4, bottom: y + height.min(40) };
    !unsafe { MonitorFromRect(&title, MONITOR_DEFAULTTONULL) }.is_invalid()
}

/// Where a window of this size (without its frame) goes on the main screen the first time: into the middle, and never beyond the edges
pub fn place(width: i32, height: i32) -> Option<[i32; 4]> {
    let mut area = RECT::default();
    let dpi = unsafe {
        SystemParametersInfoW(SPI_GETWORKAREA, 0, Some((&raw mut area).cast()), SYSTEM_PARAMETERS_INFO_UPDATE_FLAGS(0)).ok()?;
        GetDpiForSystem() as i32
    };
    let (title, room) = (40 * dpi / 96, 16 * dpi / 96);
    let (width, height) = ((width * dpi / 96).min(area.right - area.left - 2 * room), (height * dpi / 96).min(area.bottom - area.top - title - room));
    Some([(area.left + area.right - width) / 2, (area.top + area.bottom - height - title) / 2, width, height])
}

// The field for notes

pub use crate::field::{close_field, focus_field, place_field, show_field};

pub fn open_field(dark: bool, colors: &crate::Colors) -> bool {
    window().is_some_and(|w| crate::field::open_field(w, dark, [colors.get_text(), colors.get_brand(), colors.get_panel()]))
}

// The clipboard

pub fn copy(text: &str) {
    put(text, false);
}

/// The recovery code: it stays out of the history of the clipboard and does not travel to other computers.
pub fn copy_secret(text: &str) {
    put(text, true);
}

fn put(text: &str, secret: bool) {
    let set = |format: u32, bytes: &[u8]| unsafe {
        let Ok(memory) = GlobalAlloc(GMEM_MOVEABLE, bytes.len()) else { return };
        std::ptr::copy_nonoverlapping(bytes.as_ptr(), GlobalLock(memory).cast(), bytes.len());
        let _ = GlobalUnlock(memory);
        let _ = SetClipboardData(format, Some(HANDLE(memory.0)));
    };
    unsafe {
        // Another program may be using the clipboard at this moment.
        if !(0..20).any(|_| OpenClipboard(window()).is_ok() || { thread::sleep(Duration::from_millis(10)); false }) {
            return;
        }
        let _ = EmptyClipboard();
        set(CF_UNICODETEXT.0.into(), &text.encode_utf16().chain([0]).flat_map(u16::to_le_bytes).collect::<Vec<_>>());
        if secret {
            for name in [w!("ExcludeClipboardContentFromMonitorProcessing"), w!("CanIncludeInClipboardHistory"), w!("CanUploadToCloudClipboard")] {
                set(RegisterClipboardFormatW(name), &[0; 4]);
            }
        }
        let _ = CloseClipboard();
    }
}

// Questions of Windows. They run in their own threads, so the window goes on drawing.

/// Asks for the face, the fingerprint or the PIN before the recovery code is shown.
pub fn ask_owner(answer: impl FnOnce(bool) + Send + 'static) {
    let window = WINDOW.load(Ordering::Relaxed);
    let text = HSTRING::from(tr("Recovery code"));
    thread::spawn(move || {
        let ask = || -> Result<bool> {
            unsafe { let _ = RoInitialize(RO_INIT_MULTITHREADED); }
            if UserConsentVerifier::CheckAvailabilityAsync()?.join()? != UserConsentVerifierAvailability::Available {
                return Ok(true); // Windows Hello is not set up here.
            }
            let verifier = factory::<UserConsentVerifier, IUserConsentVerifierInterop>()?;
            let asked: IAsyncOperation<UserConsentVerificationResult> = unsafe { verifier.RequestVerificationForWindowAsync(HWND(window as *mut c_void), &text)? };
            Ok(asked.join()? == UserConsentVerificationResult::Verified)
        };
        answer(ask().unwrap_or(true));
    });
}

/// The window of Windows in which one chooses files
fn choose(title: &str, prepare: impl FnOnce(&IFileOpenDialog) -> Result<()> + Send + 'static, chosen: impl FnOnce(Vec<PathBuf>) + Send + 'static) {
    let (title, owner) = (HSTRING::from(title), WINDOW.load(Ordering::Relaxed));
    thread::spawn(move || {
        let ask = || -> Result<Vec<PathBuf>> {
            unsafe {
                CoInitializeEx(None, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE).ok()?;
                let dialog: IFileOpenDialog = CoCreateInstance(&FileOpenDialog, None, CLSCTX_INPROC_SERVER)?;
                dialog.SetTitle(&title)?;
                prepare(&dialog)?;
                dialog.Show(Some(HWND(owner as *mut c_void)))?;
                let results = dialog.GetResults()?;
                let one = |i| -> Result<PathBuf> {
                    let name = results.GetItemAt(i)?.GetDisplayName(SIGDN_FILESYSPATH)?;
                    let path = name.to_string().unwrap_or_default();
                    CoTaskMemFree(Some(name.0.cast()));
                    Ok(path.into())
                };
                (0..results.GetCount()?).map(one).collect()
            }
        };
        if let Ok(paths) = ask() {
            chosen(paths);
        }
    });
}

pub fn choose_photo(title: &str, chosen: impl FnOnce(PathBuf) + Send + 'static) {
    let pictures = |d: &IFileOpenDialog| unsafe { d.SetFileTypes(&[COMDLG_FILTERSPEC { pszName: w!("JPEG, PNG, WebP"), pszSpec: w!("*.jpg;*.jpeg;*.png;*.webp") }]) };
    choose(title, pictures, |paths| {
        if let Some(photo) = paths.into_iter().next() {
            chosen(photo);
        }
    });
}

pub fn choose_files(title: &str, chosen: impl FnOnce(Vec<PathBuf>) + Send + 'static) {
    let several = |d: &IFileOpenDialog| unsafe { d.SetOptions(d.GetOptions()? | FOS_ALLOWMULTISELECT | FOS_FORCEFILESYSTEM | FOS_FILEMUSTEXIST) };
    choose(title, several, chosen);
}

/// Opens a file of a task in its program. Somebody else may have sent it: Windows treats it like one from the internet, and what
/// would run by itself is only shown in its folder.
pub fn open_file(path: &Path) {
    let set_readonly = |on: bool| {
        if let Ok(about) = std::fs::metadata(path) {
            let mut rights = about.permissions();
            rights.set_readonly(on);
            let _ = std::fs::set_permissions(path, rights);
        }
    };
    let mut mark = path.as_os_str().to_os_string();
    mark.push(":Zone.Identifier");
    set_readonly(false);
    let marked = std::fs::write(&mark, "[ZoneTransfer]\r\nZoneId=3\r\n").is_ok();
    set_readonly(true);
    let kind = path.extension().map(|x| HSTRING::from(format!(".{}", x.to_string_lossy())));
    let safe = marked && kind.is_some_and(|k| unsafe { !AssocIsDangerous(&k).as_bool() });
    let name = HSTRING::from(path);
    let run = |verb, file: &HSTRING, more: &HSTRING| unsafe { ShellExecuteW(None, verb, file, more, None, SW_SHOWNORMAL) }.0 as usize;
    if safe && run(w!("open"), &name, &HSTRING::new()) == SE_ERR_NOASSOC as usize {
        run(w!("openas"), &name, &HSTRING::new());
    } else if !safe {
        run(w!("open"), &HSTRING::from("explorer.exe"), &HSTRING::from(format!("/select,\"{}\"", path.display())));
    }
}

/// Gives Claude the connector: Claude shows what it is and asks the user. False if Claude is not installed.
pub fn add_to_claude(folder: &Path) -> bool {
    let known = [HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE].iter().any(|root| unsafe {
        let mut key = HKEY::default();
        let found = RegOpenKeyExW(*root, w!(r"Software\Classes\.mcpb"), None, KEY_READ, &mut key).is_ok();
        if found {
            let _ = RegCloseKey(key);
        }
        found
    });
    let file = folder.join("Asterleo.mcpb");
    if !known || std::fs::write(&file, crate::bundle::bundle(&program_path())).is_err() {
        return false;
    }
    open(&file.display().to_string());
    true
}

// Reminders. Windows shows them at their time even if the program does not run; the buttons open links asterleo://

const GROUP: &str = "reminders";
/// The group of the notices about shared lists
const NEWS: &str = "shared";

fn ticks(at: Moment) -> DateTime {
    DateTime { UniversalTime: (at + 11_644_473_600_000) * 10_000 }
}

fn escaped(text: &str) -> String {
    let clean = text.chars().filter(|c| !c.is_control());
    clean.fold(String::new(), |out, c| match c {
        '&' => out + "&amp;",
        '<' => out + "&lt;",
        '>' => out + "&gt;",
        '"' => out + "&quot;",
        c => out + c.encode_utf8(&mut [0; 4]),
    })
}

fn toast(n: &Notice) -> String {
    let id = escaped(&n.reminder.task);
    let button = |link: &str, text: &str| format!("<action activationType=\"protocol\" arguments=\"asterleo://{link}/{id}\" content=\"{}\"/>", escaped(tr(text)));
    format!(
        "<toast activationType=\"protocol\" launch=\"asterleo://task/{id}\" scenario=\"reminder\"><visual><binding template=\"ToastGeneric\"><text>{}</text><text>{}</text></binding></visual>\
         <actions>{}{}{}</actions><audio src=\"ms-winsoundevent:Notification.Reminder\"/></toast>",
        escaped(&n.reminder.title),
        escaped(&n.list),
        button("done", "Done"),
        button("later", "In an hour"),
        button("tomorrow", "Tomorrow"),
    )
}

/// `past` are the tasks whose reminders have already come and still matter: other notices disappear.
pub fn schedule(notices: &[Notice], past: &[String]) -> Result<()> {
    unsafe { let _ = RoInitialize(RO_INIT_MULTITHREADED); }
    let (name, group) = (HSTRING::from(NAME), HSTRING::from(GROUP));
    let notifier = ToastNotificationManager::CreateToastNotifierWithId(&name)?;
    // The mark tells whether Windows already has the same reminder. It takes at most 15 characters.
    let mark = |n: &Notice, xml: &str| HSTRING::from(sha256(&format!("{}{xml}", n.reminder.at)).iter().take(7).map(|b| format!("{b:02x}")).collect::<String>());
    let mut wanted: Vec<_> = notices.iter().map(|n| (n, toast(n))).map(|(n, xml)| (mark(n, &xml), n, xml)).collect();
    for old in notifier.GetScheduledToastNotifications()? {
        match wanted.iter().position(|(id, ..)| old.Id().is_ok_and(|x| x == *id)) {
            Some(i) => drop(wanted.remove(i)),
            None => notifier.RemoveFromSchedule(&old)?,
        }
    }
    let mut result = Ok(());
    for (id, n, xml) in wanted {
        let content = XmlDocument::new()?;
        content.LoadXml(&HSTRING::from(xml))?;
        let new = ScheduledToastNotification::CreateScheduledToastNotification(&content, ticks(n.reminder.at))?;
        new.SetId(&id)?;
        new.SetTag(&HSTRING::from(&n.reminder.task))?;
        new.SetGroup(&group)?;
        // Tomorrow nobody needs it any more in the list of notices.
        new.SetExpirationTime(&PropertyValue::CreateDateTime(ticks(n.reminder.at + 3 * 86_400_000))?.cast::<IReference<DateTime>>()?)?;
        // Fails if the time has just come: the others are scheduled all the same.
        result = result.and(notifier.AddToSchedule(&new));
    }
    let history = ToastNotificationManager::History()?;
    for shown in history.GetHistoryWithId(&name)? {
        let tag = shown.Tag()?;
        if shown.Group()? == group && !past.iter().any(|id| tag == *id) {
            history.RemoveGroupedTagWithId(&tag, &group, &name)?;
        }
    }
    result
}

/// Shows at once what others have done in the shared lists.
pub fn announce(news: &[News]) -> Result<()> {
    unsafe { let _ = RoInitialize(RO_INIT_MULTITHREADED); }
    let notifier = ToastNotificationManager::CreateToastNotifierWithId(&HSTRING::from(NAME))?;
    for n in news {
        let content = XmlDocument::new()?;
        content.LoadXml(&HSTRING::from(format!(
            "<toast activationType=\"protocol\" launch=\"asterleo://list/{}/{}\"><visual><binding template=\"ToastGeneric\"><text>{}</text><text>{}</text></binding></visual></toast>",
            escaped(&n.list), escaped(&n.task), escaped(&n.title), escaped(&n.body),
        )))?;
        let toast = ToastNotification::CreateToastNotification(&content)?;
        toast.SetTag(&HSTRING::from(if n.task.is_empty() { &n.list } else { &n.task }))?; // a newer notice about the same task takes its place
        toast.SetGroup(&HSTRING::from(NEWS))?;
        notifier.Show(&toast)?;
    }
    Ok(())
}

/// The user works with the window at this moment.
pub fn is_looking() -> bool {
    window().is_some_and(|w| unsafe { GetForegroundWindow() } == w)
}

/// The notices about shared lists that Windows has shown, for the tests
pub fn announced() -> Result<Vec<String>> {
    let shown = ToastNotificationManager::History()?.GetHistoryWithId(&HSTRING::from(NAME))?;
    let of_lists: Vec<_> = shown.into_iter().filter(|t| t.Group().is_ok_and(|g| g == *NEWS)).collect();
    of_lists.into_iter().map(|t| Ok(t.Content()?.GetXml()?.to_string())).collect()
}

/// The reminders that Windows is going to show, for the tests: tasks and texts
pub fn planned() -> Result<Vec<(String, String)>> {
    let notifier = ToastNotificationManager::CreateToastNotifierWithId(&HSTRING::from(NAME))?;
    notifier.GetScheduledToastNotifications()?.into_iter().map(|t| Ok((t.Tag()?.to_string(), t.Content()?.GetXml()?.to_string()))).collect()
}

/// Whether Windows takes reminders at all, for the tests
pub fn reminders_state() -> String {
    let look = || -> Result<String> {
        let notifier = ToastNotificationManager::CreateToastNotifierWithId(&HSTRING::from(NAME))?;
        let content = XmlDocument::new()?;
        content.LoadXml(&HSTRING::from("<toast><visual><binding template=\"ToastGeneric\"><text>1</text></binding></visual></toast>"))?;
        let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap_or_default().as_millis() as Moment;
        let plain = ScheduledToastNotification::CreateScheduledToastNotification(&content, ticks(now + 3_600_000))?;
        let added = notifier.AddToSchedule(&plain);
        let count = notifier.GetScheduledToastNotifications()?.Size()?;
        Ok(format!("setting {:?}, a plain notice: {added:?}, planned now: {count}", notifier.Setting().map(|s| s.0)))
    };
    format!("{:?}", look())
}

// The token of the device and the secret of the account lie in the Credential Manager, which encrypts them for this user.

struct Protected(String);

impl Protected {
    fn get(&self, name: &str) -> Option<Vec<u8>> {
        let mut found = std::ptr::null_mut();
        unsafe {
            CredReadW(&HSTRING::from(format!("{}/{name}", self.0)), CRED_TYPE_GENERIC, None, &mut found).ok()?;
            let c = &*found;
            let value = std::slice::from_raw_parts(c.CredentialBlob, c.CredentialBlobSize as usize).to_vec();
            CredFree(found.cast());
            Some(value)
        }
    }

    fn put(&self, name: &str, value: Option<&[u8]>) {
        let target = HSTRING::from(format!("{}/{name}", self.0));
        unsafe {
            let _ = match value {
                None => CredDeleteW(&target, CRED_TYPE_GENERIC, None),
                Some(v) => CredWriteW(
                    &CREDENTIALW {
                        Type: CRED_TYPE_GENERIC,
                        TargetName: PWSTR(target.as_ptr() as *mut u16),
                        CredentialBlobSize: v.len() as u32,
                        CredentialBlob: v.as_ptr() as *mut u8,
                        Persist: CRED_PERSIST_LOCAL_MACHINE,
                        ..Default::default()
                    },
                    0,
                ),
            };
        }
    }
}

impl TokenStore for Protected {
    fn token(&self) -> Option<String> {
        String::from_utf8(self.get("token")?).ok()
    }
    fn set_token(&self, token: Option<&str>) {
        self.put("token", token.map(str::as_bytes));
    }
    fn secret(&self, account: &str) -> Option<[u8; 16]> {
        self.get(&format!("key/{account}"))?.try_into().ok()
    }
    fn set_secret(&self, secret: Option<&[u8; 16]>, account: &str) {
        self.put(&format!("key/{account}"), secret.map(|s| s.as_slice()));
    }
}

/// Another folder, as in tests, has its own store.
pub fn tokens(folder: &Path) -> Arc<dyn TokenStore> {
    let name = if folder == usual_folder() { "Asterleo".into() } else { format!("Asterleo {}", folder.display()) };
    Arc::new(Protected(name))
}
