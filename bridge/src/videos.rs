//! Videos of a card. The engine lists, rates and files videos but its import reads photos only, so they are copied
//! here, with the same options and the same care: a copy is compared with its original before it joins the library.

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicUsize};

use lightcraft_engine::catalog::{MediaKind, Op, Photo, PhotoId, Source};
use lightcraft_engine::cmd::{library::import_batch_done, metadata};
use lightcraft_engine::import::{ImportMode, ImportOptions, ImportReport, file_name, system_clock};
use lightcraft_engine::walk::{Limits, files_in};
use lightcraft_engine::{EngineError, Session};
use serde::Deserialize;

use crate::backup::{CopyError, copy, hash_of};
use crate::import::{ImportFailure, ImportSummary};

const EXTENSIONS: [&str; 12] = ["mp4", "mov", "m4v", "avi", "mts", "m2ts", "3gp", "mkv", "webm", "wmv", "mpg", "mpeg"];

pub(crate) fn is_video(file: &Path) -> bool {
    file.extension().is_some_and(|e| EXTENSIONS.iter().any(|x| e.eq_ignore_ascii_case(x)))
}

/// A video to import, with what the system found in it.
#[derive(Default, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub(crate) struct Video {
    pub(crate) path: String,
    width: u32,
    height: u32,
    /// In seconds.
    duration: Option<f64>,
    /// `YYYY-MM-DDThh:mm:ss`; `None`: the file's date.
    captured: Option<String>,
}

fn file_date(file: &Path) -> Option<String> {
    file.metadata().and_then(|m| m.modified()).ok().and_then(crate::listing::date)
}

/// The videos of the library, by size: only those of the same size can be the same.
fn known(s: &Session) -> Vec<(u64, u64, Option<String>)> {
    s.catalog.photos().filter(|p| p.is_video() && p.in_library()).map(|p| (p.file_size, p.id.0, p.content_hash.clone())).collect()
}

/// The library's photo that is this file.
fn existing(file: &Path, size: u64, known: &[(u64, u64, Option<String>)]) -> Option<u64> {
    let mut same = known.iter().filter(|k| k.0 == size && k.2.is_some()).peekable();
    same.peek()?;
    let hash = hash_of(file).ok()?.to_string();
    same.find(|k| k.2.as_ref() == Some(&hash)).map(|k| k.1)
}

/// The videos in `paths` (files and folders).
pub(crate) fn find(paths: &[String], library: Option<&Path>) -> Vec<PathBuf> {
    let mut files: Vec<PathBuf> = Vec::new();
    for path in paths.iter().map(PathBuf::from) {
        if path.is_dir() {
            files.extend(files_in(&path, library, Limits::default(), is_video).files);
        } else if is_video(&path) {
            files.push(path);
        }
    }
    files
}

/// `folder`/`name`, with a number when that is taken.
fn free_name(folder: &Path, name: &str) -> PathBuf {
    let (stem, extension) = name.rsplit_once('.').unwrap_or((name, ""));
    let named = |n: usize| if n == 0 { folder.join(name) } else { folder.join(format!("{stem}-{n}.{extension}")) };
    (0..).map(named).find(|p| p.symlink_metadata().is_err()).unwrap_or_else(|| folder.join(name))
}

/// What a video's import needs from the session, taken before the copying starts.
pub(crate) struct Target {
    known: Vec<(u64, u64, Option<String>)>,
    root: PathBuf,
}

impl Target {
    pub(crate) fn of(s: &Session, options: &ImportOptions) -> Option<Self> {
        let root = options.destination.as_ref().map(PathBuf::from).or_else(|| s.library.as_ref().map(|l| l.originals_dir()))?;
        Some(Self { known: known(s), root })
    }
}

/// A video whose copy is proven good.
pub(crate) struct Copied {
    photo: Box<Photo>,
    from: PathBuf,
}

/// Copy `video`, and make its record. `None`: skipped, `summary` says why. `Err`: no more can be copied.
pub(crate) fn copy_in(
    video: &Video,
    number: usize,
    target: &mut Target,
    options: &ImportOptions,
    cancel: &AtomicBool,
    summary: &mut ImportSummary,
) -> Result<Option<Copied>, String> {
    let from = PathBuf::from(&video.path);
    let fail = |reason: String| ImportFailure { path: video.path.clone(), reason };
    let size = match from.metadata() {
        Ok(m) => m.len(),
        Err(e) => {
            summary.failed.push(fail(e.to_string()));
            return Ok(None);
        }
    };
    if existing(&from, size, &target.known).is_some() {
        summary.duplicates += 1;
        return Ok(None);
    }
    let name = from.file_name().unwrap_or_default().to_string_lossy().into_owned();
    let format = from.extension().unwrap_or_default().to_string_lossy().to_uppercase();
    // (its number comes when it is added)
    let mut photo = Photo::new(PhotoId(0), Source::File { path: video.path.clone() }, &name, &format, video.width, video.height, &system_clock());
    photo.kind = MediaKind::Video;
    photo.file_size = size;
    photo.duration = video.duration.filter(|d| d.is_finite() && *d >= 0.0);
    photo.captured = video.captured.clone().or_else(|| file_date(&from));
    for keyword in &options.keywords {
        if !photo.meta.keywords.contains(keyword) {
            photo.meta.keywords.push(keyword.clone());
        }
    }
    let mut stored = from.clone();
    if options.mode != ImportMode::Add {
        let folders: PathBuf = options.organize.folders_with_event(&photo, &options.event).iter().collect();
        let named = options.rename.as_ref().map_or(name, |t| file_name(t, &photo, options.rename_start + number, &options.event));
        stored = free_name(&target.root.join(&folders), &named);
        let bytes = AtomicUsize::new(0);
        let hash = match copy(&from, &stored, &bytes, cancel) {
            Ok(hash) => hash,
            Err(CopyError::Cancelled) => return Ok(None),
            Err(CopyError::From(why)) => {
                summary.failed.push(fail(why));
                return Ok(None);
            }
            // (the library's drive is full or gone: the next one would not fare better)
            Err(CopyError::To(why)) => return Err(why),
        };
        photo.content_hash = Some(hash.to_string());
        if let Some(backup) = &options.backup {
            let second = free_name(&Path::new(backup).join(&folders), &stored.file_name().unwrap_or_default().to_string_lossy());
            match copy(&from, &second, &bytes, &AtomicBool::new(false)) {
                Ok(again) if again == hash => summary.backed_up += 1,
                Ok(_) => summary.no_backup.push(fail("The two copies differ.".into())),
                Err(CopyError::From(why) | CopyError::To(why)) => summary.no_backup.push(fail(why)),
                Err(CopyError::Cancelled) => summary.no_backup.push(fail("Stopped.".into())),
            }
        }
        photo.file_name = stored.file_name().unwrap_or_default().to_string_lossy().into_owned();
    } else {
        photo.content_hash = hash_of(&from).ok().map(|h| h.to_string());
    }
    target.known.push((size, 0, photo.content_hash.clone()));
    photo.source = Source::File { path: stored.to_string_lossy().into_owned() };
    Ok(Some(Copied { photo: Box::new(photo), from }))
}

impl Copied {
    /// Into the library, and into `album` or a new one. Returns the album.
    pub(crate) fn add(
        mut self,
        s: &mut Session,
        options: &ImportOptions,
        album: Option<u64>,
        new_album: Option<&str>,
        summary: &mut ImportSummary,
    ) -> Result<Option<u64>, EngineError> {
        let id = s.catalog.alloc_photo_id();
        self.photo.id = id;
        if let Some(preset) = options.metadata_preset.as_ref().and_then(|n| s.metadata_presets.iter().find(|m| m.name.eq_ignore_ascii_case(n))) {
            metadata::apply_to(&mut self.photo.meta, &preset.fields);
        }
        let size = self.photo.file_size;
        s.commit("Add Video", Op::AddPhoto { photo: self.photo })?;
        summary.imported.push(id.0);
        let report = import_batch_done(s, ImportReport { imported: vec![id.0], ..Default::default() }, album, new_album)?;
        let from = self.from.to_string_lossy().into_owned();
        let has_backup = options.backup.is_none() || !summary.no_backup.iter().any(|f| f.path == from);
        if options.mode == ImportMode::Move {
            // (safe on disk first; one written to while it was copied stays)
            let removed = if !has_backup {
                Err("It has no second copy.".to_string())
            } else if let Err(e) = s.persist().and_then(|()| s.flush_log()) {
                Err(e.to_string())
            } else if self.from.metadata().is_ok_and(|m| m.len() == size) {
                std::fs::remove_file(&self.from).map_err(|e| e.to_string())
            } else {
                Err("It changed while it was copied.".to_string())
            };
            if let Err(reason) = removed {
                summary.kept.push(ImportFailure { path: from, reason });
            }
        }
        Ok(report["album"].as_u64().or(album))
    }
}
