//! The field in which a note is written: a rich text field of Windows, because the one of Slint cannot show formatting. It lies in the
//! window of the program above the place that ui/details.slint keeps free, and lives in the same thread. What the user types goes to the
//! draft, and the draft tells the field how everything looks.

use crate::note::Told;
use crate::program::{here, on_screen};
use crate::words::tr;
use asterleo_core::{BOLD, ITALIC, Ink, LineKind, NoteDraft, UNDERLINE};
use slint::Color;
use std::cell::{Cell, RefCell};
use std::ffi::c_void;
use std::sync::OnceLock;
use windows::Win32::Foundation::*;
use windows::Win32::Graphics::Gdi::*;
use windows::Win32::System::Com::{CLSCTX_INPROC_SERVER, CoCreateInstance};
use windows::Win32::System::LibraryLoader::{GetModuleHandleW, LoadLibraryW};
use windows::Win32::System::Ole::CF_UNICODETEXT;
use windows::Win32::UI::Accessibility::{CAccPropServices, IAccPropServices, Name_Property_GUID};
use windows::Win32::UI::Controls::RichEdit::*;
use windows::Win32::UI::Controls::{EM_CANUNDO, EM_CHARFROMPOS, EM_POSFROMCHAR, EM_REPLACESEL, EM_SCROLLCARET, NMHDR, SetWindowTheme};
use windows::Win32::UI::HiDpi::{GetDpiForSystem, GetDpiForWindow};
use windows::Win32::UI::Input::KeyboardAndMouse::*;
use windows::Win32::UI::Shell::{DefSubclassProc, RemoveWindowSubclass, SetWindowSubclass};
use windows::Win32::UI::WindowsAndMessaging::*;
use windows::core::{HSTRING, Interface, PCWSTR, w};

const CLASS: PCWSTR = w!("Asterleo.Field");

struct Field {
    /// The window of the program, the frame that hears what the field tells, and the field
    main: HWND,
    frame: HWND,
    edit: HWND,
    /// The colors of text and of links
    text: COLORREF,
    brand: COLORREF,
    back: COLORREF,
    document: Option<ITextDocument>,
    /// What the field shows
    shown: RefCell<Shown>,
    seen: Cell<bool>,
    /// The program changes the field, so its messages say nothing about the user.
    busy: Cell<bool>,
    /// The user puts together a letter that needs several keys, as in Japanese.
    composing: Cell<bool>,
}

#[derive(Default)]
struct Shown {
    text: Vec<u16>,
    looks: Vec<u32>,
    from: usize,
    to: usize,
}

thread_local! {
    static FIELD: RefCell<Option<std::rc::Rc<Field>>> = const { RefCell::new(None) };
}

fn field() -> Option<std::rc::Rc<Field>> {
    FIELD.with(|f| f.borrow().clone())
}

fn send(window: HWND, what: u32, w: usize, l: isize) -> isize {
    unsafe { SendMessageW(window, what, Some(WPARAM(w)), Some(LPARAM(l))).0 }
}

fn paint(c: Color) -> COLORREF {
    COLORREF(u32::from(c.red()) | u32::from(c.green()) << 8 | u32::from(c.blue()) << 16)
}

const LINKED: u32 = 8;

/// Everything about a character that can be seen, as a number
fn look(ink: &Ink, in_address: bool) -> u32 {
    let kind = match ink.kind {
        LineKind::Heading => 16,
        LineKind::Subheading => 32,
        _ => 0,
    };
    u32::from(ink.style & (BOLD | ITALIC | UNDERLINE)) | if in_address || !ink.link.is_empty() { LINKED } else { 0 } | kind
}

impl Field {
    fn format(&self, look: u32) -> CHARFORMAT2W {
        let (style, linked) = (look as u8 & 7, look & LINKED != 0);
        let mut effects = CFE_EFFECTS(0);
        for (on, effect) in [(style & BOLD != 0 || look >= 16, CFE_BOLD), (style & ITALIC != 0, CFE_ITALIC), (style & UNDERLINE != 0 || linked, CFE_UNDERLINE)] {
            if on {
                effects |= effect;
            }
        }
        // 20, 17 and 14 pixels as in ui/details.slint: a pixel has 15 twips.
        let mut f = CHARFORMAT2W::default();
        f.Base = CHARFORMATW {
            cbSize: size_of::<CHARFORMAT2W>() as u32,
            dwMask: CFM_BOLD | CFM_ITALIC | CFM_UNDERLINE | CFM_STRIKEOUT | CFM_COLOR | CFM_SIZE | CFM_FACE | CFM_CHARSET | CFM_OFFSET | CFM_BACKCOLOR,
            dwEffects: effects | CFE_AUTOBACKCOLOR,
            yHeight: match look & 48 {
                16 => 300,
                32 => 255,
                _ => 210,
            },
            crTextColor: if linked { self.brand } else { self.text },
            bCharSet: DEFAULT_CHARSET,
            ..CHARFORMATW::default()
        };
        "Segoe UI".encode_utf16().enumerate().for_each(|(i, c)| f.Base.szFaceName[i] = c);
        f
    }

    fn set_format(&self, scope: u32, look: u32) {
        let f = self.format(look);
        send(self.edit, EM_SETCHARFORMAT, scope as usize, &raw const f as isize);
    }

    /// The text with one sign at the end of a line
    fn text(&self) -> Vec<u16> {
        let length = unsafe { GetWindowTextLengthW(self.edit) } as usize;
        let mut text = vec![0u16; length + 1];
        let ask = GETTEXTEX { cb: (text.len() * 2) as u32, flags: GT_DEFAULT, codepage: 1200, ..Default::default() };
        let got = send(self.edit, EM_GETTEXTEX, &raw const ask as usize, text.as_mut_ptr() as isize) as usize;
        text.truncate(got.min(length));
        text.iter_mut().filter(|c| matches!(**c, 13 | 11)).for_each(|c| *c = 10);
        text
    }

    /// The selection. The end of the text that only Windows knows does not count.
    fn selection(&self, length: usize) -> (usize, usize) {
        let mut range = CHARRANGE::default();
        send(self.edit, EM_EXGETSEL, 0, &raw mut range as isize);
        let end = if range.cpMax < 0 { length } else { range.cpMax as usize };
        ((range.cpMin.max(0) as usize).min(length), end.min(length))
    }

    fn select(&self, from: usize, to: usize) {
        let range = CHARRANGE { cpMin: from as i32, cpMax: to as i32 };
        send(self.edit, EM_EXSETSEL, 0, &raw const range as isize);
    }

    /// Something has happened in the field.
    fn hear(&self) {
        if self.busy.get() || self.composing.get() {
            return;
        }
        let text = self.text();
        let (from, to) = self.selection(text.len());
        let told = {
            let mut shown = self.shown.borrow_mut();
            let moved = (shown.from, shown.to) != (from, to);
            (shown.from, shown.to) = (from, to);
            if text != shown.text {
                // The looks of the letters that stay go with them; what is new gets one from the draft.
                let (same, tail) = common(&shown.text, &text);
                let end = shown.looks.len() - tail;
                shown.looks.splice(same..end, std::iter::repeat_n(u32::MAX, text.len() - tail - same));
                shown.text = text.clone();
                Told::Typed(String::from_utf16_lossy(&text), from, to)
            } else if moved {
                Told::Moved(from, to)
            } else {
                return;
            }
        };
        tell(told);
    }

    fn show(&self, draft: &NoteDraft, style: u8) {
        self.busy.set(true);
        let mut shown = self.shown.borrow_mut();
        let new: Vec<u16> = draft.text().encode_utf16().collect();
        let addresses = draft.addresses();
        let mut looks = vec![0; new.len()];
        for (range, ink) in draft.stretches() {
            for i in range {
                looks[i] = look(ink, addresses.iter().any(|a| a.contains(&i)));
            }
        }
        let typed = new != shown.text;
        let moved = typed || (draft.from, draft.to) != (shown.from, shown.to);
        let mut place = POINT::default();
        send(self.edit, WM_SETREDRAW, 0, 0);
        send(self.edit, EM_GETSCROLLPOS, 0, &raw mut place as isize);
        let mut painted = false;
        if typed {
            let (same, tail) = common(&shown.text, &new);
            let end = shown.text.len() - tail;
            let part: Vec<u16> = new[same..new.len() - tail].iter().map(|c| if *c == 10 { 13 } else { *c }).chain([0]).collect();
            self.select(same, end);
            send(self.edit, EM_REPLACESEL, 1, part.as_ptr() as isize);
            shown.looks.splice(same..end, std::iter::repeat_n(u32::MAX, new.len() - tail - same));
            shown.text = new;
        }
        // Only what looks different is formatted, and Ctrl+Z does not take it back step by step.
        self.suspend_undo(true);
        let mut i = 0;
        while i < looks.len() {
            if looks[i] == shown.looks[i] {
                i += 1;
                continue;
            }
            let start = i;
            while i < looks.len() && looks[i] == looks[start] && looks[i] != shown.looks[i] {
                i += 1;
            }
            self.select(start, i);
            self.set_format(SCF_SELECTION, looks[start]);
            painted = true;
        }
        shown.looks = looks;
        if moved || painted {
            self.select(draft.from, draft.to);
        }
        if draft.from == draft.to {
            // How the next letter looks. Behind a link the text goes on without it.
            let kind = shown.looks.get(draft.from.wrapping_sub(1)).filter(|_| draft.kind() != LineKind::Text).map_or(0, |l| l & 48);
            let kind = if kind != 0 { kind } else { look(&Ink { kind: draft.kind(), ..Ink::default() }, false) & 48 };
            self.set_format(SCF_SELECTION, u32::from(style & 7) | kind);
        }
        self.suspend_undo(false);
        (shown.from, shown.to) = (draft.from, draft.to);
        send(self.edit, EM_SETSCROLLPOS, 0, &raw const place as isize);
        send(self.edit, WM_SETREDRAW, 1, 0);
        if typed || painted {
            unsafe { let _ = InvalidateRect(Some(self.edit), None, true); }
        }
        if moved {
            send(self.edit, EM_SCROLLCARET, 0, 0);
        }
        drop(shown);
        self.busy.set(false);
    }

    fn suspend_undo(&self, on: bool) {
        if let Some(d) = &self.document {
            unsafe { let _ = d.Undo(if on { tomSuspend.0 } else { tomResume.0 }); }
        }
    }

    /// Letters grow with the screen on which the window is. Some versions of Windows do it by themselves, so the height of a line decides.
    fn fit(&self) {
        let (now, usual) = unsafe { (GetDpiForWindow(self.main).max(96) as usize, GetDpiForSystem().max(96) as usize) };
        send(self.edit, EM_SETZOOM, 0, 0);
        if now != usual && !self.grows_by_itself(now, usual) {
            send(self.edit, EM_SETZOOM, now, usual as isize);
        }
    }

    fn grows_by_itself(&self, now: usize, usual: usize) -> bool {
        let point = |at: isize| {
            let mut p = POINTL::default();
            send(self.edit, EM_POSFROMCHAR, &raw mut p as usize, at);
            p.y as f32
        };
        self.busy.set(true);
        self.suspend_undo(true);
        self.select(0, 0);
        self.set_format(SCF_SELECTION, 0);
        let two = [b'x'.into(), 13u16, b'x'.into(), 0];
        send(self.edit, EM_REPLACESEL, 0, two.as_ptr() as isize);
        let height = point(2) - point(0);
        self.select(0, 3);
        send(self.edit, EM_REPLACESEL, 0, [0u16].as_ptr() as isize);
        self.suspend_undo(false);
        self.busy.set(false);
        // A line has about 1.33 times the height of its letters.
        let of = |dpi: usize| 14.0 * 1.33 * dpi as f32 / 96.0;
        (height - of(now)).abs() < (height - of(usual)).abs()
    }
}

/// How many characters are the same at the beginning and at the end of two texts
fn common(a: &[u16], b: &[u16]) -> (usize, usize) {
    let same = a.iter().zip(b).take_while(|(x, y)| x == y).count();
    let left = a.len().min(b.len()) - same;
    (same, a.iter().rev().zip(b.iter().rev()).take(left).take_while(|(x, y)| x == y).count())
}

fn tell(what: Told) {
    if let Some(program) = here() {
        program.field_told(what);
    }
}

/// Opens the field without a place yet. False if it cannot be shown: then Slint shows the text of the note.
pub fn open_field(main: HWND, dark: bool, colors: [Color; 3]) -> bool {
    static LOADED: OnceLock<bool> = OnceLock::new();
    close_field();
    if !*LOADED.get_or_init(|| unsafe { LoadLibraryW(w!("Msftedit.dll")).is_ok() }) {
        return false;
    }
    let [text, brand, back] = colors.map(paint);
    let made = || -> windows::core::Result<Field> {
        unsafe {
            let program: HINSTANCE = GetModuleHandleW(None)?.into();
            RegisterClassW(&WNDCLASSW { lpfnWndProc: Some(frame_told), hInstance: program, hCursor: LoadCursorW(None, IDC_IBEAM)?, lpszClassName: CLASS, ..Default::default() });
            let frame = CreateWindowExW(WINDOW_EX_STYLE(0), CLASS, None, WS_CHILD | WS_CLIPCHILDREN | WS_CLIPSIBLINGS, 0, 0, 0, 0, Some(main), None, Some(program), None)?;
            let style = WS_CHILD | WS_VISIBLE | WS_VSCROLL | WS_TABSTOP | WINDOW_STYLE((ES_MULTILINE | ES_AUTOVSCROLL | ES_NOHIDESEL) as u32 | ES_NOOLEDRAGDROP);
            let edit = CreateWindowExW(WINDOW_EX_STYLE(0), MSFTEDIT_CLASS, None, style, 0, 0, 0, 0, Some(frame), None, Some(program), None)?;
            let mut ole = None::<IRichEditOle>;
            send(edit, EM_GETOLEINTERFACE, 0, &raw mut ole as isize);
            Ok(Field {
                main,
                frame,
                edit,
                text,
                brand,
                back,
                document: ole.and_then(|o| o.cast().ok()),
                shown: RefCell::default(),
                seen: Cell::new(false),
                busy: Cell::new(false),
                composing: Cell::new(false),
            })
        }
    };
    let Ok(field) = made() else { return false };
    send(field.edit, EM_EXLIMITTEXT, 0, 1 << 24);
    send(field.edit, EM_SETBKGNDCOLOR, 0, field.back.0 as isize);
    // The keyboard stays in the language that the user has chosen, whatever the text beside the cursor is in.
    let habits = send(field.edit, EM_GETLANGOPTIONS, 0, 0) as u32;
    send(field.edit, EM_SETLANGOPTIONS, 0, (habits & !IMF_AUTOKEYBOARD) as isize);
    field.set_format(SCF_DEFAULT, 0);
    field.fit();
    send(field.edit, EM_SETEVENTMASK, 0, (ENM_CHANGE | ENM_SELCHANGE) as isize);
    unsafe {
        let _ = SetWindowTheme(field.edit, if dark { w!("DarkMode_Explorer") } else { w!("Explorer") }, None);
        let _ = SetWindowSubclass(field.edit, Some(edit_told), 1, 0);
        let _ = SetWindowSubclass(field.main, Some(main_told), 1, 0);
        // What a screen reader calls it
        if let Ok(names) = CoCreateInstance::<_, IAccPropServices>(&CAccPropServices, None, CLSCTX_INPROC_SERVER) {
            let _ = names.SetHwndPropStr(field.edit, OBJID_CLIENT.0 as u32, CHILDID_SELF, Name_Property_GUID, &HSTRING::from(tr("Note")));
        }
    }
    FIELD.with(|f| f.replace(Some(field.into())));
    true
}

/// The place in the window in pixels. The field hides behind questions, because it lies above everything that Slint draws.
pub fn place_field([x, y, width, height]: [i32; 4], seen: bool) {
    let Some(f) = field() else { return };
    let (seen, before) = (seen && width > 0 && height > 0, f.seen.replace(seen && width > 0 && height > 0));
    unsafe {
        if !seen && GetFocus() == f.edit {
            let _ = SetFocus(Some(f.main));
        }
        let _ = SetWindowPos(f.frame, Some(HWND_TOP), x, y, width.max(0), height.max(0), SWP_NOACTIVATE | if seen { SWP_SHOWWINDOW } else { SWP_HIDEWINDOW });
        if seen && !before {
            let _ = SetFocus(Some(f.edit));
            send(f.edit, EM_SCROLLCARET, 0, 0);
        }
    }
}

pub fn show_field(draft: &NoteDraft, style: u8) {
    if let Some(f) = field() {
        f.show(draft, style);
    }
}

/// After a click on a button the user goes on writing.
pub fn focus_field() {
    if let Some(f) = field().filter(|f| f.seen.get()) {
        unsafe { let _ = SetFocus(Some(f.edit)); }
    }
}

pub fn close_field() {
    let Some(f) = FIELD.with(|f| f.take()) else { return };
    f.busy.set(true);
    unsafe {
        let _ = RemoveWindowSubclass(f.main, Some(main_told), 1);
        if GetFocus() == f.edit {
            let _ = SetFocus(Some(f.main));
        }
        let _ = DestroyWindow(f.frame);
    }
}

unsafe extern "system" fn frame_told(window: HWND, what: u32, w: WPARAM, l: LPARAM) -> LRESULT {
    unsafe {
        match (what, field()) {
            (WM_COMMAND, Some(f)) if (w.0 >> 16) as u32 == EN_CHANGE => f.hear(),
            (WM_NOTIFY, Some(f)) if (*(l.0 as *const NMHDR)).code == EN_SELCHANGE => f.hear(),
            (WM_SIZE, Some(f)) => {
                let _ = MoveWindow(f.edit, 0, 0, (l.0 & 0xffff) as i32, (l.0 >> 16 & 0xffff) as i32, true);
            }
            (WM_ERASEBKGND, Some(f)) => {
                let mut all = RECT::default();
                let _ = GetClientRect(window, &mut all);
                let brush = CreateSolidBrush(f.back);
                FillRect(HDC(w.0 as *mut c_void), &all, brush);
                let _ = DeleteObject(brush.into());
                return LRESULT(1);
            }
            _ => return DefWindowProcW(window, what, w, l),
        }
        LRESULT(0)
    }
}

/// A click beside the field takes the keyboard back to the rest of the window.
unsafe extern "system" fn main_told(window: HWND, what: u32, w: WPARAM, l: LPARAM, _: usize, _: usize) -> LRESULT {
    unsafe {
        match (what, field()) {
            (WM_LBUTTONDOWN | WM_RBUTTONDOWN | WM_MBUTTONDOWN, Some(f)) if GetFocus() == f.edit => {
                let _ = SetFocus(Some(f.main));
            }
            // The window comes back to the front: the user goes on where they were.
            (WM_DPICHANGED, Some(f)) => {
                let result = DefSubclassProc(window, what, w, l);
                f.fit();
                return result;
            }
            _ => {}
        }
        DefSubclassProc(window, what, w, l)
    }
}

fn pressed(key: VIRTUAL_KEY) -> bool {
    unsafe { GetKeyState(key.0.into()) < 0 }
}

unsafe extern "system" fn edit_told(window: HWND, what: u32, w: WPARAM, l: LPARAM, _: usize, _: usize) -> LRESULT {
    let Some(f) = field().filter(|f| f.edit == window) else { return unsafe { DefSubclassProc(window, what, w, l) } };
    // The right Alt key of many keyboards is Ctrl and Alt at once and types letters.
    let control = pressed(VK_CONTROL) && !pressed(VK_MENU);
    let paste = || send(window, EM_PASTESPECIAL, CF_UNICODETEXT.0.into(), 0);
    match what {
        WM_PASTE => {
            paste();
            return LRESULT(0);
        }
        WM_KEYDOWN => {
            let key = VIRTUAL_KEY(w.0 as u16);
            let format = |what| {
                tell(Told::Format(what));
                LRESULT(0)
            };
            match key {
                VK_ESCAPE if !f.composing.get() => {
                    // Not from within a message of the field, which will be gone then
                    on_screen(|p| p.field_told(Told::Leave));
                    return LRESULT(0);
                }
                VK_TAB => {
                    unsafe { let _ = SetFocus(Some(f.main)); }
                    return LRESULT(0);
                }
                VK_INSERT if pressed(VK_SHIFT) => {
                    paste();
                    return LRESULT(0);
                }
                VK_V if control => {
                    paste();
                    return LRESULT(0);
                }
                VK_B if control => return format("bold"),
                VK_I if control => return format("italic"),
                VK_U if control => return format("underline"),
                VK_K if control => return format("link"),
                VK_A | VK_C | VK_X | VK_Y | VK_Z | VK_INSERT | VK_BACK | VK_DELETE | VK_LEFT | VK_RIGHT | VK_UP | VK_DOWN | VK_HOME | VK_END | VK_PRIOR | VK_NEXT | VK_CONTROL | VK_SHIFT => {}
                // Shortcuts of the program go to the program. The others of the field would format what a note cannot keep.
                _ if control => {
                    if matches!(key, VK_N | VK_L | VK_F | VK_R | VK_T | VK_RETURN | VK_OEM_COMMA) || (VK_1.0..=VK_7.0).contains(&key.0) {
                        unsafe {
                            let _ = SetFocus(Some(f.main));
                            let _ = PostMessageW(Some(f.main), what, w, l);
                        }
                    }
                    return LRESULT(0);
                }
                _ => {}
            }
        }
        // What the keys above would write
        WM_CHAR if w.0 == 9 || w.0 == 27 || (w.0 < 32 && control) => return LRESULT(0),
        WM_LBUTTONDOWN if control => {
            let at = POINTL { x: i32::from(l.0 as i16), y: i32::from((l.0 >> 16) as i16) };
            tell(Told::Follow(send(window, EM_CHARFROMPOS, 0, &raw const at as isize).max(0) as usize));
            return LRESULT(0);
        }
        WM_CONTEXTMENU => {
            menu(&f, l);
            return LRESULT(0);
        }
        WM_IME_STARTCOMPOSITION => f.composing.set(true),
        WM_IME_ENDCOMPOSITION => {
            let result = unsafe { DefSubclassProc(window, what, w, l) };
            f.composing.set(false);
            // The letter itself comes with the next message.
            on_screen(|_| {
                if let Some(f) = field() {
                    f.hear();
                }
            });
            return result;
        }
        _ => {}
    }
    unsafe { DefSubclassProc(window, what, w, l) }
}

fn menu(f: &Field, at: LPARAM) {
    let (from, to) = f.selection(usize::MAX >> 1);
    let (chosen, any) = (from < to, !f.shown.borrow().text.is_empty());
    let can = |what| send(f.edit, what, CF_UNICODETEXT.0.into(), 0) != 0;
    let items = [
        (tr("Undo"), can(EM_CANUNDO), WM_UNDO),
        ("", true, 0),
        (tr("Cut"), chosen, WM_CUT),
        (tr("Copy"), chosen, WM_COPY),
        (tr("Paste"), can(EM_CANPASTE), WM_PASTE),
        ("", true, 0),
        (tr("Select all"), any, WM_NULL + 1),
    ];
    let (mut x, mut y) = (i32::from(at.0 as i16), i32::from((at.0 >> 16) as i16));
    unsafe {
        if at.0 == -1 {
            // The key for the menu: it opens at the cursor.
            let mut p = POINT::default();
            let _ = GetCaretPos(&mut p);
            let _ = ClientToScreen(f.edit, &mut p);
            (x, y) = (p.x, p.y + 20);
        }
        let Ok(menu) = CreatePopupMenu() else { return };
        for (title, on, what) in items {
            let kind = if title.is_empty() { MF_SEPARATOR } else if on { MF_STRING } else { MF_STRING | MF_GRAYED };
            let _ = AppendMenuW(menu, kind, what as usize, &HSTRING::from(title));
        }
        let what = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON, x, y, None, f.edit, None).0 as u32;
        let _ = DestroyMenu(menu);
        match what {
            0 => {}
            w if w == WM_NULL + 1 => f.select(0, f.shown.borrow().text.len()),
            _ => drop(send(f.edit, what, 0, 0)),
        }
    }
}
