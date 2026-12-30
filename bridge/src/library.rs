//! Keeping the library whole through what iPadOS does to an app: a new container path after an update,
//! suspension, low memory, and a catalog that cannot be opened.

use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};

use lightcraft_engine::activity::Cancel;
use lightcraft_engine::catalog::{Op, PhotoId, Source};
use lightcraft_engine::cmd::crop_aspects::CropAspects;
use lightcraft_engine::lightroom_job::{LightroomImport, LightroomJob};
use lightcraft_engine::{EngineError, Selection, Session, guard, memory};
use serde_json::{Value, json};

use crate::import::{ImportFailure, with_progress};
use crate::{Core, CoreError};

/// Holds the library's own path as of its last opening. In the library folder, so it travels with it.
pub(crate) const LAST_PATH: &str = "last-path.txt";

/// A library brought back from a backup, whole and checked, about to take the place of the one that was open.
pub(crate) const RESTORED: &str = "restored";

/// `LightCraft Library (restored)`, beside `LightCraft Library`.
pub(crate) fn beside(dir: &Path, what: &str) -> PathBuf {
    PathBuf::from(format!("{} ({what})", dir.to_string_lossy().trim_end_matches('/')))
}

pub(crate) fn open(dir: &str) -> Result<Session, CoreError> {
    if !Path::new(dir).is_absolute() {
        return Err(CoreError::Library(format!("the library folder must be an absolute path, not `{dir}`")));
    }
    let restored = beside(Path::new(dir), RESTORED);
    if !Path::new(dir).exists() && restored.exists() {
        // the app was killed after a restore put the old library aside
        std::fs::rename(&restored, dir).map_err(|e| CoreError::Library(format!("can't rename {}: {e}", restored.display())))?;
    }
    let mut s = Session::new().with_fs().with_system_clock().with_default_face_models().with_default_slide_templates();
    if cfg!(not(test)) {
        // (tests must not see what a LightCraft installed on this Mac downloaded)
        s = s.with_default_denoise_models().with_default_lens_database();
    }
    s.open_library(dir, false).map_err(failed)?;
    if let Some(now) = s.library.as_ref().map(|l| l.dir.clone()) {
        follow_move(&mut s, &now).map_err(failed)?;
        // (a list that does not read is no reason to keep the library shut)
        if let Some(kept) = std::fs::read(now.join(ASPECTS)).ok().and_then(|b| serde_json::from_slice::<CropAspects>(&b).ok()) {
            s.crop_aspects = kept.sanitized();
        }
    }
    Ok(s)
}

/// The crop tool's own ratios: the engine leaves keeping them to the app.
const ASPECTS: &str = "crop-aspects.json";

pub(crate) fn save_aspects(s: &Session) -> Result<(), EngineError> {
    let Some(library) = &s.library else { return Ok(()) };
    let (file, new) = (library.dir.join(ASPECTS), library.dir.join(format!("{ASPECTS}.new")));
    let text = serde_json::to_vec(&s.crop_aspects).map_err(|e| EngineError::Other(e.to_string()))?;
    std::fs::write(&new, text)
        .and_then(|()| std::fs::rename(&new, &file))
        .map_err(|e| EngineError::Other(format!("can't write {}: {e}", file.display())))
}

/// `chosen`, and what lies in the closed stacks they stand for. A closed stack shows as one photo: were only that one deleted,
/// the next of the stack would take its place. What the filter hides stays: nobody saw it.
fn whole_stacks(s: &Session, chosen: Vec<PhotoId>) -> Vec<PhotoId> {
    let mut all = s.catalog.with_collapsed_stacks(&chosen);
    let chosen: HashSet<_> = chosen.into_iter().collect();
    all.retain(|id| chosen.contains(id) || s.view_matches(*id));
    all
}

/// Run a command. `photo.delete` with `stacks` takes closed stacks whole. One that names its photos works on those, also while no photo is selected: many of the engine's commands
/// refuse to start without a selection, whatever photos they were given.
pub(crate) fn execute(s: &mut Session, command: &str, params: &Value) -> Result<Value, EngineError> {
    if command == "photo.delete" && params["stacks"] == true {
        let chosen = s.targets(params)?;
        return execute(s, command, &json!({"ids": whole_stacks(s, chosen).iter().map(|p| p.0).collect::<Vec<_>>()}));
    }
    let named: Vec<PhotoId> = params["ids"].as_array().into_iter().flatten().filter_map(Value::as_u64).map(PhotoId).collect();
    if named.is_empty() || s.selection != Selection::default() || command == "library.select" {
        return s.execute(command, params);
    }
    let lent = Selection { active: named.first().copied(), ids: named };
    s.selection = lent.clone();
    let result = s.execute(command, params);
    // (a command that chose photos itself keeps its choice)
    if s.selection == lent {
        s.selection = Selection::default();
    }
    result
}

fn failed(e: EngineError) -> CoreError {
    match e {
        EngineError::LibraryInUse(why) => CoreError::LibraryInUse(why),
        e => CoreError::Library(e.to_string()),
    }
}

/// The catalog holds absolute paths, and iPadOS gives the app's container a new path when it likes. Point the
/// photos that moved along with the library at where they are now: those in it (its folder can have a new name, too), and
/// those beside it in Documents.
fn follow_move(s: &mut Session, now: &Path) -> Result<(), EngineError> {
    let record = now.join(LAST_PATH);
    let before = match std::fs::read_to_string(&record) {
        Ok(path) => PathBuf::from(path),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => now.to_path_buf(),
        Err(e) => return Err(EngineError::Other(format!("can't read {}: {e}", record.display()))),
    };
    if before != now
        && let (Some(from), Some(to)) = (before.parent(), now.parent())
    {
        relink(s, &[(&before, now), (from, to)])?;
    }
    if before != now || !record.exists() {
        // written last: a crash before this only repeats the step
        let new = now.join(format!("{LAST_PATH}.new"));
        std::fs::write(&new, now.to_string_lossy().as_bytes())
            .and_then(|()| std::fs::rename(&new, &record))
            .map_err(|e| EngineError::Other(format!("can't write {}: {e}", record.display())))?;
    }
    Ok(())
}

/// `moves`: folders and where they are now; the first that holds a photo counts.
fn relink(s: &mut Session, moves: &[(&Path, &Path)]) -> Result<(), EngineError> {
    let mut ops: Vec<Op> = s
        .catalog
        .photos()
        .filter_map(|p| {
            let Source::File { path } = &p.source else { return None };
            let old = Path::new(path);
            let new = moves.iter().find_map(|(from, to)| Some(to.join(old.strip_prefix(from).ok()?)))?;
            // (still at the old path only: it did not move along)
            (new != old && (new.exists() || !old.exists())).then(|| Op::Relink {
                id: p.id,
                file_name: p.file_name.clone(),
                source: Source::File { path: new.to_string_lossy().into_owned() },
                format: None,
                kind: None,
            })
        })
        .collect();
    for (from, to) in moves {
        ops.extend(s.catalog.folder_records_located(&from.to_string_lossy(), &to.to_string_lossy()));
    }
    if ops.is_empty() {
        return Ok(());
    }
    s.commit("Follow Library", Op::Batch { ops })?;
    // nothing the person did, so nothing to undo
    s.undo.clear();
    s.persist()?;
    s.flush_log()
}

/// Everything on disk, for an app that may never run again.
pub(crate) fn save_all(s: &mut Session) -> Result<(), CoreError> {
    let saved = s.end_interaction().and_then(|()| s.persist()).and_then(|()| s.flush_log());
    s.save_view();
    saved.map_err(|e| CoreError::Library(e.to_string()))?;
    match s.unsaved() {
        Some((_, why)) => Err(CoreError::Library(format!("Some changes are not saved yet: {why}"))),
        None => Ok(()),
    }
}

/// Drop what can be made again.
pub(crate) fn free_memory(s: &mut Session) {
    let budget = memory::budget();
    s.set_memory_budget(0); // the engine's minimum
    s.set_memory_budget(budget);
    crate::recycle_again();
    memory::release();
}

/// Rename the library folder `dir`, which cannot be opened, so that a new one can take its place. Nothing is
/// deleted. Returns the new path.
#[uniffi::export]
pub fn set_library_aside(dir: String) -> Result<String, CoreError> {
    let failed = |e: std::io::Error| CoreError::Library(format!("can't rename {dir}: {e}"));
    let free = (1..1000).map(|n| format!("{} (set aside {n})", dir.trim_end_matches('/'))).find(|p| !Path::new(p).exists());
    let aside = free.ok_or_else(|| failed(std::io::ErrorKind::AlreadyExists.into()))?;
    std::fs::rename(&dir, &aside).map_err(failed)?;
    Ok(aside)
}

/// The engine's demo library, with what it lacks: places (two towns close together, one far away, and photos without any),
/// two people and a face without a name.
pub(crate) fn demo() -> Session {
    let mut s = Session::with_demo();
    let photos: Vec<_> = s.catalog.photos().map(|p| (p.id, p.meta.clone())).collect();
    for (i, (id, mut meta)) in photos.into_iter().enumerate() {
        let (lat, lon) = [(46.62, 8.04), (46.60, 7.91), (59.91, 10.75)][i % 3];
        meta.gps = (i % 5 != 4).then_some((lat + i as f64 * 0.0011, lon + i as f64 * 0.0013));
        let face = |x: f64, name: Option<&str>| json!({"rect": {"x0": x, "y0": 0.35, "x1": x + 0.2, "y1": 0.65}, "kind": "Face", "name": name});
        let faces = match i {
            0 => json!([face(0.2, Some("Ada")), face(0.6, None)]),
            1 => json!([face(0.4, Some("Berta"))]),
            3 => json!([face(0.3, Some("Ada"))]),
            _ => json!([]),
        };
        meta.regions = serde_json::from_value(faces).unwrap_or_default();
        // (as the demo is made: no undo step)
        let _ = s.catalog.apply(Op::SetMeta { id, meta: Box::new(meta) });
    }
    s
}

/// What came over from another app's catalog.
#[derive(Debug, Clone, Default, PartialEq, Eq, uniffi::Record)]
pub struct CatalogSummary {
    /// Photos of the catalog that are in the library now.
    pub photos: u64,
    /// Of these the ones that were not in it before.
    pub added: u64,
    pub albums: u64,
    /// Photos whose edits here were kept.
    pub kept_edits: u64,
    /// Where the catalog says originals are that cannot be reached. Their photos are in the library, to be found later.
    pub missing: Vec<String>,
    pub failed: Vec<ImportFailure>,
    pub warnings: Vec<String>,
    /// Photos with a setting that LightCraft has nothing like.
    pub partly_edited: u64,
    /// What was read before is there; importing again goes on.
    pub cancelled: bool,
}

impl CatalogSummary {
    fn of(report: &Value) -> Self {
        let number = |key: &str| report[key].as_u64().unwrap_or_default();
        let size = |v: &Value| v.as_array().map_or_else(|| v.as_object().map_or(0, serde_json::Map::len), Vec::len) as u64;
        let texts =
            |key: &str| report[key].as_array().into_iter().flatten().map(|v| v.as_str().map_or_else(|| v.to_string(), str::to_owned)).collect();
        let failed = report["failed"]
            .as_array()
            .into_iter()
            .flatten()
            .map(|f| ImportFailure { path: f[0].as_str().unwrap_or_default().into(), reason: f[1].as_str().unwrap_or_default().into() });
        Self {
            photos: number("photos"),
            added: number("imported"),
            albums: number("collections"),
            kept_edits: number("preservedExistingEdits"),
            missing: texts("missing"),
            failed: failed.collect(),
            warnings: texts("warnings"),
            partly_edited: size(&report["unmapped"]),
            cancelled: report["cancelled"] == true,
        }
    }
}

#[uniffi::export]
impl Core {
    /// Add the photos of a Lightroom catalog (`.lrcat`, or a backup of one, `.zip`) with their ratings, keywords, collections
    /// and edits. The originals stay where they are, and the catalog is only read. `replace_edits`: also of photos the library has
    /// and that were edited here. Give it a thread of its own; everything else goes on meanwhile. Cancel it through its task.
    pub fn import_catalog(&self, path: String, replace_edits: bool) -> Result<CatalogSummary, CoreError> {
        let failed = |e: EngineError| CoreError::Command(e.to_string());
        let cancel = Arc::new(AtomicBool::new(false));
        let (mut job, task) = {
            let mut s = self.lock();
            if s.activity.any_of(&["import", "restore"]) {
                return Err(CoreError::Command("Another import is still running.".into()));
            }
            let job = LightroomJob::new(&mut s, path.into(), replace_edits).map_err(failed)?;
            (job, s.activity.start("import", "Reading catalog", Cancel::Flag(cancel.clone())))
        };
        let progress = job.progress();
        with_progress(
            &task,
            || ((progress.fraction() * 1000.0) as usize, 1000),
            || {
                guard::catch("the catalog import", || {
                    let start = job.start(&cancel)?;
                    let mut import = LightroomImport::begin(&self.lock(), start)?;
                    let mut stopped = None;
                    while let Some(batch) = job.next_batch(&cancel) {
                        let index = batch.and_then(|batch| {
                            self.change(|s| {
                                let selection = s.selection.clone();
                                let mut index = None;
                                let added = s.execute_fn("library.importLightroom", |s| {
                                    index = import.commit(s, batch)?;
                                    Ok(Value::Null)
                                });
                                s.selection = selection;
                                // (the index names photos that must be on disk before it)
                                (
                                    added
                                        .and_then(|_| if index.is_some() { s.persist().and_then(|()| s.flush_log()) } else { Ok(()) })
                                        .map(|()| index),
                                    None,
                                )
                            })
                        });
                        match index {
                            Ok(Some(index)) => index.finish()?,
                            Ok(None) => {}
                            Err(e) => {
                                stopped = Some(e);
                                break;
                            }
                        }
                    }
                    let cancelled = cancel.load(Ordering::Relaxed);
                    task.set_cancellable(false);
                    // (what was added stays also after an error, as one undo step)
                    let complete = stopped.is_none() && !cancelled;
                    let mut index = None;
                    let report = self.change(|s| {
                        let report = s.execute_fn("library.importLightroom", |s| {
                            let done = import.finish(s, complete)?;
                            index = Some(done.finalization);
                            Ok(done.report)
                        });
                        let saved = s.persist().and_then(|()| s.flush_log());
                        (saved.and(report), None)
                    })?;
                    if let Some(index) = index {
                        index.finish()?;
                    }
                    match stopped {
                        Some(e) if !cancelled => Err(e),
                        _ => Ok(CatalogSummary::of(&report)),
                    }
                })
            },
        )
        .map_err(CoreError::Command)?
        .map_err(failed)
    }
}
