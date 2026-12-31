//! LightCraft's engine for the iPad app, as a UniFFI object Swift can call.
//!
//! Keep this crate thin. An action goes through [`Core::execute`] with an engine command id; add a typed
//! method only for hot paths (renders, grid rows) and for what JSON cannot carry (pixels, callbacks).
//! Every call blocks: Swift calls it off the main actor.

use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

use lightcraft_engine::catalog::{Catalog, MediaKind, Photo, PhotoId};
use lightcraft_engine::{Session, gpu, memory, undo_label_text};
use serde_json::{Value, json};

mod ahead;
mod backup;
mod changes;
mod curve;
mod develop;
mod export;
mod facets;
mod import;
mod info;
mod library;
mod listing;
mod look;
mod merge;
mod near;
mod original;
mod output;
mod parts;
mod people;
mod proof;
mod scope;
mod segment;
mod server;
mod shelf;
mod storage;
mod surface;
mod sync;
mod tasks;
mod videos;
mod view;

pub use backup::{BackupInfo, BackupSummary, Rescue, RestoreSummary, backup_info};
pub use changes::{ChangeListener, Changes};
pub use curve::point_curve;
pub use develop::{Develop, DevelopControl, EditHistory, FilmChoices, SliderTrack, film_choices};
pub use export::{ExportFailure, ExportSample, ExportSummary};
pub use facets::FacetValue;
pub use import::{Candidate, CandidateState, ImportFailure, ImportReview, ImportSummary, ImportSupply};
pub use info::{InfoField, InfoKeyword, KeywordMarks, PhotoInfo, Place, TrackLine};
pub use library::{CatalogSummary, set_library_aside};
pub use listing::{ListedFile, can_import};
pub use look::{Look, PresetGroups};
pub use original::MemoryMeter;
pub use output::{Slide, SlideMotion, name_example, slide_motion};
pub use people::{FaceBox, Person};
pub use proof::{ProofProfile, SoftProof};
pub use segment::{Coverage, FoundKind};
pub use server::{PhotoServer, ServerAlbum, ServerError, ServerPage, ServerPhoto};
pub use storage::DrivePhoto;
pub use surface::{Frame, FrameSource, ViewFrame};
pub use sync::{SyncPhoto, SyncStamps, default_settings, engine_version};
pub use tasks::{BackgroundTask, Pace, TaskUnit};
pub use view::{MaskView, Overlay, Part, PhotoMap, PhotoSpace, Position, RenderedView, ViewRequest};

uniffi::setup_scaffolding!();

#[derive(Debug, thiserror::Error, uniffi::Error)]
#[uniffi(flat_error)]
pub enum CoreError {
    #[error("{0}")]
    Library(String),
    /// Another copy of the app has it open: trying again later can help.
    #[error("{0}")]
    LibraryInUse(String),
    #[error("{0}")]
    Command(String),
    #[error("{0}")]
    Render(String),
    #[error("no photo {0}")]
    NoPhoto(u64),
}

/// 8-bit sRGB pixels, `width * height * 4` bytes of RGBA.
#[derive(Debug, Clone, uniffi::Record)]
pub struct Pixels {
    pub width: u32,
    pub height: u32,
    pub rgba: Vec<u8>,
}

/// What a grid cell needs, without a JSON round trip per photo.
#[derive(Debug, Clone, uniffi::Record)]
pub struct GridPhoto {
    pub id: u64,
    pub name: String,
    pub width: u32,
    pub height: u32,
    pub raw: bool,
    pub video: bool,
    pub edited: bool,
    /// 0 to 5.
    pub rating: u8,
    pub flag: Flag,
    /// `red`, `yellow`, `green`, `blue` or `purple`.
    pub label: Option<String>,
    /// `YYYY-MM-DDThh:mm:ss`, local time of the camera.
    pub captured: Option<String>,
    pub stack: Option<StackPlace>,
    /// The burst of look-alike shots culling found it in.
    pub burst: Option<u32>,
}

/// Which stack a photo is in, and where in it.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct StackPlace {
    pub id: u64,
    /// 1: the top one, the only one shown while the stack is closed.
    pub position: u32,
    pub count: u32,
    pub open: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum Flag {
    None,
    Pick,
    Reject,
}

impl GridPhoto {
    fn of(p: &Photo, catalog: &Catalog) -> Self {
        Self {
            id: p.id.0,
            name: p.copy_name.clone().unwrap_or_else(|| p.file_name.clone()),
            width: p.width,
            height: p.height,
            raw: p.kind == MediaKind::Raw,
            video: p.kind == MediaKind::Video,
            edited: p.is_edited(),
            rating: p.rating,
            flag: match p.flag {
                lightcraft_engine::catalog::Flag::None => Flag::None,
                lightcraft_engine::catalog::Flag::Pick => Flag::Pick,
                lightcraft_engine::catalog::Flag::Reject => Flag::Reject,
            },
            label: p.label.map(develop::id_of),
            captured: p.captured.clone(),
            stack: catalog.stack_of(p.id).and_then(|stack| {
                Some(StackPlace {
                    id: stack.id.0,
                    position: stack.position(p.id)? as u32 + 1,
                    count: stack.photos.len() as u32,
                    open: !stack.collapsed,
                })
            }),
            burst: p.analysis.and_then(|a| a.group),
        }
    }
}

/// One open library and everything done to it. One per process: the library folder is locked while open.
#[derive(uniffi::Object)]
pub struct Core {
    session: Mutex<Session>,
    /// Lock order: `session` before `watch`.
    watch: Mutex<Option<Watch>>,
    stages: view::Stages,
    original: original::Original,
    meter: Mutex<Option<Arc<dyn MemoryMeter>>>,
    /// Of a library that is not on disk.
    brackets: Mutex<merge::BracketEdits>,
}

struct Watch {
    listener: Arc<dyn ChangeListener>,
    seen: changes::Seen,
    pictures: tasks::Pictures,
}

impl Core {
    fn new(session: Session) -> Arc<Self> {
        surface::offer_device();
        Arc::new(Self {
            session: Mutex::new(session),
            watch: Mutex::new(None),
            stages: view::Stages::default(),
            original: original::Original::default(),
            meter: Mutex::default(),
            brackets: Mutex::default(),
        })
    }

    /// Run `f` on the session, then tell the listener what it changed, with no lock held.
    fn change<T>(&self, f: impl FnOnce(&mut Session) -> (T, Option<tasks::Pictures>)) -> T {
        let mut session = self.lock();
        let (result, pictures) = f(&mut session);
        let news = self.watch.lock().unwrap_or_else(PoisonError::into_inner).as_mut().and_then(|w| {
            let mut changes = w.seen.update(&mut session);
            if let Some(p) = pictures {
                changes.renders = p != w.pictures;
                w.pictures = p;
            }
            (changes != Changes::default()).then(|| (w.listener.clone(), changes))
        });
        drop(session);
        if let Some((listener, changes)) = news {
            listener.changed(changes);
        }
        result
    }

    /// Tell the listener about something other than a command's changes.
    fn tell(&self, changes: Changes) {
        let mut session = self.lock();
        let listener = self.watch.lock().unwrap_or_else(PoisonError::into_inner).as_mut().map(|w| {
            w.seen = changes::Seen::of(&mut session);
            w.listener.clone()
        });
        drop(session);
        if let Some(listener) = listener {
            listener.changed(changes);
        }
    }

    fn run(&self, command: &str, params: &Value) -> Result<Value, CoreError> {
        // (a failed command can have changed something before it failed)
        self.change(|s| {
            let done = library::execute(s, command, params);
            let kept = if command.starts_with("crop.customAspect.") || command.starts_with("crop.builtinAspect.") {
                library::save_aspects(s)
            } else {
                Ok(())
            };
            (done.and_then(|v| kept.map(|()| v)), None)
        })
        .map_err(|e| CoreError::Command(e.to_string()))
    }

    fn lock(&self) -> MutexGuard<'_, Session> {
        self.session.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

/// What [`recycle`] chose, for when the engine's memory is set anew. 0: nothing yet.
static RECYCLED: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

/// Let the GPU use its buffers again for a third of the `available` memory. With less, which is the engine's own choice, a large picture gives
/// back buffers the GPU still works with and takes new ones instead, which adds up to several times what it needs.
pub(crate) fn recycle(available: u64) {
    RECYCLED.store((available / 3).min(2 << 30), std::sync::atomic::Ordering::Relaxed);
    recycle_again();
}

/// The engine makes its own choice again whenever its memory is set.
pub(crate) fn recycle_again() {
    let bytes = RECYCLED.load(std::sync::atomic::Ordering::Relaxed);
    if bytes > 0 {
        gpu::set_pool_limit(bytes);
    }
}

#[uniffi::export]
impl Core {
    /// The generated demo library, in memory: nothing is saved. For previews and UI tests.
    #[uniffi::constructor]
    pub fn demo() -> Arc<Self> {
        Self::new(library::demo().with_fs().with_system_clock())
    }

    /// Open the library in the folder `dir` (absolute), creating it if needed.
    #[uniffi::constructor]
    pub fn open(dir: String) -> Result<Arc<Self>, CoreError> {
        Ok(Self::new(library::open(&dir)?))
    }

    /// Call when the app goes to the background: ends a drag and returns once every change is on disk.
    pub fn save_all(&self) -> Result<(), CoreError> {
        self.change(|s| (library::save_all(s), None))
    }

    /// Call on a memory warning: empties the caches.
    pub fn free_memory(&self) {
        self.free_stages();
        library::free_memory(&mut self.lock());
    }

    /// Let go of what only the next slider step needs: the editor was closed, or the app goes to the background.
    pub fn free_stages(&self) {
        self.original.clear();
        self.stages.clear();
    }

    /// Ask `meter` before something large is loaded.
    pub fn measure_memory(&self, meter: Arc<dyn MemoryMeter>) {
        *self.meter.lock().unwrap_or_else(PoisonError::into_inner) = Some(meter);
    }

    /// Most of what the engine may keep in memory. Its own guess, a quarter of the memory, does not know iPadOS and assumes a
    /// large machine there. `available`: what the system lets this app have.
    pub fn limit_memory(&self, physical: u64, available: u64) {
        let bytes = |v: u64| usize::try_from(v).unwrap_or(usize::MAX);
        let most = memory::default_budget().min(bytes(physical) / 4);
        self.lock().set_memory_budget(if available == 0 { most } else { most.min(bytes(available) / 3) });
        recycle(if available == 0 { physical / 2 } else { available });
    }

    /// What opening the library had to repair or could not read, in words for the person. Each is told once.
    pub fn notices(&self) -> Vec<String> {
        self.lock().take_library_warnings()
    }

    /// Run an engine command (the ids and parameters of `docs/control-protocol.md`). `params` is a JSON
    /// object, or empty for none; the result is JSON.
    pub fn execute(&self, command: String, params: String) -> Result<String, CoreError> {
        let params = if params.is_empty() {
            Value::Null
        } else {
            serde_json::from_str(&params).map_err(|e| CoreError::Command(format!("{command}: bad JSON parameters: {e}")))?
        };
        self.run(&command, &params).map(|v| v.to_string())
    }

    /// Tell `listener` what every command and tick changes from now on. Replaces the listener before it.
    pub fn listen(&self, listener: Arc<dyn ChangeListener>) {
        let mut session = self.lock();
        let on_activity = listener.clone();
        session.activity.set_wake(move || on_activity.activity_changed());
        let watch = Watch { listener, seen: changes::Seen::of(&mut session), pictures: tasks::Pictures::default() };
        *self.watch.lock().unwrap_or_else(PoisonError::into_inner) = Some(watch);
    }

    /// Keep background work going: starts waiting tasks and takes in finished work. Call it about four times a
    /// second while it returns `true`, else every second or two.
    pub fn tick(&self, pace: Pace) -> Result<bool, CoreError> {
        if self.stages.rest(std::time::Instant::now()) {
            self.original.clear();
        }
        self.change(|s| match tasks::pump(s, pace) {
            Ok((pictures, busy)) => (Ok(busy), Some(pictures)),
            Err(e) => (Err(CoreError::Command(e.to_string())), None),
        })
    }

    /// Running and waiting background tasks. Progress changes without an event: ask again while there are any.
    pub fn tasks(&self) -> Vec<BackgroundTask> {
        self.lock().activity.list().into_iter().map(Into::into).collect()
    }

    /// Ask a task to stop; it does so at its next check. `false` when it already ended.
    pub fn cancel_task(&self, id: u64) -> bool {
        self.lock().activity.cancel(id).is_ok()
    }

    /// The active photo's develop panel, or `None` without an active photo.
    pub fn develop(&self) -> Option<Develop> {
        develop::develop(&self.lock())
    }

    /// Move a slider of [`Core::develop`]. For a drag, wrap the calls in `develop.beginInteraction` and
    /// `develop.endInteraction`, which make it one undo step.
    pub fn set_control(&self, id: String, value: f64) -> Result<(), CoreError> {
        let (control, value) = develop::engine_control(&id, value);
        self.run("develop.set", &json!({"control": control, "value": value})).map(drop)
    }

    pub fn reset_control(&self, id: String) -> Result<(), CoreError> {
        let (control, _) = develop::engine_control(&id, 0.0);
        self.run("develop.resetControl", &json!({"control": control})).map(drop)
    }

    pub fn history(&self) -> EditHistory {
        let s = self.lock();
        let label = |u: &lightcraft_engine::UndoEntry| undo_label_text(&u.label).to_owned();
        EditHistory { undo: s.undo.last().map(label), redo: s.redo.last().map(label) }
    }

    /// The photos of the current view (source, filter, sort), in order.
    pub fn grid(&self) -> Vec<GridPhoto> {
        let mut s = self.lock();
        let (_, ids) = s.visible_shared();
        ids.iter().filter_map(|id| s.catalog.photo(*id)).map(|p| GridPhoto::of(p, &s.catalog)).collect()
    }

    /// These photos as [`Core::grid`] has them: after an edit, which leaves the view and its order as they were.
    pub fn grid_photos(&self, ids: Vec<u64>) -> Vec<GridPhoto> {
        let s = self.lock();
        ids.iter().filter_map(|id| s.catalog.photo(PhotoId(*id))).map(|p| GridPhoto::of(p, &s.catalog)).collect()
    }

    /// A photo's thumbnail with its current edits, from the thumbnail cache when it has one.
    pub fn thumbnail(&self, id: u64, long_edge: u32) -> Result<Pixels, CoreError> {
        let job = self.lock().thumb_job(PhotoId(id), long_edge as usize).ok_or(CoreError::NoPhoto(id))?;
        // not under the lock: commands go on while this decodes
        self.finish(memory::in_background(|| job.run()))
    }

    /// The editor's view of a photo, fitting `max_width` x `max_height`. `draft`: faster, for slider drags.
    pub fn loupe(&self, id: u64, max_width: u32, max_height: u32, draft: bool) -> Result<Pixels, CoreError> {
        let job = self.lock().loupe_job(PhotoId(id), max_width.max(1) as usize, max_height.max(1) as usize, true).ok_or(CoreError::NoPhoto(id))?;
        let job = if draft { job.draft() } else { job };
        self.finish(job.run())
    }
}

impl Core {
    /// Keep what the render decoded, and hand its pixels over.
    fn finish(&self, result: lightcraft_engine::media::RenderResult) -> Result<Pixels, CoreError> {
        self.lock().accept(&result);
        let image = result.rendered.map_err(CoreError::Render)?.image;
        Ok(Pixels { width: image.width as u32, height: image.height as u32, rgba: image.data.into_flattened() })
    }
}

#[cfg(test)]
mod tests;
#[cfg(test)]
mod tests_data;
#[cfg(test)]
mod tests_edit;
#[cfg(test)]
mod tests_inout;
#[cfg(test)]
mod tests_shell;
