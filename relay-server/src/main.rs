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
#[command(
    name = "sampifolio-relay",
    about = "SampiFolio LAN/WAN collaboration relay server"
)]
struct Args {
    #[arg(long, env = "PORT", default_value_t = 8787)]
    port: u16,

    #[arg(long, env = "BIND_ADDR", default_value = "127.0.0.1")]
    bind: String,
}

fn build_router(state: AppState) -> Router {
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
    if let Ok(std::net::IpAddr::V4(v4)) = local_ip_address::local_ip() {
        if !v4.is_loopback() && !v4.is_link_local() {
            return v4.to_string();
        }
    }
    if let Ok(list) = local_ip_address::list_afinet_netifas() {
        for (_, ip) in list {
            if let std::net::IpAddr::V4(v4) = ip {
                if !v4.is_loopback() && !v4.is_link_local() {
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

    if !addr.ip().is_loopback() {
        eprintln!("警告：当前监听明文 HTTP/WS，仅适用于可信局域网或隔离的 TLS 反代后端。禁止直接暴露到公网。");
    }
    let listener = match TcpListener::bind(addr).await {
        Ok(l) => l,
        Err(e) => {
            eprintln!("端口绑定失败 ({addr}): {e}");
            eprintln!(
                "请检查端口 {} 是否已被占用，或尝试 --port <其他端口>",
                args.port
            );
            wait_on_windows_error();
            std::process::exit(1);
        }
    };

    let lan_ip = if addr.ip().is_loopback() {
        addr.ip().to_string()
    } else {
        detect_lan_ipv4()
    };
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
        let (room_arc, is_new) = state
            .create_or_get_room(Some("123456"), "127.0.0.1".parse().unwrap())
            .unwrap();
        assert!(is_new);
        let (secret, view_token) = {
            let r = room_arc.read().await;
            (r.host_secret.clone(), r.view_token.clone())
        };

        let resp = app
            .clone()
            .oneshot(
                Request::get("/api/rooms/123456/pages")
                    .header("x-view-token", &view_token)
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(resp.status(), StatusCode::OK);

        // Missing room -> 404 (prevents room enumeration)
        let resp = app
            .clone()
            .oneshot(
                Request::get("/api/rooms/999999/pages/0")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(resp.status(), StatusCode::NOT_FOUND);

        // Missing/invalid viewToken on existing room -> 404
        let resp = app
            .clone()
            .oneshot(
                Request::get("/api/rooms/123456/pages/0")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(resp.status(), StatusCode::NOT_FOUND);

        let resp = app
            .clone()
            .oneshot(
                Request::get("/api/rooms/123456/pages?t=wrong")
                    .body(Body::empty())
                    .unwrap(),
            )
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

        use tokio_tungstenite::tungstenite::{client::IntoClientRequest, Error};
        for origin in ["null", "https://unrelated.invalid"] {
            let mut req = format!("ws://127.0.0.1:{port}/ws")
                .into_client_request()
                .unwrap();
            req.headers_mut().insert("Origin", origin.parse().unwrap());
            assert!(matches!(tokio_tungstenite::connect_async(req).await,
                Err(Error::Http(response)) if response.status() == StatusCode::FORBIDDEN));
        }
        let mut same = format!("ws://127.0.0.1:{port}/ws")
            .into_client_request()
            .unwrap();
        same.headers_mut().insert(
            "Origin",
            format!("http://127.0.0.1:{port}").parse().unwrap(),
        );
        let (mut browser, _) = tokio_tungstenite::connect_async(same).await.unwrap();
        browser.close(None).await.unwrap();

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
        let joined: Value =
            serde_json::from_str(&host_ws.next().await.unwrap().unwrap().into_text().unwrap())
                .unwrap();
        assert_eq!(joined["type"], "joined");
        assert_eq!(joined["host"], true);
        let room = joined["room"].as_str().unwrap().to_string();
        let host_secret = joined["hostSecret"].as_str().unwrap().to_string();
        let view_token = joined["viewToken"].as_str().unwrap().to_string();
        assert!(host_secret.len() >= 16);
        assert!(view_token.len() >= 16);
        let _members = host_ws.next().await.unwrap().unwrap();

        // Attacker tries to hijack existing room with create:true -> MUST NOT become host
        let (mut attacker_ws, _) =
            tokio_tungstenite::connect_async(format!("ws://127.0.0.1:{port}/ws"))
                .await
                .unwrap();
        attacker_ws
            .send(Message::Text(
                json!({"type":"join","room":room,"create":true,"id":"host1","name":"Attacker","client":"ipad"})
                    .to_string(),
            ))
            .await
            .unwrap();
        let atk_joined: Value = serde_json::from_str(
            &attacker_ws
                .next()
                .await
                .unwrap()
                .unwrap()
                .into_text()
                .unwrap(),
        )
        .unwrap();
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
        let web_joined: Value =
            serde_json::from_str(&web_ws.next().await.unwrap().unwrap().into_text().unwrap())
                .unwrap();
        assert_eq!(web_joined["type"], "joined");
        assert_eq!(web_joined["host"], false);
        let web_members: Value =
            serde_json::from_str(&web_ws.next().await.unwrap().unwrap().into_text().unwrap())
                .unwrap();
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
            .send(Message::Text(
                json!({"type":"policy","edit":true}).to_string(),
            ))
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
        let live_msg: Value =
            serde_json::from_str(&web_ws.next().await.unwrap().unwrap().into_text().unwrap())
                .unwrap();
        assert_eq!(live_msg["type"], "web_stroke_live");
        assert_eq!(live_msg["seq"], 1);

        // Drop host: another client joining WITHOUT hostSecret must NOT auto-promote
        drop(host_ws);
        wait_for_clients(&state, &room, 2).await;
        let (mut guest_ws, _) =
            tokio_tungstenite::connect_async(format!("ws://127.0.0.1:{port}/ws"))
                .await
                .unwrap();
        guest_ws
            .send(Message::Text(
                json!({"type":"join","room":room,"create":true,"id":"guest1","name":"Guest","client":"ipad"})
                    .to_string(),
            ))
            .await
            .unwrap();
        let g_joined: Value =
            serde_json::from_str(&guest_ws.next().await.unwrap().unwrap().into_text().unwrap())
                .unwrap();
        assert_eq!(g_joined["host"], false);

        // Host reconnecting WITH hostSecret restores host role
        let (mut host2_ws, _) =
            tokio_tungstenite::connect_async(format!("ws://127.0.0.1:{port}/ws"))
                .await
                .unwrap();
        host2_ws
            .send(Message::Text(
                json!({"type":"join","room":room,"create":false,"id":"host2","name":"iPad","client":"ipad","hostSecret":host_secret})
                    .to_string(),
            ))
            .await
            .unwrap();
        let h2_joined: Value =
            serde_json::from_str(&host2_ws.next().await.unwrap().unwrap().into_text().unwrap())
                .unwrap();
        assert_eq!(h2_joined["host"], true);

        // Verify empty-room GC removes expired rooms
        assert_eq!(state.gc_empty_rooms(Duration::ZERO).await, 0);
        drop(host2_ws);
        drop(guest_ws);
        drop(attacker_ws);
        drop(web_ws);
        wait_for_clients(&state, &room, 0).await;
        let removed = state.gc_empty_rooms(Duration::ZERO).await;
        assert_eq!(removed, 1);
    }

    async fn wait_for_clients(state: &AppState, code: &str, count: usize) {
        tokio::time::timeout(Duration::from_secs(5), async {
            let room = state.get_room(code).unwrap();
            while room.read().await.clients.len() != count {
                tokio::task::yield_now().await;
            }
        })
        .await
        .unwrap();
    }

    #[tokio::test]
    async fn upload_auth_precedes_buffering_and_accepts_exact_limit() {
        let state = AppState::new();
        let (room, _) = state
            .create_or_get_room(Some("123456"), "127.0.0.1".parse().unwrap())
            .unwrap();
        let secret = room.read().await.host_secret.clone();
        let app = build_router(state);
        let put = |key: &str, len| {
            app.clone().oneshot(
                Request::put("/api/rooms/123456/pages/0?rev=1")
                    .header("x-host-secret", key)
                    .body(Body::from(vec![0u8; len]))
                    .unwrap(),
            )
        };
        let max = state::MAX_PAGE_BYTES;
        assert_eq!(
            put("wrong", max + 1).await.unwrap().status(),
            StatusCode::FORBIDDEN
        );
        assert_eq!(
            put(&secret, max + 1).await.unwrap().status(),
            StatusCode::PAYLOAD_TOO_LARGE
        );
        assert_eq!(put(&secret, max).await.unwrap().status(), StatusCode::OK);
        assert_eq!(room.read().await.pages[&0].jpeg.len(), max);
    }

    type Socket = tokio_tungstenite::WebSocketStream<
        tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>,
    >;

    async fn send(ws: &mut Socket, data: Value) {
        ws.send(Message::Text(data.to_string())).await.unwrap();
    }

    async fn receive(ws: &mut Socket) -> Value {
        let next = tokio::time::timeout(Duration::from_secs(5), ws.next())
            .await
            .unwrap()
            .unwrap()
            .unwrap();
        serde_json::from_str(&next.into_text().unwrap()).unwrap()
    }

    async fn server(state: AppState) -> String {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("ws://{}/ws", listener.local_addr().unwrap());
        tokio::spawn(async move {
            axum::serve(
                listener,
                build_router(state).into_make_service_with_connect_info::<SocketAddr>(),
            )
            .await
            .unwrap();
        });
        url
    }

    #[tokio::test]
    async fn overlapping_host_reconnect_and_editor_forwarding() {
        let state = AppState::new();
        let url = server(state.clone()).await;
        let (mut old, _) = tokio_tungstenite::connect_async(&url).await.unwrap();
        send(
            &mut old,
            json!({"type":"join","id":"host","create":true,"room":"123456"}),
        )
        .await;
        let joined = receive(&mut old).await;
        let (mut host, _) = tokio_tungstenite::connect_async(&url).await.unwrap();
        send(
            &mut host,
            json!({"type":"join","id":"host","hostSecret":joined["hostSecret"],"room":"123456"}),
        )
        .await;
        let new = receive(&mut host).await;
        assert_eq!(new["host"], true);
        wait_for_clients(&state, "123456", 1).await;
        let room = state.get_room("123456").unwrap();
        assert_eq!(
            room.read().await.host_client_id.as_deref(),
            new["id"].as_str()
        );
        let (mut peer, _) = tokio_tungstenite::connect_async(&url).await.unwrap();
        send(
            &mut peer,
            json!({"type":"join","client":"web","room":"123456","viewToken":"bad"}),
        )
        .await;
        assert_eq!(receive(&mut peer).await["type"], "error");
        send(
            &mut peer,
            json!({"type":"join","room":"123456","id":"peer"}),
        )
        .await;
        assert_eq!(receive(&mut peer).await["host"], false);
        assert_eq!(receive(&mut peer).await["edit"], false);
        send(&mut peer, json!({"type":"delta_batch","from":"spoof"})).await;
        send(&mut peer, json!({"type":"sync_vector","from":"spoof"})).await;
        for _ in 0..3 {
            assert_eq!(receive(&mut host).await["type"], "members");
        }
        let sync = receive(&mut host).await;
        assert_eq!(sync["type"], "sync_vector");
        assert_eq!(sync["from"], "peer");
        send(&mut host, json!({"type":"policy","edit":true})).await;
        assert_eq!(receive(&mut peer).await["edit"], true);
        assert_eq!(receive(&mut host).await["edit"], true);
        send(
            &mut peer,
            json!({"type":"room_asset","to":new["id"],"from":"spoof","data":"abc"}),
        )
        .await;
        let asset = receive(&mut host).await;
        assert_eq!(asset["from"], "peer");
        assert_eq!(asset["data"], "abc");
    }

    #[tokio::test]
    async fn excessive_join_attempts_release_connection_slot() {
        let state = AppState::new();
        let url = server(state.clone()).await;
        let (mut client, _) = tokio_tungstenite::connect_async(&url).await.unwrap();
        for _ in 0..8 {
            send(&mut client, json!({"type":"join","room":"bad"})).await;
            assert_eq!(receive(&mut client).await["type"], "error");
        }
        send(&mut client, json!({"type":"join","room":"bad"})).await;
        tokio::time::timeout(Duration::from_secs(5), async {
            while !state.ip_connections.is_empty() {
                tokio::task::yield_now().await;
            }
        })
        .await
        .unwrap();
        assert!(state.get_room("bad").is_none());
    }

    #[tokio::test]
    async fn viewer_replays_all_strokes_in_order_then_viewport() {
        let state = AppState::new();
        let (room, _) = state
            .create_or_get_room(Some("123456"), "127.0.0.1".parse().unwrap())
            .unwrap();
        let token = {
            let mut r = room.write().await;
            r.upsert_page(1, 1, 100, 100, bytes::Bytes::from_static(b"test"))
                .unwrap();
            for seq in 0..state::MAX_LIVE_STROKES_PER_ROOM as u64 {
                r.record_live_stroke(
                    seq,
                    json!({"type":"web_stroke_live","seq":seq,"points":[[1,2]]}),
                    64,
                );
            }
            r.record_viewport(&json!({"type":"viewport_sync","body":"{}"}).to_string());
            r.view_token.clone()
        };
        let (mut viewer, _) = tokio_tungstenite::connect_async(server(state).await)
            .await
            .unwrap();
        send(
            &mut viewer,
            json!({"type":"join","client":"web","t":token,"room":"123456"}),
        )
        .await;
        for kind in ["joined", "members", "web_page_meta"] {
            assert_eq!(receive(&mut viewer).await["type"], kind);
        }
        for seq in 0..state::MAX_LIVE_STROKES_PER_ROOM {
            assert_eq!(receive(&mut viewer).await["seq"], seq);
        }
        assert_eq!(receive(&mut viewer).await["type"], "viewport_sync");
    }

    #[tokio::test]
    async fn oversized_frame_releases_membership_and_ip_quota() {
        let state = AppState::new();
        let (mut ws, _) = tokio_tungstenite::connect_async(server(state.clone()).await)
            .await
            .unwrap();
        send(
            &mut ws,
            json!({"type":"join","room":"123456","create":true}),
        )
        .await;
        assert_eq!(receive(&mut ws).await["type"], "joined");
        // The server may close as soon as it reads the frame header.
        let _ = tokio::time::timeout(
            Duration::from_secs(5),
            ws.send(Message::Binary(vec![0; state::MAX_WS_FRAME_BYTES + 1])),
        )
        .await
        .unwrap();
        wait_for_clients(&state, "123456", 0).await;
        tokio::time::timeout(Duration::from_secs(5), async {
            while !state.ip_connections.is_empty() {
                tokio::task::yield_now().await;
            }
        })
        .await
        .unwrap();
    }
}
