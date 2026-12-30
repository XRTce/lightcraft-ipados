//! The develop panel: every slider with its range, look and value, and the settings that are not sliders.

use lightcraft_engine::Session;
use lightcraft_engine::catalog::Photo;
use lightcraft_engine::develop::controls::{self, CONTROLS, ControlSpec, Track};
use lightcraft_engine::develop::{Treatment, WbMode};
use lightcraft_engine::presets;

/// The Temp slider of photos without an absolute white balance (JPEGs, and raws whose camera isn't
/// calibrated): -100 to 100 instead of Kelvin.
pub(crate) const RELATIVE_TEMP: &str = "wb.tempRel";
/// Where the relative scale's 0 is, and how many mireds one step is.
const NEUTRAL_KELVIN: f64 = 6500.0;
const MIREDS_PER_STEP: f64 = 0.8;

/// How a slider's track is drawn.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum SliderTrack {
    /// Filled from the minimum.
    Plain,
    /// Filled from zero in the middle.
    Centered,
    /// Blue to yellow.
    Temperature,
    /// Green to magenta.
    Tint,
    /// Two sRGB colours, `#rrggbb`.
    Gradient {
        from: String,
        to: String,
    },
    /// Colour mixer bands, 0 (red) to 7 (magenta).
    Hue {
        band: u8,
    },
    Saturation {
        band: u8,
    },
    Luminance {
        band: u8,
    },
    /// The whole hue circle.
    Rainbow,
}

impl From<Track> for SliderTrack {
    fn from(t: Track) -> Self {
        match t {
            Track::Plain => Self::Plain,
            Track::Centered => Self::Centered,
            Track::Temp => Self::Temperature,
            Track::Tint => Self::Tint,
            Track::Gradient { from, to } => Self::Gradient { from: from.into(), to: to.into() },
            Track::Hue { band } => Self::Hue { band },
            Track::Sat { band } => Self::Saturation { band },
            Track::Lum { band } => Self::Luminance { band },
            Track::Rainbow => Self::Rainbow,
        }
    }
}

/// One develop slider with the active photo's value. Set it with `Core::set_control`.
#[derive(Debug, Clone, uniffi::Record)]
pub struct DevelopControl {
    pub id: String,
    /// English, to be translated.
    pub label: String,
    /// `light`, `color`, `effects`…
    pub section: String,
    pub section_label: String,
    pub min: f64,
    pub max: f64,
    pub default_value: f64,
    pub step: f64,
    pub decimals: u8,
    pub value: f64,
    pub track: SliderTrack,
    /// It does something as the photo is now: a vignette's midpoint does not while there is no vignette.
    pub works: bool,
}

/// The sliders that only shape what others do, by how their ids begin: any of the others has to be on.
const SHAPING: &[(&str, &[&str])] = &[
    ("curve.split", &["curve.highlights", "curve.lights", "curve.darks", "curve.shadows"]),
    ("grading.shadows.hue", &["grading.shadows.sat"]),
    ("grading.midtones.hue", &["grading.midtones.sat"]),
    ("grading.highlights.hue", &["grading.highlights.sat"]),
    ("grading.global.hue", &["grading.global.sat"]),
    ("grading.b", GRADES),
    ("vignette.midpoint", &["vignette.amount"]),
    ("vignette.roundness", &["vignette.amount"]),
    ("vignette.feather", &["vignette.amount"]),
    ("vignette.highlights", &["vignette.amount"]),
    ("grain.size", &["grain.amount"]),
    ("grain.roughness", &["grain.amount"]),
    ("detail.sharpenRadius", &["detail.sharpenAmount"]),
    ("detail.sharpenDetail", &["detail.sharpenAmount"]),
    ("detail.sharpenMasking", &["detail.sharpenAmount"]),
    ("detail.nrDetail", &["detail.nrLuminance"]),
    ("detail.nrContrast", &["detail.nrLuminance"]),
    ("detail.nrColorDetail", &["detail.nrColor"]),
    ("detail.nrColorSmoothness", &["detail.nrColor"]),
    ("optics.vignettingMidpoint", &["optics.vignetting"]),
    ("optics.defringePurpleHue", &["optics.defringePurple"]),
    ("optics.defringeGreenHue", &["optics.defringeGreen"]),
    ("lensBlur.boost", &["lensBlur.amount"]),
    ("lensBlur.transition", &["lensBlur.amount"]),
];
const GRADES: &[&str] = &[
    "grading.shadows.sat",
    "grading.shadows.lum",
    "grading.midtones.sat",
    "grading.midtones.lum",
    "grading.highlights.sat",
    "grading.highlights.lum",
];

fn works(d: &lightcraft_engine::develop::DevelopSettings, id: &str) -> bool {
    let is_on = |id: &&str| controls::get(d, id).is_some_and(|v| v != 0.0);
    if id == "curve.refineSaturation" {
        let c = &d.curve;
        return [&c.master, &c.red, &c.green, &c.blue].iter().any(|c| !c.is_empty()) || SHAPING[0].1.iter().any(is_on);
    }
    SHAPING.iter().find(|(shaping, _)| id.starts_with(shaping)).is_none_or(|(_, shaped)| shaped.iter().any(is_on))
}

/// The active photo's develop panel.
#[derive(Debug, Clone, uniffi::Record)]
pub struct Develop {
    pub photo: u64,
    /// In panel order.
    pub controls: Vec<DevelopControl>,
    pub black_and_white: bool,
    /// `asShot`, `auto`, `daylight`… `custom`.
    pub white_balance: String,
    pub profile: String,
    pub profile_name: String,
    /// `highlightPriority`, `colorPriority` or `paintOverlay`.
    pub vignette_style: String,
    pub remove_chromatic_aberration: bool,
    pub lens_corrections: bool,
    /// The file itself carries lens correction data.
    pub embedded_lens_profile: bool,
    /// Why a raw can only be shown from its embedded preview.
    pub preview_only: Option<String>,
    /// `off`, `auto`, `guided`, `level`, `vertical` or `full`.
    pub upright: String,
    pub constrain_crop: bool,
    /// The photo was edited with an older version of the engine's processing, which `develop.updateProcess` replaces.
    pub outdated_process: bool,
    /// Edits also change the other selected photos (`develop.autoSync`).
    pub auto_sync: bool,
}

/// What Undo and Redo would do, or `None` for nothing.
#[derive(Debug, Clone, uniffi::Record)]
pub struct EditHistory {
    pub undo: Option<String>,
    pub redo: Option<String>,
}

/// An enum's id as the engine writes it in JSON.
pub(crate) fn id_of(v: impl serde::Serialize) -> String {
    serde_json::to_value(v).ok().and_then(|v| v.as_str().map(str::to_owned)).unwrap_or_default()
}

fn has_relative_white_balance(p: &Photo) -> bool {
    !p.develops_raw() || p.relative_wb()
}

fn to_relative(kelvin: f64) -> f64 {
    ((1e6 / NEUTRAL_KELVIN - 1e6 / kelvin) / MIREDS_PER_STEP).clamp(-100.0, 100.0)
}

/// The engine's control and value for one of ours.
pub(crate) fn engine_control(id: &str, value: f64) -> (&str, f64) {
    if id == RELATIVE_TEMP { ("wb.temp", 1e6 / (1e6 / NEUTRAL_KELVIN - value.clamp(-100.0, 100.0) * MIREDS_PER_STEP)) } else { (id, value) }
}

pub(crate) fn develop(s: &Session) -> Option<Develop> {
    let p = s.catalog.photo(s.active()?)?;
    let relative = has_relative_white_balance(p);
    let mut d = (*p.develop).clone();
    if relative && d.wb.mode == WbMode::AsShot {
        (d.wb.temp, d.wb.tint) = (NEUTRAL_KELVIN, 0.0);
    }
    let control = |c: &ControlSpec| {
        let value = controls::get(&d, c.id).unwrap_or(c.default);
        let absolute = DevelopControl {
            id: c.id.into(),
            label: c.label.into(),
            section: id_of(c.section),
            section_label: c.section.label().into(),
            min: c.min,
            max: c.max,
            default_value: c.default,
            step: c.step,
            decimals: c.decimals,
            value,
            track: c.track.into(),
            works: works(&d, c.id),
        };
        match c.id {
            "wb.temp" if relative => DevelopControl {
                id: RELATIVE_TEMP.into(),
                min: -100.0,
                max: 100.0,
                default_value: 0.0,
                step: 1.0,
                decimals: 0,
                value: to_relative(value),
                ..absolute
            },
            "wb.tint" if relative => DevelopControl { min: -100.0, max: 100.0, value: value.clamp(-100.0, 100.0), ..absolute },
            _ => absolute,
        }
    };
    Some(Develop {
        photo: p.id.0,
        controls: CONTROLS.iter().map(control).collect(),
        black_and_white: d.treatment == Treatment::Bw || d.profile.id == "lc.mono" || d.profile.id.starts_with("lc.bw."),
        white_balance: id_of(d.wb.mode),
        profile_name: presets::profile(&d.profile.id).map_or_else(|| d.profile.id.clone(), |x| x.name.to_string()),
        profile: d.profile.id.clone(),
        vignette_style: id_of(d.vignette.style),
        remove_chromatic_aberration: d.optics.remove_ca,
        lens_corrections: d.optics.lens_profile,
        embedded_lens_profile: p.embedded_lens.is_some(),
        preview_only: p.preview_only.clone(),
        upright: id_of(d.geometry.upright),
        constrain_crop: d.geometry.constrain_crop,
        outdated_process: d.process.is_outdated(),
        auto_sync: s.auto_sync,
    })
}

/// Where `value` sits on control `id`'s track, 0 to 1. Kelvin isn't linear.
#[uniffi::export]
pub fn slider_position(id: &str, value: f64) -> f64 {
    match controls::find(id) {
        Some(c) => c.position(value),
        None => ((value + 100.0) / 200.0).clamp(0.0, 1.0),
    }
}

/// The value at `position` (0 to 1) of control `id`'s track.
#[uniffi::export]
pub fn slider_value(id: &str, position: f64) -> f64 {
    match controls::find(id) {
        Some(c) => c.value_at(position),
        None => position.clamp(0.0, 1.0) * 200.0 - 100.0,
    }
}

/// The names a film negative's settings can take, in menu order. `develop.negative` takes them.
#[derive(Debug, Clone, uniffi::Record)]
pub struct FilmChoices {
    pub films: Vec<String>,
    pub tones: Vec<String>,
    pub looks: Vec<String>,
    pub white_balances: Vec<String>,
}

#[uniffi::export]
pub fn film_choices() -> FilmChoices {
    fn names<T>(all: &[(T, &str)]) -> Vec<String> {
        all.iter().map(|(_, name)| (*name).to_owned()).collect()
    }
    FilmChoices {
        films: lightcraft_film::PRESETS.iter().map(|p| p.name.to_owned()).collect(),
        tones: names(&lightcraft_film::Tone::ALL),
        looks: names(&lightcraft_film::Look::ALL),
        white_balances: names(&lightcraft_film::WbPreset::ALL),
    }
}
