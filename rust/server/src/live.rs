//! Tells the open apps at once that there is something to fetch.
//!
//! An app keeps a WebSocket to /api/live open, and the server sends the revision of the last change over it: right away and
//! after every change. The changes themselves are fetched with /api/sync. The server is one process, so the list of open
//! connections is kept in memory. Visitors of a shared list, who have no account, wait under the number of its store with a minus.

use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use tokio::sync::watch;

#[derive(Clone, Debug, Default, PartialEq)]
pub struct News {
    /// The last change
    pub rev: i64,
    /// The last changes of shared lists; 0 if the list is not there for this user any more
    pub spaces: HashMap<String, i64>,
    /// Goes up when a device may have lost its access: it has to be checked again.
    pub doubts: u32,
}

#[derive(Default)]
pub struct Hub(Mutex<HashMap<i64, (watch::Sender<News>, usize)>>);

/// A place among the open connections of a user. It is given back when this is dropped.
pub struct Seat {
    hub: Arc<Hub>,
    user: i64,
    pub news: watch::Receiver<News>,
}

impl Hub {
    fn rooms(&self) -> std::sync::MutexGuard<'_, HashMap<i64, (watch::Sender<News>, usize)>> {
        self.0.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// Call before looking for changes, so that none slips in between. None if the user has too many connections.
    pub fn join(self: &Arc<Self>, user: i64, most: usize) -> Option<Seat> {
        let mut rooms = self.rooms();
        let (sender, taken) = rooms.entry(user).or_insert_with(|| (watch::Sender::default(), 0));
        if *taken >= most {
            return None;
        }
        *taken += 1;
        Some(Seat { hub: self.clone(), user, news: sender.subscribe() })
    }

    pub fn changed(&self, user: i64, rev: i64) {
        if let Some((sender, _)) = self.rooms().get(&user) {
            sender.send_modify(|n| n.rev = n.rev.max(rev));
        }
    }

    pub fn told(&self, user: i64, space: &str, rev: i64) {
        if let Some((sender, _)) = self.rooms().get(&user) {
            sender.send_modify(|n| {
                let known = n.spaces.entry(space.into()).or_default();
                *known = if rev == 0 { 0 } else { rev.max(*known) };
            });
        }
    }

    /// A device has been signed out, the account is gone, or the key is another one.
    pub fn doubt(&self, user: i64) {
        if let Some((sender, _)) = self.rooms().get(&user) {
            sender.send_modify(|n| n.doubts += 1);
        }
    }
}

impl Drop for Seat {
    fn drop(&mut self) {
        let mut rooms = self.hub.rooms();
        if let Some((_, taken)) = rooms.get_mut(&self.user) {
            *taken -= 1;
            if *taken == 0 {
                rooms.remove(&self.user);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn seats() {
        let hub = Arc::new(Hub::default());
        let (mut a, b) = (hub.join(1, 2).unwrap(), hub.join(1, 2).unwrap());
        assert!(hub.join(1, 2).is_none() && hub.join(2, 2).is_some());
        hub.changed(1, 5);
        hub.changed(1, 4); // two changes may be reported in the wrong order
        hub.changed(3, 1); // nobody listens
        assert!(a.news.has_changed().unwrap() && *a.news.borrow_and_update() == News { rev: 5, ..News::default() });
        for rev in [7, 6] {
            hub.told(1, "s", rev);
        }
        assert_eq!(a.news.borrow_and_update().spaces["s"], 7);
        hub.told(1, "s", 0);
        assert_eq!(a.news.borrow_and_update().spaces["s"], 0);
        hub.doubt(1);
        assert_eq!(b.news.borrow().doubts, 1);
        drop(a);
        assert!(hub.join(1, 2).is_some());
        drop(b);
        assert!(hub.rooms().is_empty());
    }
}
