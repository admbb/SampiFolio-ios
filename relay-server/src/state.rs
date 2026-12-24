use std::collections::{HashMap, VecDeque};
use std::sync::Arc;
use std::time::{Duration, Instant};

use bytes::Bytes;
use dashmap::DashMap;
use rand::Rng;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use tokio::sync::{mpsc, RwLock};

pub const MAX_PAGES_PER_ROOM: usize = 30;
pub const MAX_PAGE_BYTES: usize = 8 * 1024 * 1024; // 8 MiB (supports 2.0x PNG lossless)
pub const MAX_WS_FRAME_BYTES: usize = 8 * 1024 * 1024; // 8 MiB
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
    pub allow_edits: bool,
    pub clients: HashMap<String, ClientInfo>,
    pub host_client_id: Option<String>,
    pub pages: HashMap<u32, CachedPage>,
    pub page_lru: VecDeque<u32>,
    pub active_page: Option<u32>,
    pub live_strokes: HashMap<u64, Value>,
    pub last_viewport: Option<String>,
    pub last_empty_at: Option<Instant>,
}

impl Room {
    pub fn new(code: String) -> Self {
        let secret = generate_host_secret();
        Self {
            code,
            host_secret: secret,
            allow_edits: false,
            clients: HashMap::new(),
            host_client_id: None,
            pages: HashMap::new(),
            page_lru: VecDeque::new(),
            active_page: None,
            live_strokes: HashMap::new(),
            last_viewport: None,
            last_empty_at: Some(Instant::now()),
        }
    }

    pub fn upsert_page(&mut self, page: u32, rev: u64, width: u32, height: u32, jpeg: Bytes) -> PageMeta {
        if let Some(existing) = self.pages.get(&page) {
            if rev < existing.meta.rev {
                return existing.meta.clone();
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
        self.live_strokes.retain(|_, v| {
            let st_page = v.get("page").and_then(|x| x.as_u64()).unwrap_or(0) as u32;
            let st_rev = v.get("rev").and_then(|x| x.as_u64()).unwrap_or(0);
            let ended = v.get("_ended").and_then(|x| x.as_bool()).unwrap_or(false);
            !(st_page == page && ended && st_rev <= rev)
        });
        meta
    }

    pub fn page_meta_message(&self, meta: &PageMeta) -> String {
        json!({
            "type": "web_page_meta",
            "page": meta.page,
            "rev": meta.rev,
            "width": meta.width,
            "height": meta.height,
            "url": format!("/api/rooms/{}/pages/{}?rev={}", self.code, meta.page, meta.rev),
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
}

impl AppState {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn generate_room_code(&self) -> String {
        let mut rng = rand::thread_rng();
        for _ in 0..100 {
            let code = format!("{:06}", rng.gen_range(0..1_000_000u32));
            if !self.rooms.contains_key(&code) {
                return code;
            }
        }
        format!("{:06}", rng.gen_range(0..1_000_000u32))
    }

    pub fn create_or_get_room(&self, code: Option<&str>) -> Arc<RwLock<Room>> {
        if let Some(c) = code {
            if let Some(r) = self.rooms.get(c) {
                return r.clone();
            }
        }
        let room_code = code
            .filter(|c| c.len() == 6 && c.bytes().all(|b| b.is_ascii_digit()))
            .map(str::to_string)
            .unwrap_or_else(|| self.generate_room_code());
        self.rooms
            .entry(room_code.clone())
            .or_insert_with(|| Arc::new(RwLock::new(Room::new(room_code))))
            .clone()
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

pub fn generate_host_secret() -> String {
    let mut rng = rand::thread_rng();
    let bytes: [u8; 16] = rng.gen();
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

pub fn is_valid_room_code(code: &str) -> bool {
    code.len() == 6 && code.bytes().all(|b| b.is_ascii_digit())
}
