use std::collections::{HashMap, VecDeque};
use std::net::IpAddr;
use std::sync::Arc;
use std::time::{Duration, Instant};

use bytes::Bytes;
use dashmap::mapref::entry::Entry;
use dashmap::DashMap;
use rand::Rng;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use tokio::sync::{mpsc, RwLock};

pub const MAX_ROOMS: usize = 512;
pub const MAX_PAGES_PER_ROOM: usize = 30;
pub const MAX_PAGE_BYTES: usize = 8 * 1024 * 1024; // 8 MiB (supports 2.0x PNG lossless)
pub const MAX_WS_FRAME_BYTES: usize = 8 * 1024 * 1024; // 8 MiB
pub const MAX_LIVE_STROKES_PER_ROOM: usize = 64;
pub const MAX_POINTS_PER_STROKE: usize = 4096;
pub const MAX_CONNS_PER_IP: usize = 64;
pub const MAX_ROOMS_PER_IP_PER_MIN: usize = 20;
pub const VIEWER_CHANNEL_CAP: usize = 64;
pub const EMPTY_ROOM_TTL: Duration = Duration::from_secs(600); // 10 min

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct PageMeta {
    pub page: u32,
    pub rev: u64,
    pub width: u32,
    pub height: u32,
}

#[derive(Clone, Debug)]
pub struct CachedPage {
    pub meta: PageMeta,
    pub jpeg: Bytes,
}

#[derive(Clone, Debug)]
pub struct ClientInfo {
    pub id: String,
    pub name: String,
    pub is_host: bool,
    pub is_web_viewer: bool,
    pub tx: mpsc::Sender<String>,
}

pub struct Room {
    pub code: String,
    pub host_secret: String,
    pub view_token: String,
    pub allow_edits: bool,
    pub clients: HashMap<String, ClientInfo>,
    pub host_client_id: Option<String>,
    pub pages: HashMap<u32, CachedPage>,
    pub page_lru: VecDeque<u32>,
    pub active_page: Option<u32>,
    pub live_strokes: HashMap<u64, Value>,
    pub live_stroke_order: VecDeque<u64>,
    pub last_viewport: Option<String>,
    pub last_empty_at: Option<Instant>,
}

impl Room {
    pub fn new(code: String) -> Self {
        Self {
            code,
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
        let meta = PageMeta { page, rev, width, height };
        self.pages.insert(
            page,
            CachedPage {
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
        self.live_strokes.retain(|seq, v| {
            let st_page = v.get("page").and_then(|x| x.as_u64()).unwrap_or(0) as u32;
            let st_rev = v.get("rev").and_then(|x| x.as_u64()).unwrap_or(0);
            let ended = v.get("_ended").and_then(|x| x.as_bool()).unwrap_or(false);
            let keep = !(st_page == page && ended && st_rev <= rev);
            if !keep {
                let _ = seq;
            }
            keep
        });
        let live = &self.live_strokes;
        self.live_stroke_order.retain(|seq| live.contains_key(seq));
        Ok(meta)
    }

    pub fn record_live_stroke(&mut self, seq: u64, mut obj: Value) {
        if let Some(entry) = self.live_strokes.get_mut(&seq) {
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
        while self.live_strokes.len() >= MAX_LIVE_STROKES_PER_ROOM {
            if let Some(oldest) = self.live_stroke_order.pop_front() {
                self.live_strokes.remove(&oldest);
            } else {
                break;
            }
        }
        if let Some(pts) = obj.get_mut("points").and_then(|v| v.as_array_mut()) {
            pts.truncate(MAX_POINTS_PER_STROKE);
        }
        self.live_strokes.insert(seq, obj);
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
                "/api/rooms/{}/pages/{}?rev={}&t={}",
                self.code, meta.page, meta.rev, self.view_token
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

    pub fn broadcast_all(&self, msg: &str, exclude: Option<&str>) {
        for (id, c) in &self.clients {
            if exclude == Some(id.as_str()) {
                continue;
            }
            let _ = c.tx.try_send(msg.to_string());
        }
    }

    pub fn broadcast_web_viewers(&self, msg: &str) {
        for c in self.clients.values() {
            if c.is_web_viewer {
                // Slow browser clients drop oldest real-time frames without stalling host/peers.
                let _ = c.tx.try_send(msg.to_string());
            }
        }
    }

    pub fn send_to(&self, target_id: &str, msg: &str) {
        if let Some(c) = self.clients.get(target_id) {
            let _ = c.tx.try_send(msg.to_string());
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

#[derive(Clone, Default)]
pub struct AppState {
    pub rooms: Arc<DashMap<String, Arc<RwLock<Room>>>>,
    pub ip_connections: Arc<DashMap<IpAddr, usize>>,
    pub ip_room_creations: Arc<DashMap<IpAddr, VecDeque<Instant>>>,
}

impl AppState {
    pub fn new() -> Self {
        Self::default()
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

    pub fn try_record_room_creation(&self, ip: IpAddr) -> bool {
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

    pub fn generate_room_code(&self) -> Result<String, &'static str> {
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
    ) -> Result<(Arc<RwLock<Room>>, bool), &'static str> {
        if let Some(c) = code {
            if let Some(r) = self.rooms.get(c) {
                return Ok((r.clone(), false));
            }
        }
        if self.rooms.len() >= MAX_ROOMS {
            return Err("too many rooms");
        }
        let room_code = match code.filter(|c| is_valid_room_code(c)) {
            Some(c) => c.to_string(),
            None => self.generate_room_code()?,
        };
        match self.rooms.entry(room_code.clone()) {
            Entry::Occupied(occ) => Ok((occ.get().clone(), false)),
            Entry::Vacant(vac) => {
                let room = Arc::new(RwLock::new(Room::new(room_code)));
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
        let mut to_remove = Vec::new();
        for entry in self.rooms.iter() {
            let room = entry.value().read().await;
            if room.clients.is_empty() {
                if let Some(since) = room.last_empty_at {
                    if now.duration_since(since) >= ttl {
                        to_remove.push(entry.key().clone());
                    }
                }
            }
        }
        let count = to_remove.len();
        for code in to_remove {
            self.rooms.remove(&code);
        }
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
