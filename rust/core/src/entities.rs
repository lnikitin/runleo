use crate::{Day, Moment, Recurrence, Row, rows::RowExt};
use serde_json::Value;

/// What every kind of row has.
pub trait Entity: From<Row> {
    fn row(&self) -> &Row;
    fn id(&self) -> &str {
        self.row().id()
    }
    fn position(&self) -> f64 {
        self.row().get("position").and_then(Value::as_f64).unwrap_or(0.0)
    }
    fn created(&self) -> Moment {
        self.row().int("created_at").unwrap_or(0)
    }
}

macro_rules! entity {
    ($($name:ident)*) => {$(
        #[derive(Clone, Debug, PartialEq)]
        pub struct $name(pub Row);
        impl From<Row> for $name {
            fn from(row: Row) -> Self {
                $name(row)
            }
        }
        impl Entity for $name {
            fn row(&self) -> &Row {
                &self.0
            }
        }
    )*};
}
entity!(ListGroup TaskList TaskItem Step);

impl ListGroup {
    pub fn name(&self) -> &str {
        self.0.text("name")
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Sort {
    Important,
    Due,
    MyDay,
    Title,
    Created,
}

impl Sort {
    pub const ALL: [(Sort, &str); 5] = [(Sort::Important, "important"), (Sort::Due, "due"), (Sort::MyDay, "my_day"), (Sort::Title, "title"), (Sort::Created, "created")];
}

impl TaskList {
    /// The apps show the default list under a translated name.
    pub fn name(&self) -> &str {
        self.0.text("name")
    }
    pub fn group(&self) -> Option<&str> {
        self.0.get("group_id")?.as_str()
    }
    pub fn color(&self) -> Option<&str> {
        self.0.get("color")?.as_str()
    }
    pub fn sort(&self) -> Option<Sort> {
        let name = self.0.text("sort_by");
        Sort::ALL.iter().find(|(_, n)| *n == name).map(|(s, _)| *s)
    }
    pub fn shows_completed(&self) -> bool {
        self.0.get("show_completed") != Some(&Value::Bool(false))
    }
    pub fn is_default(&self) -> bool {
        self.0.flag("is_default")
    }
}

impl TaskItem {
    pub fn list(&self) -> &str {
        self.0.text("list_id")
    }
    pub fn title(&self) -> &str {
        self.0.text("title")
    }
    pub fn note(&self) -> &str {
        self.0.text("note")
    }
    pub fn is_done(&self) -> bool {
        self.0.flag("is_completed")
    }
    pub fn completed(&self) -> Moment {
        self.0.int("completed_at").unwrap_or(0)
    }
    pub fn is_important(&self) -> bool {
        self.0.flag("is_important")
    }
    pub fn my_day(&self) -> Option<Day> {
        Day::parse(self.0.text("my_day"))
    }
    pub fn due(&self) -> Option<Day> {
        Day::parse(self.0.text("due_date"))
    }
    pub fn reminder(&self) -> Option<Moment> {
        self.0.int("reminder_at")
    }
    /// The member of the shared list who should do it. They may have gone, see [`crate::Database::assignee`].
    pub fn assigned_to(&self) -> Option<&str> {
        self.0.get("assigned_to")?.as_str()
    }
    pub fn completed_by(&self) -> Option<&str> {
        self.0.get("completed_by")?.as_str()
    }
    pub fn recurrence(&self) -> Option<Recurrence> {
        Recurrence::parse(self.0.text("recurrence"))
    }
}

impl Step {
    pub fn task(&self) -> &str {
        self.0.text("task_id")
    }
    pub fn title(&self) -> &str {
        self.0.text("title")
    }
    pub fn is_done(&self) -> bool {
        self.0.flag("is_completed")
    }
}

/// What a screen shows: a built-in view or a list.
#[derive(Clone, PartialEq, Eq, Hash, Debug)]
pub enum View {
    MyDay,
    Important,
    Planned,
    /// Tasks of shared lists that the user should do
    Assigned,
    All,
    Completed,
    List(String),
}

impl View {
    /// Name of the view in the shared data.
    pub fn kind(&self) -> &'static str {
        match self {
            View::MyDay => "myday",
            View::Important => "important",
            View::Planned => "planned",
            View::Assigned => "assigned",
            View::All => "all",
            View::Completed => "completed",
            View::List(_) => "list",
        }
    }
    pub fn list(&self) -> Option<&str> {
        if let View::List(id) = self { Some(id) } else { None }
    }
}
