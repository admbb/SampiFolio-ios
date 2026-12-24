use axum::body::Bytes;
use axum::extract::{Path, Query, State};
use axum::http::{header, HeaderMap, StatusCode};
use axum::response::{Html, IntoResponse, Response};
use serde::Deserialize;
use serde_json::json;

use crate::state::{is_valid_room_code, AppState, MAX_PAGE_BYTES};

pub const VIEWER_HTML: &str = include_str!("../web/viewer.html");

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
        ],
        Html(VIEWER_HTML),
    )
        .into_response()
}

pub async fn list_pages(State(state): State<AppState>, Path(room_code): Path<String>) -> Response {
    let Some(room_arc) = state.get_room(&room_code) else {
        return (StatusCode::FORBIDDEN, "room not found").into_response();
    };
    let room = room_arc.read().await;
    let body = json!({ "pages": room.list_pages() }).to_string();
    (
        StatusCode::OK,
        [
            (header::CONTENT_TYPE, "application/json; charset=utf-8"),
            (header::CACHE_CONTROL, "no-store"),
        ],
        body,
    )
        .into_response()
}

#[derive(Deserialize)]
pub struct GetPageQuery {
    #[allow(dead_code)]
    pub rev: Option<u64>,
}

pub async fn get_page(
    State(state): State<AppState>,
    Path((room_code, page)): Path<(String, u32)>,
    Query(_q): Query<GetPageQuery>,
) -> Response {
    let Some(room_arc) = state.get_room(&room_code) else {
        return (StatusCode::FORBIDDEN, "room not found").into_response();
    };
    let room = room_arc.read().await;
    match room.pages.get(&page) {
        Some(cached) => {
            let is_png = cached.jpeg.starts_with(&[0x89, 0x50, 0x4E, 0x47]);
            let mime = if is_png { "image/png" } else { "image/jpeg" };
            (
                StatusCode::OK,
                [
                    (header::CONTENT_TYPE, mime),
                    (header::CACHE_CONTROL, "public, max-age=300"),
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
    body: Bytes,
) -> Response {
    if body.len() > MAX_PAGE_BYTES {
        return (StatusCode::PAYLOAD_TOO_LARGE, "page snapshot exceeds 8 MiB").into_response();
    }
    let Some(room_arc) = state.get_room(&room_code) else {
        return (StatusCode::FORBIDDEN, "room not found").into_response();
    };
    let supplied_secret = headers
        .get("x-host-secret")
        .and_then(|v| v.to_str().ok())
        .unwrap_or("");
    let meta_msg = {
        let mut room = room_arc.write().await;
        if supplied_secret.is_empty() || supplied_secret != room.host_secret {
            return (StatusCode::FORBIDDEN, "invalid host secret").into_response();
        }
        let meta = room.upsert_page(page, q.rev, q.w.max(1), q.h.max(1), body);
        let msg = room.page_meta_message(&meta);
        room.broadcast_web_viewers(&msg);
        msg
    };
    (
        StatusCode::OK,
        [(header::CONTENT_TYPE, "application/json; charset=utf-8")],
        meta_msg,
    )
        .into_response()
}
