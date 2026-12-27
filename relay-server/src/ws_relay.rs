use std::convert::Infallible;
use std::net::{IpAddr, Ipv4Addr, SocketAddr};

use axum::async_trait;
use axum::extract::ws::{Message, WebSocket, WebSocketUpgrade};
use axum::extract::{ConnectInfo, FromRequestParts, State};
use axum::http::request::Parts;
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use futures_util::{SinkExt, StreamExt};
use serde_json::{json, Value};
use tokio::time::{timeout, Duration, Instant};

use crate::state::{
    constant_time_eq, is_valid_room_code, AppState, ClientInfo, Outbox, MAX_WS_FRAME_BYTES,
};

pub struct OptionalClientIp(pub IpAddr);

#[async_trait]
impl<S> FromRequestParts<S> for OptionalClientIp
where
    S: Send + Sync,
{
    type Rejection = Infallible;

    async fn from_request_parts(parts: &mut Parts, _state: &S) -> Result<Self, Self::Rejection> {
        let ip = parts
            .extensions
            .get::<ConnectInfo<SocketAddr>>()
            .map(|ci| ci.0.ip())
            .unwrap_or(IpAddr::V4(Ipv4Addr::LOCALHOST));
        Ok(OptionalClientIp(ip))
    }
}

struct ConnGuard {
    state: AppState,
    ip: IpAddr,
}

impl Drop for ConnGuard {
    fn drop(&mut self) {
        self.state.release_ip_conn(self.ip);
    }
}

pub async fn ws_handler(
    ws: WebSocketUpgrade,
    headers: axum::http::HeaderMap,
    State(state): State<AppState>,
    OptionalClientIp(client_ip): OptionalClientIp,
) -> Response {
    if let Some(origin) = headers.get("origin") {
        let Some(host) = headers.get("host").and_then(|v| v.to_str().ok()) else {
            return StatusCode::FORBIDDEN.into_response();
        };
        if headers.get_all("origin").iter().count() != 1
            || !origin
                .to_str()
                .is_ok_and(|s| s == format!("https://{host}") || s == format!("http://{host}"))
        {
            return StatusCode::FORBIDDEN.into_response();
        }
    }
    let Ok(slot) = state.connections.clone().try_acquire_owned() else {
        return StatusCode::TOO_MANY_REQUESTS.into_response();
    };
    if !state.try_acquire_ip_conn(client_ip) {
        return (StatusCode::TOO_MANY_REQUESTS, "too many connections").into_response();
    }
    let guard = ConnGuard {
        state: state.clone(),
        ip: client_ip,
    };
    ws.max_message_size(MAX_WS_FRAME_BYTES)
        .max_frame_size(MAX_WS_FRAME_BYTES)
        .on_upgrade(move |socket| async move {
            let _slot = slot;
            handle_socket(socket, state, client_ip, guard).await;
        })
}

async fn handle_socket(socket: WebSocket, state: AppState, client_ip: IpAddr, _guard: ConnGuard) {
    let (mut ws_tx, mut ws_rx) = socket.split();
    let (tx, mut rx) = Outbox::new();
    let writer = async {
        let mut heartbeat = tokio::time::interval(Duration::from_secs(30));
        heartbeat.tick().await;
        loop {
            let message = tokio::select! {
                _ = heartbeat.tick() => Message::Ping(Vec::new()),
                pending = rx.recv() => match pending {
                    Some(item) => Message::Text(item.text.to_string()),
                    None => break,
                }
            };
            if !matches!(
                timeout(Duration::from_secs(10), ws_tx.send(message)).await,
                Ok(Ok(()))
            ) {
                break;
            }
        }
    };
    tokio::pin!(writer);
    let mut deadline = Instant::now() + Duration::from_secs(15);
    let mut attempts = 0;
    let mut window = Instant::now();
    let mut frames = 0;
    let mut vectors = 0;
    let mut bytes = 0;
    let mut joined_room: Option<String> = None;
    let mut member_id: Option<String> = None;

    let mut is_web_viewer = false;

    loop {
        let msg = tokio::select! {
            biased;
            _ = tx.stop.notified() => break,
            _ = tokio::time::sleep_until(deadline) => break,
            _ = &mut writer => break,
            incoming = ws_rx.next() => match incoming {
                Some(Ok(msg)) => msg,
                _ => break,
            }
        };
        if joined_room.is_some() {
            deadline = Instant::now() + Duration::from_secs(90);
        }
        if window.elapsed() >= Duration::from_secs(1) {
            window = Instant::now();
            vectors = 0;
            frames = 0;
            bytes = 0;
        }
        frames += 1;
        if frames > 512 {
            break;
        }
        match &msg {
            Message::Text(t) => bytes += t.len(),
            Message::Binary(b) => bytes += b.len(),
            _ => {}
        }
        if bytes > 4 * MAX_WS_FRAME_BYTES {
            break;
        }
        let text = match msg {
            Message::Text(t) => t,
            Message::Close(_) => break,
            _ => continue,
        };
        if is_web_viewer {
            continue;
        }
        let Ok(mut obj) = serde_json::from_str::<Value>(&text) else {
            continue;
        };
        let Some(msg_type) = obj.get("type").and_then(|v| v.as_str()).map(str::to_string) else {
            continue;
        };

        if msg_type == "join" {
            if joined_room.is_some() {
                continue;
            }
            attempts += 1;
            if attempts > 8 {
                break;
            }
            let create = obj.get("create").and_then(|v| v.as_bool()).unwrap_or(false);
            let req_room = obj
                .get("room")
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .trim()
                .to_string();
            let client_kind = obj.get("client").and_then(|v| v.as_str()).unwrap_or("ipad");
            let web = client_kind == "web";

            let (room_arc, is_new) = if create && !web {
                let target = if is_valid_room_code(&req_room) {
                    Some(req_room.as_str())
                } else {
                    None
                };
                match state.create_or_get_room(target, client_ip) {
                    Ok(pair) => pair,
                    Err(message) => {
                        tx.send(json!({"type":"error","message":message}).to_string().into());
                        continue;
                    }
                }
            } else {
                if !is_valid_room_code(&req_room) {
                    tx.send(
                        json!({"type": "error", "message": "房间码无效"})
                            .to_string()
                            .into(),
                    );
                    continue;
                }
                match state.get_room(&req_room) {
                    Some(r) => (r, false),
                    None => {
                        tx.send(
                            json!({"type": "error", "message": "房间不存在"})
                                .to_string()
                                .into(),
                        );
                        continue;
                    }
                }
            };

            let supplied_secret = obj
                .get("hostSecret")
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .trim();
            let supplied_view_token = obj
                .get("viewToken")
                .or_else(|| obj.get("t"))
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .trim();
            let requested_id = obj
                .get("id")
                .and_then(|v| v.as_str())
                .filter(|s| !s.is_empty() && s.len() <= 128);
            let safe_name: String = obj
                .get("name")
                .and_then(|v| v.as_str())
                .unwrap_or("Guest")
                .chars()
                .take(48)
                .collect();

            let mut room = room_arc.write().await;

            // Browser viewers must supply the room's read-only viewToken.
            if web
                && (supplied_view_token.is_empty()
                    || !constant_time_eq(supplied_view_token, &room.view_token))
            {
                tx.send(
                    json!({"type": "error", "message": "观看凭证无效"})
                        .to_string()
                        .into(),
                );
                continue;
            }

            // Host role is granted ONLY when creating a genuinely new room or presenting the valid hostSecret.
            let has_valid_secret =
                !supplied_secret.is_empty() && constant_time_eq(supplied_secret, &room.host_secret);
            let becomes_host = !web && ((create && is_new) || has_valid_secret);

            // Server-authoritative member ID: never overwrite an existing client entry.
            let assigned_id = match requested_id {
                Some(id) if !room.clients.contains_key(id) => id.to_string(),
                _ => {
                    let mut candidate = format!("m-{}", rand::random::<u64>());
                    while room.clients.contains_key(&candidate) {
                        candidate = format!("m-{}", rand::random::<u64>());
                    }
                    candidate
                }
            };

            if becomes_host {
                if let Some(old_id) = room.host_client_id.replace(assigned_id.clone()) {
                    if let Some(old) = room.clients.get_mut(&old_id) {
                        old.is_host = false;
                        old.tx.stop.notify_one();
                    }
                }
            }
            room.clients.insert(
                assigned_id.clone(),
                ClientInfo {
                    id: assigned_id.clone(),
                    name: safe_name,
                    is_host: becomes_host,
                    is_web_viewer: web,
                    tx: tx.clone(),
                },
            );
            room.touch_empty_state();

            let mut joined_payload = json!({
                "type": "joined",
                "room": room.code,
                "id": assigned_id,
                "host": becomes_host,
            });
            if becomes_host {
                joined_payload["hostSecret"] = json!(room.host_secret);
                joined_payload["viewToken"] = json!(room.view_token);
            }
            tx.send(joined_payload.to_string().into());

            let members_msg = room.members_message();
            room.broadcast_all(&members_msg, None);

            // Catch up newly joined browser viewer immediately.
            if web {
                if let Some(active_page) = room.active_page {
                    if let Some(cached) = room.pages.get(&active_page) {
                        tx.send(room.page_meta_message(&cached.meta).into());
                    }
                }
                for seq in &room.live_stroke_order {
                    tx.send(room.live_strokes[seq].data.to_string().into());
                }
                if let Some((vp, _)) = &room.last_viewport {
                    tx.send(vp.clone());
                }
            }

            deadline = Instant::now() + Duration::from_secs(90);
            joined_room = Some(room.code.clone());
            member_id = Some(assigned_id);

            is_web_viewer = web;
            continue;
        }

        let (Some(ref room_code), Some(ref sender_id)) = (&joined_room, &member_id) else {
            continue;
        };
        let Some(room_arc) = state.get_room(room_code) else {
            break;
        };

        match msg_type.as_str() {
            "policy" => {
                let mut room = room_arc.write().await;
                if room.host_client_id.as_ref() != Some(sender_id) {
                    continue;
                }
                if let Some(edit) = obj.get("edit").and_then(|v| v.as_bool()) {
                    room.allow_edits = edit;
                }
                let m = room.members_message();
                room.broadcast_all(&m, None);
            }
            "sync_vector" => {
                vectors += 1;
                if vectors > 8 || text.len() > 16384 {
                    continue;
                }
                obj["from"] = json!(sender_id);
                let out = obj.to_string();
                let mut room = room_arc.write().await;
                room.broadcast_vector(&out, sender_id);
            }
            "delta_batch" | "room_asset" => {
                let room = room_arc.read().await;
                let can_write = room.host_client_id.as_ref() == Some(sender_id) || room.allow_edits;
                if !can_write {
                    continue;
                }
                obj["from"] = json!(sender_id);
                let target = obj
                    .get("to")
                    .and_then(|v| v.as_str())
                    .filter(|s| !s.is_empty())
                    .map(str::to_string);
                let out = obj.to_string();
                if let Some(target_id) = target {
                    room.send_to(&target_id, &out);
                } else {
                    room.broadcast_all(&out, Some(sender_id));
                }
                drop(room);
            }
            "viewport_sync" => {
                obj["from"] = json!(sender_id);
                let out = obj.to_string();
                let mut room = room_arc.write().await;
                if room.host_client_id.as_ref() != Some(sender_id) {
                    continue;
                }
                room.record_viewport(&out);
                room.broadcast_all(&out, Some(sender_id));
            }
            "web_stroke_live" | "web_stroke_end" | "web_laser" => {
                let out = obj.to_string();
                let mut room = room_arc.write().await;
                if room.host_client_id.as_ref() != Some(sender_id) {
                    continue;
                }
                if msg_type == "web_stroke_live" {
                    if let Some(seq) = obj.get("seq").and_then(|v| v.as_u64()) {
                        room.record_live_stroke(seq, obj, out.len());
                    }
                } else if msg_type == "web_stroke_end" {
                    if let Some(seq) = obj.get("seq").and_then(|v| v.as_u64()) {
                        if let Some(entry) = room.live_strokes.get_mut(&seq) {
                            entry.data["_ended"] = json!(true);
                            if let Some(rev) = obj["rev"].as_u64() {
                                entry.data["rev"] = json!(rev);
                            }
                        }
                    }
                }
                room.broadcast_web_viewers(&out);
            }
            _ => {}
        }
    }

    if let (Some(room_code), Some(sender_id)) = (joined_room, member_id) {
        if let Some(room_arc) = state.get_room(&room_code) {
            let mut room = room_arc.write().await;
            if let Some(removed) = room.clients.remove(&sender_id) {
                if removed.is_host && room.host_client_id.as_deref() == Some(sender_id.as_str()) {
                    room.host_client_id = None;
                }
            }
            room.touch_empty_state();
            let m = room.members_message();
            room.broadcast_all(&m, None);
        }
    }
}
