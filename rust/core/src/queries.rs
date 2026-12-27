use crate::choices::in_my_day;
use crate::{Choice, Database, Day, Entity, Moment, Sort, Step, TaskItem, View, plain_note};
use std::cmp::Ordering;
use std::collections::HashMap;

#[derive(Clone, PartialEq, Debug)]
pub struct Reminder {
    pub task: String,
    pub title: String,
    pub list: String,
    pub at: Moment,
}

/// Tasks that may be worth adding to My Day.
#[derive(Default)]
pub struct Suggestions {
    pub due: Vec<TaskItem>,
    pub earlier: Vec<TaskItem>,
    pub recent: Vec<TaskItem>,
}

#[derive(Default)]
pub struct Found {
    pub tasks: Vec<TaskItem>,
    /// Tasks where only a step or the note matches, with the matching text.
    pub inside: Vec<(TaskItem, String)>,
}

/// Nothing comes last.
fn last<T: PartialOrd>(a: Option<T>, b: Option<T>) -> Ordering {
    match (a, b) {
        (None, None) => Ordering::Equal,
        (None, _) => Ordering::Greater,
        (_, None) => Ordering::Less,
        (Some(a), Some(b)) => a.partial_cmp(&b).unwrap_or(Ordering::Equal),
    }
}

/// The colors of the members of a list, from 0 to 7. They follow from the ids, so that all devices show the same ones; up to
/// eight members have different ones.
pub fn tones(members: &[&str]) -> Vec<usize> {
    let mut sorted = members.to_vec();
    sorted.sort_unstable();
    let mut out: Vec<usize> = Vec::new();
    for (i, m) in sorted.iter().enumerate() {
        let mut tone = m.get(..2).or(Some(m)).and_then(|x| usize::from_str_radix(x, 16).ok()).unwrap_or(0) % 8;
        while out[i - i % 8..].contains(&tone) {
            tone = (tone + 1) % 8;
        }
        out.push(tone);
    }
    members.iter().map(|m| out[sorted.partition_point(|x| x < m)]).collect()
}

/// What a new task says about the member who should do it: “Buy paint @an” is “Buy paint” for Anna. The members that fit, in
/// their order, with the text without them; None if nobody is meant.
pub fn mention(text: &str, people: &[(String, String)]) -> Option<(String, Vec<(String, String)>)> {
    let at = text.rfind('@')?;
    if text[..at].chars().next_back().is_some_and(|c| !c.is_whitespace()) {
        return None; // an address of a mail
    }
    let wanted = text[at + 1..].to_lowercase();
    let fits = |name: &str| {
        let name = name.to_lowercase();
        name.starts_with(&wanted) || !wanted.is_empty() && name.contains(&format!(" {wanted}"))
    };
    let found: Vec<_> = people.iter().filter(|(_, name)| fits(name)).cloned().collect();
    (!found.is_empty()).then(|| (text[..at].trim_end().into(), found))
}

impl Database {
    /// Unfinished tasks of a view in the order in which it shows them. All sorting keeps the order of equals.
    pub fn open(&self, view: &View, today: Day) -> Vec<TaskItem> {
        let (mut open, due) = (self.tasks(), self.chosen(Choice::DueInMyDay));
        open.retain(|t| {
            !t.is_done()
                && match view {
                    View::MyDay => in_my_day(t, today, due),
                    View::Important => t.is_important(),
                    View::Planned => t.due().is_some(),
                    View::Assigned => self.is_mine(t),
                    View::All => true,
                    View::Completed => false,
                    View::List(id) => t.list() == id,
                }
        });
        match view {
            View::Planned => open.sort_by_key(TaskItem::due),
            View::All => {
                let order: HashMap<String, usize> = self.lists().iter().enumerate().map(|(i, l)| (l.id().into(), i)).collect();
                open.sort_by_key(|t| order.get(t.list()).copied().unwrap_or(0));
            }
            View::List(id) => match self.list(id).and_then(|l| l.sort()) {
                Some(Sort::Important) => open.sort_by_key(|t| !t.is_important()),
                Some(Sort::Due) => open.sort_by(|a, b| last(a.due(), b.due())),
                Some(Sort::MyDay) => open.sort_by(|a, b| last(b.my_day(), a.my_day())),
                Some(Sort::Title) => open.sort_by_cached_key(|t| t.title().to_lowercase()),
                Some(Sort::Created) => open.sort_by_key(|t| std::cmp::Reverse(t.created())),
                None => {}
            },
            _ => {}
        }
        open
    }

    /// Finished tasks of a view, the latest first.
    pub fn done(&self, view: &View, today: Day) -> Vec<TaskItem> {
        let (mut done, due) = (self.tasks(), self.chosen(Choice::DueInMyDay));
        done.retain(|t| {
            t.is_done()
                && match view {
                    View::MyDay => in_my_day(t, today, due),
                    View::Important | View::Planned | View::Assigned => false,
                    View::All | View::Completed => true,
                    View::List(id) => t.list() == id,
                }
        });
        done.sort_by(|a, b| b.completed().cmp(&a.completed()).then_with(|| a.id().cmp(b.id())));
        done
    }

    /// Who should do a task of a shared list, with the name. None also if they have gone.
    pub fn assignee(&self, t: &TaskItem) -> Option<(String, String)> {
        self.known_member(t, t.assigned_to()?)
    }

    pub fn completer(&self, t: &TaskItem) -> Option<(String, String)> {
        self.known_member(t, t.completed_by().filter(|_| t.is_done())?)
    }

    fn known_member(&self, t: &TaskItem, member: &str) -> Option<(String, String)> {
        self.people(&self.shared_list(t.list())?).into_iter().find(|(id, _)| id == member)
    }

    /// The color of a member of this list, see [`tones`]
    pub fn tone(&self, list: &str, member: &str) -> usize {
        let people = self.people(list);
        let ids: Vec<&str> = people.iter().map(|(id, _)| id.as_str()).collect();
        ids.iter().position(|id| *id == member).map_or(0, |i| tones(&ids)[i])
    }

    /// Whether the user should do it
    pub fn is_mine(&self, t: &TaskItem) -> bool {
        t.assigned_to().is_some_and(|m| self.shared_list(t.list()).is_some_and(|list| self.member(&list) == m))
    }

    pub fn suggestions(&self, today: Day) -> Suggestions {
        let (mut s, due) = (Suggestions::default(), self.chosen(Choice::DueInMyDay));
        for t in self.tasks().into_iter().filter(|t| !t.is_done() && !in_my_day(t, today, due)) {
            if t.due().is_some_and(|due| due <= today) {
                s.due.push(t);
            } else if t.my_day().is_some() {
                s.earlier.push(t);
            } else {
                s.recent.push(t);
            }
        }
        s.earlier.sort_by_key(|t| std::cmp::Reverse(t.my_day()));
        s.earlier.truncate(10);
        s.recent.sort_by_key(|t| std::cmp::Reverse(t.created()));
        s.recent.truncate(10);
        s
    }

    pub fn search(&self, query: &str) -> Found {
        let (needle, mut out) = (query.trim().to_lowercase(), Found::default());
        if needle.is_empty() {
            return out;
        }
        let mut steps: HashMap<String, Vec<Step>> = HashMap::new();
        for s in self.steps() {
            steps.entry(s.task().into()).or_default().push(s);
        }
        let mut tasks = self.tasks();
        tasks.sort_by_key(TaskItem::is_done);
        for t in tasks {
            if t.title().to_lowercase().contains(&needle) {
                out.tasks.push(t);
                continue;
            }
            let (note, categories) = (plain_note(t.note()), t.categories());
            let texts = steps.get(t.id()).into_iter().flatten().map(Step::title).chain(note.lines()).chain(categories.iter().map(String::as_str));
            let inside = texts.into_iter().find(|x| x.to_lowercase().contains(&needle)).map(|x| x.trim().to_string());
            if let Some(text) = inside {
                out.inside.push((t, text));
            }
        }
        out
    }

    /// Reminders of unfinished tasks after `now`, the nearest first.
    pub fn reminders(&self, now: Moment, limit: usize) -> Vec<Reminder> {
        let found = self.tasks().into_iter().filter(|t| !t.is_done()).filter_map(|t| {
            let at = t.reminder().filter(|at| *at > now)?;
            Some(Reminder { task: t.id().into(), title: t.title().into(), list: t.list().into(), at })
        });
        let mut found: Vec<Reminder> = found.collect();
        found.sort_by(|a, b| a.at.cmp(&b.at).then_with(|| a.task.cmp(&b.task)));
        found.truncate(limit);
        found
    }
}
