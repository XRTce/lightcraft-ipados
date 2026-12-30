//! Exports of photos that do not fit into memory whole: rendered part by part, put together, and encoded once.

use std::sync::Arc;

use lightcraft_engine::catalog::{PhotoId, rules};
use lightcraft_engine::develop::Spot;
use lightcraft_engine::export::{ExportFormat, ExportOptions, encode_gain_map_jpeg, encode_rendered, export_metadata, output_size};
use lightcraft_engine::media::{DecodedSource, RenderJob, SourceRef};
use lightcraft_engine::memory;
use lightcraft_engine::pipeline::{self, DeepImage, DeepSamples, OutputDepth, PixelWindow, Rendered, StageCache};
use lightcraft_engine::{Session, gpu};
use lightcraft_raster::{Histogram, Plane, Rgba8};

use crate::near::{grown, margin, reads, spots_in, to_8_bits};
use crate::original::{PER_PIXEL, PER_SHOWN, SPARE};

/// For each pixel rendered at once: more than a view, as nothing of the last part is used again.
const PER_RENDERED: u64 = 210;

/// Pixels rendered at once.
const LEAST: u64 = 5 << 19;
const MOST: u64 = 16 << 20;

/// Makes the file, with what brightens the picture on an HDR screen.
type Encode = Box<dyn FnOnce(&Rendered, Option<&DeepImage>) -> Result<Vec<u8>, String> + Send>;

/// One photo's export, taken from the library.
pub(crate) struct PartsExport {
    job: RenderJob,
    /// What is brighter than white, for a JPEG with a gain map.
    hdr: Option<RenderJob>,
    encode: Encode,
    size: (usize, usize),
    native: u64,
}

/// What exporting photo `id` whole takes.
pub(crate) fn whole(s: &Session, id: PhotoId, o: &ExportOptions) -> u64 {
    s.catalog.photo(id).map_or(0, |p| {
        let (w, h) = output_size(p, o);
        u64::from(p.width) * u64::from(p.height) * PER_PIXEL + (w * h) as u64 * PER_SHOWN + SPARE
    })
}

/// As the engine prepares an export of its own.
pub(crate) fn prepare(s: &mut Session, id: PhotoId, o: &ExportOptions) -> Result<PartsExport, String> {
    let p = s.catalog.photo(id).ok_or("no such photo")?;
    let mut o = ExportOptions { hdr: o.hdr && p.develop.hdr.enabled, ..o.clone() };
    // (a place the person keeps private stays private)
    let is_unknown = s.map.locations.is_incomplete() && rules::valid_gps(p.meta.gps).is_some();
    o.remove_location |= is_unknown || s.map.locations.private_at(p.meta.gps).is_some();
    if let Some(mark) = &mut o.watermark {
        mark.expand_text(p, o.rights.as_deref());
    }
    let (size, native) = (output_size(p, &o), u64::from(p.width) * u64::from(p.height));
    let metadata = export_metadata(p, &s.catalog, &o);
    let keeps_alpha = o.format.keeps_alpha() && !o.hdr_output();
    let mut job = s.export_job_with_alpha(id, size.0, size.1, o.effective_space(), o.effective_depth(), keeps_alpha)?;
    job.request.exact_size = true;
    let hdr = if o.hdr_output() && o.format == ExportFormat::Jpeg {
        let mut hdr = s.export_job(id, size.0, size.1, o.effective_space(), OutputDepth::F32Hdr)?;
        hdr.request.exact_size = true;
        Some(hdr)
    } else {
        job.request.omit_deep_preview = true;
        None
    };
    let encode = Box::new(move |picture: &Rendered, hdr: Option<&DeepImage>| match hdr {
        Some(hdr) => encode_gain_map_jpeg(&picture.image, hdr, &o, metadata.as_ref()),
        None => encode_rendered(picture, &o, metadata.as_ref()),
    });
    Ok(PartsExport { job, hdr, encode, size, native })
}

impl PartsExport {
    /// The file. `available`: what the system still lets this app have (0: not known). `None`: `is_cancelled` said so.
    pub(crate) fn run(mut self, available: impl Fn() -> u64, is_cancelled: impl Fn() -> bool) -> Result<Option<Vec<u8>>, String> {
        let source = self.job.source.load_source()?;
        memory::release();
        let near = self.settle(&source);
        let reach = |window| near(window).1;
        self.job.source = SourceRef::Loaded(Box::new(source));
        if let Some(hdr) = &mut self.hdr {
            hdr.source = self.job.source.clone();
        }
        let (w, h) = self.size;
        // (still to come: the original's two copies for the GPU, and the picture)
        let picture = (w * h) as u64 * if self.hdr.is_some() { 16 } else { 12 };
        let left = available().saturating_sub(self.native * 24 + picture + SPARE);
        let at_once = (left / PER_RENDERED).clamp(LEAST, MOST);
        let largest = |parts: &[Piece]| parts.iter().map(|p| (p.read.w * p.read.h) as u64).max().unwrap_or(0);
        let no_room = "There is not enough memory for this photo's retouching. Export it smaller.";
        let mut windows = windows_of(w, h, at_once, &reach);
        let needed = largest(&windows);
        if needed > at_once {
            // (a spot reads from far away. As one part has to be that large, the others may be)
            if needed > at_once * 2 {
                return Err(no_room.into());
            }
            windows = windows_of(w, h, needed, &reach);
        }
        let stages = Arc::new(StageCache::default());
        // (at 8 bits the engine makes the parts larger itself, by more than they need)
        let has_auto = self.job.request.depth == OutputDepth::U8 && windows.iter().any(|p| near(p.window).2);
        let render = |job: &RenderJob| -> Result<Option<Rendered>, String> {
            let mut whole = Assembled::new(w, h);
            for &Piece { window, read, keep } in &windows {
                if is_cancelled() {
                    return Ok(None);
                }
                let mut job = job.clone();
                job.request.window = Some(read);
                if !job.settings.spots.is_empty() {
                    Arc::make_mut(&mut job.settings).spots = near(window).0;
                }
                let is_8_bits = has_auto && job.request.depth == OutputDepth::U8;
                if is_8_bits {
                    job.request.depth = OutputDepth::U16;
                    job.request.omit_deep_preview = true;
                }
                // (they keep the original on the GPU for the next part)
                let mut part = job.with_stages(stages.clone()).run().rendered?;
                if is_8_bits {
                    part.image = part.deep.take().as_ref().and_then(|deep| to_8_bits(deep, (read.x, read.y))).ok_or("the render has no samples")?;
                }
                stages.clear();
                whole.add(&part, read, keep)?;
            }
            Ok(Some(whole.rendered))
        };
        let Some(rendered) = render(&self.job)? else { return Ok(None) };
        let hdr = match &self.hdr {
            Some(job) => match render(job)? {
                Some(hdr) => Some(hdr.deep.ok_or("the HDR render has no float samples")?),
                None => return Ok(None),
            },
            None => None,
        };
        let PartsExport { job, hdr: hdr_job, encode, .. } = self;
        drop((job, hdr_job));
        gpu::trim_pool(0);
        memory::release();
        encode(&rendered, hdr.as_ref()).map(Some)
    }
}

impl PartsExport {
    /// Choose where retouched spots take their pixels from once, not in each part, and tell which of them a part needs and what it has
    /// to hold for them. The engine sees to that only for 8 bits.
    fn settle(&mut self, source: &DecodedSource) -> impl Fn(PixelWindow) -> (Vec<Spot>, PixelWindow, bool) + use<> {
        let info = source.info.as_ref().unwrap_or(&self.job.info);
        let mut settings = pipeline::upright::resolve(&source.image, info, &self.job.settings).into_owned();
        let offsets: Vec<_> = settings
            .spots
            .iter()
            .map(|spot| spot.source_offset.or_else(|| pipeline::spots::pick_source(&source.image, info, &settings, spot, None)))
            .collect();
        let frame = pipeline::frame_for(&source.image, info, &settings, true);
        for job in [Some(&mut self.job), self.hdr.as_mut()].into_iter().flatten() {
            for (spot, offset) in Arc::make_mut(&mut job.settings).spots.iter_mut().zip(&offsets) {
                spot.source_offset = *offset;
            }
        }
        for (spot, offset) in settings.spots.iter_mut().zip(offsets) {
            spot.source_offset = offset;
        }
        let (w, h) = self.size;
        move |window| {
            let near = spots_in(&settings, &frame, (w, h), window);
            let (read, has_auto) = reads(&settings, &near, &frame, (w, h), window);
            (near, read, has_auto)
        }
    }
}

/// A part of a picture to render.
struct Piece {
    /// What is kept, with what lies near it.
    window: PixelWindow,
    /// The same with what its spots read: what is rendered.
    read: PixelWindow,
    keep: PixelWindow,
}

/// The parts of a picture to render. What is kept of them meets without a gap. `reach`: a part with all it reads.
fn windows_of(w: usize, h: usize, at_once: u64, reach: &impl Fn(PixelWindow) -> PixelWindow) -> Vec<Piece> {
    let margin = margin(w, h);
    let side = (at_once as f64).sqrt() as usize;
    let cells = |length: usize, side: usize| {
        let core = if length <= side { length } else { side.saturating_sub(2 * margin).max(margin).max(1) };
        (0..length).step_by(core).map(move |from| (from, core.min(length - from))).collect::<Vec<_>>()
    };
    // (a side that is short leaves more for the other)
    let (across, down) = if w <= h {
        (cells(w, side), cells(h, if w < side { at_once as usize / w.max(1) } else { side }))
    } else {
        (cells(w, if h < side { at_once as usize / h.max(1) } else { side }), cells(h, side))
    };
    let mut left: Vec<_> = down.iter().rev().flat_map(|y| across.iter().rev().map(|x| PixelWindow { x: x.0, y: y.0, w: x.1, h: y.1 })).collect();
    let mut all = Vec::with_capacity(left.len());
    while let Some(keep) = left.pop() {
        let window = grown(keep, margin, (w, h));
        let read = reach(window);
        let is_small = read == window || (read.w * read.h) as u64 <= at_once;
        // (a spot that reads from far away: in a smaller part it asks for less beside itself)
        if is_small || keep.w.max(keep.h) <= margin.max(2) {
            all.push(Piece { window, read, keep });
        } else if keep.w >= keep.h {
            let half = keep.w / 2;
            left.extend([PixelWindow { x: keep.x + half, w: keep.w - half, ..keep }, PixelWindow { w: half, ..keep }]);
        } else {
            let half = keep.h / 2;
            left.extend([PixelWindow { y: keep.y + half, h: keep.h - half, ..keep }, PixelWindow { h: half, ..keep }]);
        }
    }
    all
}

/// A picture growing part by part.
struct Assembled {
    size: (usize, usize),
    rendered: Rendered,
}

impl Assembled {
    fn new(w: usize, h: usize) -> Self {
        let rendered = Rendered { image: Rgba8::new(0, 0), histogram: Histogram::of_srgb8(&Rgba8::new(0, 0)), deep: None, alpha: None };
        Self { size: (w, h), rendered }
    }

    fn add(&mut self, part: &Rendered, window: PixelWindow, keep: PixelWindow) -> Result<(), String> {
        let (w, h) = self.size;
        let place = Place { window, keep, width: w };
        let is_whole = |width: usize, height: usize| (width, height) == (window.w, window.h);
        if !part.image.is_empty() {
            if !is_whole(part.image.width, part.image.height) {
                return Err("a part of the export has another size than asked for".into());
            }
            if self.rendered.image.is_empty() {
                self.rendered.image = Rgba8::new(w, h);
            }
            place.copy(&part.image.data, &mut self.rendered.image.data, 1);
        }
        if let Some(deep) = &part.deep {
            if !is_whole(deep.width, deep.height) {
                return Err("a part of the export has another size than asked for".into());
            }
            let all = self.rendered.deep.get_or_insert_with(|| DeepImage {
                width: w,
                height: h,
                space: deep.space,
                samples: match deep.samples {
                    DeepSamples::U16(_) => DeepSamples::U16(vec![0; w * h * 3]),
                    DeepSamples::F32(_) => DeepSamples::F32(vec![0.0; w * h * 3]),
                },
            });
            match (&deep.samples, &mut all.samples) {
                (DeepSamples::U16(from), DeepSamples::U16(to)) => place.copy(from, to, 3),
                (DeepSamples::F32(from), DeepSamples::F32(to)) => place.copy(from, to, 3),
                _ => return Err("the parts of the export differ in depth".into()),
            }
        }
        if let Some(alpha) = &part.alpha {
            place.copy(&alpha.data, &mut self.rendered.alpha.get_or_insert_with(|| Plane::new(w, h)).data, 1);
        }
        Ok(())
    }
}

struct Place {
    window: PixelWindow,
    keep: PixelWindow,
    width: usize,
}

impl Place {
    fn copy<T: Copy>(&self, from: &[T], to: &mut [T], channels: usize) {
        let (window, keep) = (self.window, self.keep);
        let rows = to.chunks_exact_mut(self.width * channels).skip(keep.y).take(keep.h);
        for (row, source) in rows.zip(from.chunks_exact(window.w * channels).skip(keep.y - window.y)) {
            let at = (keep.x - window.x) * channels;
            row[keep.x * channels..(keep.x + keep.w) * channels].copy_from_slice(&source[at..at + keep.w * channels]);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{Piece, windows_of};

    #[test]
    fn the_parts_cover_the_picture_once_and_stay_small() {
        for (w, h, at_once) in [(8214, 5476, 3 << 20), (5476, 8214, 6 << 20), (300, 200, 3 << 20), (30_000, 900, 3 << 20), (1, 1, 1)] {
            let all = windows_of(w, h, at_once, &|window| window);
            assert_eq!(all.iter().map(|p| p.keep.w * p.keep.h).sum::<usize>(), w * h);
            for (i, Piece { window, keep: k, .. }) in all.iter().enumerate() {
                assert!(window.x <= k.x && window.y <= k.y && window.x + window.w >= k.x + k.w && window.y + window.h >= k.y + k.h);
                assert!(window.x + window.w <= w && window.y + window.h <= h);
                assert!(k.x == 0 || window.x < k.x, "sees what is beside it");
                assert!(all[..i].iter().map(|p| p.keep).all(|o| o.x + o.w <= k.x || k.x + k.w <= o.x || o.y + o.h <= k.y || k.y + k.h <= o.y));
                assert!(all.len() == 1 || window.w * window.h <= at_once as usize * 2, "{window:?}");
            }
        }
    }
}
