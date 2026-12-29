//! HDR and panorama merges without holding the engine.

use std::collections::HashMap;
use std::path::Path;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};

use lightcraft_engine::activity::Cancel;
use lightcraft_engine::catalog::query::merged_kind;
use lightcraft_engine::catalog::{Photo, PhotoId, Source};
use lightcraft_engine::merge::{self, MergeJob, MergeOutput};
use lightcraft_engine::{EngineError, guard};
use serde_json::Value;

use crate::{Core, CoreError, Pixels};

/// What one decoded frame takes, per pixel: 3 channels of 32-bit float, and working space. Measured with
/// `tests/merge_memory.rs` at 12, 24 and 45 megapixels.
const BYTES_PER_PIXEL: u64 = 14;
/// What a merge takes at any size.
const WORKING_SPACE: u64 = 200_000_000;

fn failed(e: EngineError) -> CoreError {
    CoreError::Command(e.to_string())
}

/// iPadOS ends an app that takes too much memory, and says nothing: refuse before that.
fn check_memory(job: &MergeJob, available: u64) -> Result<(), CoreError> {
    let pixels: u64 = job.sizes.iter().flatten().map(|s| s.width as u64 * s.height as u64).sum();
    let largest = job.sizes.iter().flatten().map(|s| s.width as u64 * s.height as u64).max().unwrap_or(0);
    // (the sources, and the result being put together)
    let needs = (pixels + largest) * BYTES_PER_PIXEL + WORKING_SPACE;
    if available > 0 && needs > available {
        let gb = |b: u64| b as f64 / 1e9;
        return Err(CoreError::Command(format!(
            "Merging these {} photos needs about {:.1} GB of memory and {:.1} GB are free. Merge fewer photos, or close other apps.",
            job.sources.len(),
            gb(needs),
            gb(available)
        )));
    }
    Ok(())
}

impl Core {
    fn run_merge(
        &self,
        command: &str,
        ids: &[u64],
        params: &str,
        available_memory: u64,
        preview: bool,
    ) -> Result<(MergeJob, MergeOutput), CoreError> {
        let params: Value = serde_json::from_str(params).map_err(|e| CoreError::Command(format!("bad merge settings: {e}")))?;
        if !matches!(command, "merge.hdr" | "merge.panorama" | "merge.hdrPanorama") {
            return Err(CoreError::Command(format!("unknown merge `{command}`")));
        }
        let (kind, finish) = merge::parse(command, &params).map_err(failed)?;
        let ids: Vec<_> = ids.iter().copied().map(PhotoId).collect();
        let cancel = Arc::new(AtomicBool::new(false));
        let (job, task) = {
            let s = self.lock();
            let job = s.plan_merge(kind, finish, &ids, preview).map_err(failed)?;
            if !preview {
                check_memory(&job, available_memory)?;
            }
            (job, s.activity.start("merge", if preview { "Merge preview" } else { "Merging" }, Cancel::Flag(cancel.clone())))
        };
        let progress = |fraction: f32, stage: &str| {
            task.progress((fraction * 100.0) as u64, 100);
            task.detail(stage);
            !cancel.load(Ordering::Relaxed)
        };
        let out = guard::catch("the merge", || job.run(&progress)).and_then(|r| r).map_err(CoreError::Command)?;
        Ok((job, out))
    }
}

/// An exposure bracket in the library.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct Bracket {
    pub photos: Vec<u64>,
    /// The first photo's file and when it was taken.
    pub name: String,
    pub captured: Option<String>,
    /// The HDR photo that was merged from it.
    pub merged: Option<u64>,
}

/// From how many stops on photos of a stack are a bracket and not a burst, as the engine has it for photos outside stacks.
const LEAST_STOPS: f64 = 0.5;

/// How much light the camera let in, in stops. `None`: the file does not say.
fn exposure(p: &Photo) -> Option<f64> {
    let aperture = p.meta.aperture.filter(|n| n.is_finite() && *n > 0.0).map_or(1.0, f64::from);
    let iso = p.meta.iso.filter(|i| *i > 0).map_or(100.0, f64::from);
    Some((p.meta.shutter_seconds()? * iso / (aperture * aperture)).log2())
}

/// The photo's file without its extension, in lower case.
fn stem(p: &Photo) -> Option<String> {
    let Source::File { path } = &p.source else { return None };
    Some(Path::new(path).with_extension("").to_string_lossy().to_lowercase())
}

#[uniffi::export]
impl Core {
    /// Every exposure bracket in the library, the newest first.
    pub fn all_brackets(&self) -> Vec<Bracket> {
        let s = self.lock();
        let mut all = Vec::new();
        let mut merged: HashMap<String, u64> = HashMap::new();
        for p in s.catalog.photos().filter(|p| p.in_library()) {
            if matches!(merged_kind(&p.file_name), Some("hdr" | "hdrPanorama"))
                && let Some(stem) = stem(p)
                && let Some(at) = stem.rfind("-hdr")
            {
                merged.insert(stem[..at].to_owned(), p.id.0);
            } else if !p.is_video() {
                all.push(p.id);
            }
        }
        let bracket = |set: Vec<PhotoId>| {
            let photos: Vec<_> = set.iter().filter_map(|id| s.catalog.photo(*id)).collect();
            let stops = || photos.iter().filter_map(|p| exposure(p));
            // (a stack can also be a burst, or variants of one photo)
            let is_bracket = stops().fold(f64::NEG_INFINITY, f64::max) - stops().fold(f64::INFINITY, f64::min) >= LEAST_STOPS;
            let first = photos.first().filter(|_| is_bracket)?;
            Some(Bracket {
                photos: set.iter().map(|id| id.0).collect(),
                name: first.file_name.clone(),
                captured: first.captured.clone(),
                merged: photos.iter().filter_map(|p| stem(p)).find_map(|stem| merged.get(&stem).copied()),
            })
        };
        let mut found: Vec<_> = s.catalog.bracket_sets(&all).into_iter().filter_map(bracket).collect();
        found.sort_by(|a, b| b.captured.cmp(&a.captured));
        found
    }

    /// The exposure brackets among photos `ids`: stacks, and photos taken right after each other at different exposures.
    pub fn bracket_sets(&self, ids: Vec<u64>) -> Vec<Vec<u64>> {
        let ids: Vec<_> = ids.into_iter().map(PhotoId).collect();
        self.lock().catalog.bracket_sets(&ids).into_iter().map(|set| set.into_iter().map(|p| p.0).collect()).collect()
    }

    /// Merge photos `ids` into a new DNG beside the first one and select it. `command` is `merge.hdr`,
    /// `merge.panorama` or `merge.hdrPanorama`, `params` its parameters (JSON); `available_memory` in bytes, 0 when
    /// unknown. Returns the new photo. Takes long: give it a thread of its own; cancel it through its task.
    pub fn merge_photos(&self, command: String, ids: Vec<u64>, params: String, available_memory: u64) -> Result<u64, CoreError> {
        let (job, out) = self.run_merge(&command, &ids, &params, available_memory, false)?;
        let done = self.change(|s| (s.execute_fn(&command, |s| s.finish_merge(&job, out)), None)).map_err(failed)?;
        done["id"].as_u64().ok_or_else(|| CoreError::Command("the merge gave no photo".into()))
    }

    /// A small version of what [`Core::merge_photos`] would make. Nothing is saved.
    pub fn merge_preview(&self, command: String, ids: Vec<u64>, params: String) -> Result<Pixels, CoreError> {
        let (_, out) = self.run_merge(&command, &ids, &params, 0, true)?;
        let image = out.preview.ok_or_else(|| CoreError::Render("the merge gave no preview".into()))?;
        Ok(Pixels { width: image.width as u32, height: image.height as u32, rgba: image.data.into_flattened() })
    }
}
