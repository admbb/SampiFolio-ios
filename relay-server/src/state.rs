use std::collections::{HashMap, VecDeque};
use std::net::IpAddr;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use bytes::Bytes;
use dashmap::mapref::entry::Entry;
use dashmap::DashMap;
use rand::Rng;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use tokio::sync::{mpsc, Notify, OwnedSemaphorePermit, RwLock, Semaphore};

pub const MAX_ROOMS: usize = 512;
pub const MAX_PAGES_PER_ROOM: usize = 30;
pub const MAX_PAGE_BYTES: usize = 8 * 1024 * 1024; // 8 MiB (supports 2.0x PNG lossless)
pub const MAX_WS_FRAME_BYTES: usize = 8 * 1024 * 1024; // 8 MiB
pub const MAX_LIVE_STROKES_PER_ROOM: usize = 64;
pub const MAX_POINTS_PER_STROKE: usize = 4096;
pub const MAX_CONNS_PER_IP: usize = 64;
pub const MAX_ROOMS_PER_IP_PER_MIN: usize = 20;
// joined, members, active page, every cached stroke and viewport must fit together.
pub const VIEWER_CHANNEL_CAP: usize = MAX_LIVE_STROKES_PER_ROOM + 16;
const QUEUE_BYTES: usize = 2 * MAX_WS_FRAME_BYTES;
const CACHE_BYTES: usize = 128 * 1024 * 1024;

pub struct Pending {
    pub text: Arc<str>,
    _bytes: OwnedSemaphorePermit,
}

#[derive(Clone, Debug)]
pub struct Outbox {
    tx: mpsc::Sender<Pending>,
    capacity: Arc<Semaphore>,
    pub stop: Arc<Notify>,
}

impl Outbox {
    pub fn new() -> (Self, mpsc::Receiver<Pending>) {
        let (tx, rx) = mpsc::channel(VIEWER_CHANNEL_CAP);
        (
            Self {
                tx,
                capacity: Arc::new(Semaphore::new(QUEUE_BYTES)),
                stop: Arc::default(),
            },
            rx,
        )
    }

    pub fn send(&self, text: Arc<str>) {
        if !self.try_send(text) {
            self.stop.notify_one();
        }
    }

    fn try_send(&self, text: Arc<str>) -> bool {
        // A missing delta cannot be recovered by dropping subsequent frames.
        if let Ok(permit) = self
            .capacity
            .clone()
            .try_acquire_many_owned(text.len() as u32)
        {
            if self
                .tx
                .try_send(Pending {
                    text,
                    _bytes: permit,
                })
                .is_ok()
            {
                return true;
            }
        }
        false
    }
}

pub const EMPTY_ROOM_TTL: Duration = Duration::from_secs(600); // 10 min

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct PageMeta {
    pub page: u32,
    pub rev: u64,
    pub width: u32,
    pub height: u32,
}

#[derive(Debug)]
pub struct CachedPage {
    _bytes: OwnedSemaphorePermit,
    pub meta: PageMeta,
    pub jpeg: Bytes,
}

#[derive(Clone, Debug)]
pub struct ClientInfo {
    pub id: String,
    pub name: String,
    pub is_host: bool,
    pub is_web_viewer: bool,
    pub tx: Outbox,
}

pub struct CachedStroke {
    pub data: Value,
    budget: OwnedSemaphorePermit,
}

pub struct Room {
    pub code: String,
    cache: Arc<Semaphore>,
    pub host_secret: String,
    pub view_token: String,
    pub allow_edits: bool,
    pub clients: HashMap<String, ClientInfo>,
    pub host_client_id: Option<String>,
    pub pages: HashMap<u32, CachedPage>,
    pub page_lru: VecDeque<u32>,
    pub active_page: Option<u32>,
    pub live_strokes: HashMap<u64, CachedStroke>,
    pub live_stroke_order: VecDeque<u64>,
    pub last_viewport: Option<(Arc<str>, OwnedSemaphorePermit)>,
    vector_window: Instant,
    vector_bytes: usize,
    pub last_empty_at: Option<Instant>,
}

impl Room {
    pub fn new(code: String, cache: Arc<Semaphore>) -> Self {
        Self {
            code,
            cache,
            host_secret: generate_host_secret(),
            view_token: generate_view_token(),
            allow_edits: false,
            clients: HashMap::new(),
            host_client_id: None,
            pages: HashMap::new(),
            page_lru: VecDeque::new(),
            active_page: None,
            live_strokes: HashMap::new(),
            live_stroke_order: VecDeque::new(),
            last_viewport: None,
            vector_window: Instant::now(),
            vector_bytes: 0,
            last_empty_at: Some(Instant::now()),
        }
    }

    pub fn upsert_page(
        &mut self,
        page: u32,
        rev: u64,
        width: u32,
        height: u32,
        jpeg: Bytes,
    ) -> Result<PageMeta, &'static str> {
        if let Some(existing) = self.pages.get(&page) {
            if rev <= existing.meta.rev {
                return Err("stale revision");
            }
        }
        // Reuse the replaced snapshot's reservation even when the cache is full.
        let replace = if !self.pages.contains_key(&page) && self.pages.len() >= MAX_PAGES_PER_ROOM {
            self.page_lru.front().copied().unwrap_or(page)
        } else {
            page
        };
        let previous = self.pages.get_mut(&replace);
        let reuse = previous
            .as_ref()
            .map_or(0, |old| old.jpeg.len().min(jpeg.len()));
        let mut permit = self
            .cache
            .clone()
            .try_acquire_many_owned((jpeg.len() - reuse) as u32)
            .map_err(|_| "cache full")?;
        if let Some(old) = previous {
            permit.merge(old._bytes.split(reuse).unwrap());
        }
        let meta = PageMeta {
            page,
            rev,
            width,
            height,
        };
        self.pages.insert(
            page,
            CachedPage {
                _bytes: permit,
                meta: meta.clone(),
                jpeg,
            },
        );
        self.page_lru.retain(|&p| p != page);
        self.page_lru.push_back(page);
        while self.page_lru.len() > MAX_PAGES_PER_ROOM {
            if let Some(evict) = self.page_lru.pop_front() {
                self.pages.remove(&evict);
            }
        }
        self.active_page = Some(page);
        // Prune ended live strokes already baked into this snapshot revision.
        self.live_strokes.retain(|_, stroke| {
            let v = &stroke.data;
            let st_page = v.get("page").and_then(|x| x.as_u64()).unwrap_or(0) as u32;
            let st_rev = v.get("rev").and_then(|x| x.as_u64()).unwrap_or(0);
            let ended = v.get("_ended").and_then(|x| x.as_bool()).unwrap_or(false);
            !(st_page == page && ended && st_rev <= rev)
        });
        let live = &self.live_strokes;
        self.live_stroke_order.retain(|seq| live.contains_key(seq));
        Ok(meta)
    }

    pub fn record_viewport(&mut self, msg: &str) {
        self.last_viewport = None;
        if let Ok(permit) = self.cache.clone().try_acquire_many_owned(msg.len() as u32) {
            self.last_viewport = Some((msg.into(), permit));
        }
    }

    pub fn record_live_stroke(&mut self, seq: u64, mut obj: Value, size: usize) {
        // Charge the expanded point arrays as well as the wire data. Leave room for
        // a maximum-size viewport and membership in a viewer's initial queue.
        let points = obj["points"]
            .as_array()
            .map_or(0, Vec::len)
            .min(MAX_POINTS_PER_STROKE);
        let charge = size + points * 128;
        let mut used: usize = self
            .live_strokes
            .values()
            .map(|s| s.budget.num_permits())
            .sum();
        if charge > MAX_WS_FRAME_BYTES / 2 {
            return;
        }

        while used + charge > MAX_WS_FRAME_BYTES / 2
            || (self.live_strokes.len() >= MAX_LIVE_STROKES_PER_ROOM
                && !self.live_strokes.contains_key(&seq))
        {
            let Some(first) = self.live_stroke_order.pop_front() else {
                break;
            };
            if let Some(old) = self.live_strokes.remove(&first) {
                used -= old.budget.num_permits();
            }
        }
        let Ok(budget) = self.cache.clone().try_acquire_many_owned(charge as u32) else {
            return;
        };
        if let Some(stroke) = self.live_strokes.get_mut(&seq) {
            stroke.budget.merge(budget);
            let entry = &mut stroke.data;
            if let Some(pts) = obj.get("points").and_then(|v| v.as_array()) {
                if let Some(dst) = entry.get_mut("points").and_then(|v| v.as_array_mut()) {
                    let remaining = MAX_POINTS_PER_STROKE.saturating_sub(dst.len());
                    if remaining > 0 {
                        dst.extend(pts.iter().take(remaining).cloned());
                    }
                }
            }
            if let Some(rev) = obj.get("rev") {
                entry["rev"] = rev.clone();
            }
            return;
        }
        if let Some(pts) = obj.get_mut("points").and_then(|v| v.as_array_mut()) {
            pts.truncate(MAX_POINTS_PER_STROKE);
        }
        self.live_strokes
            .insert(seq, CachedStroke { data: obj, budget });
        self.live_stroke_order.push_back(seq);
    }

    pub fn page_meta_message(&self, meta: &PageMeta) -> String {
        json!({
            "type": "web_page_meta",
            "page": meta.page,
            "rev": meta.rev,
            "width": meta.width,
            "height": meta.height,
            "url": format!(
                "/api/rooms/{}/pages/{}?rev={}",
                self.code, meta.page, meta.rev
            ),
        })
        .to_string()
    }

    pub fn members_message(&self) -> String {
        let mut list = Vec::new();
        let mut web_viewers = 0usize;
        for c in self.clients.values() {
            if c.is_web_viewer {
                web_viewers += 1;
                continue;
            }
            let role = if c.is_host {
                "HOST"
            } else if self.allow_edits {
                "EDITOR"
            } else {
                "VIEWER"
            };
            list.push(json!({
                "id": c.id,
                "name": c.name,
                "role": role,
            }));
        }
        json!({
            "type": "members",
            "list": list,
            "edit": self.allow_edits,
            "follow": true,
            "webViewers": web_viewers,
        })
        .to_string()
    }

    pub fn broadcast_vector(&mut self, msg: &str, sender: &str) {
        if self.vector_window.elapsed() >= Duration::from_secs(1) {
            self.vector_window = Instant::now();
            self.vector_bytes = 0;
        }
        let cost = msg.len().saturating_mul(self.clients.len());
        if cost > (8 * 1024 * 1024) - self.vector_bytes {
            return;
        }
        self.vector_bytes += cost;
        let msg: Arc<str> = msg.into();
        for (id, c) in &self.clients {
            if id != sender
                && !c.is_web_viewer
                && c.tx.capacity.available_permits() > QUEUE_BYTES / 2
                && c.tx.tx.capacity() > VIEWER_CHANNEL_CAP / 2
            {
                let _ = c.tx.try_send(msg.clone());
            }
        }
    }

    pub fn broadcast_all(&self, msg: &str, exclude: Option<&str>) {
        let msg: Arc<str> = msg.into();
        for (id, c) in &self.clients {
            if exclude == Some(id.as_str()) {
                continue;
            }
            c.tx.send(msg.clone());
        }
    }

    pub fn broadcast_web_viewers(&self, msg: &str) {
        let msg: Arc<str> = msg.into();
        for c in self.clients.values() {
            if c.is_web_viewer {
                c.tx.send(msg.clone());
            }
        }
    }

    pub fn send_to(&self, target_id: &str, msg: &str) {
        if let Some(c) = self.clients.get(target_id) {
            c.tx.send(msg.into());
        }
    }

    pub fn list_pages(&self) -> Vec<PageMeta> {
        let mut out: Vec<PageMeta> = self.pages.values().map(|c| c.meta.clone()).collect();
        out.sort_by_key(|m| m.page);
        out
    }

    pub fn touch_empty_state(&mut self) {
        if self.clients.is_empty() {
            if self.last_empty_at.is_none() {
                self.last_empty_at = Some(Instant::now());
            }
        } else {
            self.last_empty_at = None;
        }
    }
}

#[derive(Clone)]
pub struct AppState {
    creation: Arc<Mutex<()>>,
    cache: Arc<Semaphore>,
    pub uploads: Arc<Semaphore>,
    pub connections: Arc<Semaphore>,
    rooms: Arc<DashMap<String, Arc<RwLock<Room>>>>,
    pub ip_connections: Arc<DashMap<IpAddr, usize>>,
    pub ip_room_creations: Arc<DashMap<IpAddr, VecDeque<Instant>>>,
}

impl AppState {
    pub fn new() -> Self {
        Self {
            creation: Arc::default(),
            cache: Arc::new(Semaphore::new(CACHE_BYTES)),
            uploads: Arc::new(Semaphore::new(4)),
            connections: Arc::new(Semaphore::new(1024)),
            rooms: Arc::default(),
            ip_connections: Arc::default(),
            ip_room_creations: Arc::default(),
        }
    }

    pub fn try_acquire_ip_conn(&self, ip: IpAddr) -> bool {
        let mut entry = self.ip_connections.entry(ip).or_insert(0);
        if *entry >= MAX_CONNS_PER_IP {
            return false;
        }
        *entry += 1;
        true
    }

    pub fn release_ip_conn(&self, ip: IpAddr) {
        if let Entry::Occupied(mut occ) = self.ip_connections.entry(ip) {
            if *occ.get() <= 1 {
                occ.remove();
            } else {
                *occ.get_mut() -= 1;
            }
        }
    }

    fn try_record_room_creation(&self, ip: IpAddr) -> bool {
        let now = Instant::now();
        let window = Duration::from_secs(60);
        let mut entry = self.ip_room_creations.entry(ip).or_default();
        while let Some(&front) = entry.front() {
            if now.duration_since(front) >= window {
                entry.pop_front();
            } else {
                break;
            }
        }
        if entry.len() >= MAX_ROOMS_PER_IP_PER_MIN {
            return false;
        }
        entry.push_back(now);
        true
    }

    fn generate_room_code(&self) -> Result<String, &'static str> {
        let mut rng = rand::thread_rng();
        for _ in 0..100 {
            let code = format!("{:06}", rng.gen_range(0..1_000_000u32));
            if !self.rooms.contains_key(&code) {
                return Ok(code);
            }
        }
        Err("room code space exhausted")
    }

    pub fn create_or_get_room(
        &self,
        code: Option<&str>,
        ip: IpAddr,
    ) -> Result<(Arc<RwLock<Room>>, bool), &'static str> {
        if let Some(c) = code {
            if let Some(r) = self.rooms.get(c) {
                return Ok((r.clone(), false));
            }
        }
        // Serialize only insertion. Recheck after waiting so a racing join costs no quota.
        let _creation = self.creation.lock().unwrap();
        if let Some(existing) = code.and_then(|c| self.get_room(c)) {
            return Ok((existing, false));
        }
        if self.rooms.len() >= MAX_ROOMS {
            return Err("服务器房间已满");
        }
        if !self.try_record_room_creation(ip) {
            return Err("建房过于频繁，请稍后再试");
        }
        let room_code = match code.filter(|c| is_valid_room_code(c)) {
            Some(c) => c.to_string(),
            None => self.generate_room_code()?,
        };
        match self.rooms.entry(room_code.clone()) {
            Entry::Occupied(occ) => Ok((occ.get().clone(), false)),
            Entry::Vacant(vac) => {
                let room = Arc::new(RwLock::new(Room::new(room_code, self.cache.clone())));
                vac.insert(room.clone());
                Ok((room, true))
            }
        }
    }

    pub fn get_room(&self, code: &str) -> Option<Arc<RwLock<Room>>> {
        self.rooms.get(code).map(|r| r.clone())
    }

    pub async fn gc_empty_rooms(&self, ttl: Duration) -> usize {
        let now = Instant::now();
        self.ip_room_creations.retain(|_, times| {
            times
                .back()
                .is_some_and(|last| now.duration_since(*last) < Duration::from_secs(60))
        });
        let mut count = 0;
        // The shard excludes new lookups. An outstanding Arc pins an in-flight join/PUT.
        self.rooms.retain(|_, room| {
            let expired = Arc::strong_count(room) == 1
                && room.try_read().is_ok_and(|r| {
                    r.clients.is_empty()
                        && r.last_empty_at
                            .is_some_and(|t| now.duration_since(t) >= ttl)
                });
            count += usize::from(expired);
            !expired
        });
        count
    }
}

pub fn constant_time_eq(a: &str, b: &str) -> bool {
    let ab = a.as_bytes();
    let bb = b.as_bytes();
    if ab.len() != bb.len() {
        return false;
    }
    let mut diff: u8 = 0;
    for (&x, &y) in ab.iter().zip(bb.iter()) {
        diff |= x ^ y;
    }
    diff == 0
}

pub fn generate_host_secret() -> String {
    let mut rng = rand::thread_rng();
    let bytes: [u8; 16] = rng.gen();
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

pub fn generate_view_token() -> String {
    let mut rng = rand::thread_rng();
    let bytes: [u8; 16] = rng.gen();
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

pub fn is_valid_room_code(code: &str) -> bool {
    code.len() == 6 && code.bytes().all(|b| b.is_ascii_digit())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::net::Ipv4Addr;
    const IP: IpAddr = IpAddr::V4(Ipv4Addr::LOCALHOST);

    #[tokio::test]
    async fn creation_quota_and_gc_respect_inflight_joins() {
        let state = AppState::new();
        let (pin, _) = state.create_or_get_room(Some("000000"), IP).unwrap();
        for n in 1..MAX_ROOMS_PER_IP_PER_MIN {
            state
                .create_or_get_room(Some(&format!("{n:06}")), IP)
                .unwrap();
        }
        assert!(state.create_or_get_room(None, IP).is_err());
        assert!(!state.create_or_get_room(Some("000000"), IP).unwrap().1);
        state.ip_room_creations.insert(
            IP,
            VecDeque::from([Instant::now() - Duration::from_secs(61)]),
        );
        assert_eq!(
            state.gc_empty_rooms(Duration::ZERO).await,
            MAX_ROOMS_PER_IP_PER_MIN - 1
        );
        assert!(state.ip_room_creations.is_empty());
        assert!(Arc::ptr_eq(&pin, &state.get_room("000000").unwrap()));
        drop(pin);
        assert_eq!(state.gc_empty_rooms(Duration::ZERO).await, 1);
    }

    #[test]
    fn concurrent_creation_has_one_owner() {
        let state = AppState::new();
        let barrier = std::sync::Barrier::new(8);
        std::thread::scope(|scope| {
            let jobs: Vec<_> = (0..8)
                .map(|_| {
                    scope.spawn(|| {
                        barrier.wait();
                        state.create_or_get_room(Some("123456"), IP).unwrap().1
                    })
                })
                .collect();
            assert_eq!(
                jobs.into_iter()
                    .map(|j| j.join().unwrap())
                    .filter(|new| *new)
                    .count(),
                1
            );
        });
        assert_eq!(state.ip_room_creations.get(&IP).unwrap().len(), 1);
    }

    #[test]
    fn page_replacement_and_failed_growth_preserve_budget() {
        let cache = Arc::new(Semaphore::new(4));
        let mut room = Room::new("123456".into(), cache.clone());
        for rev in [1, 2] {
            room.upsert_page(0, rev, 1, 1, Bytes::from_static(b"1234"))
                .unwrap();
        }
        assert!(room
            .upsert_page(0, 3, 1, 1, Bytes::from_static(b"12345"))
            .is_err());
        assert_eq!(room.pages[&0].meta.rev, 2);
        room.upsert_page(0, 3, 1, 1, Bytes::from_static(b"1"))
            .unwrap();
        assert_eq!(cache.available_permits(), 3);
        drop(room);
        assert_eq!(cache.available_permits(), 4);
    }

    #[tokio::test]
    async fn vectors_leave_capacity_for_durable_updates() {
        let mut room = Room::new("123456".into(), Arc::new(Semaphore::new(CACHE_BYTES)));
        let (tx, rx) = Outbox::new();
        room.clients.insert(
            "peer".into(),
            ClientInfo {
                id: "peer".into(),
                name: "test".into(),
                is_host: false,
                is_web_viewer: false,
                tx: tx.clone(),
            },
        );
        for _ in 0..=VIEWER_CHANNEL_CAP {
            room.broadcast_vector("sync", "sender");
        }
        assert!(!rx.is_empty() && rx.len() < VIEWER_CHANNEL_CAP);
        let before = rx.len();
        tx.send("delta".into());
        assert_eq!(rx.len(), before + 1);
        assert!(
            tokio::time::timeout(Duration::from_millis(10), tx.stop.notified())
                .await
                .is_err()
        );
        assert!(!room
            .page_meta_message(&PageMeta {
                page: 0,
                rev: 1,
                width: 1,
                height: 1
            })
            .contains(&room.view_token));
    }

    #[tokio::test]
    async fn slow_writer_signals_disconnect_and_returns_budget() {
        let (tx, rx) = Outbox::new();
        for _ in 0..=VIEWER_CHANNEL_CAP {
            tx.send("x".into());
        }
        tokio::time::timeout(Duration::from_secs(1), tx.stop.notified())
            .await
            .unwrap();
        drop(rx);
        assert_eq!(tx.capacity.available_permits(), QUEUE_BYTES);
    }

    #[test]
    fn stroke_replay_order_and_snapshot_pruning() {
        let mut room = Room::new("123456".into(), Arc::new(Semaphore::new(CACHE_BYTES)));
        for seq in 0..=64 {
            room.record_live_stroke(
                seq,
                json!({"seq":seq,"page":1,"rev":3,"points":[[1,2]]}),
                64,
            );
        }
        assert_eq!(room.live_stroke_order.front(), Some(&1));
        room.record_live_stroke(1, json!({"points":[[3,4]]}), 32);
        assert_eq!(
            room.live_strokes[&1].data["points"],
            json!([[1, 2], [3, 4]])
        );
        room.live_strokes.get_mut(&1).unwrap().data["_ended"] = json!(true);
        for (page, rev) in [(0, 3), (1, 2), (1, 3)] {
            room.upsert_page(page, rev, 1, 1, Bytes::new()).unwrap();
            assert_eq!(room.live_strokes.contains_key(&1), (page, rev) != (1, 3));
        }
        assert_eq!(room.live_stroke_order.front(), Some(&2));
    }
}
