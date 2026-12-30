//! The original behind a view zoomed in. Whole, it is there three times for a moment: decoded, on its way to the GPU, and on it. iPadOS
//! ends an app that takes too much without a word, so a large photo is loaded no larger than there is room for.

use std::sync::{Mutex, MutexGuard, PoisonError};

use lightcraft_engine::camera_profiles::cache_key;
use lightcraft_engine::media::{DecodedSource, RenderJob, SourceLevel, SourceRef};

/// What the system still lets this app have.
#[uniffi::export(with_foreign)]
pub trait MemoryMeter: Send + Sync {
    /// In bytes; 0: not known.
    fn available(&self) -> u64;
}

/// For each pixel of the original: decoding a raw, and later the three copies of twelve bytes.
pub(crate) const PER_PIXEL: u64 = 36;
/// For each pixel the GPU makes smaller first, when the original has more than the view needs.
const PER_FITTED: u64 = 24;
/// For each pixel of the view, with masks and HDR.
pub(crate) const PER_SHOWN: u64 = 220;
/// What stays free for everything else.
pub(crate) const SPARE: u64 = 300 << 20;

/// A photo's original and a view of it.
#[derive(Debug, Clone, Copy)]
pub(crate) struct Need {
    /// The original's sides.
    pub native: (u64, u64),
    /// The long side the original needs for the view to be sharp.
    pub edge: u64,
    /// Pixels of the view.
    pub shown: u64,
    /// It is decoded twice: as it is, and without its noise.
    pub is_double: bool,
}

impl Need {
    fn long(&self) -> u64 {
        self.native.0.max(self.native.1).max(1)
    }

    fn pixels(&self, edge: u64) -> u64 {
        let of = |side: u64| (side * edge).div_ceil(self.long());
        of(self.native.0) * of(self.native.1)
    }

    fn bytes(&self, edge: u64) -> u64 {
        let fitted = if edge > self.edge { self.pixels(self.edge) * PER_FITTED } else { 0 };
        self.pixels(edge) * if self.is_double { PER_PIXEL * 2 } else { PER_PIXEL } + fitted + self.shown * PER_SHOWN + SPARE
    }

    /// To make the picture from an original that is there.
    pub(crate) fn beside_source(&self) -> u64 {
        self.shown * PER_SHOWN + SPARE
    }

    /// To load as much of it as the view can show.
    pub(crate) fn sharp(&self) -> u64 {
        self.bytes(self.edge.min(self.long()))
    }

    /// How much smaller, along each side, the view has to be for `available` bytes.
    pub(crate) fn scale_for(&self, available: u64, is_there: bool) -> f64 {
        let all = if is_there { self.beside_source() } else { self.sharp() };
        (available.saturating_sub(SPARE) as f64 / (all - SPARE).max(1) as f64).sqrt()
    }

    /// To load all of it.
    pub(crate) fn whole(&self) -> u64 {
        self.bytes(self.long())
    }

    /// The long side to load the original with. All of it if there is room, as every other part and zoom can use that; else what
    /// this view needs; else what there is room for.
    pub(crate) fn edge_for(&self, available: u64) -> u64 {
        let long = self.long();
        // (in steps, so that the next little zoom does not decode again)
        let sharp = self.edge.div_ceil(long.div_ceil(8)).saturating_mul(long.div_ceil(8)).min(long);
        if available == 0 || self.bytes(long) <= available {
            return long;
        }
        if self.bytes(sharp) <= available {
            return sharp;
        }
        // (never less than the whole picture is made from)
        let least = (SourceLevel::Preview.max_edge() as u64).min(long);
        (1..8).rev().map(|n| long * n / 8).filter(|e| *e < sharp && *e > least).find(|e| self.bytes(*e) <= available).unwrap_or(least)
    }
}

/// The one loaded last.
#[derive(Default)]
pub(crate) struct Original {
    kept: Mutex<Option<Kept>>,
}

struct Kept {
    what: String,
    /// The longest side a view may need for this to be the right one: more than it has, when there was no room for more.
    good_for: u64,
    profiles: u64,
    source: DecodedSource,
}

impl Kept {
    fn is(&self, what: &str, need: Need) -> bool {
        self.what == what && self.profiles == cache_key() && self.good_for >= need.edge
    }
}

/// What tells the original of `job` from others.
fn what_of(job: &RenderJob) -> Option<String> {
    let SourceRef::File { path, denoise, camera_profile, outliers, infrared, lens, .. } = &job.source else { return None };
    let (denoise, profile) = (denoise.as_ref().map(|(spec, _)| &spec.key), camera_profile.as_ref().map(|(id, _)| id));
    Some(format!("{path} {:?} {denoise:?} {profile:?} {outliers} {infrared} {lens:?}", job.source_key))
}

impl Original {
    /// Whether one for `job` is here, however large.
    pub(crate) fn has(&self, job: &RenderJob) -> bool {
        what_of(job).is_some_and(|what| self.kept().as_ref().is_some_and(|k| k.what == what && k.profiles == cache_key()))
    }

    /// Give `job` the one that is here.
    pub(crate) fn reuse(&self, job: &mut RenderJob) {
        if job.level == SourceLevel::Full
            && self.has(job)
            && let Some(k) = self.kept().as_ref()
        {
            job.source = SourceRef::Loaded(Box::new(k.source.clone()));
        }
    }

    /// Whether the one for `job` and what it needs is here.
    pub(crate) fn holds(&self, job: &RenderJob, need: Need) -> bool {
        what_of(job).is_some_and(|what| self.kept().as_ref().is_some_and(|k| k.is(&what, need)))
    }

    fn kept(&self) -> MutexGuard<'_, Option<Kept>> {
        self.kept.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// The photo that is here.
    #[cfg(test)]
    pub(crate) fn image(&self) -> Option<std::sync::Arc<lightcraft_raster::Rgb32f>> {
        self.kept().as_ref().map(|k| k.source.image.clone())
    }

    pub(crate) fn clear(&self) {
        *self.kept() = None;
    }

    /// Give `job` the original it needs, if it would load it from the file. `room` empties what can be made again and says what is
    /// available then.
    pub(crate) fn provide(&self, job: &mut RenderJob, mut need: Need, room: impl FnOnce(Need) -> u64) -> Result<(), String> {
        if job.level != SourceLevel::Full {
            return Ok(());
        }
        let Some(what) = what_of(job) else { return Ok(()) };
        let SourceRef::File { max_edge, denoise, .. } = &mut job.source else { return Ok(()) };
        need.is_double = denoise.is_some();
        let long = need.long();
        if let Some(k) = self.kept().as_ref().filter(|k| k.is(&what, need)) {
            job.source = SourceRef::Loaded(Box::new(k.source.clone()));
            return Ok(());
        }
        self.clear();
        let edge = need.edge_for(room(need));
        if edge < long {
            *max_edge = usize::try_from(edge).unwrap_or(usize::MAX);
        }
        let profiles = cache_key();
        let source = job.source.load_source()?;
        *self.kept() = Some(Kept { what, good_for: if edge < long { edge.max(need.edge) } else { u64::MAX }, profiles, source: source.clone() });
        job.source = SourceRef::Loaded(Box::new(source));
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::Need;

    /// 45 megapixels on the 13-inch screen.
    fn need(edge: u64) -> Need {
        Need { native: (8214, 5476), edge, shown: 2752 * 1835, is_double: false }
    }

    #[test]
    fn the_original_is_as_large_as_there_is_room_for() {
        let (some, all) = (need(5000), need(8214));
        assert_eq!(some.edge_for(0), 8214, "nobody says how much there is");
        assert_eq!(some.edge_for(some.whole()), 8214);
        let fitted = some.edge_for(some.whole() - 1);
        assert!((5000..8214).contains(&fitted), "as sharp as before: {fitted}");
        // Less room, fewer pixels, but never fewer than the whole picture has, and never more than there is room for.
        let mut last = 8214;
        for tenths in (0..40).rev() {
            let available = tenths * 100_000_000;
            let edge = all.edge_for(available);
            assert!((2560..=last).contains(&edge) && (edge == 2560 || all.bytes(edge) <= available || available == 0), "{edge} of {available}");
            last = if available == 0 { last } else { edge };
            if tenths == 1 {
                break;
            }
        }
        let double = Need { is_double: true, ..all };
        assert!(double.whole() > all.whole());
    }
}
