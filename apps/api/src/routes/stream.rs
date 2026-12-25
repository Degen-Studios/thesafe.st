// apps/api/src/routes/stream.rs
//! Server-Sent Events (SSE) live stream backed by EventBus / Valkey pub/sub,
//! protected by global and per-IP RAII connection guards.

use std::convert::Infallible;
use std::time::Duration;

use axum::Json;
use axum::extract::State;
use axum::http::{HeaderMap, StatusCode};
use axum::response::sse::{Event, KeepAlive, Sse};
use axum::response::{IntoResponse, Response};
use serde_json::json;
use tokio_stream::StreamExt;
use tokio_stream::wrappers::BroadcastStream;
use tracing::warn;

use crate::middleware::extract_client_ip;
use crate::state::{AppState, StreamEvent};

/// GET /api/v1/events/stream
pub async fn stream_events(State(state): State<AppState>, headers: HeaderMap) -> Response {
    let client_ip = extract_client_ip(&headers).unwrap_or_else(|| "unknown".to_string());
    let Some(guard) = state.sse_limiter.try_acquire(client_ip) else {
        return (
            StatusCode::TOO_MANY_REQUESTS,
            Json(json!({ "error": "too many concurrent SSE connections" })),
        )
            .into_response();
    };

    let rx = state.events.subscribe();
    let stream = BroadcastStream::new(rx).filter_map(move |item| {
        let _keep_slot_alive = &guard;
        match item {
            Ok(event) => encode_event(&event),
            Err(err) => {
                warn!(error = %err, "SSE subscriber lagged; skipping dropped messages");
                None
            }
        }
    });

    Sse::new(stream)
        .keep_alive(
            KeepAlive::new()
                .interval(Duration::from_secs(15))
                .text("keep-alive"),
        )
        .into_response()
}

fn encode_event(event: &StreamEvent) -> Option<Result<Event, Infallible>> {
    match serde_json::to_string(event) {
        Ok(json) => Some(Ok(Event::default().event(&event.event_type).data(json))),
        Err(err) => {
            warn!(error = %err, "failed to encode StreamEvent for SSE");
            None
        }
    }
}
