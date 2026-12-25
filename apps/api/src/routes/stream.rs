// apps/api/src/routes/stream.rs
//! Server-Sent Events (SSE) live stream backed by EventBus / Valkey pub/sub.

use std::convert::Infallible;
use std::time::Duration;

use axum::extract::State;
use axum::response::sse::{Event, KeepAlive, Sse};
use tokio_stream::wrappers::BroadcastStream;
use tokio_stream::{Stream, StreamExt};
use tracing::warn;

use crate::state::{AppState, StreamEvent};

/// GET /api/v1/events/stream
pub async fn stream_events(
    State(state): State<AppState>,
) -> Sse<impl Stream<Item = Result<Event, Infallible>>> {
    let rx = state.events.subscribe();
    let stream = BroadcastStream::new(rx).filter_map(|item| match item {
        Ok(event) => encode_event(&event),
        Err(err) => {
            warn!(error = %err, "SSE subscriber lagged; skipping dropped messages");
            None
        }
    });

    Sse::new(stream).keep_alive(
        KeepAlive::new()
            .interval(Duration::from_secs(15))
            .text("keep-alive"),
    )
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
