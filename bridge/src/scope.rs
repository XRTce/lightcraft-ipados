//! Scopes: a photo's colours and tones measured by the engine and drawn as small pictures, as the desktop's panel shows them.

use lightcraft_engine::catalog::PhotoId;
use lightcraft_engine::pipeline::{DisplaySpace, OutputSpace};
use lightcraft_raster::Rgba8;
use lightcraft_raster::scope::{ColumnGrid, LabHistogram, SkinTones, Vectorscope, Waveform};

use crate::view::DISPLAY_P3;
use crate::{Core, CoreError, Pixels, SoftProof};

/// Long edge of the render a scope measures, as the engine's own scope commands.
const SIDE: usize = 512;
const LAB_ROW: usize = 64;

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum ScopeKind {
    /// Brightness from the photo's left to its right.
    Waveform,
    /// The same for red, green and blue, side by side.
    Parade,
    /// Hue and saturation around grey.
    Vectorscope,
    /// How often each L*, a* and b* occurs, one above the other.
    Lab,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct Scope {
    /// Transparent where nothing was counted; the colours are not multiplied by it.
    pub pixels: Pixels,
    /// Of the colourful pixels, those in the range of skin, 0 to 1. Only from the vectorscope.
    pub skin_share: Option<f32>,
}

/// Where a vectorscope's marks go, 0 to 1 from the top left corner.
#[derive(Debug, Clone, uniffi::Record)]
pub struct ScopeMarks {
    /// Red, yellow, green, cyan, blue and magenta at full strength, x and y in turn.
    pub targets: Vec<f32>,
    /// The end of the line of skin tones, which starts in the middle.
    pub skin: Vec<f32>,
}

/// How often each value occurs, and the colour at a place from 0 to 255.
type LabRow<'a> = (&'a [u32], fn(usize) -> [u8; 3]);

fn shine(color: [u8; 3], density: f32) -> [u8; 4] {
    // (a single pixel still shows)
    let alpha = if density > 0.0 { 0.18 + 0.82 * density.sqrt() } else { 0.0 };
    [color[0], color[1], color[2], (alpha.min(1.0) * 255.0) as u8]
}

/// Light enough to be seen on black, with its hue.
fn lifted(color: [u8; 3]) -> [u8; 3] {
    let top = color.into_iter().max().unwrap_or(0);
    if top >= 170 { color } else { color.map(|c| (u32::from(c) + 170 - u32::from(top)).min(255) as u8) }
}

fn grid_row(grid: &ColumnGrid, level: usize, color: impl Fn(usize) -> [u8; 3]) -> Vec<[u8; 4]> {
    (level * grid.columns..(level + 1) * grid.columns).map(|i| shine(color(i), grid.density(i))).collect()
}

fn draw(kind: ScopeKind, image: &Rgba8, space: OutputSpace) -> (usize, usize, Vec<[u8; 4]>, Option<f32>) {
    let space = space.scope_space();
    match kind {
        ScopeKind::Waveform => {
            let w = Waveform::of(image, &space);
            let rows = (0..w.luma.levels).flat_map(|y| grid_row(&w.luma, y, |i| lifted(w.mean_color(i).unwrap_or_default()))).collect();
            (w.luma.columns, w.luma.levels, rows, None)
        }
        ScopeKind::Parade => {
            let w = Waveform::of(image, &space);
            let channels = [(&w.red, [255, 90, 80]), (&w.green, [90, 230, 110]), (&w.blue, [100, 150, 255])];
            let rows = (0..w.luma.levels).flat_map(|y| channels.iter().flat_map(move |(grid, color)| grid_row(grid, y, |_| *color))).collect();
            (w.luma.columns * 3, w.luma.levels, rows, None)
        }
        ScopeKind::Vectorscope => {
            let v = Vectorscope::of(image, &space);
            let peak = (v.peak().max(1) as f32).ln_1p();
            let cells = v.counts.iter().enumerate();
            let pixels = cells.map(|(i, n)| shine(lifted(v.mean_color(i).unwrap_or_default()), (*n as f32).ln_1p() / peak)).collect();
            (v.size, v.size, pixels, (v.chromatic > 0).then(|| v.skin_share()))
        }
        ScopeKind::Lab => {
            let h = LabHistogram::of(image, &space);
            let rows: [LabRow; 3] = [
                (&h.l, |_| [215, 215, 215]),
                (&h.a, |x| if x < 128 { [70, 200, 130] } else { [240, 90, 150] }),
                (&h.b, |x| if x < 128 { [90, 140, 255] } else { [240, 210, 70] }),
            ];
            let mut pixels = Vec::with_capacity(256 * LAB_ROW * 3);
            for (counts, color) in rows {
                let peak = counts.iter().copied().max().unwrap_or(0).max(1) as f32;
                for y in 0..LAB_ROW {
                    pixels.extend((0..256).map(|x| {
                        let count = counts.get(x * counts.len() / 256).copied().unwrap_or(0) as f32;
                        let [r, g, b] = color(x);
                        [r, g, b, if count / peak * (LAB_ROW - 2) as f32 > (LAB_ROW - 1 - y) as f32 { 230 } else { 0 }]
                    }));
                }
            }
            (256, LAB_ROW * 3, pixels, None)
        }
    }
}

#[uniffi::export]
impl Core {
    /// Measure a photo as it is edited now, or as `proof` would print it. `draft`: faster, for slider drags.
    pub fn scope(&self, photo: u64, kind: ScopeKind, draft: bool, proof: Option<SoftProof>) -> Result<Scope, CoreError> {
        let proof = proof.as_ref().map(SoftProof::for_engine).transpose()?;
        let job = self.lock().loupe_job(PhotoId(photo), SIDE, SIDE, true).ok_or(CoreError::NoPhoto(photo))?;
        let mut job = if draft { job.draft() } else { job }.with_proof(proof);
        job.request.display = DisplaySpace::of(OutputSpace::DisplayP3, DISPLAY_P3);
        job.key ^= DISPLAY_P3;
        // (kept views are sRGB; the loupe's stages stay the loupe's)
        job.view_cache = None;
        let result = job.run();
        self.lock().accept(&result);
        let image = result.rendered.map_err(CoreError::Render)?.image;
        let (width, height, pixels, skin_share) = draw(kind, &image, OutputSpace::DisplayP3);
        Ok(Scope { pixels: Pixels { width: width as u32, height: height as u32, rgba: pixels.into_flattened() }, skin_share })
    }
}

/// The same for every photo.
#[uniffi::export]
pub fn vectorscope_marks() -> ScopeMarks {
    let space = OutputSpace::DisplayP3.scope_space();
    let angle = SkinTones::center_in(&space).to_radians();
    let end = Vectorscope::plot_position([angle.cos() * Vectorscope::REACH, angle.sin() * Vectorscope::REACH]);
    ScopeMarks { targets: space.targets().into_iter().flat_map(Vectorscope::plot_position).collect(), skin: end.to_vec() }
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;
    use crate::tests::run;

    /// Mean height of what is drawn, 0 at the bottom to 1.
    fn height(s: &Scope) -> f64 {
        let (w, h) = (s.pixels.width as usize, s.pixels.height as usize);
        let (mut sum, mut weight) = (0.0, 0.0);
        for (i, p) in s.pixels.rgba.as_chunks::<4>().0.iter().enumerate() {
            sum += f64::from(p[3]) * (1.0 - (i / w) as f64 / h as f64);
            weight += f64::from(p[3]);
        }
        sum / weight
    }

    /// How far from the middle the drawn cells lie.
    fn spread(s: &Scope) -> f64 {
        let w = s.pixels.width as usize;
        let middle = w as f64 / 2.0;
        let far = |i: usize| ((i % w) as f64 - middle).hypot((i / w) as f64 - middle);
        s.pixels.rgba.as_chunks::<4>().0.iter().enumerate().filter(|(_, p)| p[3] > 0).map(|(i, _)| far(i)).fold(0.0, f64::max)
    }

    #[test]
    fn scopes_follow_the_edit() {
        let core = Core::demo();
        let id = core.grid()[0].id;
        let of = |kind| core.scope(id, kind, false, None).unwrap();
        for kind in [ScopeKind::Waveform, ScopeKind::Parade, ScopeKind::Vectorscope, ScopeKind::Lab] {
            let s = of(kind);
            assert_eq!(s.pixels.rgba.len(), (s.pixels.width * s.pixels.height * 4) as usize, "{kind:?}");
            assert!(s.pixels.rgba.as_chunks::<4>().0.iter().any(|p| p[3] > 0), "{kind:?} is not empty");
        }
        let (dark, colorful) = (of(ScopeKind::Waveform), of(ScopeKind::Vectorscope));
        run(&core, "library.select", json!({"ids": [id]}));
        run(&core, "develop.set", json!({"control": "light.exposure", "value": 1.0}));
        assert!(height(&of(ScopeKind::Waveform)) > height(&dark), "brighter is higher");
        run(&core, "edit.undo", json!(null));
        run(&core, "develop.set", json!({"control": "color.saturation", "value": -100.0}));
        assert!(spread(&of(ScopeKind::Vectorscope)) < spread(&colorful) / 4.0, "grey is in the middle");
    }

    #[test]
    fn the_marks_are_on_the_plot() {
        let marks = vectorscope_marks();
        assert_eq!((marks.targets.len(), marks.skin.len()), (12, 2));
        assert!(marks.targets.iter().chain(&marks.skin).all(|v| (0.0..=1.0).contains(v)));
    }
}
