//! The editor's picture of a photo, and where on the photo a point of that picture is.

use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use lightcraft_engine::catalog::PhotoId;
use lightcraft_engine::develop::Hdr;
use lightcraft_engine::media::{RenderJob, ScreenFrame};
use lightcraft_engine::pipeline::{self, DeepSamples, DisplaySpace, OutputDepth, OutputSpace, PixelWindow, StageCache, geometry::Frame};
use lightcraft_engine::{Session, gpu, memory};
use lightcraft_geom::Point;

use crate::{Core, CoreError, Pixels, SoftProof};

/// Which picture of a photo to render.
#[derive(Debug, Clone, uniffi::Record)]
pub struct ViewRequest {
    pub photo: u64,
    /// The whole picture fits into this many pixels.
    pub max_width: u32,
    pub max_height: u32,
    /// Faster, for slider drags.
    pub draft: bool,
    /// `false`: the straightened photo with what the crop cuts off, for the crop tool.
    pub cropped: bool,
    /// Without the edits (the crop stays).
    pub before: bool,
    /// Drawn over the picture, or instead of it.
    pub overlay: Overlay,
    /// Only this part of the picture, for a view zoomed in; `None`: all of it.
    pub part: Option<Part>,
    /// As another colour space or a printer would hold it.
    #[uniffi(default = None)]
    pub proof: Option<SoftProof>,
}

/// Helps for the eye while editing.
#[derive(Debug, Clone, uniffi::Enum)]
pub enum Overlay {
    None,
    /// Where mask `id` works, or with `None` every visible one; `tint` (`0xRRGGBB`) and `opacity` (0 to 100) count for the
    /// views in colour.
    Mask {
        id: Option<u16>,
        view: MaskView,
        tint: u32,
        opacity: u8,
    },
    /// The global edits alone.
    WithoutMasks,
    /// Clipped highlights red, clipped shadows blue.
    Clipping,
    /// What a slider looks at while it is dragged with this help on: clipping for Whites, edges for Sharpening Masking…
    Control {
        id: String,
    },
    /// Small spots stand out; `threshold` 0 to 100.
    Spots {
        threshold: u8,
    },
    /// The colours of point colour sample `index`, the rest grey.
    PointColor {
        index: u8,
    },
}

/// How a mask is shown.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum MaskView {
    Color,
    ColorOnGray,
    PhotoOnBlack,
    PhotoOnWhite,
    WhiteOnBlack,
}

impl MaskView {
    fn for_engine(self) -> pipeline::MaskView {
        match self {
            Self::Color => pipeline::MaskView::Color,
            Self::ColorOnGray => pipeline::MaskView::ColorOnBw,
            Self::PhotoOnBlack => pipeline::MaskView::ImageOnBlack,
            Self::PhotoOnWhite => pipeline::MaskView::ImageOnWhite,
            Self::WhiteOnBlack => pipeline::MaskView::WhiteOnBlack,
        }
    }
}

impl Overlay {
    fn for_engine(&self) -> pipeline::Overlay {
        match self {
            Self::None | Self::WithoutMasks => pipeline::Overlay::None,
            Self::Mask { id, view, tint, opacity } => {
                let [_, r, g, b] = tint.to_be_bytes();
                let (color, opacity, view) = ([r, g, b], (*opacity).min(100), view.for_engine());
                match id {
                    Some(id) => pipeline::Overlay::Mask { id: *id, view, color, opacity },
                    None => pipeline::Overlay::AllMasks { view, color, opacity },
                }
            }
            Self::Clipping => pipeline::Overlay::ClipWarnings { shadows: true, highlights: true },
            Self::Control { id } => pipeline::Overlay::for_control(id).unwrap_or_default(),
            Self::Spots { threshold } => pipeline::Overlay::Spots(*threshold),
            Self::PointColor { index } => pipeline::Overlay::PointColorRange(*index),
        }
    }
}

/// A part of a picture, 0 to 1 from its top left corner.
#[derive(Debug, Clone, Copy, uniffi::Record)]
pub struct Part {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct RenderedView {
    pub pixels: Pixels,
    /// 3 × [`HISTOGRAM_BINS`] heights from 0 to 1: red, green, blue. Empty for a part.
    pub histogram: Vec<f32>,
    /// As in [`Core::view_key`], of what this really shows.
    pub key: u64,
}

/// 0 to 1 from the top left corner, of the picture on screen or of the photo.
#[derive(Debug, Clone, Copy, PartialEq, uniffi::Record)]
pub struct Position {
    pub x: f64,
    pub y: f64,
}

/// Which coordinates the engine wants.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum PhotoSpace {
    /// Spots, white balance, crop.
    Image,
    /// Masks, which stay on the subject when lens corrections move it.
    Mask,
    /// Perspective guides, which stay on the photo when the perspective is corrected.
    Guide,
}

/// Our id for the iPad's screen in the engine's render keys.
pub(crate) const DISPLAY_P3: u64 = 0x7061_6433;

pub const HISTOGRAM_BINS: usize = 128;

fn frame(s: &Session, id: PhotoId, cropped: bool, space: PhotoSpace) -> Option<Frame> {
    let p = s.catalog.photo(id)?;
    let d = &p.develop;
    let frame = Frame::with_lens(p.width.max(1) as usize, p.height.max(1) as usize, d, cropped, p.embedded_lens.as_deref());
    Some(match space {
        PhotoSpace::Image | PhotoSpace::Guide => frame,
        PhotoSpace::Mask => frame.for_mask(true).into_owned(),
    })
}

fn heights(channel: &[u32], scale: f32) -> impl Iterator<Item = f32> + '_ {
    let per_bin = channel.len().div_ceil(HISTOGRAM_BINS).max(1);
    // (the ends are clipped pixels, which would flatten everything else)
    channel.chunks(per_bin).map(move |bins| (bins.iter().sum::<u32>() as f32 / scale).min(1.0))
}

/// As in [`RenderedView::histogram`]; empty without pixels.
fn histogram(h: &lightcraft_raster::Histogram) -> Vec<f32> {
    if h.total == 0 {
        return Vec::new();
    }
    let peak = [&h.r, &h.g, &h.b].iter().flat_map(|c| c.iter().skip(1).take(c.len().saturating_sub(2))).max().copied().unwrap_or(1).max(1);
    let scale = (peak as f32) * h.r.len().div_ceil(HISTOGRAM_BINS).max(1) as f32;
    heights(&h.r, scale).chain(heights(&h.g, scale)).chain(heights(&h.b, scale)).collect()
}

/// What the engine worked out on the way to the active photo's last pictures: the sampled source, noise reduction, retouching,
/// masks, planes. A slider then costs only the steps after it, not the whole development again.
#[derive(Default)]
pub(crate) struct Stages {
    whole: Arc<StageCache>,
    part: Arc<StageCache>,
    idle: Mutex<Option<Idle>>,
}

/// How long nobody has needed them.
struct Idle {
    since: Instant,
    /// What the GPU recycles between two pictures was given back.
    trimmed: bool,
}

/// As in the desktop app: a pause between two sliders is shorter than the first, looking at a photo longer than the second.
const TRIM_AFTER: Duration = Duration::from_secs(5);
const CLEAR_AFTER: Duration = Duration::from_secs(60);

impl Stages {
    fn of(&self, request: &ViewRequest) -> Arc<StageCache> {
        if request.part.is_some() { self.part.clone() } else { self.whole.clone() }
    }

    pub(crate) fn clear(&self) {
        *self.idle() = None;
        self.whole.clear();
        self.part.clear();
        pipeline::haze::clear_cache();
        give_back();
    }

    pub(crate) fn bytes(&self) -> usize {
        [&self.whole, &self.part].into_iter().map(bytes_of).sum()
    }

    fn idle(&self) -> MutexGuard<'_, Option<Idle>> {
        self.idle.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// After a picture. Both together may have a quarter of the engine's memory; the ones in use stay longest.
    fn used(&self, is_part: bool, budget: usize) {
        // (zoomed in, the GPU's copy of the photo is among it, and the next pan needs that)
        *self.idle() = Some(Idle { since: Instant::now(), trimmed: is_part });
        let (own, other) = if is_part { (&self.part, &self.whole) } else { (&self.whole, &self.part) };
        for stages in [other, own] {
            if self.bytes() > budget / 4 {
                stages.clear();
            }
        }
    }

    /// Now and then: memory nobody needed for a while goes back, before iPadOS ends other apps, or this one, to get it.
    pub(crate) fn rest(&self, now: Instant) {
        let mut idle = self.idle();
        let Some(state) = idle.as_mut() else { return };
        let past = now.saturating_duration_since(state.since);
        if past >= CLEAR_AFTER {
            drop(idle);
            self.clear();
        } else if past >= TRIM_AFTER && !state.trimmed {
            state.trimmed = true;
            drop(idle);
            give_back();
        }
    }
}

fn bytes_of(stages: &Arc<StageCache>) -> usize {
    stages.bytes() + gpu::stage_bytes(stages)
}

fn give_back() {
    gpu::trim_pool(0);
    memory::release();
}

/// What a render made: pixels, or a texture with only the size in `rendered`.
pub(crate) struct Render {
    pub rendered: pipeline::Rendered,
    pub frame: Option<ScreenFrame>,
    pub histogram: Vec<f32>,
    /// The part of the picture this really is: whole pixels of the one asked for.
    pub part: Option<Part>,
    pub key: u64,
}

/// `hdr`: it has other pixels than an ordinary render of the same.
fn key_of(job: &RenderJob, hdr: bool) -> u64 {
    job.key ^ if hdr { 0x9e37_79b9_7f4a_7c15 } else { 0 }
}

impl Core {
    /// The engine's job for a request, whether it is an HDR one, and the part it really covers.
    fn job(&self, request: &ViewRequest, on_screen: bool, hdr: bool) -> Result<(RenderJob, bool, Option<Part>), CoreError> {
        let id = PhotoId(request.photo);
        let proof = request.proof.as_ref().map(SoftProof::for_engine).transpose()?;
        let missing = || CoreError::NoPhoto(request.photo);
        let (w, h) = (request.max_width.max(1) as usize, request.max_height.max(1) as usize);
        let mut real = None;
        let (job, hdr, is_active) = {
            let mut s = self.lock();
            let is_active = s.active() == Some(id);
            let hdr = hdr
                && proof.is_none()
                && !request.before
                && matches!(request.overlay, Overlay::None)
                && s.catalog.photo(id).is_some_and(|p| p.develop.hdr.enabled);
            let job = if request.before || request.part.is_some() {
                let (w, h) = frame(&s, id, request.cropped, PhotoSpace::Image).ok_or_else(missing)?.fit(w, h);
                let window = match request.part {
                    None => PixelWindow { x: 0, y: 0, w, h },
                    Some(p) => {
                        let at = |v: f64, size: usize| ((v.clamp(0.0, 1.0) * size as f64) as usize).min(size - 1);
                        let (x, y) = (at(p.x, w), at(p.y, h));
                        let length = |v: f64, size: usize, from: usize| ((v.max(0.0) * size as f64).ceil() as usize).clamp(1, size - from);
                        let window = PixelWindow { x, y, w: length(p.width, w, x), h: length(p.height, h, y) };
                        let of = |a: usize, b: usize| a as f64 / b as f64;
                        real = Some(Part { x: of(x, w), y: of(y, h), width: of(window.w, w), height: of(window.h, h) });
                        window
                    }
                };
                if request.before { s.region_job_before(id, w, h, window, request.cropped) } else { s.region_job(id, w, h, window, request.cropped) }
            } else {
                s.loupe_job(id, w, h, request.cropped)
            }
            .ok_or_else(missing)?;
            (job, hdr, is_active)
        };
        let mut job = if request.draft { job.draft() } else { job }.with_overlay(request.overlay.for_engine()).with_proof(proof);
        if matches!(request.overlay, Overlay::WithoutMasks) {
            job = job.without_masks();
        }
        if hdr {
            job = job.with_space(OutputSpace::DisplayP3);
            job.request.depth = OutputDepth::F32Hdr;
        } else {
            job.request.display = DisplaySpace::of(OutputSpace::DisplayP3, DISPLAY_P3);
            job.key ^= DISPLAY_P3;
            if on_screen {
                job = job.on_screen();
            }
        }
        // (kept views are sRGB)
        job.view_cache = None;
        // (the unedited photo stays as it is, and another photo is rendered once: they must not displace the edited one's)
        if is_active && !request.before {
            job = job.with_stages(self.stages.of(request));
        }
        Ok((job, hdr, real))
    }

    /// The whole picture of a job for the screen, in Display P3 and with what is known of the photo's last pictures.
    pub(crate) fn render_look(&self, mut job: RenderJob, draft: bool) -> Result<Render, CoreError> {
        if draft {
            job = job.draft();
        }
        job.request.display = DisplaySpace::of(OutputSpace::DisplayP3, DISPLAY_P3);
        job.key ^= DISPLAY_P3;
        job.view_cache = None;
        let key = job.key;
        let result = job.on_screen().with_stages(self.stages.whole.clone()).run();
        self.stages.used(false, memory::budget());
        self.lock().accept(&result);
        let rendered = result.rendered.map_err(CoreError::Render)?;
        let histogram = histogram(&rendered.histogram);
        Ok(Render { rendered, frame: result.frame, histogram, part: None, key })
    }

    /// `on_screen`: leave the result on the GPU if it is there. `hdr`: linear floats for an HDR edit.
    pub(crate) fn render(&self, request: &ViewRequest, on_screen: bool, hdr: bool) -> Result<Render, CoreError> {
        let (job, hdr, real) = self.job(request, on_screen, hdr)?;
        let key = key_of(&job, hdr);
        let result = job.run();
        self.stages.used(request.part.is_some(), memory::budget());
        self.lock().accept(&result);
        let rendered = result.rendered.map_err(CoreError::Render)?;
        // (as the engine shows an HDR edit's: SDR on the left half, what is above white on the right)
        let of_hdr = match rendered.deep.as_ref().map(|d| &d.samples) {
            Some(DeepSamples::F32(v)) if hdr => Some(lightcraft_raster::Histogram::of_hdr(v.as_chunks::<3>().0, Hdr::MAX_EV_LIMIT as f32)),
            _ => None,
        };
        let h = of_hdr.as_ref().unwrap_or(&rendered.histogram);
        let histogram = if request.part.is_some() { Vec::new() } else { histogram(h) };
        Ok(Render { rendered, frame: result.frame, histogram, part: real, key })
    }
}

#[uniffi::export]
impl Core {
    /// Render a photo for the editor, in Display P3.
    pub fn view(&self, request: ViewRequest) -> Result<RenderedView, CoreError> {
        let Render { rendered, histogram, key, .. } = self.render(&request, false, false)?;
        let image = rendered.image;
        Ok(RenderedView {
            pixels: Pixels { width: image.width as u32, height: image.height as u32, rgba: image.data.into_flattened() },
            histogram,
            key,
        })
    }

    /// Stands for the picture [`Core::frame`] or [`Core::view`] would give now: while it is the same, the picture on screen is still right.
    pub fn view_key(&self, request: ViewRequest, hdr: bool) -> Result<u64, CoreError> {
        let (job, hdr, _) = self.job(&request, true, hdr)?;
        Ok(key_of(&job, hdr))
    }

    /// Where the camera focused, on the cropped picture. `None`: the file does not say, or the crop cut it off.
    pub fn focus_area(&self, photo: u64) -> Option<Part> {
        let s = self.lock();
        let id = PhotoId(photo);
        let p = s.catalog.photo(id)?;
        let area = p.develop.orientation.map_norm_rect(p.meta.focus.as_ref()?.rect);
        let to_picture = frame(&s, id, true, PhotoSpace::Image)?.norm_to_out(1, 1);
        let corners =
            [(area.x0, area.y0), (area.x1, area.y0), (area.x0, area.y1), (area.x1, area.y1)].map(|(x, y)| to_picture.apply(Point::new(x, y)));
        let low = |v: fn(&Point) -> f64| corners.iter().map(v).fold(f64::INFINITY, f64::min);
        let high = |v: fn(&Point) -> f64| corners.iter().map(v).fold(f64::NEG_INFINITY, f64::max);
        let (x0, x1, y0, y1) = (low(|p| p.x), high(|p| p.x), low(|p| p.y), high(|p| p.y));
        let is_inside = |from: f64, to: f64| (0.0..=1.0).contains(&((from + to) / 2.0));
        (is_inside(x0, x1) && is_inside(y0, y1)).then_some(Part { x: x0, y: y0, width: x1 - x0, height: y1 - y0 })
    }

    /// How the picture of a photo lies on it, as its edits are now.
    pub fn photo_map(&self, photo: u64, cropped: bool) -> Result<Arc<PhotoMap>, CoreError> {
        let s = self.lock();
        let frame = |space| frame(&s, PhotoId(photo), cropped, space).ok_or(CoreError::NoPhoto(photo));
        Ok(Arc::new(PhotoMap { image: frame(PhotoSpace::Image)?, mask: frame(PhotoSpace::Mask)? }))
    }
}

/// Translates between points of a photo's picture and of the photo. A snapshot, so it answers at once: get a new one
/// when crop, rotation, lens or geometry settings change.
#[derive(uniffi::Object)]
pub struct PhotoMap {
    image: Frame,
    mask: Frame,
}

#[uniffi::export]
impl PhotoMap {
    /// The picture's width over its height.
    pub fn aspect(&self) -> f64 {
        self.image.aspect()
    }

    /// Pixels of the photo along the picture's long side: what 100 % is.
    pub fn native_long_edge(&self) -> f64 {
        let (w, h) = self.image.native_size();
        w.max(h)
    }

    /// The picture's width when the photo's long edge is 1: brush and spot sizes are parts of that edge.
    pub fn width_in_long_edges(&self) -> f64 {
        1.0 / self.image.px_per_long(1)
    }

    /// Points outside the photo come back below 0 or above 1.
    pub fn to_photo(&self, space: PhotoSpace, points: Vec<Position>) -> Vec<Position> {
        let map = self.image.out_to_norm(1, 1);
        points
            .into_iter()
            .map(|p| {
                let on_photo = map.apply(Point::new(p.x, p.y));
                let q = match space {
                    PhotoSpace::Image => on_photo,
                    PhotoSpace::Mask => self.mask.norm_to_mask(on_photo),
                    PhotoSpace::Guide => self.image.transformed_to_corrected(on_photo),
                };
                Position { x: q.x, y: q.y }
            })
            .collect()
    }

    /// The inverse of [`PhotoMap::to_photo`]. `None`: a point a strong lens correction moves out of the picture.
    pub fn from_photo(&self, space: PhotoSpace, points: Vec<Position>) -> Vec<Option<Position>> {
        let map = self.image.norm_to_out(1, 1);
        let of_mask = self.mask.mask_to_out(1, 1);
        points
            .into_iter()
            .map(|p| {
                let p = Point::new(p.x, p.y);
                let q = match space {
                    PhotoSpace::Image => map.apply(p),
                    PhotoSpace::Mask => of_mask(p)?,
                    PhotoSpace::Guide => map.apply(self.image.corrected_to_transformed(p)),
                };
                Some(Position { x: q.x, y: q.y })
            })
            .collect()
    }
}
