//! Long-running work: the activity stack, and the heartbeat that keeps it going.

use lightcraft_engine::Session;
use lightcraft_engine::activity::{TaskInfo, Unit};
use serde_json::{Value, json};

/// How hard background work may go.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum Pace {
    /// Start nothing new: the person is drawing, dragging or scrolling, or the device is hot.
    Pause,
    Light,
    Normal,
}

/// What a task's `done` and `total` count.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum TaskUnit {
    Count,
    Bytes,
    Percent,
}

/// One running or waiting job (`docs/background-tasks.md`).
#[derive(Debug, Clone, uniffi::Record)]
pub struct BackgroundTask {
    pub id: u64,
    /// Stable id: `import`, `export`, `previews`, `merge`…
    pub kind: String,
    /// English, to be translated.
    pub label: String,
    pub detail: String,
    pub done: u64,
    /// 0 while the amount of work isn't known.
    pub total: u64,
    pub unit: TaskUnit,
    pub cancellable: bool,
    pub cancelling: bool,
    /// In line behind another task.
    pub waiting: bool,
}

impl From<TaskInfo> for BackgroundTask {
    fn from(t: TaskInfo) -> Self {
        Self {
            id: t.id,
            kind: t.kind.into(),
            label: t.label,
            detail: t.detail,
            done: t.done,
            total: t.total,
            unit: match t.unit {
                Unit::Count => TaskUnit::Count,
                Unit::Bytes => TaskUnit::Bytes,
                Unit::Percent => TaskUnit::Percent,
            },
            cancellable: t.cancellable,
            cancelling: t.cancelling,
            waiting: t.waiting,
        }
    }
}

/// The generations of the pictures background work makes, to notice a new one.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub(crate) struct Pictures {
    denoise: u64,
    defringe: u64,
}

/// What the desktop app does every frame: start waiting tasks and take in what the workers finished.
/// Returns the pictures' generations and whether anything is still going on.
pub(crate) fn pump(s: &mut Session, pace: Pace) -> lightcraft_engine::Result<(Pictures, bool)> {
    let pace = json!({"pace": match pace {
        Pace::Pause => "pause",
        Pace::Light => "light",
        Pace::Normal => "normal",
    }});
    s.start_waiting();
    let denoise = s.execute("denoise.pump", &pace)?;
    let defringe = s.execute("aiDefringe.pump", &json!({}))?;
    let focus = s.execute("focus.pump", &pace)?;
    let faces = s.execute("faces.pump", &pace)?;

    let count = |v: &Value| v.as_u64().unwrap_or(0);
    let pictures = Pictures { denoise: count(&denoise["generation"]), defringe: count(&defringe["generation"]) };
    let busy = denoise["running"].is_object()
        || count(&denoise["queued"]) > 0
        || focus["active"] == true
        || count(&faces["inFlight"]) > 0
        || count(&faces["pendingPhotos"]) > 0
        || faces["ordering"] == true
        || !s.activity.list().is_empty()
        || s.has_waiting();
    Ok((pictures, busy))
}
