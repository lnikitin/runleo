use chrono::{DateTime, Datelike, Days, Local, NaiveDate, NaiveTime, TimeZone, Timelike, Utc};
use std::ops::{Add, Sub};

/// Milliseconds since 1970, UTC.
pub type Moment = i64;

pub fn now() -> Moment {
    Utc::now().timestamp_millis()
}

/// A calendar date without time or time zone, as the number of days since 1 January 1970. Written as 2026-12-25.
#[derive(Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord, Debug, Default)]
pub struct Day(pub i32);

const EPOCH: NaiveDate = NaiveDate::from_ymd_opt(1970, 1, 1).unwrap();

impl Day {
    /// Months outside 1..=12 move the year, and day 0 is the last day of the month before.
    pub fn new(year: i32, month: i32, day: i32) -> Day {
        let months = year * 12 + month - 1;
        let first = NaiveDate::from_ymd_opt(months.div_euclid(12), months.rem_euclid(12) as u32 + 1, 1).unwrap_or(EPOCH);
        Day::from(first) + (day - 1)
    }

    pub fn parse(iso: &str) -> Option<Day> {
        let mut parts = iso.get(..10).unwrap_or(iso).split('-').map(|x| x.parse::<i32>().ok());
        let (y, m, d) = (parts.next()??, parts.next()??, parts.next()??);
        (parts.next().is_none() && (1..=12).contains(&m) && (1..=31).contains(&d)).then(|| Day::new(y, m, d))
    }

    pub fn today() -> Day {
        Day::at(now())
    }

    /// The day at this moment here.
    pub fn at(time: Moment) -> Day {
        Day::at_in(time, &Local)
    }

    pub fn at_in<Z: TimeZone>(time: Moment, zone: &Z) -> Day {
        zone.timestamp_millis_opt(time).single().map_or(Day(0), |t| Day::from(t.date_naive()))
    }

    fn naive(self) -> NaiveDate {
        EPOCH.checked_add_signed(chrono::Duration::days(self.0.into())).unwrap_or(EPOCH)
    }

    pub fn year(self) -> i32 {
        self.naive().year()
    }
    pub fn month(self) -> i32 {
        self.naive().month() as i32
    }
    pub fn day(self) -> i32 {
        self.naive().day() as i32
    }

    /// 1 = Monday.
    pub fn weekday(self) -> i32 {
        (self.0 + 3).rem_euclid(7) + 1
    }

    pub fn iso(self) -> String {
        format!("{:04}-{:02}-{:02}", self.year(), self.month(), self.day())
    }

    /// This time of the day here.
    pub fn time(self, hour: u32, minute: u32) -> Moment {
        self.time_in(hour, minute, &Local)
    }

    pub fn time_in<Z: TimeZone>(self, hour: u32, minute: u32, zone: &Z) -> Moment {
        moment(self.naive(), NaiveTime::from_hms_opt(hour, minute, 0).unwrap_or_default(), zone)
    }

    pub fn monday(self) -> Day {
        self - (self.weekday() - 1)
    }
    pub fn next_monday(self) -> Day {
        self + (8 - self.weekday())
    }
}

/// When the clock is put forward, an hour is missing: then it is the time an hour later.
fn moment<Z: TimeZone>(day: NaiveDate, time: NaiveTime, zone: &Z) -> Moment {
    let at = day.and_time(time);
    let found = zone.from_local_datetime(&at).earliest().or_else(|| zone.from_local_datetime(&(at + chrono::Duration::hours(1))).earliest());
    found.map_or_else(|| at.and_utc().timestamp_millis(), |t: DateTime<Z>| t.timestamp_millis())
}

/// The same clock time some days later, whatever daylight saving does in between.
pub fn later<Z: TimeZone>(time: Moment, days: i32, zone: &Z) -> Moment {
    let Some(t) = zone.timestamp_millis_opt(time).single() else { return time };
    let day = t.date_naive();
    let day = if days < 0 { day.checked_sub_days(Days::new(days.unsigned_abs().into())) } else { day.checked_add_days(Days::new(days as u64)) };
    let clock = t.time();
    moment(day.unwrap_or(EPOCH), clock.with_nanosecond(0).unwrap_or(clock), zone) + time.rem_euclid(1000)
}

impl From<NaiveDate> for Day {
    fn from(date: NaiveDate) -> Day {
        Day(date.signed_duration_since(EPOCH).num_days() as i32)
    }
}

impl Add<i32> for Day {
    type Output = Day;
    fn add(self, days: i32) -> Day {
        Day(self.0 + days)
    }
}

impl Sub<i32> for Day {
    type Output = Day;
    fn sub(self, days: i32) -> Day {
        Day(self.0 - days)
    }
}

impl Sub for Day {
    type Output = i32;
    fn sub(self, other: Day) -> i32 {
        self.0 - other.0
    }
}
