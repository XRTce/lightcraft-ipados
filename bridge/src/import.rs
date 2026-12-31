//! Importing without holding the engine: files are read and copied on the caller's thread, and each batch joins
//! the library as soon as it is safe, so photos can be looked at and edited while a card is still being read.

use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::time::Duration;

use lightcraft_engine::activity::{Cancel, TaskGuard};
use lightcraft_engine::cmd::library::{import_batch_done, import_params};
use lightcraft_engine::import::{ImportCleanup, ImportJob, batch_size, commit_batch, expand_report};
use lightcraft_engine::walk::Limits;
use lightcraft_engine::{Session, UndoEntry, guard, memory};
use serde_json::Value;

use crate::listing::{self, ListedFile};
use crate::{Core, CoreError, Pixels, videos};

/// How often a running import's progress is brought up to date.
const PROGRESS_EVERY: Duration = Duration::from_millis(200);

/// Why a file of a card is not simply new.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum CandidateState {
    New,
    /// The library has it already, as photo `existing`; `None`: an earlier file of this list has the same content.
    Duplicate {
        existing: Option<u64>,
    },
    Unreadable {
        reason: String,
    },
}

/// A file an import would add.
#[derive(Debug, Clone, uniffi::Record)]
pub struct Candidate {
    pub path: String,
    pub name: String,
    pub format: String,
    pub raw: bool,
    pub video: bool,
    pub width: u32,
    pub height: u32,
    pub bytes: u64,
    /// `YYYY-MM-DDThh:mm:ss`, local time of the camera.
    pub captured: Option<String>,
    pub state: CandidateState,
}

/// What a card or folder holds, before anything is imported.
#[derive(uniffi::Object)]
pub struct ImportReview {
    /// Videos come last; they have no picture here (the system reads them).
    candidates: Vec<Candidate>,
    incomplete: bool,
}

#[uniffi::export]
impl ImportReview {
    pub fn candidates(&self) -> Vec<Candidate> {
        self.candidates.clone()
    }

    /// Some folders could not be read, or there were too many files: there may be more photos.
    pub fn incomplete(&self) -> bool {
        self.incomplete
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ImportFailure {
    pub path: String,
    pub reason: String,
}

/// What an import did. Whatever stopped it, the photos in `imported` are safely in the library.
#[derive(Debug, Clone, Default, PartialEq, Eq, uniffi::Record)]
pub struct ImportSummary {
    pub imported: Vec<u64>,
    /// Brought back from Recently Deleted instead of imported again.
    pub restored: Vec<u64>,
    /// Files the library had already.
    pub duplicates: u64,
    pub failed: Vec<ImportFailure>,
    /// Second copies that were made and compared with their original.
    pub backed_up: u64,
    /// Imported, but without the second copy that was asked for.
    pub no_backup: Vec<ImportFailure>,
    /// Imported, but the original was not removed from the source as asked: its copies were not all proven good.
    pub kept: Vec<ImportFailure>,
    pub cancelled: bool,
    /// The album the photos went to.
    #[uniffi(default = None)]
    pub album: Option<u64>,
    /// Why the import ended before its last file.
    pub stopped: Option<String>,
}

impl ImportSummary {
    fn add(&mut self, report: &Value) {
        let ids = |key: &str| report[key].as_array().into_iter().flatten().filter_map(Value::as_u64).collect::<Vec<_>>();
        self.imported.extend(ids("imported"));
        self.restored.extend(ids("restored"));
        self.duplicates += report["duplicates"].as_array().map_or(0, |d| d.len() as u64);
        for f in report["failed"].as_array().into_iter().flatten() {
            self.failed.push(failure(&f[0], &f[1]));
        }
        self.backed_up += report["backups"].as_array().map_or(0, |b| b.len() as u64);
        for (key, list) in [("backupFailed", &mut self.no_backup), ("kept", &mut self.kept)] {
            list.extend(report[key].as_array().into_iter().flatten().map(|f| failure(&f["path"], &f["reason"])));
        }
    }
}

fn failure(path: &Value, reason: &Value) -> ImportFailure {
    ImportFailure { path: path.as_str().unwrap_or_default().into(), reason: reason.as_str().unwrap_or_default().into() }
}

/// Brings the files of an import that are not on this iPad when it starts: those of a camera. Called on the import's
/// thread, which waits; never call [`Core`] from inside.
#[uniffi::export(with_foreign)]
pub trait ImportSupply: Send + Sync {
    /// Put the file at `path`, whole. Returns why that is not possible.
    fn bring(&self, path: String) -> Option<String>;
    /// `{path, width, height, duration, captured?}` of a video that was brought.
    fn video(&self, path: String) -> String;
}

/// Files brought before the next batch joins the library: few, so the first photos are there soon.
const BROUGHT_AT_ONCE: usize = 4;

/// Run `work` while `progress` (done, total) is passed on to `task`.
pub(crate) fn with_progress<T>(task: &TaskGuard, progress: impl Fn() -> (usize, usize) + Send, work: impl FnOnce() -> T) -> T {
    let (stop, stopped) = std::sync::mpsc::channel::<()>();
    let handle = task.handle();
    std::thread::scope(|threads| {
        threads.spawn(move || {
            loop {
                let (done, total) = progress();
                handle.progress(done as u64, total as u64);
                // (an error other than the time-out: `stop` is gone, the work is over)
                if stopped.recv_timeout(PROGRESS_EVERY) != Err(std::sync::mpsc::RecvTimeoutError::Timeout) {
                    break;
                }
            }
        });
        let result = work();
        drop(stop);
        result
    })
}

#[uniffi::export]
impl Core {
    /// List the photos and videos in `paths` (files and folders) and which of them the library seems to have. No file is
    /// opened: contents are compared when the chosen ones are imported.
    pub fn review_import(&self, paths: Vec<String>) -> Result<Arc<ImportReview>, CoreError> {
        let skip = self.lock().library.as_ref().map(|l| l.dir.clone());
        let found = guard::catch("the import review", || expand_report(&paths, skip.as_deref(), Limits::default())).map_err(CoreError::Command)?;
        // (a video named by itself is among the photos: the engine tries whatever it is given)
        let photos = found.files.into_iter().map(PathBuf::from).filter(|f| !videos::is_video(f));
        let mut unreadable = Vec::new();
        let files: Vec<ListedFile> = photos
            .chain(videos::find(&paths, skip.as_deref()))
            .map(|file| {
                let (bytes, taken, problem) = match file.metadata() {
                    Ok(m) => (m.len(), m.modified().ok().and_then(listing::date), (m.len() == 0).then(|| "It is empty.".to_owned())),
                    Err(e) => (0, None, Some(e.to_string())),
                };
                unreadable.push(problem);
                ListedFile { path: file.to_string_lossy().into_owned(), bytes, taken }
            })
            .collect();
        let mut candidates = self.look_up(files);
        for (candidate, problem) in candidates.iter_mut().zip(unreadable) {
            if let Some(reason) = problem {
                candidate.state = CandidateState::Unreadable { reason };
            }
        }
        Ok(Arc::new(ImportReview { incomplete: found.truncated || found.unreadable > 0 || found.inaccessible > 0, candidates }))
    }

    /// The same for files a camera lists.
    pub fn look_up(&self, files: Vec<ListedFile>) -> Vec<Candidate> {
        let library = listing::Library::of(&self.lock(), &files);
        listing::candidates(&files, &library)
    }

    /// The picture of candidate `index` of `review`: a raw's embedded preview, of which only that part of the file is
    /// read where its header says where it is, or a small render.
    pub fn candidate_thumbnail(&self, review: &ImportReview, index: u32, long_edge: u32) -> Result<Pixels, CoreError> {
        let candidate = review.candidates.get(index as usize).ok_or(CoreError::NoPhoto(index.into()))?;
        let job = self
            .lock()
            .candidate_thumb_job(&listing::unread(candidate), long_edge as usize, index.into())
            .ok_or_else(|| CoreError::Render(candidate.name.clone()))?;
        let image = memory::in_background(|| job.run()).rendered.map_err(CoreError::Render)?.image;
        Ok(Pixels { width: image.width as u32, height: image.height as u32, rgba: image.data.into_flattened() })
    }

    /// Import photos: `params` are those of the `library.import` command. Returns when the last file is done, so
    /// give it a thread of its own; everything else goes on meanwhile. Cancel it through its task. One at a time.
    /// The selection stays. Videos are listed apart, as `videos: [{path, width, height, duration, captured?}]`.
    /// `quiet: true`: photos the sync brings. They are no undo step, as the person did not add them.
    /// `source`: brings the files, which are not there yet.
    pub fn import_photos(&self, params: String, source: Option<Arc<dyn ImportSupply>>) -> Result<ImportSummary, CoreError> {
        let failed = |e: lightcraft_engine::EngineError| CoreError::Command(e.to_string());
        let params: Value = serde_json::from_str(&params).map_err(|e| CoreError::Command(format!("bad import parameters: {e}")))?;
        let clips: Vec<videos::Video> = match params.get("videos") {
            Some(list) => serde_json::from_value(list.clone()).map_err(|e| CoreError::Command(format!("bad import parameters: {e}")))?,
            None => Vec::new(),
        };
        let quiet = params["quiet"] == true;
        let cancel = Arc::new(AtomicBool::new(false));

        let (request, mut job, task, first_commit, target) = {
            let mut s = self.lock();
            if s.activity.any_of(&["import"]) {
                return Err(CoreError::Command("Another import is still running.".into()));
            }
            let request = import_params(&s, &params).map_err(failed)?;
            let job = ImportJob::new(&mut s, request.opts.clone()).map_err(failed)?;
            let task = s.activity.start("import", "Importing", Cancel::Flag(cancel.clone()));
            let target = videos::Target::of(&s, &request.opts);
            (request, job, task, s.commits(), target)
        };

        let now = job.now().to_owned();
        let (done, total) = (job.done.clone(), job.total.clone());
        let clips_done = AtomicUsize::new(0);
        let counts = || (done.load(Ordering::Relaxed) + clips_done.load(Ordering::Relaxed), total.load(Ordering::Relaxed) + clips.len());
        let mut summary = ImportSummary::default();
        let mut cleanup = ImportCleanup::default();
        let mut album = request.album;
        let mut commits = 0;
        with_progress(&task, counts, || {
            let files = job.expand(&request.paths);
            for batch in files.chunks(if source.is_some() { BROUGHT_AT_ONCE } else { batch_size() }) {
                let named = batch.len();
                let batch = bring(source.as_deref(), batch, &cancel, &mut summary);
                done.fetch_add(named - batch.len(), Ordering::Relaxed);
                if cancel.load(Ordering::Relaxed) {
                    break;
                }
                if batch.is_empty() {
                    continue;
                }
                let prepared = match guard::catch("the import", || job.prepare_files(batch, &cancel)) {
                    Ok(prepared) => prepared,
                    Err(why) => {
                        summary.stopped = Some(why);
                        break;
                    }
                };
                let committed = self.change(|s| {
                    let before = s.commits();
                    let (selection, steps) = (s.selection.clone(), (s.undo.len(), s.redo.clone()));
                    let report = s.execute_fn("library.import", |s| {
                        let report = commit_batch(s, &request.opts, &now, prepared, &mut cleanup)?;
                        import_batch_done(s, report, album, request.album_name.as_deref())
                    });
                    s.selection = selection;
                    if quiet {
                        no_undo_step(s, before, steps);
                    }
                    commits += s.commits() - before;
                    (report, None)
                });
                match committed {
                    Ok(report) => {
                        // (the first batch creates a new album, the others join it)
                        album = report["album"].as_u64().or(album);
                        summary.add(&report);
                    }
                    Err(e) => {
                        summary.stopped = Some(e.to_string());
                        break;
                    }
                }
            }
            let Some(mut target) = target else { return };
            for (number, clip) in clips.iter().enumerate() {
                if summary.stopped.is_some() || cancel.load(Ordering::Relaxed) {
                    break;
                }
                let mut told = None;
                if let Some(source) = &source {
                    if bring(Some(source.as_ref()), std::slice::from_ref(&clip.path), &cancel, &mut summary).is_empty() {
                        clips_done.fetch_add(1, Ordering::Relaxed);
                        continue;
                    }
                    told = serde_json::from_str::<videos::Video>(&source.video(clip.path.clone())).ok().filter(|v| v.path == clip.path);
                }
                let copied = videos::copy_in(told.as_ref().unwrap_or(clip), files.len() + number, &mut target, &request.opts, &cancel, &mut summary);
                let added = copied.map_err(CoreError::Command).and_then(|copied| {
                    let Some(copied) = copied else { return Ok(album) };
                    self.change(|s| {
                        let (before, selection, steps) = (s.commits(), s.selection.clone(), (s.undo.len(), s.redo.clone()));
                        let added = copied.add(s, &request.opts, album, request.album_name.as_deref(), &mut summary);
                        s.selection = selection;
                        if quiet {
                            no_undo_step(s, before, steps);
                        }
                        commits += s.commits() - before;
                        (added.map_err(|e| CoreError::Command(e.to_string())), None)
                    })
                });
                match added {
                    Ok(now) => album = now,
                    Err(e) => summary.stopped = Some(e.to_string()),
                }
                clips_done.fetch_add(1, Ordering::Relaxed);
            }
        });
        summary.cancelled = cancel.load(Ordering::Relaxed);
        summary.album = album;

        task.set_cancellable(false);
        let clean = self.change(|s| {
            if !quiet {
                one_undo_step(s, first_commit, commits, &summary);
            }
            (cleanup.job(s), None)
        });
        if let Some(clean) = clean {
            summary.kept.extend(clean().into_iter().map(|(path, reason)| ImportFailure { path, reason }));
        }
        Ok(summary)
    }
}

/// The files of `batch` that are there, after `source` brought them. The others are told in `summary`.
fn bring(source: Option<&dyn ImportSupply>, batch: &[String], cancel: &AtomicBool, summary: &mut ImportSummary) -> Vec<String> {
    let Some(source) = source else { return batch.to_vec() };
    let mut there = Vec::new();
    for path in batch {
        if cancel.load(Ordering::Relaxed) {
            break;
        }
        match source.bring(path.clone()) {
            None => there.push(path.clone()),
            // (given up because the person stopped the import: not a failure)
            Some(_) if cancel.load(Ordering::Relaxed) => break,
            Some(reason) => summary.failed.push(ImportFailure { path: path.clone(), reason }),
        }
    }
    there
}

/// Take back what was added to the undo steps since `before`: `had` is how many there were, and the redo steps then.
fn no_undo_step(s: &mut Session, before: u64, (undo, redo): (usize, Vec<UndoEntry>)) {
    let new = (s.commits() - before) as usize;
    if new > 0 {
        // (the engine keeps 1000 steps: with more, the oldest went)
        s.undo.truncate(undo.min(1000_usize.saturating_sub(new)));
        s.redo = redo;
    }
}

/// Make the import one undo step, unless the person edited in between: those steps must stay theirs, and the
/// batches then stay steps of their own.
fn one_undo_step(s: &mut Session, first_commit: u64, commits: u64, summary: &ImportSummary) {
    let photos = summary.imported.len() + summary.restored.len();
    if commits > 1 && s.commits() - first_commit == commits {
        s.merge_undo(commits as usize, &format!("Add {photos} Photos"));
    }
}
