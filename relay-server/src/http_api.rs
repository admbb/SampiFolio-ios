use axum::body::{to_bytes, Body};
use axum::extract::{Path, Query, State};
use axum::http::{header, HeaderMap, StatusCode};
use axum::response::{Html, IntoResponse, Response};
use serde::Deserialize;
use serde_json::json;
use tokio::time::{timeout, Duration};

use crate::state::{constant_time_eq, is_valid_room_code, AppState, Room, MAX_PAGE_BYTES};

pub const VIEWER_HTML: &str = include_str!("../web/viewer.html");

fn is_authorized(room: &Room, query_token: Option<&str>, headers: &HeaderMap) -> bool {
    if let Some(token) = headers
        .get("x-view-token")
        .and_then(|v| v.to_str().ok())
        .or(query_token)
    {
        if !token.is_empty() && constant_time_eq(token, &room.view_token) {
            return true;
        }
    }
    if let Some(secret) = headers.get("x-host-secret").and_then(|v| v.to_str().ok()) {
        if !secret.is_empty() && constant_time_eq(secret, &room.host_secret) {
            return true;
        }
    }
    false
}

pub async fn healthz() -> impl IntoResponse {
    (StatusCode::OK, "ok")
}

pub async fn serve_viewer(Path(room): Path<String>) -> Response {
    if !is_valid_room_code(&room) {
        return (StatusCode::BAD_REQUEST, "invalid room code").into_response();
    }
    (
        StatusCode::OK,
        [
            (header::CONTENT_TYPE, "text/html; charset=utf-8"),
            (header::CACHE_CONTROL, "no-store"),
            (header::REFERRER_POLICY, "no-referrer"),
        ],
        Html(VIEWER_HTML),
    )
        .into_response()
}

#[derive(Deserialize)]
pub struct ListPagesQuery {
    pub t: Option<String>,
}

pub async fn list_pages(
    State(state): State<AppState>,
    Path(room_code): Path<String>,
    Query(q): Query<ListPagesQuery>,
    headers: HeaderMap,
) -> Response {
    let Some(room_arc) = state.get_room(&room_code) else {
        return (StatusCode::NOT_FOUND, "not found").into_response();
    };
    let room = room_arc.read().await;
    if !is_authorized(&room, q.t.as_deref(), &headers) {
        return (StatusCode::NOT_FOUND, "not found").into_response();
    }
    let body = json!({ "pages": room.list_pages() }).to_string();
    (
        StatusCode::OK,
        [
            (header::CONTENT_TYPE, "application/json; charset=utf-8"),
            (header::CACHE_CONTROL, "private, no-store"),
        ],
        body,
    )
        .into_response()
}

#[derive(Deserialize)]
pub struct GetPageQuery {
    pub rev: Option<u64>,
    pub t: Option<String>,
}

pub async fn get_page(
    State(state): State<AppState>,
    Path((room_code, page)): Path<(String, u32)>,
    Query(q): Query<GetPageQuery>,
    headers: HeaderMap,
) -> Response {
    let Some(room_arc) = state.get_room(&room_code) else {
        return (StatusCode::NOT_FOUND, "not found").into_response();
    };
    let room = room_arc.read().await;
    if !is_authorized(&room, q.t.as_deref(), &headers) {
        return (StatusCode::NOT_FOUND, "not found").into_response();
    }
    match room.pages.get(&page) {
        Some(cached) => {
            if let Some(req_rev) = q.rev {
                if req_rev != cached.meta.rev {
                    return (StatusCode::NOT_FOUND, "not found").into_response();
                }
            }
            let is_png = cached.jpeg.starts_with(&[0x89, 0x50, 0x4E, 0x47]);
            let mime = if is_png { "image/png" } else { "image/jpeg" };
            (
                StatusCode::OK,
                [
                    (header::CONTENT_TYPE, mime),
                    (header::X_CONTENT_TYPE_OPTIONS, "nosniff"),
                    (header::CACHE_CONTROL, "private, no-store"),
                ],
                cached.jpeg.clone(),
            )
                .into_response()
        }
        None => StatusCode::NO_CONTENT.into_response(),
    }
}

#[derive(Deserialize)]
pub struct PutPageQuery {
    pub rev: u64,
    #[serde(default = "default_w")]
    pub w: u32,
    #[serde(default = "default_h")]
    pub h: u32,
}

fn default_w() -> u32 {
    1190
}
fn default_h() -> u32 {
    1684
}

pub async fn put_page(
    State(state): State<AppState>,
    Path((room_code, page)): Path<(String, u32)>,
    Query(q): Query<PutPageQuery>,
    headers: HeaderMap,
    body: Body,
) -> Response {
    let Some(room_arc) = state.get_room(&room_code) else {
        return (StatusCode::NOT_FOUND, "not found").into_response();
    };
    let supplied_secret = headers
        .get("x-host-secret")
        .and_then(|v| v.to_str().ok())
        .unwrap_or("");
    if !constant_time_eq(supplied_secret, &room_arc.read().await.host_secret) {
        return (StatusCode::FORBIDDEN, "invalid host secret").into_response();
    }
    let Ok(_upload) = state.uploads.try_acquire() else {
        return StatusCode::TOO_MANY_REQUESTS.into_response();
    };
    // Authenticate before buffering and never hold the room lock across network I/O.
    let body = match timeout(Duration::from_secs(30), to_bytes(body, MAX_PAGE_BYTES)).await {
        Ok(Ok(body)) => body,
        Ok(Err(_)) => {
            return (StatusCode::PAYLOAD_TOO_LARGE, "page snapshot exceeds 8 MiB").into_response()
        }
        Err(_) => return StatusCode::REQUEST_TIMEOUT.into_response(),
    };
    let meta_msg = {
        let mut room = room_arc.write().await;
        let meta = match room.upsert_page(page, q.rev, q.w.max(1), q.h.max(1), body) {
            Ok(m) => m,
            Err("cache full") => return StatusCode::SERVICE_UNAVAILABLE.into_response(),
            Err(_) => return (StatusCode::CONFLICT, "stale revision").into_response(),
        };
        let msg = room.page_meta_message(&meta);
        room.broadcast_web_viewers(&msg);
        msg
    };
    (
        StatusCode::OK,
        [
            (header::CONTENT_TYPE, "application/json; charset=utf-8"),
            (header::CACHE_CONTROL, "private, no-store"),
        ],
        meta_msg,
    )
        .into_response()
}
