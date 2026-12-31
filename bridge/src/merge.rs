//! HDR and panorama merges without holding the engine.

use std::collections::{BTreeSet, HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, PoisonError};

use lightcraft_engine::activity::Cancel;
use lightcraft_engine::catalog::query::merged_kind;
use lightcraft_engine::catalog::{Photo, PhotoId, Source, safe_file};
use lightcraft_engine::merge::{self, MergeJob, MergeOutput};
use lightcraft_engine::{EngineError, Session, guard};
use serde::{Deserialize, Serialize};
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
    pub(crate) fn bracket_edits(&self, s: &Session) -> BracketEdits {
        match BracketEdits::file(s) {
            // (one that does not read is no reason to show no brackets)
            Some(file) => std::fs::read(file).ok().and_then(|text| serde_json::from_slice(&text).ok()).unwrap_or_default(),
            None => self.brackets.lock().unwrap_or_else(PoisonError::into_inner).clone(),
        }
    }

    pub(crate) fn keep_bracket_edits(&self, s: &Session, edits: BracketEdits) -> Result<(), CoreError> {
        let Some(file) = BracketEdits::file(s) else {
            *self.brackets.lock().unwrap_or_else(PoisonError::into_inner) = edits;
            return Ok(());
        };
        let text = serde_json::to_vec(&edits).map_err(|e| CoreError::Command(e.to_string()))?;
        safe_file::write_atomic(&file, &text).map_err(|e| CoreError::Command(format!("can't write {}: {e}", file.display())))
    }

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
    /// How much brighter each photo was exposed than the middle one, in stops. `None`: its file does not say.
    pub stops: Vec<Option<f64>>,
    /// How many photos each of the brackets has that this one seems to consist of: the exposures repeat.
    pub repeats_after: Option<u32>,
}

/// What the person changed about the brackets that were found. In the library folder, so that a backup has it.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub(crate) struct BracketEdits {
    /// Brackets as they are, whatever would be found.
    sets: Vec<Vec<u64>>,
    /// Photos of no bracket.
    out: BTreeSet<u64>,
}

const BRACKET_EDITS: &str = "brackets.json";

impl BracketEdits {
    fn file(s: &Session) -> Option<PathBuf> {
        s.library.as_ref().filter(|l| l.on_disk).map(|l| l.dir.join(BRACKET_EDITS))
    }

    /// The brackets among `ids`. Those of the person count with the photos that are in `ids`.
    fn apply(&self, s: &Session, ids: &[PhotoId]) -> Vec<Vec<PhotoId>> {
        let asked: HashSet<u64> = ids.iter().map(|p| p.0).collect();
        let edited: HashSet<u64> = self.sets.iter().flatten().chain(&self.out).copied().collect();
        let own = self.sets.iter().map(|set| set.iter().filter(|id| asked.contains(id)).copied().map(PhotoId).collect::<Vec<_>>());
        let rest: Vec<_> = ids.iter().filter(|p| !edited.contains(&p.0)).copied().collect();
        // (a stack is found whole, whichever of its photos were asked for)
        let found = s.catalog.bracket_sets(&rest).into_iter().map(|set| set.into_iter().filter(|p| !edited.contains(&p.0)).collect());
        own.chain(found).filter(|set| set.len() >= 2).collect()
    }
}

/// The smallest group of exposures that repeats through all of `stops`.
fn repeats_after(stops: &[Option<f64>]) -> Option<u32> {
    let ev: Vec<f64> = stops.iter().copied().collect::<Option<_>>()?;
    let n = ev.len();
    let same = |a: f64, b: f64| (a - b).abs() < 0.2;
    (2..=n / 2)
        .find(|&size| n.is_multiple_of(size) && (0..n).all(|i| same(ev[i], ev[i % size])) && (1..size).any(|i| (ev[i] - ev[0]).abs() >= LEAST_STOPS))
        .map(|size| size as u32)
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
        let edits = self.bracket_edits(&s);
        let is_own = |set: &[PhotoId]| edits.sets.iter().any(|own| set.iter().any(|p| own.contains(&p.0)));
        let bracket = |set: Vec<PhotoId>| {
            let photos: Vec<_> = set.iter().filter_map(|id| s.catalog.photo(*id)).collect();
            let exposures: Vec<_> = photos.iter().map(|p| exposure(p)).collect();
            let stops = || exposures.iter().copied().flatten();
            // (a stack can also be a burst, or variants of one photo)
            let is_bracket = stops().fold(f64::NEG_INFINITY, f64::max) - stops().fold(f64::INFINITY, f64::min) >= LEAST_STOPS || is_own(&set);
            let first = photos.first().filter(|_| is_bracket)?;
            let mut sorted: Vec<f64> = stops().collect();
            sorted.sort_by(f64::total_cmp);
            let middle = sorted.get(sorted.len() / 2).copied().unwrap_or(0.0);
            Some(Bracket {
                photos: set.iter().map(|id| id.0).collect(),
                name: first.file_name.clone(),
                captured: first.captured.clone(),
                merged: photos.iter().filter_map(|p| stem(p)).find_map(|stem| merged.get(&stem).copied()),
                stops: exposures.iter().map(|ev| ev.map(|ev| ev - middle)).collect(),
                repeats_after: repeats_after(&exposures),
            })
        };
        let mut found: Vec<_> = edits.apply(&s, &all).into_iter().filter_map(bracket).collect();
        found.sort_by(|a, b| b.captured.cmp(&a.captured).then_with(|| a.name.cmp(&b.name)));
        found
    }

    /// From now on the photos `of` make the brackets `sets`, and those in none of them are in no bracket. Returns what
    /// [`Core::restore_bracket_edits`] takes to undo it.
    pub fn edit_brackets(&self, of: Vec<u64>, sets: Vec<Vec<u64>>) -> Result<String, CoreError> {
        let s = self.lock();
        let old = self.bracket_edits(&s);
        let mut new = old.clone();
        for set in &mut new.sets {
            set.retain(|id| !of.contains(id));
        }
        new.sets.extend(sets);
        new.sets.retain(|set| set.len() >= 2);
        new.out.extend(of);
        for id in new.sets.iter().flatten() {
            new.out.remove(id);
        }
        self.keep_bracket_edits(&s, new)?;
        serde_json::to_string(&old).map_err(|e| CoreError::Command(e.to_string()))
    }

    /// Back to what [`Core::edit_brackets`] returned; empty: to the brackets as they are found. Returns what undoes this.
    pub fn restore_bracket_edits(&self, edits: String) -> Result<String, CoreError> {
        let bad = |e: serde_json::Error| CoreError::Command(e.to_string());
        let s = self.lock();
        let old = self.bracket_edits(&s);
        self.keep_bracket_edits(&s, if edits.is_empty() { BracketEdits::default() } else { serde_json::from_str(&edits).map_err(bad)? })?;
        serde_json::to_string(&old).map_err(bad)
    }

    /// Whether the person changed any bracket.
    pub fn has_bracket_edits(&self) -> bool {
        self.bracket_edits(&self.lock()) != BracketEdits::default()
    }

    /// The exposure brackets among photos `ids`: those the person made, stacks, and photos taken right after each other at different exposures.
    pub fn bracket_sets(&self, ids: Vec<u64>) -> Vec<Vec<u64>> {
        let ids: Vec<_> = ids.into_iter().map(PhotoId).collect();
        let s = self.lock();
        self.bracket_edits(&s).apply(&s, &ids).into_iter().map(|set| set.into_iter().map(|p| p.0).collect()).collect()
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
