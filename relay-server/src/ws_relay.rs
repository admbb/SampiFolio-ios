use axum::extract::ws::{Message, WebSocket, WebSocketUpgrade};
use axum::extract::State;
use axum::response::Response;
use futures_util::{SinkExt, StreamExt};
use serde_json::{json, Value};
use tokio::sync::mpsc;

use crate::state::{is_valid_room_code, AppState, ClientInfo, MAX_WS_FRAME_BYTES, VIEWER_CHANNEL_CAP};

pub async fn ws_handler(ws: WebSocketUpgrade, State(state): State<AppState>) -> Response {
    ws.max_message_size(MAX_WS_FRAME_BYTES)
        .on_upgrade(move |socket| handle_socket(socket, state))
}

async fn handle_socket(socket: WebSocket, state: AppState) {
    let (mut ws_tx, mut ws_rx) = socket.split();
    let (tx, mut rx) = mpsc::channel::<String>(VIEWER_CHANNEL_CAP);

    let send_task = tokio::spawn(async move {
        while let Some(msg) = rx.recv().await {
            if ws_tx.send(Message::Text(msg)).await.is_err() {
                break;
            }
        }
    });

    let mut joined_room: Option<String> = None;
    let mut member_id: Option<String> = None;
    let mut is_host = false;
    let mut is_web_viewer = false;

    while let Some(Ok(msg)) = ws_rx.next().await {
        let text = match msg {
            Message::Text(t) => t,
            Message::Close(_) => break,
            _ => continue,
        };
        if text.len() > MAX_WS_FRAME_BYTES {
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
            let create = obj.get("create").and_then(|v| v.as_bool()).unwrap_or(false);
            let req_room = obj
                .get("room")
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .trim()
                .to_string();
            let client_kind = obj
                .get("client")
                .and_then(|v| v.as_str())
                .unwrap_or("ipad");
            let web = client_kind == "web";

            let room_arc = if create && !web {
                let target = if is_valid_room_code(&req_room) {
                    Some(req_room.as_str())
                } else {
                    None
                };
                state.create_or_get_room(target)
            } else {
                if !is_valid_room_code(&req_room) {
                    let _ = tx.try_send(json!({"type": "error", "message": "房间码无效"}).to_string());
                    continue;
                }
                match state.get_room(&req_room) {
                    Some(r) => r,
                    None => {
                        let _ = tx.try_send(json!({"type": "error", "message": "房间不存在"}).to_string());
                        continue;
                    }
                }
            };

            let raw_id = obj
                .get("id")
                .and_then(|v| v.as_str())
                .filter(|s| !s.is_empty() && s.len() <= 128)
                .map(str::to_string)
                .unwrap_or_else(|| format!("c-{}", rand::random::<u64>()));
            let safe_name: String = obj
                .get("name")
                .and_then(|v| v.as_str())
                .unwrap_or("Guest")
                .chars()
                .take(48)
                .collect();

            let mut room = room_arc.write().await;
            let becomes_host = !web && (create || room.host_client_id.is_none());
            if becomes_host {
                room.host_client_id = Some(raw_id.clone());
            }
            room.clients.insert(
                raw_id.clone(),
                ClientInfo {
                    id: raw_id.clone(),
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
                "host": becomes_host,
            });
            if becomes_host {
                joined_payload["hostSecret"] = json!(room.host_secret);
            }
            let _ = tx.try_send(joined_payload.to_string());

            let members_msg = room.members_message();
            room.broadcast_all(&members_msg, None);

            // Catch up newly joined browser viewer immediately.
            if web {
                if let Some(active_page) = room.active_page {
                    if let Some(cached) = room.pages.get(&active_page) {
                        let _ = tx.try_send(room.page_meta_message(&cached.meta));
                    }
                }
                for st in room.live_strokes.values() {
                    let _ = tx.try_send(st.to_string());
                }
                if let Some(vp) = &room.last_viewport {
                    let _ = tx.try_send(vp.clone());
                }
            }

            joined_room = Some(room.code.clone());
            member_id = Some(raw_id);
            is_host = becomes_host;
            is_web_viewer = web;
            continue;
        }

        // Strict WEB_VIEWER read-only isolation: discard all write/control frames.
        if is_web_viewer {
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
                if !is_host {
                    continue;
                }
                let mut room = room_arc.write().await;
                if let Some(edit) = obj.get("edit").and_then(|v| v.as_bool()) {
                    room.allow_edits = edit;
                }
                let m = room.members_message();
                room.broadcast_all(&m, None);
            }
            "sync_vector" => {
                obj["from"] = json!(sender_id);
                let out = obj.to_string();
                let room = room_arc.read().await;
                room.broadcast_all(&out, Some(sender_id));
            }
            "delta_batch" | "room_asset" => {
                let room = room_arc.read().await;
                let can_write = is_host || room.allow_edits;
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
                // keep room write lock minimal
                drop(room);
            }
            "viewport_sync" => {
                obj["from"] = json!(sender_id);
                let out = obj.to_string();
                let mut room = room_arc.write().await;
                if is_host {
                    room.last_viewport = Some(out.clone());
                }
                room.broadcast_all(&out, Some(sender_id));
            }
            "web_stroke_live" | "web_stroke_end" | "web_laser" => {
                if !is_host {
                    continue;
                }
                let out = obj.to_string();
                let mut room = room_arc.write().await;
                if msg_type == "web_stroke_live" {
                    if let Some(seq) = obj.get("seq").and_then(|v| v.as_u64()) {
                        let entry = room.live_strokes.entry(seq).or_insert_with(|| obj.clone());
                        if let Some(pts) = obj.get("points").and_then(|v| v.as_array()) {
                            if let Some(dst) = entry.get_mut("points").and_then(|v| v.as_array_mut()) {
                                if dst.len() < 4096 {
                                    dst.extend(pts.iter().cloned());
                                }
                            }
                        }
                    }
                } else if msg_type == "web_stroke_end" {
                    if let Some(seq) = obj.get("seq").and_then(|v| v.as_u64()) {
                        if let Some(entry) = room.live_strokes.get_mut(&seq) {
                            entry["_ended"] = json!(true);
                            if let Some(rev) = obj.get("rev") {
                                entry["rev"] = rev.clone();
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

    send_task.abort();
}
