//! What a command or a background job changed, so the app refreshes only that.

use std::sync::Arc;

use lightcraft_engine::Session;
use lightcraft_engine::catalog::PhotoId;
use lightcraft_engine::develop::DevelopSettings;

/// Hints, not data: read the new state from [`crate::Core`]. Several may be merged into one refresh.
#[derive(Debug, Clone, Default, PartialEq, Eq, uniffi::Record)]
pub struct Changes {
    /// The photos in view or their order: read `grid` again.
    pub grid: bool,
    /// Photos whose edits or metadata changed, were added or removed: their thumbnails are out of date.
    /// A slider drag lists its photo only once it ends.
    pub photos: Vec<u64>,
    /// Any photo may have changed; `photos` is then empty.
    pub all_photos: bool,
    pub selection: bool,
    /// Which mask of the active photo is chosen: read `library.state` again.
    pub mask: bool,
    /// The active photo, or its develop settings: read `develop` again and render.
    pub develop: bool,
    /// What Undo and Redo would do.
    pub history: bool,
    /// Background work (AI Denoise, AI Defringe) finished a better picture: render again.
    pub renders: bool,
}

/// Told about changes, on whatever thread made them.
#[uniffi::export(with_foreign)]
pub trait ChangeListener: Send + Sync {
    /// After a command or tick that changed something.
    fn changed(&self, changes: Changes);
    /// A background task began, ended or queued. Called while the engine is busy: never call [`crate::Core`]
    /// from inside it, only schedule doing so.
    fn activity_changed(&self);
}

/// The state [`Changes`] are measured against.
pub(crate) struct Seen {
    grid: u64,
    revision: u64,
    selection: (Vec<PhotoId>, Option<PhotoId>),
    /// Holding the `Arc` makes every edit a new allocation, so comparing pointers is enough.
    develop: Option<Arc<DevelopSettings>>,
    history: (u64, usize, usize),
    auto_sync: bool,
    mask: Option<u32>,
}

impl Seen {
    pub(crate) fn of(s: &mut Session) -> Self {
        let active = s.active();
        Self {
            grid: s.visible_shared().0,
            revision: s.catalog.revision,
            selection: (s.selection.ids.clone(), active),
            develop: active.and_then(|id| s.develop_of(id)),
            history: (s.commits(), s.undo.len(), s.redo.len()),
            auto_sync: s.auto_sync,
            mask: s.active_mask,
        }
    }

    /// What changed since, taking the state of `s` as seen.
    pub(crate) fn update(&mut self, s: &mut Session) -> Changes {
        let now = Self::of(s);
        let touched = if now.revision == self.revision { Some(Vec::new()) } else { s.catalog.touched_since(self.revision) };
        let same_develop = match (&now.develop, &self.develop) {
            (Some(a), Some(b)) => Arc::ptr_eq(a, b),
            (None, None) => true,
            _ => false,
        };
        let changes = Changes {
            grid: now.grid != self.grid,
            all_photos: touched.is_none(),
            photos: touched.unwrap_or_default().into_iter().map(|id| id.0).collect(),
            selection: now.selection != self.selection,
            mask: now.mask != self.mask,
            develop: !same_develop || now.auto_sync != self.auto_sync || now.selection.1 != self.selection.1,
            history: now.history != self.history,
            renders: false,
        };
        *self = now;
        changes
    }
}
