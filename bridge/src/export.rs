//! Exporting without holding the engine: photos render, encode and are written on the caller's thread.

use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};

use lightcraft_engine::activity::Cancel;
use lightcraft_engine::catalog::PhotoId;
use lightcraft_engine::export::{
    Conflict, Destination, Disk, ExportOptions, Resize, Watermark, draw_watermark, export_parallelism, output_size, prepare_batch, prepare_export,
    run_batch, write_file_durable, write_file_new,
};
use lightcraft_engine::{guard, memory};
use lightcraft_raster::Rgba8;
use serde_json::Value;

use crate::{Core, CoreError, Part, parts};

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ExportFailure {
    pub photo: Option<u64>,
    pub name: String,
    pub reason: String,
}

/// What an export did. Every file in `files` is complete, whatever stopped the rest.
#[derive(Debug, Clone, Default, PartialEq, Eq, uniffi::Record)]
pub struct ExportSummary {
    pub files: Vec<String>,
    /// Which photo each of `files` shows.
    pub photos: Vec<u64>,
    pub bytes: u64,
    /// Left out because a file of that name was there, as asked.
    pub skipped: u64,
    pub failed: Vec<ExportFailure>,
    pub cancelled: bool,
}

/// What an export will be like.
#[derive(Debug, Clone, uniffi::Record)]
pub struct ExportSample {
    /// The first photo as it will be exported, at most [`SAMPLE_EDGE`] pixels long; empty when files are only copied.
    pub file: Vec<u8>,
    /// About what all the files will take. Rather too much than too little.
    pub bytes: u64,
    /// Where the watermark is on the photo, with its shadow; `None` without one.
    pub watermark: Option<Part>,
}

const SAMPLE_EDGE: usize = 1600;
const CANCELLED: &str = "cancelled";

fn export_options(params: &str) -> Result<ExportOptions, CoreError> {
    let params: Value = serde_json::from_str(params).map_err(|e| CoreError::Command(format!("bad export settings: {e}")))?;
    ExportOptions::from_params(&params).map_err(|e| CoreError::Command(e.to_string()))
}

/// The part of a picture of `width` by `height` pixels that `mark` covers.
fn place_of(mark: &Watermark, (width, height): (usize, usize)) -> Option<Part> {
    // (drawn opaque on a grey neither the mark nor its shadow has: what is no longer grey is the mark)
    let grey = if mark.color.iter().all(|c| c.abs_diff(128) < 16) { [40, 40, 40, 255] } else { [128, 128, 128, 255] };
    let mut picture = Rgba8::new(width, height);
    picture.data.fill(grey);
    draw_watermark(&mut picture, &Watermark { opacity: 1.0, ..mark.clone() });
    let (mut x0, mut y0, mut x1, mut y1) = (width, height, 0, 0);
    for (i, _) in picture.data.iter().enumerate().filter(|(_, p)| **p != grey) {
        let (x, y) = (i % width, i / width);
        (x0, y0, x1, y1) = (x0.min(x), y0.min(y), x1.max(x + 1), y1.max(y + 1));
    }
    let part = |v: usize, of: usize| v as f64 / of as f64;
    (x1 > x0).then(|| Part { x: part(x0, width), y: part(y0, height), width: part(x1 - x0, width), height: part(y1 - y0, height) })
}

#[uniffi::export]
impl Core {
    /// Render the first of photos `ids` small, with the settings of [`Core::export_photos`], and tell from it how large
    /// the export will be. Takes a second or more: give it a thread of its own.
    pub fn export_sample(&self, ids: Vec<u64>, params: String) -> Result<ExportSample, CoreError> {
        let options = export_options(&params)?;
        let first = *ids.first().ok_or_else(|| CoreError::Command("no photos to export".into()))?;
        let small = ExportOptions { resize: Some(Resize::long_edge(SAMPLE_EDGE as u32)), ..options.clone() };
        let need = parts::whole(&self.lock(), PhotoId(first), &small);
        self.has_room(need);
        let (item, sizes, sampled, watermark) = {
            let mut s = self.lock();
            let photos: Vec<_> = ids.iter().filter_map(|id| s.catalog.photo(PhotoId(*id))).collect();
            if !options.format.is_rendered() {
                return Ok(ExportSample { file: Vec::new(), bytes: photos.iter().map(|p| p.file_size).sum(), watermark: None });
            }
            let pixels = |(w, h): (usize, usize)| w as f64 * h as f64;
            let sizes: Vec<f64> = photos.iter().map(|p| pixels(output_size(p, &options))).collect();
            let mut small = ExportOptions { limit_kb: None, ..options.clone() };
            let photo = s.catalog.photo(PhotoId(first)).ok_or(CoreError::NoPhoto(first))?;
            let (w, h) = output_size(photo, &small);
            if w.max(h) > SAMPLE_EDGE {
                small.resize = Some(Resize::long_edge(SAMPLE_EDGE as u32));
            }
            let sample = output_size(photo, &small);
            let watermark = small.watermark.clone().and_then(|mut mark| {
                mark.expand_text(photo, small.rights.as_deref());
                place_of(&mark, sample)
            });
            let sampled = pixels(sample);
            (prepare_export(&mut s, PhotoId(first), &small, 1).map_err(CoreError::Command)?, sizes, sampled, watermark)
        };
        let file = guard::catch("the export preview", || item.run()).and_then(|r| r).map_err(CoreError::Command)?.bytes;
        let limit = options.limit_kb.map_or(f64::MAX, |kb| f64::from(kb) * 1024.0);
        let per_pixel = file.len() as f64 / sampled.max(1.0);
        Ok(ExportSample { bytes: sizes.iter().map(|px| (px * per_pixel).min(limit)).sum::<f64>() as u64, file, watermark })
    }

    /// Export photos `ids` into `folder`. `params` are those of the `app.export` command (JSON), without the target.
    /// A file appears under its name only when it is complete. Returns when the last one is written, so give it a
    /// thread of its own; everything else goes on meanwhile. Cancel it through its task.
    pub fn export_photos(&self, ids: Vec<u64>, params: String, folder: String) -> Result<ExportSummary, CoreError> {
        let options = export_options(&params)?;
        if !std::path::Path::new(&folder).is_dir() {
            return Err(CoreError::Command(format!("The folder to export to is not there: {folder}")));
        }
        let ids: Vec<_> = ids.into_iter().map(PhotoId).collect();
        let cancel = Arc::new(AtomicBool::new(false));
        let largest = {
            let s = self.lock();
            ids.iter().map(|id| parts::whole(&s, *id, &options)).max().unwrap_or(0)
        };
        // iPadOS ends an app that takes too much. Then the engine exports the photos tiny, which finds each its place and name, and what
        // is written there is made part by part.
        let by_parts = options.format.is_rendered() && !self.has_room(largest * export_parallelism(ids.len()) as u64);
        let tiny = ExportOptions { resize: Some(Resize::long_edge(64)), limit_kb: None, watermark: None, hdr: false, ..options.clone() };
        let (items, mut large, task) = {
            let mut s = self.lock();
            let items = prepare_batch(&mut s, &ids, if by_parts { &tiny } else { &options }).map_err(CoreError::Command)?;
            let large: Vec<_> = if by_parts { ids.iter().map(|id| Some(parts::prepare(&mut s, *id, &options))).collect() } else { vec![] };
            (items, large, s.activity.start("export", "Exporting", Cancel::Flag(cancel.clone())))
        };
        let total = items.len() as u64;
        let to = Destination { dir: folder, exact: None };
        let at = std::cell::Cell::new(0);
        let progress = &mut |done: usize, name: &str| {
            at.set(done);
            task.progress(done as u64, total);
            task.detail(name);
            !cancel.load(Ordering::Relaxed)
        };
        let mut sizes = std::collections::HashMap::new();
        let write = &mut |path: &str, bytes: &[u8]| {
            if !by_parts {
                return write_file_durable(path, bytes);
            }
            let export = large.get_mut(at.get()).and_then(Option::take).ok_or("the file could not be written")?;
            // (alone: the engine prepares the next photo meanwhile)
            let _alone = memory::export_gate().acquire(usize::MAX);
            let made = guard::catch("the export", || export?.run(|| self.available(), || cancel.load(Ordering::Relaxed)));
            let file = made.and_then(|r| r)?.ok_or(CANCELLED)?;
            sizes.insert(path.to_owned(), file.len() as u64);
            if options.conflict == Conflict::Overwrite { write_file_durable(path, &file) } else { write_file_new(path, &file) }
        };
        let disk = if by_parts { Disk { publish_new: None, ..Disk::native() } } else { Disk::native() };
        let results = guard::catch("the export", || run_batch(items, &options, &to, write, disk, false, progress))
            .and_then(|r| r)
            .map_err(CoreError::Command)?;

        let mut summary = ExportSummary { cancelled: cancel.load(Ordering::Relaxed), ..Default::default() };
        // (one for each photo, in their order)
        for (r, id) in results.iter().zip(&ids) {
            if let Some(error) = r["error"].as_str() {
                if error == CANCELLED {
                    continue;
                }
                let name = r["file"].as_str().unwrap_or_default().to_owned();
                summary.failed.push(ExportFailure { photo: r["photo"].as_u64(), name, reason: error.to_owned() });
            } else if let Some(path) = r["path"].as_str() {
                summary.files.push(path.to_owned());
                summary.photos.push(id.0);
                summary.bytes += sizes.get(path).copied().or(r["bytes"].as_u64()).unwrap_or_default();
            } else {
                summary.skipped += 1;
            }
        }
        Ok(summary)
    }
}
