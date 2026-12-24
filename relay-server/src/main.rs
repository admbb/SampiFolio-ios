mod http_api;
mod state;
mod ws_relay;

use std::net::SocketAddr;
use std::time::Duration;

use axum::routing::get;
use axum::Router;
use clap::Parser;
use tokio::net::TcpListener;
use tracing::{info, warn};

use crate::state::{AppState, EMPTY_ROOM_TTL};

#[derive(Parser, Debug)]
#[command(name = "sampifolio-relay", about = "SampiFolio LAN/WAN collaboration relay server")]
struct Args {
    #[arg(long, env = "PORT", default_value_t = 8787)]
    port: u16,

    #[arg(long, env = "BIND_ADDR", default_value = "0.0.0.0")]
    bind: String,
}

pub fn build_router(state: AppState) -> Router {
    Router::new()
        .route("/healthz", get(http_api::healthz))
        .route("/r/:room", get(http_api::serve_viewer))
        .route("/api/rooms/:room/pages", get(http_api::list_pages))
        .route(
            "/api/rooms/:room/pages/:page",
            get(http_api::get_page).put(http_api::put_page),
        )
        .route("/ws", get(ws_relay::ws_handler))
        .route("/", get(ws_relay::ws_handler))
        .with_state(state)
}

fn detect_lan_ipv4() -> String {
    if let Ok(ip) = local_ip_address::local_ip() {
        if let std::net::IpAddr::V4(v4) = ip {
            let octets = v4.octets();
            if !v4.is_loopback() && !(octets[0] == 169 && octets[1] == 254) {
                return v4.to_string();
            }
        }
    }
    if let Ok(list) = local_ip_address::list_afinet_netifas() {
        for (_, ip) in list {
            if let std::net::IpAddr::V4(v4) = ip {
                let octets = v4.octets();
                if !v4.is_loopback() && !(octets[0] == 169 && octets[1] == 254) {
                    return v4.to_string();
                }
            }
        }
    }
    "127.0.0.1".to_string()
}

#[tokio::main]
async fn main() {
    tracing_subscriber::fmt()
        .with_env_filter(
            tracing_subscriber::EnvFilter::try_from_default_env()
                .unwrap_or_else(|_| "sampifolio_relay=info".into()),
        )
        .init();

    let args = Args::parse();
    let addr_str = format!("{}:{}", args.bind, args.port);
    let addr: SocketAddr = match addr_str.parse() {
        Ok(a) => a,
        Err(e) => {
            eprintln!("绑定地址无效 ({addr_str}): {e}");
            wait_on_windows_error();
            std::process::exit(1);
        }
    };

    let listener = match TcpListener::bind(addr).await {
        Ok(l) => l,
        Err(e) => {
            eprintln!("端口绑定失败 ({addr}): {e}");
            eprintln!("请检查端口 {} 是否已被占用，或尝试 --port <其他端口>", args.port);
            wait_on_windows_error();
            std::process::exit(1);
        }
    };

    let lan_ip = detect_lan_ipv4();
    println!("====================================================");
    println!("  SampiFolio Relay Server 已启动");
    println!("  监听地址:     {addr}");
    println!("  iPad 中继地址: ws://{lan_ip}:{}/", args.port);
    println!("  浏览器观看示例: http://{lan_ip}:{}/r/123456", args.port);
    println!("  健康检查:     http://127.0.0.1:{}/healthz", args.port);
    println!("====================================================");

    let state = AppState::new();
    let gc_state = state.clone();
    tokio::spawn(async move {
        let mut interval = tokio::time::interval(Duration::from_secs(60));
        loop {
            interval.tick().await;
            let removed = gc_state.gc_empty_rooms(EMPTY_ROOM_TTL).await;
            if removed > 0 {
                info!("已自动清理 {removed} 个超时空房间");
            }
        }
    });

    let app = build_router(state);
    info!("listening on {addr}");
    if let Err(e) = axum::serve(
        listener,
        app.into_make_service_with_connect_info::<SocketAddr>(),
    )
    .await
    {
        warn!("server error: {e}");
        wait_on_windows_error();
        std::process::exit(1);
    }
}

fn wait_on_windows_error() {
    #[cfg(windows)]
    {
        use std::io::Read;
        eprintln!("按回车键退出…");
        let _ = std::io::stdin().read(&mut [0u8]);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use axum::body::Body;
    use axum::http::{Request, StatusCode};
    use futures_util::{SinkExt, StreamExt};
    use http_body_util::BodyExt;
    use serde_json::{json, Value};
    use tokio_tungstenite::tungstenite::Message;
    use tower::ServiceExt;

    #[tokio::test]
    async fn http_healthz_and_page_put_get_auth() {
        let state = AppState::new();
        let app = build_router(state.clone());

        let resp = app
            .clone()
            .oneshot(Request::get("/healthz").body(Body::empty()).unwrap())
            .await
            .unwrap();
        assert_eq!(resp.status(), StatusCode::OK);

        // Create room & grab secret + viewToken
        let (room_arc, is_new) = state.create_or_get_room(Some("123456")).unwrap();
        assert!(is_new);
        let (secret, view_token) = {
            let r = room_arc.read().await;
            (r.host_secret.clone(), r.view_token.clone())
        };

        // Missing room -> 404 (prevents room enumeration)
        let resp = app
            .clone()
            .oneshot(Request::get("/api/rooms/999999/pages/0").body(Body::empty()).unwrap())
            .await
            .unwrap();
        assert_eq!(resp.status(), StatusCode::NOT_FOUND);

        // Missing/invalid viewToken on existing room -> 404
        let resp = app
            .clone()
            .oneshot(Request::get("/api/rooms/123456/pages/0").body(Body::empty()).unwrap())
            .await
            .unwrap();
        assert_eq!(resp.status(), StatusCode::NOT_FOUND);

        let resp = app
            .clone()
            .oneshot(Request::get("/api/rooms/123456/pages?t=wrong").body(Body::empty()).unwrap())
            .await
            .unwrap();
        assert_eq!(resp.status(), StatusCode::NOT_FOUND);

        // Existing room with valid viewToken but empty page -> 204
        let resp = app
            .clone()
            .oneshot(
                Request::get(format!("/api/rooms/123456/pages/0?t={view_token}"))
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(resp.status(), StatusCode::NO_CONTENT);

        // PUT with wrong secret -> 403
        let resp = app
            .clone()
            .oneshot(
                Request::put("/api/rooms/123456/pages/0?rev=1&w=1190&h=1684")
                    .header("x-host-secret", "wrong")
                    .body(Body::from(vec![1u8, 2, 3]))
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(resp.status(), StatusCode::FORBIDDEN);

        // PUT with valid secret -> 200
        let payload = vec![0xFFu8, 0xD8, 0xFF, 0xD9];
        let resp = app
            .clone()
            .oneshot(
                Request::put("/api/rooms/123456/pages/0?rev=3&w=1190&h=1684")
                    .header("x-host-secret", secret.clone())
                    .body(Body::from(payload.clone()))
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(resp.status(), StatusCode::OK);

        // PUT with equal rev -> 409 Conflict (must strictly increase)
        let resp = app
            .clone()
            .oneshot(
                Request::put("/api/rooms/123456/pages/0?rev=3&w=1190&h=1684")
                    .header("x-host-secret", secret)
                    .body(Body::from(payload.clone()))
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(resp.status(), StatusCode::CONFLICT);

        // GET with wrong rev -> 404
        let resp = app
            .clone()
            .oneshot(
                Request::get(format!("/api/rooms/123456/pages/0?rev=2&t={view_token}"))
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(resp.status(), StatusCode::NOT_FOUND);

        // GET with valid viewToken & matching rev -> 200 with private, no-store
        let resp = app
            .clone()
            .oneshot(
                Request::get(format!("/api/rooms/123456/pages/0?rev=3&t={view_token}"))
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(resp.status(), StatusCode::OK);
        let cache_ctl = resp
            .headers()
            .get(axum::http::header::CACHE_CONTROL)
            .unwrap()
            .to_str()
            .unwrap()
            .to_string();
        assert!(cache_ctl.contains("no-store"));
        assert!(!cache_ctl.contains("public"));
        let bytes = resp.into_body().collect().await.unwrap().to_bytes();
        assert_eq!(bytes.as_ref(), payload.as_slice());

        // Viewer HTML route returns text/html
        let resp = app
            .oneshot(Request::get("/r/123456").body(Body::empty()).unwrap())
            .await
            .unwrap();
        assert_eq!(resp.status(), StatusCode::OK);
        let body = resp.into_body().collect().await.unwrap().to_bytes();
        assert!(String::from_utf8_lossy(&body).contains("SampiFolio"));
    }

    #[tokio::test]
    async fn ws_dual_path_and_web_viewer_readonly() {
        let state = AppState::new();
        let app = build_router(state.clone());
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        tokio::spawn(async move {
            axum::serve(
                listener,
                app.into_make_service_with_connect_info::<SocketAddr>(),
            )
            .await
            .unwrap();
        });

        // Host connects on `/`
        let (mut host_ws, _) = tokio_tungstenite::connect_async(format!("ws://127.0.0.1:{port}/"))
            .await
            .unwrap();
        host_ws
            .send(Message::Text(
                json!({"type":"join","create":true,"id":"host1","name":"iPad","client":"ipad"})
                    .to_string(),
            ))
            .await
            .unwrap();
        let joined: Value = serde_json::from_str(&host_ws.next().await.unwrap().unwrap().into_text().unwrap()).unwrap();
        assert_eq!(joined["type"], "joined");
        assert_eq!(joined["host"], true);
        let room = joined["room"].as_str().unwrap().to_string();
        let host_secret = joined["hostSecret"].as_str().unwrap().to_string();
        let view_token = joined["viewToken"].as_str().unwrap().to_string();
        assert!(host_secret.len() >= 16);
        assert!(view_token.len() >= 16);
        let _members = host_ws.next().await.unwrap().unwrap();

        // Attacker tries to hijack existing room with create:true -> MUST NOT become host
        let (mut attacker_ws, _) = tokio_tungstenite::connect_async(format!("ws://127.0.0.1:{port}/ws"))
            .await
            .unwrap();
        attacker_ws
            .send(Message::Text(
                json!({"type":"join","room":room,"create":true,"id":"host1","name":"Attacker","client":"ipad"})
                    .to_string(),
            ))
            .await
            .unwrap();
        let atk_joined: Value = serde_json::from_str(&attacker_ws.next().await.unwrap().unwrap().into_text().unwrap()).unwrap();
        assert_eq!(atk_joined["type"], "joined");
        assert_eq!(atk_joined["host"], false);
        assert!(atk_joined.get("hostSecret").is_none());
        assert_ne!(atk_joined["id"].as_str().unwrap(), "host1");
        let _ = attacker_ws.next().await;
        let _ = host_ws.next().await;

        // Browser viewer connects on `/ws` with viewToken
        let (mut web_ws, _) = tokio_tungstenite::connect_async(format!("ws://127.0.0.1:{port}/ws"))
            .await
            .unwrap();
        web_ws
            .send(Message::Text(
                json!({"type":"join","room":room,"create":false,"id":"web1","name":"Browser","client":"web","viewToken":view_token})
                    .to_string(),
            ))
            .await
            .unwrap();
        let web_joined: Value = serde_json::from_str(&web_ws.next().await.unwrap().unwrap().into_text().unwrap()).unwrap();
        assert_eq!(web_joined["type"], "joined");
        assert_eq!(web_joined["host"], false);
        let web_members: Value = serde_json::from_str(&web_ws.next().await.unwrap().unwrap().into_text().unwrap()).unwrap();
        assert_eq!(web_members["webViewers"], 1);

        // Viewer tries to re-join as ipad/host and send policy -> MUST be ignored
        web_ws
            .send(Message::Text(
                json!({"type":"join","room":room,"create":true,"id":"web2","client":"ipad"})
                    .to_string(),
            ))
            .await
            .unwrap();
        web_ws
            .send(Message::Text(json!({"type":"policy","edit":true}).to_string()))
            .await
            .unwrap();

        // Host sends live stroke -> viewer receives it
        host_ws
            .send(Message::Text(
                json!({"type":"web_stroke_live","page":0,"seq":1,"rev":0,"tool":"pen","color":"#000000","alpha":1.0,"width":2.5,"points":[[10,20],[30,40]]})
                    .to_string(),
            ))
            .await
            .unwrap();
        let live_msg: Value = serde_json::from_str(&web_ws.next().await.unwrap().unwrap().into_text().unwrap()).unwrap();
        assert_eq!(live_msg["type"], "web_stroke_live");
        assert_eq!(live_msg["seq"], 1);

        // Drop host: another client joining WITHOUT hostSecret must NOT auto-promote
        drop(host_ws);
        tokio::time::sleep(Duration::from_millis(60)).await;
        let (mut guest_ws, _) = tokio_tungstenite::connect_async(format!("ws://127.0.0.1:{port}/ws"))
            .await
            .unwrap();
        guest_ws
            .send(Message::Text(
                json!({"type":"join","room":room,"create":true,"id":"guest1","name":"Guest","client":"ipad"})
                    .to_string(),
            ))
            .await
            .unwrap();
        let g_joined: Value = serde_json::from_str(&guest_ws.next().await.unwrap().unwrap().into_text().unwrap()).unwrap();
        assert_eq!(g_joined["host"], false);

        // Host reconnecting WITH hostSecret restores host role
        let (mut host2_ws, _) = tokio_tungstenite::connect_async(format!("ws://127.0.0.1:{port}/ws"))
            .await
            .unwrap();
        host2_ws
            .send(Message::Text(
                json!({"type":"join","room":room,"create":false,"id":"host2","name":"iPad","client":"ipad","hostSecret":host_secret})
                    .to_string(),
            ))
            .await
            .unwrap();
        let h2_joined: Value = serde_json::from_str(&host2_ws.next().await.unwrap().unwrap().into_text().unwrap()).unwrap();
        assert_eq!(h2_joined["host"], true);

        // Verify empty-room GC removes expired rooms
        assert!(!state.read_owned_count_zero_check(&room).await);
        drop(host2_ws);
        drop(guest_ws);
        drop(attacker_ws);
        drop(web_ws);
        tokio::time::sleep(Duration::from_millis(80)).await;
        let removed = state.gc_empty_rooms(Duration::from_millis(1)).await;
        assert_eq!(removed, 1);
    }

    trait TestExt {
        async fn read_owned_count_zero_check(&self, room: &str) -> bool;
    }
    impl TestExt for AppState {
        async fn read_owned_count_zero_check(&self, room: &str) -> bool {
            self.get_room(room).unwrap().read().await.clients.is_empty()
        }
    }
}
