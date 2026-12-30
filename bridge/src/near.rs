//! What a part of a picture needs of what lies beside it. The engine takes far more: a part that touches a retouched spot grows by what
//! that spot reads, then touches others, and so on, which with many close together is most of the photo. Yet each spot reads the photo as
//! it was before all of them, so a part needs only those that reach into it. Around a brush with Auto Mask it takes twice as much.

use std::sync::Arc;

use lightcraft_engine::develop::{DevelopSettings, MaskShape, Spot};
use lightcraft_engine::pipeline::{DeepImage, DeepSamples, PixelWindow, geometry::Frame, lens_blur, masks, spots};
use lightcraft_raster::Rgba8;

/// As the desktop app's zoomed view: what lies this near, in shares of the long side, changes a pixel.
const MARGIN: f64 = 0.045;

/// In pixels of a picture of `w` by `h`.
pub(crate) fn margin(w: usize, h: usize) -> usize {
    (w.max(h) as f64 * MARGIN).ceil() as usize
}

pub(crate) fn grown(window: PixelWindow, by: usize, (w, h): (usize, usize)) -> PixelWindow {
    let (x, y) = (window.x.saturating_sub(by), window.y.saturating_sub(by));
    PixelWindow { x, y, w: (window.x + window.w + by).min(w) - x, h: (window.y + window.h + by).min(h) - y }
}

/// The spots of `settings` that change something in `window` of a picture of `size`, or in what a lens blur brings into it.
pub(crate) fn spots_in(settings: &DevelopSettings, frame: &Frame, size: (usize, usize), window: PixelWindow) -> Vec<Spot> {
    let ((w, h), scale) = (size, frame.px_per_long(size.0));
    let seen = lens_blur::window_for_reads(settings, masks::max_masks(frame, w, h), w, h, scale, window);
    let reaches_in = |l: spots::SpotLayout| l.bx < seen.x + seen.w && l.bx + l.bw > seen.x && l.by < seen.y + seen.h && l.by + l.bh > seen.y;
    settings.spots.iter().filter(|spot| spots::layout(spot, frame, w, h, scale).is_some_and(reaches_in)).cloned().collect()
}

/// Leave only the spots a view of `window` needs.
pub(crate) fn keep_near(settings: &mut Arc<DevelopSettings>, frame: &Frame, size: (usize, usize), window: PixelWindow) {
    if !settings.spots.is_empty() {
        let near = spots_in(settings, frame, size, grown(window, margin(size.0, size.1), size));
        if near.len() < settings.spots.len() {
            Arc::make_mut(settings).spots = near;
        }
    }
}

/// Dabs of a brush looked at before it counts as being everywhere.
const DABS: usize = 200_000;

/// `window` with what `near`, the spots that reach into it, and the brushes with Auto Mask read for it, and whether there is such a brush.
pub(crate) fn reads(settings: &DevelopSettings, near: &[Spot], frame: &Frame, size: (usize, usize), window: PixelWindow) -> (PixelWindow, bool) {
    let ((w, h), scale) = (size, frame.px_per_long(size.0));
    let (mut x0, mut y0) = (window.x as f64, window.y as f64);
    let (mut x1, mut y1) = (x0 + window.w as f64, y0 + window.h as f64);
    let asked = (x0, y0, x1, y1);
    let mut include = |from: (f64, f64), to: (f64, f64)| {
        if [from.0, from.1, to.0, to.1].iter().all(|v| v.is_finite()) {
            (x0, y0, x1, y1) = (x0.min(from.0), y0.min(from.1), x1.max(to.0), y1.max(to.1));
        }
    };
    for l in near.iter().filter_map(|spot| spots::layout(spot, frame, w, h, scale)) {
        let (left, top) = (l.bx as f64, l.by as f64);
        let (right, bottom) = (left + l.bw as f64, top + l.bh as f64);
        include((left, top), (right, bottom));
        // (between two pixels it reads both; without an offset it looks for one, up to 4.2 radii away)
        let ((dx, dy), around) = l.offset.map_or(((0.0, 0.0), 4.2 * f64::from(l.r) + 1.0), |(x, y)| ((f64::from(x), f64::from(y)), 1.0));
        include((left + dx - around, top + dy - around), (right + dx + around, bottom + dy + around));
    }
    // A dab changes pixels up to 2.5 radii from its middle: its own radius, and what makes the stroke follow the edges.
    let mut has_auto = false;
    for m in settings.masks.iter().filter(|m| m.visible) {
        let strokes = m.components.iter().filter_map(|c| if let MaskShape::Brush { strokes } = &c.shape { Some(strokes) } else { None });
        for stroke in strokes.flatten().filter(|s| s.auto_mask) {
            let dabs = masks::brush_dabs_within(stroke, &frame.for_mask(m.on_photo), w, h, DABS);
            let reach = 2.5 * dabs.r;
            let is_near =
                |d: &lightcraft_geom::Point| d.x + reach > asked.0 && d.x - reach < asked.2 && d.y + reach > asked.1 && d.y - reach < asked.3;
            if dabs.dabs.len() >= DABS || dabs.dabs.iter().any(is_near) {
                has_auto = true;
                include((asked.0 - reach - 1.0, asked.1 - reach - 1.0), (asked.2 + reach + 1.0, asked.3 + reach + 1.0));
            }
        }
    }
    let (x, y) = (x0.max(0.0).floor() as usize, y0.max(0.0).floor() as usize);
    let (right, bottom) = ((x1.ceil() as usize).min(w), (y1.ceil() as usize).min(h));
    (PixelWindow { x, y, w: right.saturating_sub(x).max(1), h: bottom.saturating_sub(y).max(1) }, has_auto)
}

/// Samples of 16 bits as 8, with the engine's ordered dither, which keeps a sky smooth. `origin`: where they begin in the whole picture.
pub(crate) fn to_8_bits(deep: &DeepImage, origin: (usize, usize)) -> Option<Rgba8> {
    let DeepSamples::U16(samples) = &deep.samples else { return None };
    let mut image = Rgba8::new(deep.width, deep.height);
    let pixels = samples.as_chunks::<3>().0;
    lightcraft_raster::par_rows(&mut image.data, deep.width.max(1), |y, row| {
        for (x, (to, from)) in row.iter_mut().zip(pixels.get(y * deep.width..).unwrap_or_default()).enumerate() {
            let offset = dither(origin.0 + x, origin.1 + y);
            let [r, g, b] = from.map(|v| {
                let level = f32::from(v) / 257.0;
                if level >= 254.9 { 255 } else { (level + offset) as u8 }
            });
            *to = [r, g, b, 255];
        }
    });
    Some(image)
}

/// Ordered (Bayer) dither over 8 by 8 pixels: 0 to 1.
fn dither(x: usize, y: usize) -> f32 {
    let rank = (0..3).fold(0, |rank, bit| rank << 2 | ((x ^ y) >> bit & 1) << 1 | y >> bit & 1);
    (rank as f32 + 0.5) / 64.0
}
