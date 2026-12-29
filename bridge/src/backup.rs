//! A copy of the library in a folder the person chooses, and the way back.
//!
//! ```text
//! LightCraft Backup/
//!   backup.json        the last complete backup: which files it consists of, with their hashes
//!   unfinished.jsonl   the files a backup that is not complete has copied so far
//!   1/ 2/ …            the files, under the number of the backup that copied them
//! ```
//!
//! A backup never writes to a file `backup.json` names, and replaces `backup.json` last: an interrupted one leaves
//! the backup before it whole, and the next one goes on from where it stopped.

use std::collections::{HashMap, HashSet};
use std::fs::File;
use std::hash::{BuildHasher, Hasher, RandomState};
use std::io::{self, Read, Write};
use std::path::{Component, Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

use lightcraft_engine::activity::{Activity, Cancel, TaskGuard, Unit};
use lightcraft_engine::catalog::{Source, safe_file};
use lightcraft_engine::{Session, disk_space, guard};
use lightcraft_preview::{Hash128, Hasher128};
use serde::{Deserialize, Serialize};

use crate::import::{ImportFailure, with_progress};
use crate::library::{self, set_library_aside};
use crate::{BackgroundTask, Changes, Core, CoreError};

const FOLDER: &str = "LightCraft Backup";
const MANIFEST: &str = "backup.json";
const UNFINISHED: &str = "unfinished.jsonl";
const FORMAT: &str = "lightcraft-ipad-backup";
/// In the library folder: tells its backups from those of another library.
const LIBRARY_ID: &str = "library-id.txt";
const CATALOG_LOG: &str = "catalog.log";

#[derive(Serialize, Deserialize)]
struct Manifest {
    format: String,
    version: u32,
    number: u64,
    library_id: String,
    /// The library folder's name, which the paths of the files in it start with.
    library: String,
    /// Seconds since 1970.
    created: u64,
    photos: u64,
    files: Vec<Entry>,
}

#[derive(Clone, Serialize, Deserialize)]
struct Entry {
    /// From the folder the library is in, with `/`.
    path: String,
    /// From the backup's folder.
    stored: String,
    size: u64,
    /// Nanoseconds since 1970, of the file in the library.
    modified: u64,
    hash: String,
}

/// What a backup did. Without `cancelled`, the backup is complete but for `failed`.
#[derive(Debug, Clone, Default, PartialEq, Eq, uniffi::Record)]
pub struct BackupSummary {
    pub photos: u64,
    /// New or changed since the last backup.
    pub copied: u64,
    pub bytes: u64,
    /// Photos whose original is on another drive or missing: the backup has their edits only.
    pub without_original: u64,
    /// Files that could not be read. The last backup's copy of them stays.
    pub failed: Vec<ImportFailure>,
    pub cancelled: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct BackupInfo {
    /// Seconds since 1970.
    pub created: u64,
    pub photos: u64,
    pub bytes: u64,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, uniffi::Record)]
pub struct RestoreSummary {
    pub photos: u64,
    /// Originals that are damaged or missing in the backup. Their edits are there.
    pub failed: Vec<ImportFailure>,
    /// Where the library that was open before is now.
    pub set_aside: String,
    /// Nothing has changed.
    pub cancelled: bool,
}

pub(crate) enum CopyError {
    From(String),
    To(String),
    Cancelled,
}

fn error(why: impl Into<String>) -> CoreError {
    CoreError::Library(why.into())
}

fn cannot(what: &str, path: &Path) -> impl FnOnce(io::Error) -> CoreError {
    let what = format!("can't {what} {}", path.display());
    move |e| error(format!("{what}: {e}"))
}

fn stamp(file: &Path) -> io::Result<(u64, u64)> {
    let m = file.metadata()?;
    let modified = m.modified()?.duration_since(UNIX_EPOCH).map_or(0, |d| d.as_nanos() as u64);
    Ok((m.len(), modified))
}

pub(crate) fn hash_of(file: &Path) -> io::Result<Hash128> {
    let (mut file, mut hash, mut buffer) = (File::open(file)?, Hasher128::new(), vec![0; 1 << 20]);
    loop {
        match file.read(&mut buffer)? {
            0 => return Ok(hash.finish()),
            n => hash.update(&buffer[..n]),
        };
    }
}

/// Copy a file, compare the copy with it, and only then give it its name. `done` counts the bytes.
pub(crate) fn copy(from: &Path, to: &Path, done: &AtomicUsize, cancel: &AtomicBool) -> Result<Hash128, CopyError> {
    let unread = |e: io::Error| CopyError::From(e.to_string());
    let unwritten = |e: io::Error| CopyError::To(format!("can't write {}: {e}", to.display()));
    let mut source = File::open(from).map_err(unread)?;
    if let Some(folder) = to.parent() {
        std::fs::create_dir_all(folder).map_err(unwritten)?;
    }
    let (mut hash, mut buffer, mut stopped) = (Hasher128::new(), vec![0; 1 << 20], None);
    let written = safe_file::write_atomic_with(to, &mut |out| {
        loop {
            if cancel.load(Ordering::Relaxed) {
                stopped = Some(CopyError::Cancelled);
                return Err(io::Error::other("cancelled"));
            }
            let n = match source.read(&mut buffer) {
                Ok(0) => return Ok(()),
                Ok(n) => n,
                Err(e) => {
                    stopped = Some(CopyError::From(e.to_string()));
                    return Err(e);
                }
            };
            hash.update(&buffer[..n]);
            out.write_all(&buffer[..n])?;
            done.fetch_add(n, Ordering::Relaxed);
        }
    });
    if let Err(e) = written {
        return Err(stopped.unwrap_or_else(|| unwritten(e)));
    }
    let hash = hash.finish();
    if hash_of(to).map_err(unwritten)? != hash {
        let _ = std::fs::remove_file(to);
        return Err(CopyError::To(format!("{} was not written correctly. The drive may be damaged.", to.display())));
    }
    // (a drive that keeps no dates is no reason to stop)
    if let (Ok(m), Ok(f)) = (from.metadata().and_then(|m| m.modified()), File::options().write(true).open(to)) {
        let _ = f.set_modified(m);
    }
    Ok(hash)
}

/// The files below `folder` that a backup keeps. A folder that can't be read is an error: its photos would be missing.
pub(crate) fn files_in(folder: &Path, files: &mut Vec<PathBuf>) -> Result<(), CoreError> {
    for entry in std::fs::read_dir(folder).map_err(cannot("read", folder))? {
        let entry = entry.map_err(cannot("read", folder))?;
        let kind = entry.file_type().map_err(cannot("read", &entry.path()))?;
        if kind.is_dir() {
            files_in(&entry.path(), files)?;
        } else if kind.is_file() && !is_temporary(&entry.path()) {
            files.push(entry.path());
        }
    }
    Ok(())
}

fn is_temporary(file: &Path) -> bool {
    file.file_name().is_some_and(|n| n.to_string_lossy().starts_with(".lightcraft-"))
}

/// The backup in the folder the person chose: that folder itself, or the one in it.
fn backup_in(chosen: &Path) -> PathBuf {
    if chosen.join(MANIFEST).exists() || chosen.join(UNFINISHED).exists() { chosen.to_path_buf() } else { chosen.join(FOLDER) }
}

fn read_manifest(backup: &Path) -> Result<Option<Manifest>, CoreError> {
    let path = backup.join(MANIFEST);
    let text = match std::fs::read(&path) {
        Ok(text) => text,
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(None),
        Err(e) => return Err(cannot("read", &path)(e)),
    };
    let manifest: Manifest = serde_json::from_slice(&text).map_err(|e| error(format!("The backup is damaged: {}: {e}", path.display())))?;
    if manifest.format != FORMAT || manifest.version != 1 {
        return Err(error("This backup was made by a newer version of LightCraft."));
    }
    let inside = |p: &str| !p.is_empty() && Path::new(p).components().all(|c| matches!(c, Component::Normal(_)));
    if !inside(&manifest.library) || manifest.files.iter().any(|f| !inside(&f.path) || !inside(&f.stored)) {
        return Err(error("The backup is damaged: it names files outside its folder."));
    }
    Ok(Some(manifest))
}

fn need_space(at: &Path, bytes: u64) -> Result<(), CoreError> {
    let gb = |b: u64| format!("{:.1} GB", b as f64 / 1e9);
    match disk_space::read(at) {
        Some(space) if space.available < bytes => {
            Err(error(format!("There is not enough space: {} are needed and {} are free.", gb(bytes), gb(space.available))))
        }
        _ => Ok(()),
    }
}

/// Everything a backup copies: what changes with every edit as bytes, the rest as files.
struct Contents {
    documents: PathBuf,
    library: String,
    library_id: String,
    photos: u64,
    without_original: u64,
    small: Vec<(String, Vec<u8>)>,
    files: Vec<PathBuf>,
}

/// The part that needs the engine: the catalog and settings as they are now, and where the photos are.
fn contents(s: &mut Session) -> Result<Contents, CoreError> {
    library::save_all(s)?;
    let Some(dir) = s.library.as_ref().filter(|l| l.on_disk).map(|l| l.dir.clone()) else {
        return Err(error("This library is not saved on the iPad, so there is nothing to back up."));
    };
    let (Some(documents), Some(name)) = (dir.parent(), dir.file_name()) else { return Err(error("The library has no folder of its own.")) };
    let id_file = dir.join(LIBRARY_ID);
    if !id_file.exists() {
        let random = || RandomState::new().build_hasher().finish();
        safe_file::write_atomic(&id_file, format!("{:016x}{:016x}", random(), random()).as_bytes()).map_err(cannot("write", &id_file))?;
    }

    let name = name.to_string_lossy().into_owned();
    let mut small = Vec::new();
    let mut folders = Vec::new();
    for entry in std::fs::read_dir(&dir).map_err(cannot("read", &dir))? {
        let path = entry.map_err(cannot("read", &dir))?.path();
        let file = path.file_name().unwrap_or_default().to_string_lossy().into_owned();
        if path.is_dir() {
            if file != "thumbs" {
                folders.push(path);
            }
        } else if !file.starts_with("catalog.lock") && !is_temporary(&path) {
            small.push(file);
        }
    }
    // A snapshot being written on another thread empties the log after it: the log read first fits either snapshot.
    small.sort_by_key(|file| file != CATALOG_LOG);
    let small = small.into_iter().map(|file| {
        let path = dir.join(&file);
        std::fs::read(&path).map(|bytes| (format!("{name}/{file}"), bytes)).map_err(cannot("read", &path))
    });
    let small = small.collect::<Result<Vec<_>, _>>()?;

    let mut files = Vec::new();
    let (mut photos, mut without_original) = (0, 0);
    for photo in s.catalog.photos() {
        photos += 1;
        let Source::File { path } = &photo.source else { continue };
        let path = Path::new(path);
        if !path.starts_with(documents) || !path.exists() {
            without_original += 1;
        } else if !path.starts_with(&dir) {
            // (beside the library in the app's folder, so it goes when the app is deleted)
            files.push(path.to_path_buf());
            files.extend([path.with_extension("xmp"), PathBuf::from(format!("{}.xmp", path.display()))].into_iter().filter(|p| p.exists()));
        }
    }
    files.sort();
    files.dedup();
    let library_id = std::fs::read_to_string(&id_file).map_err(cannot("read", &id_file))?;
    for folder in folders {
        files_in(&folder, &mut files)?;
    }
    Ok(Contents { documents: documents.to_path_buf(), library: name, library_id, photos, without_original, small, files })
}

fn run_backup(contents: Contents, backup: &Path, task: &TaskGuard, cancel: &AtomicBool) -> Result<BackupSummary, CoreError> {
    let last = read_manifest(backup)?;
    if let Some(last) = last.as_ref().filter(|m| m.library_id != contents.library_id) {
        return Err(error(format!("This folder has the backup of another library, with {} photos. Choose another folder.", last.photos)));
    }
    let number = last.as_ref().map_or(1, |m| m.number + 1);
    let unfinished = backup.join(UNFINISHED);
    let mut known: HashMap<String, Entry> = last.into_iter().flat_map(|m| m.files).map(|f| (f.path.clone(), f)).collect();
    let resumed = std::fs::read_to_string(&unfinished).unwrap_or_default();
    // (the last line may be cut off)
    known.extend(resumed.lines().filter_map(|l| serde_json::from_str::<Entry>(l).ok()).map(|f| (f.path.clone(), f)));

    let mut summary = BackupSummary { photos: contents.photos, without_original: contents.without_original, ..Default::default() };
    let mut files = Vec::new();
    let mut new = Vec::new();
    // Drives that do not tell `a.jpg` from `A.JPG` would keep only one of them.
    let mut taken: HashSet<String> = HashSet::new();
    for file in contents.files {
        let Some(path) = file.strip_prefix(&contents.documents).ok().and_then(Path::to_str).map(str::to_owned) else {
            summary.failed.push(ImportFailure { path: file.to_string_lossy().into(), reason: "its name can't be read".into() });
            continue;
        };
        // (deleted since the folder was listed)
        let Ok((size, modified)) = stamp(&file) else { continue };
        let kept = known.get(&path).filter(|k| backup.join(&k.stored).metadata().is_ok_and(|m| m.len() == k.size));
        match kept {
            Some(k) if (k.size, k.modified) == (size, modified) => {
                taken.insert(k.stored.to_lowercase());
                files.push(k.clone());
            }
            _ => new.push((file, path, size, modified, kept.cloned())),
        }
    }
    let total = new.iter().map(|(_, _, size, ..)| size).sum::<u64>() + contents.small.iter().map(|(_, b)| b.len() as u64).sum::<u64>();
    need_space(backup, total)?;
    std::fs::create_dir_all(backup).map_err(cannot("create", backup))?;
    let mut log = File::options().create(true).append(true).open(&unfinished).map_err(cannot("write", &unfinished))?;
    if !resumed.is_empty() && !resumed.ends_with('\n') {
        writeln!(log).map_err(cannot("write", &unfinished))?;
    }

    let done = AtomicUsize::new(0);
    let copied = with_progress(
        task,
        || (done.load(Ordering::Relaxed), total as usize),
        || {
            for (file, path, size, modified, kept) in new {
                let stored = (0..)
                    .map(|i| if i == 0 { format!("{number}/{path}") } else { format!("{number}/{i}/{path}") })
                    .find(|s| taken.insert(s.to_lowercase()))
                    .unwrap_or_default();
                match copy(&file, &backup.join(&stored), &done, cancel) {
                    Ok(hash) => {
                        // (written to while it was read: the next backup copies it again)
                        let size = backup.join(&stored).metadata().map_or(size, |m| m.len());
                        let entry = Entry { path, stored, size, modified, hash: hash.to_string() };
                        let line = serde_json::to_string(&entry).unwrap_or_default();
                        writeln!(log, "{line}").map_err(|e| CopyError::To(e.to_string()))?;
                        summary.copied += 1;
                        summary.bytes += size;
                        files.push(entry);
                    }
                    Err(CopyError::From(_)) if !file.exists() => {}
                    Err(CopyError::From(reason)) => {
                        summary.failed.push(ImportFailure { path, reason });
                        files.extend(kept);
                    }
                    Err(stopped) => return Err(stopped),
                }
            }
            for (path, bytes) in contents.small {
                if cancel.load(Ordering::Relaxed) {
                    return Err(CopyError::Cancelled);
                }
                let stored = format!("{number}/{path}");
                let to = backup.join(&stored);
                let failed = |e: io::Error| CopyError::To(format!("can't write {}: {e}", to.display()));
                if let Some(folder) = to.parent() {
                    std::fs::create_dir_all(folder).map_err(failed)?;
                }
                safe_file::write_atomic(&to, &bytes).map_err(failed)?;
                if std::fs::read(&to).map_err(failed)? != bytes {
                    return Err(failed(io::Error::other("it was not written correctly")));
                }
                done.fetch_add(bytes.len(), Ordering::Relaxed);
                files.push(Entry { path, stored, size: bytes.len() as u64, modified: 0, hash: lightcraft_preview::hash_bytes(&bytes).to_string() });
            }
            Ok(())
        },
    );
    drop(log);
    match copied {
        Ok(()) => {}
        Err(CopyError::Cancelled) => return Ok(BackupSummary { cancelled: true, ..summary }),
        Err(CopyError::From(why) | CopyError::To(why)) => return Err(error(why)),
    }

    let manifest = Manifest {
        format: FORMAT.into(),
        version: 1,
        number,
        library_id: contents.library_id,
        library: contents.library,
        created: SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs()),
        photos: contents.photos,
        files,
    };
    let path = backup.join(MANIFEST);
    let json = serde_json::to_vec(&manifest).map_err(|e| error(e.to_string()))?;
    safe_file::write_atomic(&path, &json).map_err(cannot("write", &path))?;
    let _ = std::fs::remove_file(unfinished);
    let used: HashSet<PathBuf> = manifest.files.iter().map(|f| backup.join(&f.stored)).collect();
    for n in 1..=number {
        remove_unused(&backup.join(n.to_string()), &used);
    }
    Ok(summary)
}

/// Delete what the backup in place no longer names. What can't be deleted now is tried again next time.
fn remove_unused(folder: &Path, used: &HashSet<PathBuf>) {
    for entry in std::fs::read_dir(folder).into_iter().flatten().flatten() {
        let path = entry.path();
        if entry.file_type().is_ok_and(|t| t.is_dir()) {
            remove_unused(&path, used);
        } else if !used.contains(&path) {
            let _ = std::fs::remove_file(&path);
        }
    }
    // (fails unless it is empty)
    let _ = std::fs::remove_dir(folder);
}

/// Copy the backup's files to where they belong, the library's own into the folder `staged`. `made` gets the files put
/// beside the library, to take back if the rest fails.
fn stage(
    backup: &Path,
    manifest: &Manifest,
    staged: &Path,
    documents: &Path,
    task: &TaskGuard,
    cancel: &AtomicBool,
    made: &mut Vec<PathBuf>,
) -> Result<Vec<ImportFailure>, CopyError> {
    let total = manifest.files.iter().map(|f| f.size).sum::<u64>() as usize;
    let done = AtomicUsize::new(0);
    let mut failed = Vec::new();
    with_progress(
        task,
        || (done.load(Ordering::Relaxed), total),
        || {
            for f in &manifest.files {
                let of_library = Path::new(&f.path).strip_prefix(&manifest.library).ok();
                let to = of_library.map_or_else(|| documents.join(&f.path), |p| staged.join(p));
                // (its own file, or a photo that is still there)
                if of_library.is_none() && to.exists() {
                    if hash_of(&to).ok().is_none_or(|h| h.to_string() != f.hash) {
                        failed.push(ImportFailure { path: f.path.clone(), reason: "Another file of this name is in its place.".into() });
                    }
                    done.fetch_add(f.size as usize, Ordering::Relaxed);
                    continue;
                }
                let copied = match copy(&backup.join(&f.stored), &to, &done, cancel) {
                    Ok(hash) if hash.to_string() == f.hash => {
                        if of_library.is_none() {
                            made.push(to);
                        }
                        continue;
                    }
                    Ok(_) => {
                        let _ = std::fs::remove_file(&to);
                        CopyError::From("The copy in the backup is damaged.".into())
                    }
                    Err(e) => e,
                };
                match copied {
                    // Without its catalog the library is nothing; without one original it is still nearly everything.
                    CopyError::From(reason) if of_library.is_none_or(|p| p.components().count() > 1) => {
                        failed.push(ImportFailure { path: f.path.clone(), reason });
                    }
                    CopyError::From(reason) => return Err(CopyError::From(format!("The backup is damaged: {}: {reason}", f.path))),
                    e => return Err(e),
                }
            }
            Ok(failed)
        },
    )
}

/// Whether the library in `dir` opens and has its photos.
fn check(dir: &Path, photos: u64) -> Result<(), CoreError> {
    let mut s = Session::new().with_fs();
    s.open_library(dir, false).map_err(|e| error(format!("The backup is damaged: {e}")))?;
    let found = s.catalog.photos().count() as u64;
    if found != photos {
        return Err(error(format!("The backup is damaged: only {found} of its {photos} photos can be read.")));
    }
    Ok(())
}

/// Put the library `ready` in the place of the one open in `s`. On an error `s` has its library as before.
fn swap(s: &mut Session, ready: &Path) -> Result<String, CoreError> {
    busy(s)?;
    let Some(dir) = s.library.as_ref().map(|l| l.dir.clone()) else { return Err(error("No library is open.")) };
    let at = dir.to_string_lossy().into_owned();
    library::save_all(s)?;
    s.close_library().map_err(|e| error(e.to_string()))?;
    let activity = s.activity.clone();
    let reopen = |s: &mut Session| {
        library::open(&at).map(|new| {
            *s = new;
            s.activity = activity.clone();
            s.activity.library_changed();
        })
    };
    // (its lock is a file in the folder that is renamed)
    *s = Session::new();
    let swapped = set_library_aside(at.clone()).and_then(|aside| {
        let opened = std::fs::rename(ready, &dir).map_err(cannot("rename", ready)).and_then(|()| reopen(s));
        if let Err(e) = opened {
            // (leaves the name free; a restored library that does not open is no loss, the backup has it)
            let _ = std::fs::rename(&dir, ready);
            std::fs::rename(&aside, &dir).map_err(cannot("rename", Path::new(&aside)))?;
            return Err(e);
        }
        Ok(aside)
    });
    if swapped.is_err() {
        reopen(s)?;
    }
    swapped
}

fn busy(s: &Session) -> Result<(), CoreError> {
    if s.activity.any_of(&["import", "export", "merge", "backup"]) {
        return Err(error("Wait until the import, export, merge or backup has finished."));
    }
    Ok(())
}

/// What a restore from this folder would bring back; `None`: there is no backup in it.
#[uniffi::export]
pub fn backup_info(folder: String) -> Result<Option<BackupInfo>, CoreError> {
    let manifest = read_manifest(&backup_in(Path::new(&folder)))?;
    Ok(manifest.map(|m| BackupInfo { created: m.created, photos: m.photos, bytes: m.files.iter().map(|f| f.size).sum() }))
}

#[uniffi::export]
impl Core {
    /// Bring the backup in `folder` up to date, or start one there. Only what is new or changed is copied, and every
    /// copy is compared with its source. Returns when it is done, so give it a thread of its own; everything else goes on
    /// meanwhile. Cancel it through its task: the next one goes on from there.
    pub fn back_up(&self, folder: String) -> Result<BackupSummary, CoreError> {
        let backup = backup_in(Path::new(&folder));
        let cancel = Arc::new(AtomicBool::new(false));
        let (contents, task) = {
            let mut s = self.lock();
            if s.activity.any_of(&["backup", "restore"]) {
                return Err(error("Another backup is still running."));
            }
            if s.library.as_ref().is_some_and(|l| backup.starts_with(&l.dir)) {
                return Err(error("A backup inside the library would be lost with it. Choose another folder."));
            }
            let contents = contents(&mut s)?;
            (contents, s.activity.start("backup", "Backing up", Cancel::Flag(cancel.clone())))
        };
        task.set_unit(Unit::Bytes);
        guard::catch("the backup", || run_backup(contents, &backup, &task, &cancel)).map_err(CoreError::Library)?
    }

    /// Replace the open library by the backup in `folder`. The library that was open is kept under another name.
    /// Until the last moment, and after an error, the open library stays as it is. Give it a thread of its own.
    pub fn restore_backup(&self, folder: String) -> Result<RestoreSummary, CoreError> {
        let cancel = Arc::new(AtomicBool::new(false));
        let (dir, task) = {
            let s = self.lock();
            busy(&s)?;
            if s.activity.any_of(&["restore"]) {
                return Err(error("A backup is being restored already."));
            }
            let dir = s.library.as_ref().filter(|l| l.on_disk).map(|l| l.dir.clone());
            let dir = dir.ok_or_else(|| error("This library is not saved on the iPad and can't be replaced."))?;
            (dir, s.activity.start("restore", "Restoring", Cancel::Flag(cancel.clone())))
        };
        let result = bring_back(Path::new(&folder), &dir, &task, &cancel, |ready| self.change(|s| (swap(s, ready), None)));
        if result.as_ref().is_ok_and(|r| !r.cancelled) {
            self.tell(Changes {
                grid: true,
                photos: vec![],
                all_photos: true,
                selection: true,
                mask: true,
                develop: true,
                history: true,
                renders: true,
            });
        }
        result
    }
}

/// Copy the backup in `folder` beside the library folder `dir`, check it, and let `swap` put it in its place.
fn bring_back(
    folder: &Path,
    dir: &Path,
    task: &TaskGuard,
    cancel: &AtomicBool,
    swap: impl FnOnce(&Path) -> Result<String, CoreError>,
) -> Result<RestoreSummary, CoreError> {
    let backup = backup_in(folder);
    let manifest = read_manifest(&backup)?.ok_or_else(|| error("There is no LightCraft backup in this folder."))?;
    task.set_unit(Unit::Bytes);
    let Some(documents) = dir.parent() else { return Err(error("The library has no folder of its own.")) };

    let staged = library::beside(dir, "restoring");
    let ready = library::beside(dir, library::RESTORED);
    for leftover in [&staged, &ready] {
        if leftover.exists() {
            std::fs::remove_dir_all(leftover).map_err(cannot("remove", leftover))?;
        }
    }
    need_space(documents, manifest.files.iter().map(|f| f.size).sum())?;

    let mut made = Vec::new();
    let result = guard::catch("the restore", || {
        let failed = match stage(&backup, &manifest, &staged, documents, task, cancel, &mut made) {
            Ok(failed) => failed,
            Err(CopyError::Cancelled) => return Ok(RestoreSummary { cancelled: true, ..Default::default() }),
            Err(CopyError::From(why) | CopyError::To(why)) => return Err(error(why)),
        };
        task.set_cancellable(false);
        check(&staged, manifest.photos)?;
        std::fs::rename(&staged, &ready).map_err(cannot("rename", &staged))?;
        let set_aside = swap(&ready)?;
        Ok(RestoreSummary { photos: manifest.photos, failed, set_aside, cancelled: false })
    })
    .map_err(CoreError::Library)
    .and_then(|r| r);
    if result.as_ref().map_or(true, |r| r.cancelled) {
        for path in [&staged, &ready] {
            let _ = std::fs::remove_dir_all(path);
        }
        for file in made {
            let _ = std::fs::remove_file(file);
        }
    }
    result
}

/// Bringing a backup back while no library is open, because the one on the iPad does not open.
#[derive(Default, uniffi::Object)]
pub struct Rescue {
    activity: Activity,
}

#[uniffi::export]
impl Rescue {
    #[uniffi::constructor]
    pub fn new() -> Arc<Self> {
        Arc::default()
    }

    /// Put the backup in `folder` in the place of the library folder `dir`, which is kept under another name. After an error
    /// or a cancel `dir` is as it was. Give it a thread of its own, and open `dir` afterwards.
    pub fn restore(&self, folder: String, dir: String) -> Result<RestoreSummary, CoreError> {
        let cancel = Arc::new(AtomicBool::new(false));
        let task = self.activity.start("restore", "Restoring", Cancel::Flag(cancel.clone()));
        let dir = Path::new(&dir);
        bring_back(Path::new(&folder), dir, &task, &cancel, |ready| {
            let aside = if dir.exists() { set_library_aside(dir.to_string_lossy().into_owned())? } else { String::new() };
            std::fs::rename(ready, dir).map_err(|e| {
                if !aside.is_empty() {
                    let _ = std::fs::rename(&aside, dir);
                }
                cannot("rename", ready)(e)
            })?;
            Ok(aside)
        })
    }

    /// The restore while it runs.
    pub fn task(&self) -> Option<BackgroundTask> {
        self.activity.list().into_iter().next().map(Into::into)
    }

    pub fn cancel(&self) {
        if let Some(task) = self.activity.list().first() {
            let _ = self.activity.cancel(task.id);
        }
    }
}
