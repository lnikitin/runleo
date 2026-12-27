//! The Asterleo server: keeps the encrypted rows of its users and tells their devices about changes. See `sync` for the rules.

pub mod accounts;
pub mod config;
pub mod db;
pub mod files;
pub mod http;
pub mod live;
pub mod manage;
pub mod pages;
pub mod spaces;
pub mod sso;
pub mod sync;
pub mod upkeep;

use base64::Engine;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use sha2::{Digest, Sha256};
use std::time::{SystemTime, UNIX_EPOCH};

pub fn now_ms() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_millis() as i64)
}

/// `N` random bytes as a text for addresses and tokens.
pub fn random<const N: usize>() -> String {
    URL_SAFE_NO_PAD.encode(bytes::<N>())
}

pub fn bytes<const N: usize>() -> [u8; N] {
    let mut b = [0; N];
    getrandom::fill(&mut b).expect("the system has no random numbers");
    b
}

pub fn sha256(text: &str) -> [u8; 32] {
    Sha256::digest(text.as_bytes()).into()
}

pub fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

/// Takes the same time wherever the first difference is.
pub fn same(a: &[u8], b: &[u8]) -> bool {
    a.len() == b.len() && std::hint::black_box(a.iter().zip(b).fold(0, |all, (x, y)| all | (x ^ y))) == 0
}

/// Year, month, day of a moment, in UTC.
pub fn date(ms: i64) -> String {
    // Days are counted from 1 March of the year 0, so that a leap day is the last one of its year.
    let days = ms.div_euclid(86_400_000) + 719_468;
    let (era, day) = (days.div_euclid(146_097), days.rem_euclid(146_097));
    let year = (day - day / 1460 + day / 36_524 - day / 146_096) / 365;
    let day = day - (365 * year + year / 4 - year / 100);
    let month = (5 * day + 2) / 153;
    let (d, m) = (day - (153 * month + 2) / 5 + 1, if month < 10 { month + 3 } else { month - 9 });
    format!("{:04}-{m:02}-{d:02}", year + era * 400 + i64::from(m <= 2))
}

/// One line in the log, with the time.
pub fn log(line: std::fmt::Arguments) {
    let now = now_ms();
    let s = now.div_euclid(1000).rem_euclid(86_400);
    println!("{} {:02}:{:02}:{:02} {line}", date(now), s / 3600, s / 60 % 60, s % 60);
}

#[macro_export]
macro_rules! log {
    ($($x:tt)*) => { $crate::log(format_args!($($x)*)) };
}

#[cfg(test)]
mod tests {
    #[test]
    fn dates() {
        for (ms, text) in [(0, "1970-01-01"), (951_782_399_000, "2000-02-28"), (951_782_400_000, "2000-02-29"), (951_868_800_000, "2000-03-01"), (1_798_286_400_000, "2026-12-26"),
            (1_798_761_599_999, "2026-12-31"), (4_107_542_400_000, "2100-03-01"), (4_107_456_000_000, "2100-02-28")] {
            assert_eq!(super::date(ms), text);
        }
    }

    #[test]
    fn comparison() {
        assert!(super::same(b"abc", b"abc") && !super::same(b"abc", b"abd") && !super::same(b"abc", b"ab") && super::same(b"", b""));
    }
}
