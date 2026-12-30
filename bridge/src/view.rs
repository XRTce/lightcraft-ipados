//! The editor's picture of a photo, and where on the photo a point of that picture is.

use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use lightcraft_color::Mat3;
use lightcraft_engine::catalog::PhotoId;
use lightcraft_engine::develop::{ChannelMixer, DevelopSettings, Hdr, LocalAdjustments, Mask, MixRow, WhiteBalance};
use lightcraft_engine::media::{DecodedSource, RenderJob, ScreenFrame, SourceLevel, SourceRef};
use lightcraft_engine::pipeline::{self, DeepSamples, DisplaySpace, OutputDepth, OutputSpace, PixelWindow, StageCache, geometry::Frame};
use lightcraft_engine::{Session, gpu, memory};
use lightcraft_geom::Point;
use lightcraft_raster::Rgb32f;

use crate::near::{keep_near, reads, spots_in, to_8_bits};
use crate::original::{Need, SPARE};
use crate::{Core, CoreError, Pixels, SoftProof, library};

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
    /// The white balance the last pictures of a photo were worked out with.
    balance: Mutex<Option<(u64, WhiteBalance)>>,
    /// The last part asked for, as [`part_key`] tells them apart, and how it was made to fit into memory: again, it takes no more than it did.
    fitting: Mutex<Option<(u64, ViewRequest)>>,
}

/// How long nobody has needed them.
struct Idle {
    since: Instant,
    /// What the GPU recycles between two pictures was given back.
    trimmed: bool,
    is_part: bool,
}

/// As in the desktop app: a pause between two sliders is shorter than the first, looking at a photo longer than the second.
const TRIM_AFTER: Duration = Duration::from_secs(5);
const CLEAR_AFTER: Duration = Duration::from_secs(60);
const GIVEN_BACK_AFTER: Duration = Duration::from_millis(150);

impl Stages {
    fn of(&self, request: &ViewRequest) -> Arc<StageCache> {
        if request.part.is_some() { self.part.clone() } else { self.whole.clone() }
    }

    fn fitting(&self) -> MutexGuard<'_, Option<(u64, ViewRequest)>> {
        self.fitting.lock().unwrap_or_else(PoisonError::into_inner)
    }

    pub(crate) fn clear(&self) {
        *self.idle() = None;
        *self.fitting() = None;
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

    /// After a picture. Both together may have `most` bytes; the ones in use stay longest.
    fn used(&self, is_part: bool, most: usize) {
        *self.idle() = Some(Idle { since: Instant::now(), trimmed: false, is_part });
        let (own, other) = if is_part { (&self.part, &self.whole) } else { (&self.whole, &self.part) };
        for stages in [other, own] {
            if self.bytes() > most {
                stages.clear();
            }
        }
    }

    /// Now and then: memory nobody needed for a while goes back, before iPadOS ends other apps, or this one, to get it.
    /// `true`: all of it went.
    pub(crate) fn rest(&self, now: Instant) -> bool {
        let mut idle = self.idle();
        let Some(state) = idle.as_mut() else { return false };
        let past = now.saturating_duration_since(state.since);
        if past >= CLEAR_AFTER {
            drop(idle);
            self.clear();
            return true;
        } else if past >= TRIM_AFTER && !state.trimmed {
            state.trimmed = true;
            // (zoomed in, the GPU's copy of the photo stays: the next pan needs it)
            let keep = u64::from(state.is_part);
            drop(idle);
            gpu::trim_pool(keep);
            memory::release();
        }
        false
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

/// How far a draft's white balance may be from the one it is worked out from (of a colour's value). The tones of the picture come from
/// before the mixer, so further away they would be off by more than anybody can see.
const MAX_BALANCE_CHANGE: f64 = 0.08;

/// Of a draft's pixels, every so many count in the histogram of an HDR edit. (Odd, so that it does not follow columns.)
const DRAFT_HISTOGRAM_STEP: usize = 13;

/// `hdr`: it has other pixels than an ordinary render of the same.
fn key_of(job: &RenderJob, hdr: bool) -> u64 {
    job.key ^ if hdr { 0x9e37_79b9_7f4a_7c15 } else { 0 }
}

/// The key of `window` of a picture that has `key`.
fn key_in(key: u64, window: PixelWindow) -> u64 {
    use std::hash::{DefaultHasher, Hash, Hasher};
    let mut hash = DefaultHasher::new();
    (key, window.x, window.y, window.w, window.h).hash(&mut hash);
    hash.finish()
}

/// How many pixels a job renders, at most.
fn pixels_of(job: &RenderJob) -> u64 {
    job.request.window.map_or(job.request.max_w * job.request.max_h, |part| part.w * part.h) as u64
}

/// What tells one part from another, whatever the edits.
fn part_key(request: &ViewRequest, hdr: bool) -> u64 {
    use std::hash::{DefaultHasher, Hash, Hasher};
    let mut hash = DefaultHasher::new();
    let part = request.part.map(|p| [p.x, p.y, p.width, p.height].map(f64::to_bits));
    (request.photo, request.max_width, request.max_height, request.cropped, request.before, hdr, part).hash(&mut hash);
    matches!(request.overlay, Overlay::None).hash(&mut hash);
    hash.finish()
}

/// The engine keeps a blurred photo until one of the masks that blur it changes, in whatever way: a mask's Temperature would
/// cost noise reduction and blur at every step. So a mask that blurs becomes two of the same shape: one that only blurs, and one with
/// the rest. The picture is the same.
fn blur_apart(job: &mut RenderJob, long_edge: usize) {
    let settings = &job.settings;
    let is_focus = |m: &Mask| settings.lens_blur.enabled && settings.lens_blur.focus_mask == Some(m.id);
    let blurs = |m: &Mask| !m.adjust.lens_blur_off && m.adjust.lens_blur > 0.0 || is_focus(m);
    let shown = |m: &&Mask| m.visible && !m.components.is_empty();
    let extra = settings.masks.iter().filter(shown).filter(|m| blurs(m)).count();
    // (the engine applies only so many masks, the fewer the larger the photo)
    if extra == 0 || settings.masks.iter().filter(shown).count() + extra > pipeline::masks::cap_for(long_edge, long_edge) {
        return;
    }
    let mut next = settings.next_mask_id();
    let mut focus = settings.lens_blur.focus_mask;
    let mut masks = Vec::with_capacity(settings.masks.len() + extra);
    for m in &settings.masks {
        let mut rest = m.clone();
        if shown(&m) && blurs(m) {
            let a = &m.adjust;
            let (lens_blur, lens_blur_off, lens_blur_outside) = (a.lens_blur, a.lens_blur_off, a.lens_blur_outside);
            let (lens_blur_boost, lens_blur_transition, amount) = (a.lens_blur_boost, a.lens_blur_transition, a.amount);
            let adjust =
                LocalAdjustments { lens_blur, lens_blur_off, lens_blur_outside, lens_blur_boost, lens_blur_transition, amount, ..Default::default() };
            let blur = Mask {
                id: next,
                name: String::new(),
                adjust,
                disabled_sections: Vec::new(),
                point_colors: Vec::new(),
                curve: Default::default(),
                ..m.clone()
            };
            if is_focus(m) {
                focus = Some(next);
            }
            next += 1;
            masks.push(blur);
            rest.adjust.lens_blur = 0.0;
        }
        masks.push(rest);
    }
    let mut new = (**settings).clone();
    new.masks = masks;
    new.lens_blur.focus_mask = focus;
    job.settings = Arc::new(new);
}

/// A step of the white balance would have the engine measure the photo's noise and reduce it anew, each time. So while a slider
/// moves, the balance stays what it was (`base`), and the change goes into the channel mixer, which comes right after. `false`: too
/// far from the base for the same picture, so the job is as it was.
fn balance_apart(job: &mut RenderJob, base: WhiteBalance) -> bool {
    let settings = &job.settings;
    if settings.wb == base {
        return true;
    }
    let mut new = (**settings).clone();
    new.wb = base;
    let of = |s: &DevelopSettings| pipeline::local::wb_matrix_for(&job.info, s).map_or(Mat3::IDENTITY, |m| Mat3(m.map(|r| r.map(f64::from))));
    let Some(undo) = of(&new).inverse() else { return false };
    let change = of(settings).mul(&undo);
    if change.0.iter().flatten().zip(Mat3::IDENTITY.0.iter().flatten()).any(|(a, b)| !a.is_finite() || (a - b).abs() > MAX_BALANCE_CHANGE) {
        return false;
    }
    let mixer = if settings.section_enabled("channelMixer") { settings.channel_mixer } else { ChannelMixer::default() };
    let rows = Mat3(mixer.rows()).mul(&change).0;
    // (what the mixer can hold)
    if rows.iter().flatten().any(|v| !v.is_finite() || v.abs() > 200.0) {
        return false;
    }
    let [red, green, blue] = rows.map(|[red, green, blue]| MixRow { red, green, blue });
    new.channel_mixer = ChannelMixer { red, green, blue };
    new.disabled_sections.retain(|s| s != "channelMixer");
    job.settings = Arc::new(new);
    true
}

/// A part of a picture and what it reads beside itself.
struct Read {
    asked: PixelWindow,
    all: PixelWindow,
    has_auto: bool,
}

struct Job {
    job: RenderJob,
    hdr: bool,
    /// The part of the picture it really covers.
    part: Option<Part>,
    /// What to keep of what is rendered.
    keep: Option<PixelWindow>,
}

/// For each pixel of a view that is made anew while what was worked out for it is still there, beside what it takes without that.
const PER_KEPT: u64 = 70;

/// With this many bytes a view is made again as it was the last time.
const ENOUGH_AGAIN: u64 = 500 << 20;

/// A view is made no coarser than this for want of memory: less would not be the photo any more.
const COARSEST: f64 = 0.3;

impl Core {
    /// The engine's job for a request.
    fn job(&self, request: &ViewRequest, on_screen: bool, hdr: bool) -> Result<Job, CoreError> {
        let id = PhotoId(request.photo);
        let proof = request.proof.as_ref().map(SoftProof::for_engine).transpose()?;
        let is_proof = proof.is_some();
        let missing = || CoreError::NoPhoto(request.photo);
        let (w, h) = (request.max_width.max(1) as usize, request.max_height.max(1) as usize);
        let (mut real, mut read) = (None, None);
        let (job, hdr, is_active, long_edge) = {
            let mut s = self.lock();
            let long_edge = s.catalog.photo(id).map_or(0, |p| p.width.max(p.height) as usize);
            let is_active = s.active() == Some(id);
            let hdr = hdr
                && proof.is_none()
                && !request.before
                && matches!(request.overlay, Overlay::None)
                && s.catalog.photo(id).is_some_and(|p| p.develop.hdr.enabled);
            let job = if request.before || request.part.is_some() {
                let picture = frame(&s, id, request.cropped, PhotoSpace::Image).ok_or_else(missing)?;
                let (w, h) = picture.fit(w, h);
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
                s.render_job(id, w, h, request.before, request.cropped).map(|mut job| {
                    job.request.window = Some(window);
                    job.key = key_in(job.key, window);
                    // (a perspective still to be found: where a spot is on the picture is not known yet)
                    if request.part.is_some() && !request.before && !pipeline::upright::needs_resolution(&job.settings) {
                        let near = spots_in(&job.settings, &picture, (w, h), window);
                        let (with_reads, has_auto) = reads(&job.settings, &near, &picture, (w, h), window);
                        read = Some(Read { asked: window, all: with_reads, has_auto });
                        keep_near(&mut job.settings, &picture, (w, h), window);
                    }
                    job
                })
            } else {
                s.loupe_job(id, w, h, request.cropped)
            }
            .ok_or_else(missing)?;
            (job, hdr, is_active, long_edge)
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
        blur_apart(&mut job, long_edge);
        // (a negative is turned with its balance)
        if is_active && !request.before && !job.settings.negative.enabled {
            let mut base = self.stages.balance.lock().unwrap_or_else(PoisonError::into_inner);
            let is_near = request.draft && base.is_some_and(|(photo, wb)| photo == request.photo && balance_apart(&mut job, wb));
            if !is_near {
                *base = Some((request.photo, job.settings.wb));
            }
        }
        // (the unedited photo stays as it is, and another photo is rendered once: they must not displace the edited one's)
        if is_active && !request.before {
            job = job.with_stages(self.stages.of(request));
        }
        // The engine makes a part larger only at 8 bits, and for a brush with Auto Mask by more than it needs.
        let keep = read.filter(|r| r.all != r.asked && (hdr || r.has_auto && matches!(request.overlay, Overlay::None) && !is_proof)).map(|r| {
            job.request.window = Some(r.all);
            if !hdr {
                job = job.clone().with_space(OutputSpace::DisplayP3);
                job.request.depth = OutputDepth::U16;
                job.request.omit_deep_preview = true;
            }
            PixelWindow { x: r.asked.x - r.all.x, y: r.asked.y - r.all.y, ..r.asked }
        });
        Ok(Job { job, hdr, part: real, keep })
    }

    /// The whole picture of a job for the screen, in Display P3 and with what is known of the photo's last pictures.
    pub(crate) fn render_look(&self, mut job: RenderJob, draft: bool) -> Result<Render, CoreError> {
        if draft {
            job = job.draft();
        }
        job.request.display = DisplaySpace::of(OutputSpace::DisplayP3, DISPLAY_P3);
        job.key ^= DISPLAY_P3;
        job.view_cache = None;
        let (key, pixels) = (job.key, pixels_of(&job));
        let result = job.on_screen().with_stages(self.stages.whole.clone()).run();
        self.stages.used(false, self.most_kept(pixels));
        self.lock().accept(&result);
        let rendered = result.rendered.map_err(CoreError::Render)?;
        let histogram = histogram(&rendered.histogram);
        Ok(Render { rendered, frame: result.frame, histogram, part: None, key })
    }

    /// Before a picture is made: see that there is room for it, and for a view zoomed in read the photo no larger than there is. If not even
    /// that is enough, the answer is a request for a coarser picture of the same part.
    fn make_room(&self, job: &mut RenderJob, request: &ViewRequest) -> Result<Option<ViewRequest>, CoreError> {
        let need = {
            let s = self.lock();
            let id = PhotoId(request.photo);
            let missing = || CoreError::NoPhoto(request.photo);
            let photo = s.catalog.photo(id).ok_or_else(missing)?;
            let native = (u64::from(photo.width), u64::from(photo.height));
            let picture = frame(&s, id, request.cropped, PhotoSpace::Image).ok_or_else(missing)?;
            let ((w, h), (fw, fh)) = (picture.fit(request.max_width.max(1) as usize, request.max_height.max(1) as usize), picture.native_size());
            let shown = job.request.window.map_or(w * h, |part| {
                // (at 8 bits the engine makes it larger)
                let is_8_bits = job.request.depth == OutputDepth::U8;
                let all =
                    if is_8_bits { pipeline::spots::window_for_reads(&job.settings, &picture, w, h, picture.px_per_long(w), part) } else { part };
                all.w * all.h
            }) as u64;
            // (of a crop, the original needs as many more pixels as it is larger)
            let edge = native.0.max(native.1) as f64 * w.max(h) as f64 / fw.max(fh).max(1.0);
            Need { native, edge: edge as u64, shown, is_double: false }
        };
        let available = self.available();
        if job.request.window.is_none() {
            if matches!(job.source, SourceRef::File { .. }) && available > 0 && available < need.whole() {
                self.original.clear();
                self.room_for(need.whole());
            }
            return Ok(None);
        }
        if job.level != SourceLevel::Full {
            return Ok(None);
        }
        if available == 0 || available >= need.whole() {
            self.original.provide(job, need, |_| available).map_err(CoreError::Render)?;
            return Ok(None);
        }
        let is_there = self.original.holds(job, need);
        if is_there && available >= need.beside_source() {
            self.original.provide(job, need, |_| available).map_err(CoreError::Render)?;
            return Ok(None);
        }
        // (the engine's own copy of the photo goes as well: it is read again, as large as there is room for)
        let was_loaded = matches!(job.source, SourceRef::Loaded(_));
        if was_loaded {
            job.source = SourceRef::Loaded(Box::new(DecodedSource::new(Arc::new(Rgb32f::new(1, 1)), None)));
        }
        let mut left = self.room_for(if is_there { need.beside_source() } else { need.whole() });
        if is_there && left < need.beside_source() {
            self.original.clear();
            left = self.room_for(need.whole());
        }
        let is_there = is_there && self.original.holds(job, need);
        let least = if is_there { need.beside_source() } else { need.sharp() };
        if left < least && request.max_width > 1 {
            let scale = need.scale_for(left, is_there).clamp(COARSEST, 0.98);
            let side = |v: u32| ((f64::from(v) * scale) as u32).max(1);
            return Ok(Some(ViewRequest { max_width: side(request.max_width), max_height: side(request.max_height), ..request.clone() }));
        }
        if was_loaded {
            return Ok(Some(request.clone()));
        }
        self.original.provide(job, need, |_| left).map_err(CoreError::Render)?;
        Ok(None)
    }

    /// Whether the photo behind a view need not be read from its file.
    fn is_at_hand(&self, job: &RenderJob) -> bool {
        matches!(job.source, SourceRef::Loaded(_)) || self.original.has(job)
    }

    /// How many bytes of what views worked out may stay after one of `pixels`. All of it while there is room to make the same view anew
    /// beside it: a slider's step then takes a thirtieth of the time.
    fn most_kept(&self, pixels: u64) -> usize {
        if self.available() >= SPARE + pixels * PER_KEPT { usize::MAX } else { memory::budget() / 4 }
    }

    pub(crate) fn available(&self) -> u64 {
        let meter = self.meter.lock().unwrap_or_else(PoisonError::into_inner).clone();
        meter.map_or(0, |m| m.available())
    }

    /// Whether there are `bytes` for a while of work beside the editor. Lets go of what the editor would only make faster.
    pub(crate) fn has_room(&self, bytes: u64) -> bool {
        let available = self.available();
        if available == 0 || available >= bytes {
            return true;
        }
        self.original.clear();
        self.room_for(bytes) >= bytes
    }

    /// Let go of what can be made again until there are `bytes`, and say how many there are.
    fn room_for(&self, bytes: u64) -> u64 {
        self.stages.clear();
        let mut available = self.available();
        if available == 0 || available >= bytes {
            return available;
        }
        library::free_memory(&mut self.lock());
        // (the GPU gives back what it held a moment later)
        let (start, mut grew) = (Instant::now(), Instant::now());
        while available < bytes && grew.elapsed() < GIVEN_BACK_AFTER && start.elapsed() < GIVEN_BACK_AFTER * 5 {
            std::thread::sleep(Duration::from_millis(10));
            give_back();
            let now = self.available();
            if now > available + (16 << 20) {
                grew = Instant::now();
            }
            available = now;
        }
        available
    }

    /// `on_screen`: leave the result on the GPU if it is there. `hdr`: linear floats for an HDR edit.
    pub(crate) fn render(&self, request: &ViewRequest, on_screen: bool, hdr: bool) -> Result<Render, CoreError> {
        let mut made = self.job(request, on_screen, hdr)?;
        let key = key_of(&made.job, made.hdr);
        let this = part_key(request, hdr);
        let before = self.stages.fitting().clone().filter(|(k, _)| *k == this && self.available() >= ENOUGH_AGAIN).map(|(_, request)| request);
        let mut fitting = before.clone().unwrap_or_else(|| request.clone());
        if before.is_some() {
            made = self.job(&fitting, on_screen, hdr)?;
        }
        if before.is_none() || !self.is_at_hand(&made.job) {
            // (coarser once or twice; then it is made with what there is)
            for _ in 0..4 {
                let Some(next) = self.make_room(&mut made.job, &fitting)? else { break };
                made = self.job(&next, on_screen, hdr)?;
                fitting = next;
            }
        } else {
            self.original.reuse(&mut made.job);
        }
        if request.part.is_some() {
            *self.stages.fitting() = Some((this, fitting));
        }
        let Job { job, hdr, part: real, keep } = made;
        let is_deep = job.request.depth == OutputDepth::U16;
        let pixels = pixels_of(&job);
        let origin = job.request.window.zip(keep).map_or((0, 0), |(all, k)| (all.x + k.x, all.y + k.y));
        let result = job.run();
        self.stages.used(request.part.is_some(), self.most_kept(pixels));
        self.lock().accept(&result);
        let mut rendered = result.rendered.map_err(CoreError::Render)?;
        if let Some(k) = keep {
            rendered.deep = rendered.deep.map(|deep| deep.crop(k.x, k.y, k.w, k.h));
        }
        if is_deep {
            let deep = rendered.deep.take();
            rendered.image =
                deep.as_ref().and_then(|deep| to_8_bits(deep, origin)).ok_or_else(|| CoreError::Render("the render has no samples".into()))?;
        }
        // (as the engine shows an HDR edit's: SDR on the left half, what is above white on the right)
        let of_hdr = match rendered.deep.as_ref().map(|d| &d.samples) {
            Some(DeepSamples::F32(v)) if hdr => {
                let pixels = v.as_chunks::<3>().0;
                let of = |pixels: &[[f32; 3]]| lightcraft_raster::Histogram::of_hdr(pixels, Hdr::MAX_EV_LIMIT as f32);
                // (a third of the time of a slider's step: there, a sample of the pixels draws the same curve)
                Some(if request.draft { of(&pixels.iter().step_by(DRAFT_HISTOGRAM_STEP).copied().collect::<Vec<_>>()) } else { of(pixels) })
            }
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
        let Job { job, hdr, .. } = self.job(&request, true, hdr)?;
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

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;

    /// A mask that blurs and one that does not, each with other settings: apart, they make the same picture, and a slider of the
    /// mask leaves what only blurs as it is.
    #[test]
    fn a_mask_and_its_blur_apart_make_the_same_picture() {
        let core = Core::demo();
        let id = core.grid()[0].id;
        let run = |command: &str, p: serde_json::Value| core.execute(command.into(), p.to_string()).unwrap();
        run("library.select", json!({"ids": [id]}));
        for (kind, values) in [
            (
                json!({"kind": "radial", "center": [0.5, 0.4], "rx": 0.25, "ry": 0.2, "feather": 50.0}),
                json!({"lens_blur": 60, "lens_blur_boost": 30, "temp": 70, "exposure": 0.8, "amount": 60}),
            ),
            (json!({"kind": "luminanceRange"}), json!({"saturation": -60, "clarity": 40})),
            (
                json!({"kind": "linear", "start": [0.5, 0.2], "end": [0.5, 0.9]}),
                json!({"lens_blur": 30, "lens_blur_outside": true, "contrast": 50, "dehaze": 20}),
            ),
        ] {
            run("mask.add", kind);
            let mask = core.lock().active_mask;
            run("mask.adjust", json!({"id": mask, "values": values}));
        }
        let job = || core.lock().loupe_job(PhotoId(id), 500, 400, true).unwrap();
        let (whole, mut apart) = (job(), job());
        blur_apart(&mut apart, 6000);
        assert_eq!(apart.settings.masks.len(), 5);
        let blurs = |job: &RenderJob| job.settings.masks.iter().filter(|m| m.adjust.lens_blur > 0.0).cloned().collect::<Vec<_>>();
        run("mask.adjust", json!({"id": 1, "values": {"temp": -20}}));
        let mut later = job();
        blur_apart(&mut later, 6000);
        assert_eq!(blurs(&later), blurs(&apart));
        let picture = |mut job: RenderJob| {
            job.view_cache = None;
            job.run().rendered.unwrap().image.data
        };
        let (a, b) = (picture(whole), picture(apart));
        let far = a.iter().zip(&b).flat_map(|(a, b)| a.iter().zip(b).map(|(a, b)| a.abs_diff(*b))).max();
        assert!(far <= Some(1), "they differ by {far:?}");
        // (a photo so large that the engine would leave masks out keeps them as they are)
        let mut large = job();
        blur_apart(&mut large, 20_000);
        assert_eq!(large.settings.masks.len(), 3);
    }

    /// While a slider moves, the change of the white balance comes after noise reduction: the picture looks the same, and too far
    /// from the balance it is worked out from, it is not done.
    #[test]
    fn a_step_of_the_white_balance_shows_what_the_whole_development_shows() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("a.dng");
        std::fs::write(&file, crate::tests_edit::bayer_dng(1500, 1000)).unwrap();
        let raw = Core::open(dir.path().join("Library").to_string_lossy().into_owned()).unwrap();
        raw.import_photos(json!({"paths": [file]}).to_string(), None).unwrap();
        let demo = Core::demo();
        let ids = |core: &Core, n: usize| core.grid().iter().take(n).map(|p| p.id).collect::<Vec<_>>();
        for (core, id) in ids(&raw, 1).into_iter().map(|id| (&raw, id)).chain(ids(&demo, 3).into_iter().map(|id| (&demo, id))) {
            let run = |command: &str, p: serde_json::Value| core.execute(command.into(), p.to_string()).unwrap();
            run("library.select", json!({"ids": [id]}));
            run("mask.add", json!({"kind": "luminanceRange", "lo": 0.4, "hi": 0.8}));
            let mask = core.lock().active_mask;
            run("mask.adjust", json!({"id": mask, "values": {"exposure": 0.7}}));
            for (control, value) in [("light.highlights", -60.0), ("light.shadows", 60.0), ("effects.clarity", 40.0)] {
                core.set_control(control.into(), value).unwrap();
            }
            let temp = core.develop().unwrap().controls.iter().find(|c| c.id.starts_with("wb.temp")).unwrap().clone();
            let job = || {
                let mut job = core.lock().loupe_job(PhotoId(id), 500, 400, true).unwrap().draft();
                job.view_cache = None;
                job
            };
            let base = job().settings.wb;
            let mut done = 0;
            for share in [-0.3, -0.02, -0.01, 0.01, 0.02, 0.3] {
                core.set_control(temp.id.clone(), (temp.value + share * (temp.max - temp.min)).clamp(temp.min, temp.max)).unwrap();
                let mut apart = job();
                if !balance_apart(&mut apart, base) {
                    assert_eq!(apart.settings, job().settings);
                    continue;
                }
                done += 1;
                assert_eq!(apart.settings.wb, base);
                let picture = |job: RenderJob| job.run().rendered.unwrap().image.data;
                let (a, b) = (picture(job()), picture(apart));
                let mut far: Vec<u8> = a.iter().zip(&b).flat_map(|(a, b)| a.iter().zip(b).map(|(a, b)| a.abs_diff(*b))).collect();
                far.sort_unstable();
                assert!(far[far.len() * 99 / 100] <= 4, "photo {id}, {share}: {} of 255", far[far.len() * 99 / 100]);
            }
            assert!((2..6).contains(&done), "photo {id}: {done} steps were near");
        }
    }
}
