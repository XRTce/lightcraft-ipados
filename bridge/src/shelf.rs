//! What a person made that belongs to no single photo: presets, albums and changed HDR brackets, as another device can take it
//! over (docs/sync.md). Ids here are those of this library; the app turns them into ones all devices share.

use lightcraft_engine::Session;
use lightcraft_engine::catalog::{Album, AlbumId, Filter, Op, PhotoId};
use lightcraft_engine::develop::Preset;
use serde::Deserialize;
use serde_json::{Value, json};

use crate::merge::BracketEdits;
use crate::sync::{stamp, take_over};
use crate::{Core, CoreError};

/// One change to take over. `id: None`: something new.
#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "camelCase")]
enum Change {
    Preset {
        id: Option<String>,
        name: String,
        group: String,
        settings: Value,
        #[serde(default)]
        favorite: bool,
    },
    NoPreset {
        id: String,
    },
    Album {
        id: Option<u64>,
        name: String,
        parent: Option<u64>,
        #[serde(default)]
        folder: bool,
        rules: Option<Value>,
        place: Option<u32>,
    },
    NoAlbum {
        id: u64,
    },
    Members {
        id: u64,
        #[serde(default)]
        add: Vec<u64>,
        #[serde(default)]
        remove: Vec<u64>,
        order: Option<Vec<u64>>,
    },
    Brackets {
        edits: BracketEdits,
    },
}

fn bad(e: impl std::fmt::Display) -> CoreError {
    CoreError::Command(format!("bad synced list: {e}"))
}

fn albums_of(s: &Session) -> Vec<Value> {
    let album = |a: &Album| {
        let photos: Vec<u64> = a.photos.iter().map(|p| p.0).collect();
        let order: Vec<u64> = a.photo_order.iter().map(|p| p.0).collect();
        json!({"id": a.id.0, "name": a.name, "parent": a.parent.map(|p| p.0), "folder": a.folder, "rules": a.smart, "place": a.order, "photos": photos, "order": order})
    };
    s.catalog.albums().filter(|a| !a.quick).map(album).collect()
}

fn set_preset(s: &mut Session, id: Option<String>, new: Preset) -> Result<Value, CoreError> {
    if let Some(id) = id
        && let Some(old) = s.presets.iter_mut().find(|p| p.id == id && !p.builtin)
    {
        (old.name, old.group, old.settings, old.favorite) = (new.name, new.group, new.settings, new.favorite);
        s.presets.prune_favorite_groups();
        return Ok(json!(id));
    }
    let favorite = new.favorite;
    let same = |p: &Preset| !p.builtin && p.name == new.name && p.group == new.group && p.settings == new.settings;
    let id = match s.add_presets(vec![new.clone()]).pop() {
        Some(id) => id,
        // (one like it was here already)
        None => s.presets.iter().find(|p| same(p)).map(|p| p.id.clone()).ok_or_else(|| bad("the preset could not be added"))?,
    };
    if favorite && let Some(preset) = s.presets.iter_mut().find(|p| p.id == id) {
        preset.favorite = true;
    }
    Ok(json!(id))
}

/// `None` for a change that can't be made here, such as one of an album that was just deleted.
fn take(core: &Core, s: &mut Session, change: Change, label: &str) -> Result<Option<Value>, CoreError> {
    match change {
        Change::Preset { id, name, group, settings, favorite } => {
            if !settings.is_object() {
                return Err(bad("a preset without settings"));
            }
            set_preset(s, id, Preset { id: String::new(), name, group, settings, favorite, builtin: false }).map(Some)
        }
        Change::NoPreset { id } => {
            let Some(at) = s.presets.iter().position(|p| p.id == id && !p.builtin) else { return Ok(None) };
            s.presets.remove(at);
            s.presets.prune_favorite_groups();
            Ok(Some(json!(id)))
        }
        Change::Album { id, name, parent, folder, rules, place } => {
            let parent = parent.map(AlbumId);
            if parent.is_some_and(|p| s.catalog.album(p).is_none_or(|a| !a.folder)) {
                return Ok(None);
            }
            let rules: Option<Filter> = rules.filter(|r| !r.is_null()).map(serde_json::from_value).transpose().map_err(bad)?;
            let Some(id) = id.map(AlbumId) else {
                let id = s.catalog.alloc_album_id();
                let album = Album { parent, folder, smart: rules.map(Box::new), order: place, ..Album::new(id, name) };
                take_over(s, label, vec![Op::AddAlbum { album }])?;
                return Ok(Some(json!(id.0)));
            };
            let Some(old) = s.catalog.album(id).cloned() else { return Ok(None) };
            let mut ops = Vec::new();
            if old.name != name {
                ops.push(Op::RenameAlbum { id, name });
            }
            // (moves made on two devices could put two folders into each other)
            let is_inside = |mut at: Option<AlbumId>| {
                for _ in 0..1000 {
                    match at {
                        Some(a) if a == id => return true,
                        Some(a) => at = s.catalog.album(a).and_then(|a| a.parent),
                        None => return false,
                    }
                }
                true
            };
            if old.parent != parent && !is_inside(parent) {
                ops.push(Op::MoveAlbum { id, parent });
            }
            if let (Some(rules), Some(own)) = (rules, &old.smart)
                && **own != rules
            {
                ops.push(Op::SetAlbumRules { id, rules: Box::new(rules) });
            }
            if old.order != place {
                ops.push(Op::SetAlbumOrder { id, order: place });
            }
            take_over(s, label, ops)?;
            Ok(Some(json!(id.0)))
        }
        Change::NoAlbum { id } => {
            // (what lies in a folder is told of by itself: something new in it must not go too)
            let id = AlbumId(id);
            if s.catalog.album(id).is_none() || s.catalog.albums().any(|a| a.parent == Some(id)) {
                return Ok(None);
            }
            take_over(s, label, vec![Op::RemoveAlbum { id }])?;
            Ok(Some(json!(id.0)))
        }
        Change::Members { id, add, remove, order } => {
            let id = AlbumId(id);
            let Some(album) = s.catalog.album(id).filter(|a| !a.folder && !a.is_smart()).cloned() else { return Ok(None) };
            let mut photos = album.photos.clone();
            photos.retain(|p| !remove.contains(&p.0));
            for p in add.into_iter().map(PhotoId) {
                if !photos.contains(&p) && s.catalog.photo(p).is_some() {
                    photos.push(p);
                }
            }
            let mut ops = Vec::new();
            if photos != album.photos {
                let cover = album.cover.filter(|c| photos.contains(c)).or(photos.first().copied());
                ops.push(Op::SetAlbumPhotos { id, photos: photos.clone() });
                ops.push(Op::SetAlbumCover { id, cover });
            }
            if let Some(order) = order {
                let order: Vec<_> = order.into_iter().map(PhotoId).filter(|p| photos.contains(p)).collect();
                if order != album.photo_order {
                    ops.push(Op::SetAlbumPhotoOrder { id, order });
                }
            }
            take_over(s, label, ops)?;
            Ok(Some(json!(id.0)))
        }
        Change::Brackets { edits } => {
            core.keep_bracket_edits(s, edits)?;
            Ok(Some(Value::Null))
        }
    }
}

impl Core {
    fn shelf_of(&self, s: &Session) -> Value {
        let preset = |p: &Preset| json!({"id": p.id, "name": p.name, "group": p.group, "settings": p.settings, "favorite": p.favorite});
        let presets: Vec<_> = s.presets.iter().filter(|p| !p.builtin).map(preset).collect();
        json!({"presets": presets, "albums": albums_of(s), "brackets": self.bracket_edits(s)})
    }
}

#[uniffi::export]
impl Core {
    /// The same number as long as nothing on the shelf changed since the app was opened.
    pub fn shelf_stamp(&self) -> u64 {
        let s = self.lock();
        let rest = json!([s.presets.generation(), albums_of(&s), self.bracket_edits(&s)]);
        stamp(&rest.to_string())
    }

    /// The person's presets, albums and changed brackets, as JSON.
    pub fn shelf(&self) -> String {
        self.shelf_of(&self.lock()).to_string()
    }

    /// Take over changes another device made. No undo step. Gives `{made: [an id for each, null: not possible here], shelf}`, the
    /// shelf as it is right after.
    pub fn take_shelf(&self, changes: String, label: String) -> Result<String, CoreError> {
        let changes: Vec<Change> = serde_json::from_str(&changes).map_err(bad)?;
        self.change(|s| {
            let made: Result<Vec<_>, _> = changes.into_iter().map(|c| take(self, s, c, &label)).collect();
            // (presets are no part of the catalog, and are otherwise written after a command)
            let saved = s.persist().map_err(|e| CoreError::Command(e.to_string()));
            (saved.and(made).map(|made| json!({"made": made, "shelf": self.shelf_of(s)}).to_string()), None)
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn run(core: &Core, id: &str, params: Value) -> Value {
        serde_json::from_str(&core.execute(id.into(), params.to_string()).unwrap()).unwrap()
    }
    fn take(core: &Core, changes: Value) -> Value {
        serde_json::from_str(&core.take_shelf(changes.to_string(), "From iPad".into()).unwrap()).unwrap()
    }

    #[test]
    fn a_preset_is_added_once_changed_and_removed() {
        let core = Core::demo();
        let before = core.shelf_stamp();
        let bright =
            json!({"op": "preset", "id": null, "name": "Bright", "group": "Travel", "settings": {"light": {"exposure": 0.5}}, "favorite": true});
        let made = take(&core, json!([bright, bright]));
        assert_eq!(made["made"][0], made["made"][1]);
        assert_eq!(made["shelf"]["presets"].as_array().unwrap().len(), 1);
        assert_eq!(made["shelf"]["presets"][0]["favorite"], true);
        assert_ne!(core.shelf_stamp(), before);
        let id = made["made"][0].clone();
        let made = take(&core, json!([{"op": "preset", "id": id, "name": "Brighter", "group": "Travel", "settings": {"light": {"exposure": 0.9}}}]));
        assert_eq!((&made["shelf"]["presets"][0]["id"], &made["shelf"]["presets"][0]["name"]), (&id, &json!("Brighter")));
        assert_eq!(take(&core, json!([{"op": "noPreset", "id": id}, {"op": "noPreset", "id": "lc.bw-soft"}]))["made"], json!([id, null]));
        assert!(core.shelf_stamp() != before && core.history().undo.is_none());
    }

    #[test]
    fn albums_come_with_folder_rules_and_order_and_are_no_undo_step() {
        let core = Core::demo();
        let photos: Vec<u64> = core.grid().iter().map(|p| p.id).take(3).collect();
        let folder = take(&core, json!([{"op": "album", "id": null, "name": "2026", "parent": null, "folder": true}]))["made"][0].clone();
        let made = take(
            &core,
            json!([
                {"op": "album", "id": null, "name": "Sea", "parent": folder, "rules": null},
                {"op": "album", "id": null, "name": "Best", "parent": null, "rules": {"rating": 5}},
                {"op": "album", "id": null, "name": "Lost", "parent": 9999},
            ]),
        );
        assert_eq!(made["made"][2], Value::Null);
        let sea = made["made"][0].clone();
        let shelf = take(
            &core,
            json!([{"op": "members", "id": sea, "add": photos, "order": [photos[2], photos[0]]}, {"op": "members", "id": sea, "remove": [photos[1]]}]),
        );
        let find = |name: &str| shelf["shelf"]["albums"].as_array().unwrap().iter().find(|a| a["name"] == name).unwrap().clone();
        assert_eq!(find("Sea")["photos"], json!([photos[0], photos[2]]));
        assert_eq!(find("Sea")["order"], json!([photos[2], photos[0]]));
        assert_eq!(find("Best")["rules"]["rating"], 5);
        // (a folder with something in it stays, and none goes into itself)
        assert_eq!(take(&core, json!([{"op": "noAlbum", "id": folder}]))["made"], json!([null]));
        take(&core, json!([{"op": "album", "id": folder, "name": "2026", "parent": folder, "folder": true}]));
        assert_eq!(take(&core, json!([{"op": "noAlbum", "id": sea}, {"op": "noAlbum", "id": folder}]))["made"], json!([sea, folder]));
        assert!(core.history().undo.is_none());
        assert_eq!(run(&core, "albums.list", json!({})).as_array().unwrap().iter().filter(|a| a["name"] == "2026").count(), 0);
    }

    #[test]
    fn changed_brackets_are_told_and_taken() {
        let (a, b) = (Core::demo(), Core::demo());
        let ids: Vec<u64> = a.grid().iter().map(|p| p.id).take(3).collect();
        a.edit_brackets(ids.clone(), vec![vec![ids[0], ids[1]]]).unwrap();
        let edits = serde_json::from_str::<Value>(&a.shelf()).unwrap()["brackets"].clone();
        take(&b, json!([{"op": "brackets", "edits": edits}]));
        assert_eq!(b.bracket_sets(ids.clone()), a.bracket_sets(ids));
        assert!(b.has_bracket_edits());
    }
}
