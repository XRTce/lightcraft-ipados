//! What a photo is edited to, as text another device can take over (docs/sync.md). The app sends and fetches it.

use std::collections::HashMap;

use lightcraft_engine::Session;
use lightcraft_engine::catalog::{ColorLabel, Flag, HistoryStep, Meta, Op, Photo, PhotoId, Source, Version};
use lightcraft_engine::develop::DevelopSettings;
use serde_json::{Map, Value, json};

use crate::{Core, CoreError};

/// A photo of the library as the sync sees it.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct SyncPhoto {
    pub id: u64,
    pub name: String,
    pub path: String,
    pub bytes: u64,
    /// `YYYY-MM-DDThh:mm:ss`, local time of the camera.
    pub captured: Option<String>,
    pub video: bool,
    /// A virtual copy: the photo whose file it shares.
    pub copy_of: Option<u64>,
    pub copy_name: Option<String>,
    /// The person's albums it is in, by name.
    pub albums: Vec<String>,
}

/// An album the person fills, as the sync sees it.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SyncAlbum {
    pub id: u64,
    pub name: String,
}

/// Stands for what a photo is edited to: the same number as long as nothing changed.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct SyncStamps {
    pub id: u64,
    /// The settings and versions. 0: never edited.
    pub develop: u64,
    /// Rating, flag, label and texts. 0: there are none.
    pub info: u64,
}

/// Of the LightCraft in this app: an older one does not write over the edits of a newer one.
#[uniffi::export]
pub fn engine_version() -> String {
    let versions = include_str!("../../engine/Cargo.toml").lines().find_map(|line| line.strip_prefix("version = "));
    versions.unwrap_or_default().trim_matches('"').to_owned()
}

/// The fields of the metadata a person gives. The rest is in the file.
const TEXTS: [&str; 16] = [
    "title",
    "caption",
    "alt_text",
    "extended_description",
    "copyright",
    "copyright_status",
    "usage_terms",
    "copyright_url",
    "creator",
    "location",
    "city",
    "state",
    "country",
    "country_code",
    "gps",
    "keywords",
];

/// FNV-1a: must be the same after every start and in every version.
pub(crate) fn stamp(text: &str) -> u64 {
    let hash = text.bytes().fold(0xcbf2_9ce4_8422_2325_u64, |h, b| (h ^ u64::from(b)).wrapping_mul(0x0100_0000_01b3));
    hash.max(1)
}

/// The settings of a photo nobody edited, as they are sent.
#[uniffi::export]
pub fn default_settings() -> String {
    DevelopSettings::default().to_json_for_merge().to_string()
}

fn develop_of(p: &Photo) -> Value {
    let versions: Vec<Value> = p
        .versions
        .iter()
        .filter(|v| !v.auto)
        .map(|v| json!({"name": v.name, "created": v.created, "settings": v.settings.to_json_for_merge()}))
        .collect();
    json!({"settings": p.develop.to_json_for_merge(), "versions": versions})
}

fn texts_of(meta: &Meta) -> Map<String, Value> {
    let Ok(Value::Object(mut all)) = serde_json::to_value(meta) else { return Map::new() };
    all.retain(|key, value| TEXTS.contains(&key.as_str()) && !(value.is_null() || value == "" || value.as_array().is_some_and(Vec::is_empty)));
    all
}

fn info_of(p: &Photo) -> Value {
    json!({"rating": p.rating, "flag": p.flag, "label": p.label, "texts": texts_of(&p.meta)})
}

fn develop_stamp(p: &Photo) -> u64 {
    if p.is_edited() || p.versions.iter().any(|v| !v.auto) || p.edited.is_some() { stamp(&develop_of(p).to_string()) } else { 0 }
}

fn info_stamp(p: &Photo) -> u64 {
    let given = p.rating > 0 || p.flag != Flag::None || p.label.is_some() || p.copy_of.is_some() || !texts_of(&p.meta).is_empty();
    if given { stamp(&info_of(p).to_string()) } else { 0 }
}

/// Commit a change that another device made: nothing Undo should take back here.
pub(crate) fn take_over(s: &mut Session, label: &str, ops: Vec<Op>) -> Result<(), CoreError> {
    if ops.is_empty() {
        return Ok(());
    }
    let (steps, redo) = (s.commits(), s.redo.clone());
    s.commit(label, Op::Batch { ops }).map_err(|e| CoreError::Command(e.to_string()))?;
    if s.commits() != steps {
        s.undo.pop();
        s.redo = redo;
    }
    Ok(())
}

fn bad(e: impl std::fmt::Display) -> CoreError {
    CoreError::Command(format!("bad synced settings: {e}"))
}

fn versions_in(value: &Value) -> Result<Vec<Version>, CoreError> {
    let read = |v: &Value| {
        let text = |key: &str| v[key].as_str().unwrap_or_default().to_owned();
        let settings = DevelopSettings::from_json(&v["settings"]).map_err(bad)?;
        Ok(Version { name: text("name"), created: text("created"), settings: settings.into(), auto: false })
    };
    value.as_array().into_iter().flatten().map(read).collect()
}

#[uniffi::export]
impl Core {
    /// Every photo of the library, without those in Recently Deleted.
    pub fn sync_photos(&self) -> Vec<SyncPhoto> {
        let s = self.lock();
        let mut albums: HashMap<PhotoId, Vec<String>> = HashMap::new();
        for album in s.catalog.albums().filter(|a| !a.folder && a.smart.is_none() && !a.quick) {
            for photo in &album.photos {
                albums.entry(*photo).or_default().push(album.name.clone());
            }
        }
        let photos = s.catalog.photos().filter(|p| p.in_library()).filter_map(|p| {
            let Source::File { path } = &p.source else { return None };
            Some(SyncPhoto {
                id: p.id.0,
                name: p.file_name.clone(),
                path: path.clone(),
                bytes: p.file_size,
                captured: p.captured.clone(),
                video: p.is_video(),
                copy_of: p.copy_of.map(|id| id.0),
                copy_name: p.copy_name.clone(),
                albums: albums.remove(&p.id).unwrap_or_default(),
            })
        });
        photos.collect()
    }

    /// The photos in Recently Deleted. One that is in neither list went another way, as by undoing its import.
    pub fn sync_deleted(&self) -> Vec<u64> {
        self.lock().catalog.photos().filter(|p| p.deleted && !p.local).map(|p| p.id.0).collect()
    }

    /// These photos, none for the selection, with what closed stacks among them hide: what is deleted together.
    pub fn sync_targets(&self, photos: Vec<u64>) -> Vec<u64> {
        let s = self.lock();
        let ids = if photos.is_empty() { s.selection.ids.clone() } else { photos.into_iter().map(PhotoId).collect() };
        s.catalog.with_collapsed_stacks(&ids).into_iter().map(|id| id.0).collect()
    }

    /// The albums [`SyncPhoto::albums`] names, also empty ones.
    pub fn sync_albums(&self) -> Vec<SyncAlbum> {
        let s = self.lock();
        let albums = s.catalog.albums().filter(|a| !a.folder && a.smart.is_none() && !a.quick);
        albums.map(|a| SyncAlbum { id: a.id.0, name: a.name.clone() }).collect()
    }

    /// Reads all settings of each photo: ask for a few hundred at a time, as commands wait meanwhile. Photos that are gone are left out.
    pub fn sync_stamps(&self, ids: Vec<u64>) -> Vec<SyncStamps> {
        let s = self.lock();
        let photos = ids.iter().filter_map(|id| s.catalog.photo(PhotoId(*id))).filter(|p| p.in_library());
        photos.map(|p| SyncStamps { id: p.id.0, develop: develop_stamp(p), info: info_stamp(p) }).collect()
    }

    /// The settings and saved versions of a photo.
    pub fn sync_develop(&self, photo: u64) -> Option<String> {
        self.lock().catalog.photo(PhotoId(photo)).map(|p| develop_of(p).to_string())
    }

    /// Its rating, flag, label and texts.
    pub fn sync_info(&self, photo: u64) -> Option<String> {
        self.lock().catalog.photo(PhotoId(photo)).map(|p| info_of(p).to_string())
    }

    /// When its settings were changed last.
    pub fn sync_edited(&self, photo: u64) -> Option<String> {
        self.lock().catalog.photo(PhotoId(photo)).and_then(|p| p.edited.clone())
    }

    /// The XMP that would lie beside the photo's file.
    pub fn sync_sidecar(&self, photo: u64) -> Option<String> {
        let s = self.lock();
        s.catalog.photo(PhotoId(photo)).map(|p| s.sidecar_packet_of(p))
    }

    /// Take over what [`Core::sync_develop`] gave on another device. `label` names the step in the photo's history. No undo step.
    /// `false`: a slider of this photo is being dragged, ask again later.
    pub fn take_develop(&self, photo: u64, develop: String, label: String) -> Result<bool, CoreError> {
        let id = PhotoId(photo);
        let given: Value = serde_json::from_str(&develop).map_err(bad)?;
        let settings = DevelopSettings::from_json(&given["settings"]).map_err(bad)?;
        let mut versions = versions_in(&given["versions"])?;
        self.change(|s| {
            if s.interaction.as_ref().is_some_and(|i| i.photo == id) {
                return (Ok(false), None);
            }
            let Some(p) = s.catalog.photo(id) else { return (Err(CoreError::NoPhoto(photo)), None) };
            let mut ops = Vec::new();
            if p.develop.to_json_for_merge() != settings.to_json_for_merge() {
                let edited = Some((s.clock)());
                let settings = std::sync::Arc::new(settings);
                ops.push(Op::SetDevelop { id, settings: settings.clone(), label: label.clone(), edited });
                ops.push(Op::PushHistory { id, step: HistoryStep { label: label.clone(), settings, start: false, control: None } });
            }
            let mut all: Vec<Version> = p.versions.iter().filter(|v| v.auto).cloned().collect();
            all.append(&mut versions);
            if all != p.versions {
                ops.push(Op::SetVersions { id, versions: all });
            }
            (take_over(s, &label, ops).map(|()| true), None)
        })
    }

    /// Take over what [`Core::sync_info`] gave on another device. No undo step.
    pub fn take_info(&self, photo: u64, info: String, label: String) -> Result<(), CoreError> {
        let id = PhotoId(photo);
        let given: Value = serde_json::from_str(&info).map_err(bad)?;
        let flag: Flag = serde_json::from_value(given["flag"].clone()).unwrap_or_default();
        let color: Option<ColorLabel> = serde_json::from_value(given["label"].clone()).unwrap_or_default();
        let rating = given["rating"].as_u64().map_or(0, |r| r.min(5) as u8);
        self.change(|s| {
            let Some(p) = s.catalog.photo(id) else { return (Err(CoreError::NoPhoto(photo)), None) };
            let Ok(Value::Object(mut meta)) = serde_json::to_value(&p.meta) else { return (Err(bad("no metadata")), None) };
            let none = serde_json::to_value(Meta::default()).unwrap_or_default();
            for key in TEXTS {
                match given["texts"].get(key).or_else(|| none.get(key)) {
                    Some(value) => meta.insert(key.into(), value.clone()),
                    None => meta.remove(key),
                };
            }
            let meta: Meta = match serde_json::from_value(Value::Object(meta)) {
                Ok(meta) => meta,
                Err(e) => return (Err(bad(e)), None),
            };
            let mut ops = Vec::new();
            if p.rating != rating {
                ops.push(Op::SetRating { id, rating });
            }
            if p.flag != flag {
                ops.push(Op::SetFlag { id, flag });
            }
            if p.label != color {
                ops.push(Op::SetLabel { id, label: color });
            }
            if p.meta != meta {
                ops.push(Op::set_meta(p, meta));
            }
            (take_over(s, &label, ops), None)
        })
    }

    /// A virtual copy made on another device. Leaves the selection as it is. No undo step.
    pub fn take_copy(&self, photo: u64, name: String) -> Result<u64, CoreError> {
        self.change(|s| {
            let (selection, steps, redo) = (s.selection.clone(), s.commits(), s.redo.clone());
            // (the engine wants a photo to be selected, whichever it copies)
            s.selection.ids = vec![PhotoId(photo)];
            let made = s.execute("photo.virtualCopy", &json!({"ids": [photo], "name": name}));
            if s.commits() != steps {
                s.undo.pop();
                s.redo = redo;
            }
            s.selection = selection;
            let made = made.map_err(|e| CoreError::Command(e.to_string()));
            (made.and_then(|v| v["ids"][0].as_u64().ok_or(CoreError::NoPhoto(photo))), None)
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn run(core: &Core, id: &str, params: Value) -> Value {
        serde_json::from_str(&core.execute(id.into(), params.to_string()).unwrap()).unwrap()
    }

    /// Two devices with the same photos.
    fn two() -> (std::sync::Arc<Core>, std::sync::Arc<Core>, u64) {
        let (a, b) = (Core::demo(), Core::demo());
        let photo = a.grid()[0].id;
        run(&a, "library.select", json!({"ids": [photo]}));
        run(&b, "library.select", json!({"ids": [photo]}));
        (a, b, photo)
    }

    #[test]
    fn the_engine_has_a_version() {
        assert!(engine_version().split('.').count() == 3 && engine_version().split('.').all(|n| n.parse::<u32>().is_ok()), "{}", engine_version());
    }

    #[test]
    fn an_edit_looks_the_same_on_the_other_device_and_is_no_undo_step_there() {
        let (a, b, photo) = two();
        run(&a, "develop.set", json!({"control": "light.exposure", "value": 0.7}));
        run(&a, "version.create", json!({"name": "Bright"}));
        run(&a, "preset.apply", json!({"id": "lc.bw-soft"}));
        run(&b, "develop.set", json!({"control": "light.contrast", "value": 30}));
        let before = b.history();
        let stamps = |core: &Core| core.sync_stamps(vec![photo])[0];
        assert_ne!(stamps(&a), stamps(&b));

        assert!(b.take_develop(photo, a.sync_develop(photo).unwrap(), "Edited on iPad".into()).unwrap());
        assert_eq!(b.sync_develop(photo), a.sync_develop(photo));
        assert_eq!(stamps(&a), stamps(&b));
        assert_eq!(b.thumbnail(photo, 160).unwrap().rgba, a.thumbnail(photo, 160).unwrap().rgba);
        assert_eq!(b.history().undo, before.undo);
        // (its own edit is not lost: the history has it)
        let steps = run(&b, "history.list", json!({"id": photo}))["history"].to_string();
        assert!(steps.contains("Contrast") && steps.contains("Edited on iPad"), "{steps}");
    }

    #[test]
    fn an_edit_back_to_nothing_is_taken_over_too() {
        let (a, b, photo) = two();
        for core in [&a, &b] {
            run(core, "develop.set", json!({"control": "light.exposure", "value": 0.7}));
        }
        run(&a, "develop.reset", json!({}));
        b.take_develop(photo, a.sync_develop(photo).unwrap(), "x".into()).unwrap();
        assert_eq!(b.sync_develop(photo), a.sync_develop(photo));
    }

    #[test]
    fn nothing_is_taken_over_under_the_finger() {
        let (a, b, photo) = two();
        run(&b, "develop.beginInteraction", json!({}));
        assert!(!b.take_develop(photo, a.sync_develop(photo).unwrap(), "x".into()).unwrap());
        run(&b, "develop.endInteraction", json!({}));
        assert!(b.take_develop(photo, a.sync_develop(photo).unwrap(), "x".into()).unwrap());
    }

    #[test]
    fn rating_and_texts_travel_and_what_the_camera_wrote_stays() {
        let (a, b, photo) = two();
        run(&a, "photo.rate", json!({"rating": 4}));
        run(&a, "photo.setMeta", json!({"title": "Pier", "keywords": ["sea", "fog"]}));
        run(&b, "photo.setMeta", json!({"caption": "old"}));
        let camera = |core: &Core| core.lock().catalog.photo(PhotoId(photo)).unwrap().meta.camera.clone();
        let own = camera(&b);
        b.take_info(photo, a.sync_info(photo).unwrap(), "x".into()).unwrap();
        assert_eq!(b.sync_info(photo), a.sync_info(photo));
        assert_eq!(camera(&b), own);
    }

    #[test]
    fn a_copy_from_elsewhere_leaves_the_choice_alone() {
        let core = Core::demo();
        let ids: Vec<u64> = core.grid().iter().map(|p| p.id).take(2).collect();
        run(&core, "library.select", json!({"ids": [ids[1]]}));
        let copy = core.take_copy(ids[0], "Black and White".into()).unwrap();
        let s = core.lock();
        assert_eq!(s.selection.ids, [PhotoId(ids[1])]);
        let made = s.catalog.photo(PhotoId(copy)).unwrap();
        assert_eq!((made.copy_of, made.copy_name.as_deref()), (Some(PhotoId(ids[0])), Some("Black and White")));
        assert!(s.undo.is_empty());
        drop(s);

        run(&core, "library.select", json!({"ids": []}));
        core.take_copy(ids[0], "Cool".into()).unwrap();
        assert!(core.lock().selection.ids.is_empty(), "and none is needed");
    }
}
