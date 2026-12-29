//! Trying a preset or profile on a photo without editing it.

use lightcraft_engine::catalog::PhotoId;
use lightcraft_engine::media::RenderJob;
use lightcraft_engine::pipeline::{DisplaySpace, OutputSpace};

use crate::view::DISPLAY_P3;
use crate::{Core, CoreError, Pixels};

/// What to lay over a photo's edits.
#[derive(Debug, Clone, PartialEq, uniffi::Enum)]
pub enum Look {
    /// `amount` in percent, 0 to 200.
    Preset {
        id: String,
        amount: f64,
    },
    Profile {
        id: String,
    },
    /// A saved version instead of the photo's edits, by its place in `history.list`.
    Version {
        index: u32,
    },
    /// A step of the photo's history, by its place in `history.list`.
    Step {
        index: u32,
    },
}

/// What `presets.list` does not tell about the groups of presets.
#[derive(Debug, Clone, uniffi::Record)]
pub struct PresetGroups {
    /// Made by name; they stay while they are empty.
    pub created: Vec<String>,
    pub favorites: Vec<String>,
}

#[uniffi::export]
impl Core {
    pub fn preset_groups(&self) -> PresetGroups {
        let s = self.lock();
        PresetGroups {
            created: s.presets.created_groups().iter().cloned().collect(),
            favorites: s.presets.favorite_groups().iter().cloned().collect(),
        }
    }

    /// The photo as it would be with `look`, fitting `max_width` x `max_height`, in Display P3. Changes nothing.
    pub fn try_look(&self, photo: u64, look: Look, max_width: u32, max_height: u32) -> Result<Pixels, CoreError> {
        let mut job = self.look_job(photo, look, max_width, max_height)?;
        job.request.display = DisplaySpace::of(OutputSpace::DisplayP3, DISPLAY_P3);
        job.key ^= DISPLAY_P3;
        job.view_cache = None;
        self.finish(job.run())
    }
}

impl Core {
    pub(crate) fn look_job(&self, photo: u64, look: Look, max_width: u32, max_height: u32) -> Result<RenderJob, CoreError> {
        let id = PhotoId(photo);
        let gone = |what| CoreError::Render(format!("This {what} no longer exists."));
        let missing = || CoreError::NoPhoto(photo);
        let mut s = self.lock();
        let settings = match look {
            Look::Preset { id: preset, amount } => {
                let preset = s.presets.iter().find(|p| p.id == preset).cloned();
                let preset = preset.ok_or_else(|| gone("preset"))?;
                s.preset_applied(id, &preset, amount / 100.0).ok_or_else(missing)?
            }
            Look::Profile { id: profile } => {
                if let Some(why) = s.profile_misfit(&profile, id) {
                    return Err(CoreError::Render(why));
                }
                let mut d = (*s.develop_of(id).ok_or_else(missing)?).clone();
                d.profile.id = profile;
                d
            }
            Look::Version { index } => {
                let photo = s.catalog.photo(id).ok_or_else(missing)?;
                (*photo.versions.get(index as usize).ok_or_else(|| gone("version"))?.settings).clone()
            }
            Look::Step { index } => {
                let photo = s.catalog.photo(id).ok_or_else(missing)?;
                (*photo.history.get(index as usize).ok_or_else(|| gone("step"))?.settings).clone()
            }
        };
        s.preview_job(id, max_width.max(1) as usize, max_height.max(1) as usize, true, &settings).ok_or_else(missing)
    }
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;

    #[test]
    fn trying_a_look_shows_what_applying_it_gives_and_changes_nothing() {
        let core = Core::demo();
        let photo = core.grid()[0].id;
        core.execute("library.select".into(), json!({"ids": [photo]}).to_string()).unwrap();
        let shown = |look: Look| core.try_look(photo, look, 160, 160).unwrap().rgba;
        let plain = shown(Look::Profile { id: "lc.color".into() });
        let tried = shown(Look::Preset { id: "lc.bw-soft".into(), amount: 100.0 });
        assert_ne!(tried, plain);
        assert_ne!(shown(Look::Preset { id: "lc.bw-soft".into(), amount: 30.0 }), tried);
        assert_ne!(shown(Look::Profile { id: "lc.mono".into() }), plain);
        assert!(core.history().undo.is_none());

        // (the loupe's own way gives the same picture; a draft may differ a little)
        let frame = |amount: f64, draft: bool| core.look_frame(photo, Look::Preset { id: "lc.bw-soft".into(), amount }, 160, 160, draft).unwrap();
        let off = |a: &[u8], b: &[u8]| a.iter().zip(b).map(|(a, b)| a.abs_diff(*b)).max();
        assert!(off(&frame(100.0, false).frame.pixels().unwrap().rgba, &tried) <= Some(2));
        // (what is kept between two amounts must not hold on to the first)
        assert_ne!(frame(30.0, true).frame.pixels().unwrap().rgba, frame(200.0, true).frame.pixels().unwrap().rgba);

        core.execute("version.create".into(), json!({"name": "Plain"}).to_string()).unwrap();
        core.execute("preset.apply".into(), json!({"id": "lc.bw-soft"}).to_string()).unwrap();
        assert_eq!(shown(Look::Version { index: 0 }), plain);
        assert!(core.try_look(photo, Look::Version { index: 9 }, 160, 160).is_err());
        let applied: serde_json::Value = serde_json::from_str(&core.execute("develop.get".into(), String::new()).unwrap()).unwrap();
        assert_eq!(shown(Look::Profile { id: applied["profile"]["id"].as_str().unwrap().into() }), tried);
    }
}
