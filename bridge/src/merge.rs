//! HDR and panorama merges without holding the engine.

use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};

use lightcraft_engine::activity::Cancel;
use lightcraft_engine::catalog::PhotoId;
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

#[uniffi::export]
impl Core {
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
