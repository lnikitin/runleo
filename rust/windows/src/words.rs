//! Texts, dates and numbers in the language of the user.

use crate::system::News;
use crate::texts::TEXTS;
use asterleo_core::{Activity, ApiError, Database, Day, Deed, Frequency, ImportError, Moment, NoRoom, Recurrence, Room, Sort, TaskList, View, size_text};
use std::fmt::Display;
use std::sync::atomic::{AtomicUsize, Ordering};

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Language {
    English,
    Russian,
    Uzbek,
}

static LANGUAGE: AtomicUsize = AtomicUsize::new(0);

impl Language {
    pub const ALL: [(Language, &str); 3] = [(Language::Russian, "ru"), (Language::English, "en"), (Language::Uzbek, "uz")];

    /// From "ru", "ru-RU" and so on.
    pub fn parse(name: &str) -> Option<Language> {
        let name = name.split(['-', '_', '.']).next()?.to_lowercase();
        Language::ALL.iter().find(|(_, n)| *n == name).map(|(l, _)| *l)
    }

    pub fn current() -> Language {
        [Language::English, Language::Russian, Language::Uzbek][LANGUAGE.load(Ordering::Relaxed)]
    }

    pub fn code(self) -> &'static str {
        Language::ALL.iter().find(|(l, _)| *l == self).map_or("en", |(_, n)| n)
    }

    pub fn set(self) {
        LANGUAGE.store(self as usize, Ordering::Relaxed);
    }
}

pub fn tr(text: &str) -> &str {
    match (TEXTS.binary_search_by(|(k, _, _)| k.as_bytes().cmp(text.as_bytes())), Language::current()) {
        (Ok(i), Language::Russian) => TEXTS[i].1,
        (Ok(i), Language::Uzbek) => TEXTS[i].2,
        _ => text,
    }
}

/// Fills in {0} and {1}, the last one first: {0} may be any text of the user.
pub fn trf(text: &str, values: &[&dyn Display]) -> String {
    values.iter().enumerate().rev().fold(tr(text).to_string(), |s, (i, v)| s.replace(&format!("{{{i}}}"), &v.to_string()))
}

/// Marks a text that is translated later.
pub const fn key(text: &str) -> &str {
    text
}

fn is_english() -> bool {
    Language::current() == Language::English
}

fn first(text: &str, change: fn(char) -> String) -> String {
    let mut chars = text.chars();
    chars.next().map(change).unwrap_or_default() + chars.as_str()
}

pub fn capital(text: &str) -> String {
    first(text, |c| c.to_uppercase().collect())
}

/// Inside a phrase, where Russian and Uzbek need a small letter.
pub fn in_phrase(text: &str) -> String {
    if is_english() { text.into() } else { first(text, |c| c.to_lowercase().collect()) }
}

/// Russian counts in its own way: one, few, many.
fn plural(n: usize, english: [&str; 2], russian: [&str; 3], uzbek: &str) -> String {
    let form = match Language::current() {
        Language::English => english[usize::from(n != 1)],
        Language::Uzbek => uzbek,
        Language::Russian => match (n % 10, n % 100) {
            (1, h) if h != 11 => russian[0],
            (2..=4, h) if !(12..=14).contains(&h) => russian[1],
            _ => russian[2],
        },
    };
    form.replace('#', &n.to_string())
}

pub fn task_count(n: usize) -> String {
    plural(n, ["# task", "# tasks"], ["# задача", "# задачи", "# задач"], "# ta vazifa")
}

pub fn done_count(n: usize) -> String {
    plural(n, ["# completed", "# completed"], ["# завершена", "# завершены", "# завершено"], "# tasi bajarilgan")
}

/// Monday first.
pub fn weekdays() -> [&'static str; 7] {
    match Language::current() {
        Language::Russian => ["Пн", "Вт", "Ср", "Чт", "Пт", "Сб", "Вс"],
        Language::Uzbek => ["Du", "Se", "Cho", "Pa", "Ju", "Sha", "Ya"],
        Language::English => ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"],
    }
}

fn long_weekdays() -> [&'static str; 7] {
    match Language::current() {
        Language::Russian => ["Понедельник", "Вторник", "Среда", "Четверг", "Пятница", "Суббота", "Воскресенье"],
        Language::Uzbek => ["Dushanba", "Seshanba", "Chorshanba", "Payshanba", "Juma", "Shanba", "Yakshanba"],
        Language::English => ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"],
    }
}

const RUSSIAN: [&str; 12] = ["января", "февраля", "марта", "апреля", "мая", "июня", "июля", "августа", "сентября", "октября", "ноября", "декабря"];
const RUSSIAN_ALONE: [&str; 12] = ["Январь", "Февраль", "Март", "Апрель", "Май", "Июнь", "Июль", "Август", "Сентябрь", "Октябрь", "Ноябрь", "Декабрь"];
const UZBEK: [&str; 12] = ["yanvar", "fevral", "mart", "aprel", "may", "iyun", "iyul", "avgust", "sentabr", "oktabr", "noyabr", "dekabr"];
const ENGLISH: [&str; 12] = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];

/// December 2026
pub fn month(day: Day) -> String {
    let m = day.month() as usize - 1;
    let name = match Language::current() {
        Language::Russian => RUSSIAN_ALONE[m].into(),
        Language::Uzbek => capital(UZBEK[m]),
        Language::English => ENGLISH[m].into(),
    };
    format!("{name} {}", day.year())
}

/// 25 December
pub fn date(day: Day) -> String {
    let m = day.month() as usize - 1;
    match Language::current() {
        Language::Russian => format!("{} {}", day.day(), RUSSIAN[m]),
        Language::Uzbek => format!("{}-{}", day.day(), UZBEK[m]),
        Language::English => format!("{} {}", day.day(), ENGLISH[m]),
    }
}

/// Friday, 25 December
pub fn full_date(day: Day) -> String {
    format!("{}, {}", long_weekdays()[day.weekday() as usize - 1], date(day))
}

pub fn weekday(day: Day) -> &'static str {
    weekdays()[day.weekday() as usize - 1]
}

/// Today, Tomorrow or a date.
pub fn day(day: Day, today: Day) -> String {
    match day - today {
        0 => tr("Today").into(),
        1 => tr("Tomorrow").into(),
        -1 => tr("Yesterday").into(),
        _ => {
            let year = if day.year() == today.year() { String::new() } else { format!(" {}", day.year()) };
            format!("{}, {}{year}", weekday(day), date(day))
        }
    }
}

pub fn time(at: Moment) -> String {
    let local = chrono::DateTime::from_timestamp_millis(at).unwrap_or_default().with_timezone(&chrono::Local);
    local.format("%H:%M").to_string()
}

/// The time alone today, otherwise with the date.
pub fn reminder(at: Moment, today: Day) -> String {
    let on = Day::at(at);
    if on == today { time(at) } else { format!("{}, {}", day(on, today), time(at)) }
}

pub fn recurrence(rule: &Recurrence) -> String {
    if rule.is_weekdays() {
        return tr("Weekdays").into();
    }
    let base = match (rule.frequency, rule.interval) {
        (Frequency::Daily, 1) => tr("Daily").into(),
        (Frequency::Weekly, 1) => tr("Weekly").into(),
        (Frequency::Monthly, 1) => tr("Monthly").into(),
        (Frequency::Yearly, 1) => tr("Yearly").into(),
        (Frequency::Daily, n) => trf("Every {0} days", &[&n]),
        (Frequency::Weekly, n) => trf("Every {0} weeks", &[&n]),
        (Frequency::Monthly, n) => trf("Every {0} months", &[&n]),
        (Frequency::Yearly, n) => trf("Every {0} years", &[&n]),
    };
    let days: Vec<String> = rule.days.iter().map(|d| weekdays()[*d as usize - 1].to_lowercase()).collect();
    if days.is_empty() { base } else { format!("{base}: {}", days.join(", ")) }
}

/// The default list cannot be renamed, so its name follows the language.
pub fn list(list: &TaskList) -> String {
    if list.is_default() { tr("Tasks").into() } else { list.name().into() }
}

pub fn view(view: &View, db: &Database) -> String {
    match view {
        View::MyDay => tr("My Day").into(),
        View::Important => tr("Important").into(),
        View::Planned => tr("Planned").into(),
        View::Assigned => tr("Assigned to me").into(),
        View::All => tr("All").into(),
        View::Completed => tr("Completed").into(),
        View::List(id) => db.list(id).as_ref().map(list).unwrap_or_default(),
    }
}

pub fn sorted_by(sort: Sort) -> String {
    let name = match sort {
        Sort::Important => tr("By importance"),
        Sort::Due => tr("By due date"),
        Sort::MyDay => tr("Added to My Day"),
        Sort::Title => tr("Alphabetically"),
        Sort::Created => tr("By creation date"),
    };
    trf("Sorted: {0}", &[&in_phrase(name)])
}

/// The name of a member; not everybody gives one.
pub fn called(name: &str) -> &str {
    if name.is_empty() { tr("Without a name") } else { name }
}

/// `by`: the member of a shared list who has completed it
pub fn created(at: Moment, done: Option<Moment>, today: Day, by: Option<&str>) -> String {
    match done {
        Some(done) => trf("Completed: {0}", &[&[Some(in_phrase(&day(Day::at(done), today)).as_str()), by].into_iter().flatten().collect::<Vec<_>>().join(", ")]),
        None => trf("Created: {0}", &[&format!("{} {}", date(Day::at(at)), Day::at(at).year())]),
    }
}

/// The same for what the user does with a shared list
pub fn sharing_problem(e: &ApiError) -> String {
    match e {
        ApiError::Server(403) => tr("The link is switched off. Ask the owner of the list for a new one.").into(),
        ApiError::Server(404 | 410) => tr("This list is not shared any more").into(),
        ApiError::Server(507) => tr("There is no more room: a list can have 50 members, and an account 200 shared lists.").into(),
        _ => problem(e),
    }
}

pub fn size(bytes: u64) -> String {
    let (number, large) = size_text(bytes);
    let number = if is_english() { number } else { number.replace('.', ",") };
    if large { trf("{0} MB", &[&number]) } else { trf("{0} KB", &[&number]) }
}

/// Why a file cannot be added to a task
pub fn no_room(why: NoRoom, name: &str, room: Room) -> String {
    match why {
        NoRoom::TooLarge => trf("“{0}” is too large. A file can take up to {1}.", &[&name, &size(room.file)]),
        NoRoom::TaskFull => trf("The files of one task can take up to {0} together.", &[&size(room.task)]),
        NoRoom::Full => trf("There is no more room for files: {0} of {1} are taken. Delete files you no longer need.", &[&size(room.used), &size(room.limit)]),
        NoRoom::Unreadable => trf("“{0}” cannot be read.", &[&name]),
    }
}

/// The same in short, for a file that is on its way
pub fn not_sent(why: NoRoom) -> &'static str {
    match why {
        NoRoom::TooLarge => tr("The file is too large"),
        NoRoom::TaskFull | NoRoom::Full => tr("No room for this file"),
        NoRoom::Unreadable => tr("The file cannot be read"),
    }
}

pub fn file_problem(e: &ApiError) -> String {
    if *e == ApiError::Server(404) { tr("The file is not on the server any more").into() } else { problem(e) }
}

pub fn problem(e: &ApiError) -> String {
    match e {
        ApiError::Offline => tr("Cannot reach the server"),
        ApiError::NotAsterleo => tr("There is no Asterleo server at this address"),
        ApiError::NotProtected => tr("Without https:// your password could be read on its way. Only a server in your own network may do without it."),
        ApiError::OldServer => tr("The server needs an update to sync with this version of the app"),
        ApiError::OldApp => tr("Update the app to keep syncing"),
        ApiError::Moved(to) if to.starts_with("http") => return trf("The server is now at another address: {0}", &[to]),
        ApiError::Moved(_) => tr("Update the app to keep syncing"),
        ApiError::NeedsKey => tr("The data is encrypted with a new key. Enter the recovery code."),
        ApiError::WrongPassword => tr("Wrong username or password"),
        ApiError::Unauthorized => tr("Sign-in required"),
        ApiError::LimitReached => tr("Your account has reached its limit. Delete tasks you no longer need."),
        ApiError::TooManyAttempts => tr("Too many attempts, try again in 15 minutes"),
        ApiError::TooManyRequests => tr("Too many requests. Try again later."),
        ApiError::Damaged => tr("The file is damaged"),
        ApiError::DiskFull => tr("There is not enough space on this device"),
        ApiError::Server(status) => return trf("Error {0}", &[status]),
        ApiError::Refused(why) => match why.as_str() {
            "cancelled" => tr("Sign-in was cancelled"),
            "not_allowed" => tr("This account has no access. Ask the server administrator to add it."),
            "no_email" => tr("The provider did not confirm the email address of this account"),
            "disabled" => tr("Your access has been turned off by the server administrator"),
            _ => tr("Sign-in failed. Please try again."),
        },
        ApiError::SignInFailed => tr("Sign-in failed. Please try again."),
    }
    .into()
}

pub fn import_problem(e: &ImportError) -> String {
    match e {
        ImportError::Offline => tr("Cannot reach Microsoft").into(),
        ImportError::Cancelled => tr("Sign-in was cancelled").into(),
        ImportError::Refused => tr("Microsoft did not allow access to the tasks. A work or school account may need the permission of its administrator.").into(),
        ImportError::Failed(status) => trf("Microsoft answered with an error: {0}. Please try again later.", &[status]),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn texts_are_sorted() {
        assert!(TEXTS.is_sorted_by(|a, b| a.0.as_bytes() < b.0.as_bytes()));
    }

    #[test]
    fn dates_and_numbers() {
        let friday = Day::new(2026, 12, 25);
        assert_eq!((day(friday + 7, friday), task_count(1)), ("Fri, 1 January 2027".into(), "1 task".into()));
        Language::Russian.set();
        assert_eq!((full_date(friday), day(friday + 1, friday), day(friday - 4, friday)), ("Пятница, 25 декабря".into(), "Завтра".into(), "Пн, 21 декабря".into()));
        assert_eq!([1, 3, 5, 11, 21, 112].map(task_count), ["1 задача", "3 задачи", "5 задач", "11 задач", "21 задача", "112 задач"]);
        assert_eq!(recurrence(&Recurrence::new(Frequency::Weekly, 2, [1, 3])), "Каждые 2 нед.: пн, ср");
        assert_eq!(sorted_by(Sort::Title), "Сортировка: по алфавиту");
        Language::English.set();
    }
}

/// What the others have done: a notice for each task, or one for the list if much has happened. The newest is the last.
pub fn news(all: &[Activity], db: &Database) -> Vec<News> {
    let mut lists: Vec<&str> = Vec::new();
    all.iter().for_each(|a| if !lists.contains(&a.list.as_str()) { lists.push(&a.list) });
    lists.into_iter().flat_map(|id| {
        let own: Vec<&Activity> = all.iter().filter(|a| a.list == id).collect();
        let name = db.list(id).as_ref().map(list).unwrap_or_default();
        if own.len() > 3 {
            return vec![News { title: name, body: trf("Changes: {0}", &[&own.len()]), list: id.into(), task: String::new() }];
        }
        own.into_iter().map(|a| News {
            title: if a.who.is_empty() { name.clone() } else { format!("{} · {name}", a.who) },
            body: trf(match a.deed { Deed::Added => "New task: {0}", Deed::Completed => "Completed: {0}", Deed::Assigned => "Assigned to you: {0}" }, &[&a.title]),
            list: id.into(),
            task: a.task.clone(),
        }).collect()
    }).collect()
}
