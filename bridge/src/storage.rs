//! Photos whose originals stay on drives that come and go.

use std::collections::HashMap;
use std::path::Path;

use lightcraft_engine::catalog::{PhotoId, Source};
use lightcraft_engine::import::ScanProgress;
use lightcraft_engine::relocate::Relocation;
use lightcraft_engine::smart;

use crate::{Core, CoreError};

/// A photo whose original is outside the app's folder, or missing.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DrivePhoto {
    pub id: u64,
    pub path: String,
    /// Its original can't be reached now.
    pub offline: bool,
    /// It has a smart preview: offline it can be edited, and exported at that size. Without one only its thumbnail shows.
    pub smart_preview: bool,
}

#[uniffi::export]
impl Core {
    /// The photos that depend on a drive, and those whose original is missing. Looks at every file, so give it a thread
    /// of its own.
    pub fn drive_photos(&self) -> Vec<DrivePhoto> {
        let (photos, smart_dir, documents) = {
            let s = self.lock();
            let dir = s.media.smart_dir.clone();
            let documents = s.library.as_ref().filter(|l| l.on_disk).and_then(|l| l.dir.parent()).map(Path::to_path_buf);
            let photos: Vec<_> = s
                .catalog
                .photos()
                .filter(|p| p.in_library())
                .filter_map(|p| {
                    let Source::File { path } = &p.source else { return None };
                    Some((p.id.0, path.clone(), dir.as_deref().map(|d| smart::sharded_file_path(d, p))))
                })
                .collect();
            (photos, dir, documents)
        };
        // (one question for a drive that is gone, not one for each of its photos)
        let mut folders = HashMap::new();
        let mut there = |path: &Path| {
            let folder = path.parent().unwrap_or(path).to_path_buf();
            *folders.entry(folder).or_insert_with_key(|f| f.is_dir()) && path.exists()
        };
        let all = photos.into_iter().filter_map(|(id, path, preview)| {
            let offline = !there(Path::new(&path));
            if !offline && documents.as_ref().is_some_and(|d| Path::new(&path).starts_with(d)) {
                return None;
            }
            let smart_preview = smart_dir.as_deref().zip(preview).is_some_and(|(d, p)| smart::existing_file_path(d, p).exists());
            Some(DrivePhoto { id, path, offline, smart_preview })
        });
        all.collect()
    }

    /// Those of `photos` that can be edited without their original.
    pub fn with_smart_preview(&self, photos: Vec<u64>) -> Vec<u64> {
        let (dir, paths) = {
            let s = self.lock();
            let Some(dir) = s.media.smart_dir.clone() else { return vec![] };
            let path = |id: u64| s.catalog.photo(PhotoId(id)).map(|p| (id, smart::sharded_file_path(&dir, p)));
            let paths: Vec<_> = photos.into_iter().filter_map(path).collect();
            (dir, paths)
        };
        paths.into_iter().filter(|(_, path)| smart::existing_file_path(&dir, path.clone()).exists()).map(|(id, _)| id).collect()
    }

    /// The folder `from`, which photos were added from, is at `to` now (a drive that was given another path): point its
    /// photos there. Returns how many. Files that aren't there stay missing; an error when none is.
    pub fn folder_moved(&self, from: String, to: String) -> Result<u64, CoreError> {
        let failed = |why: String| CoreError::Command(why);
        let plan = Relocation::new(&self.lock(), &from, &to, true).map_err(|e| failed(e.to_string()))?;
        let located = plan.look(&ScanProgress::default()).map_err(failed)?;
        let done = self.change(|s| {
            let done = located.commit(s, true);
            // where a drive is mounted is nothing a person undoes
            if done.is_ok() && !s.undo.is_empty() {
                s.undo.pop();
            }
            (done, None)
        });
        done.map(|v| v["relinked"].as_u64().unwrap_or_default()).map_err(|e| failed(e.to_string()))
    }
}
