use crate::Day;
use serde_json::Value;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Frequency {
    Daily,
    Weekly,
    Monthly,
    Yearly,
}

#[derive(Clone, PartialEq, Eq, Debug)]
pub struct Recurrence {
    pub frequency: Frequency,
    pub interval: i32,
    /// 1 = Monday.
    pub days: Vec<i32>,
    /// Original day of the month: Jan 31, Feb 28, Mar 31.
    pub day: Option<i32>,
}

impl Recurrence {
    pub fn new(frequency: Frequency, interval: i32, days: impl IntoIterator<Item = i32>) -> Self {
        let mut days: Vec<i32> = days.into_iter().filter(|d| (1..=7).contains(d)).collect();
        days.sort_unstable();
        days.dedup();
        Recurrence { frequency, interval: interval.max(1), days, day: None }
    }

    pub fn every(frequency: Frequency) -> Self {
        Self::new(frequency, 1, [])
    }
    pub fn weekdays() -> Self {
        Self::new(Frequency::Weekly, 1, 1..=5)
    }
    pub fn is_weekdays(&self) -> bool {
        self.frequency == Frequency::Weekly && self.interval == 1 && self.days == [1, 2, 3, 4, 5]
    }

    pub fn parse(text: &str) -> Option<Self> {
        let o: Value = serde_json::from_str(text).ok()?;
        let frequency = match o.get("freq")?.as_str()? {
            "daily" => Frequency::Daily,
            "weekly" => Frequency::Weekly,
            "monthly" => Frequency::Monthly,
            "yearly" => Frequency::Yearly,
            _ => return None,
        };
        let number = |v: &Value| v.as_f64().map(|n| n as i32);
        let days = o.get("days").and_then(Value::as_array).into_iter().flatten().filter_map(number);
        let rule = Self::new(frequency, o.get("interval").and_then(number).unwrap_or(1), days);
        Some(Recurrence { day: o.get("day").and_then(number), ..rule })
    }

    pub fn encode(&self) -> String {
        let name = match self.frequency {
            Frequency::Daily => "daily",
            Frequency::Weekly => "weekly",
            Frequency::Monthly => "monthly",
            Frequency::Yearly => "yearly",
        };
        let mut s = format!("{{\"freq\":\"{name}\",\"interval\":{}", self.interval);
        if !self.days.is_empty() {
            s += &format!(",\"days\":[{}]", self.days.iter().map(i32::to_string).collect::<Vec<_>>().join(","));
        }
        if let Some(day) = self.day {
            s += &format!(",\"day\":{day}");
        }
        s + "}"
    }

    /// Remembers the day of the month if it is not set yet.
    pub fn anchored(mut self, due: Day) -> Self {
        if matches!(self.frequency, Frequency::Monthly | Frequency::Yearly) && self.day.is_none() {
            self.day = Some(due.day());
        }
        self
    }

    fn step(&self, from: Day) -> Day {
        match self.frequency {
            Frequency::Daily => from + self.interval,
            Frequency::Weekly => {
                let Some(first) = self.days.first() else { return from + 7 * self.interval };
                match self.days.iter().find(|d| **d > from.weekday()) {
                    Some(later) => from + (later - from.weekday()),
                    None => from + (7 * self.interval - from.weekday() + first),
                }
            }
            Frequency::Monthly | Frequency::Yearly => {
                let months = if self.frequency == Frequency::Yearly { 12 * self.interval } else { self.interval };
                let last = Day::new(from.year(), from.month() + months + 1, 0);
                Day::new(last.year(), last.month(), self.day.unwrap_or(from.day()).min(last.day()))
            }
        }
    }

    /// The next date after `due`, but no earlier than `today`.
    pub fn next(&self, due: Day, today: Day) -> Day {
        let mut d = self.step(due);
        while d < today {
            d = self.step(d);
        }
        d
    }
}
