//! Backup and restore, photos on other drives, and renders against the engine's own.

use std::path::Path;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};

use serde_json::{Value, json};

use super::tests::{card, copy_all, documents, ids, library_of, paths, run};
use super::{ChangeListener, Changes, Core, CoreError, Rescue, backup_info};

fn text(p: &Path) -> String {
    p.to_string_lossy().into_owned()
}

fn open(library: &Path) -> Arc<Core> {
    Core::open(text(library)).unwrap()
}

fn expose(core: &Core, id: u64, ev: f64) {
    run(core, "library.select", json!({"ids": [id]}));
    core.set_control("light.exposure".into(), ev).unwrap();
}

/// As an export renders it: the editor's first picture after a restart comes from a kept JPEG preview.
fn picture(core: &Core, id: u64) -> Vec<u8> {
    let options = lightcraft_engine::export::ExportOptions::from_params(&json!({"format": "png", "longEdge": 200})).unwrap();
    lightcraft_engine::export::export_photo(&mut core.lock(), lightcraft_engine::catalog::PhotoId(id), &options, 1).unwrap().bytes
}

fn backup(core: &Core, to: &Path) -> super::BackupSummary {
    std::fs::create_dir_all(to).unwrap();
    core.back_up(text(to)).unwrap()
}

#[test]
fn a_backup_restores_every_photo_with_its_edits_on_a_new_ipad() {
    let dir = tempfile::tempdir().unwrap();
    let drive = dir.path().join("drive");
    let core = documents(&dir.path().join("old"));
    let photos = ids(&core);
    expose(&core, photos[0], 1.5);
    let before: Vec<_> = photos.iter().map(|id| picture(&core, *id)).collect();
    let summary = backup(&core, &drive);
    assert!(summary.failed.is_empty() && !summary.cancelled, "{summary:?}");
    assert_eq!((summary.photos, summary.without_original), (2, 0));
    assert_eq!(backup_info(text(&drive)).unwrap().unwrap().photos, 2);
    drop(core);
    std::fs::remove_dir_all(dir.path().join("old")).unwrap();

    let library = dir.path().join("new/LightCraft Library");
    let core = open(&library);
    assert_eq!(core.grid().len(), 0);
    let summary = core.restore_backup(text(&drive)).unwrap();
    assert!(summary.failed.is_empty() && Path::new(&summary.set_aside).exists(), "{summary:?}");
    for opening in ["the open library", "after a restart"] {
        let core = if opening == "after a restart" { open(&library) } else { core.clone() };
        assert_eq!(ids(&core), photos, "{opening}");
        for (id, before) in photos.iter().zip(&before) {
            assert!(&picture(&core, *id) == before, "{opening}: photo {id} looks different");
        }
        assert!(paths(&core).iter().all(|p| p.starts_with(dir.path().join("new"))), "{opening}: {:?}", paths(&core));
        if opening == "the open library" {
            core.lock().close_library().unwrap();
            core.lock().release_library_lock();
        }
    }
}

#[test]
fn a_second_backup_copies_only_what_is_new_and_drops_what_is_gone() {
    let dir = tempfile::tempdir().unwrap();
    let drive = dir.path().join("drive");
    let core = library_of(dir.path(), 5);
    assert_eq!(backup(&core, &drive).copied, 5);
    expose(&core, ids(&core)[0], 1.0);
    assert_eq!(backup(&core, &drive).copied, 0, "an edit is in the catalog");

    super::tests::card(&dir.path().join("card"), 7);
    core.import_photos(json!({"paths": [dir.path().join("card")], "mode": "copy"}).to_string(), None).unwrap();
    let gone = paths(&core).swap_remove(0);
    std::fs::remove_file(&gone).unwrap();
    let summary = backup(&core, &drive);
    assert_eq!((summary.copied, summary.without_original), (2, 1), "{summary:?}");
    let mut kept = Vec::new();
    super::backup::files_in(&drive, &mut kept).unwrap();
    assert_eq!(kept.iter().filter(|p| p.extension().is_some_and(|e| e == "jpg")).count(), 6);
    assert_eq!(kept.iter().filter(|p| p.ends_with("catalog.log") || p.ends_with("catalog.snap")).count(), 2, "one catalog: {kept:?}");
}

/// Cancels a restore before its first file, on its own thread: a small one may be over before another thread gets to it.
struct CancelFirst(lightcraft_engine::activity::Activity, AtomicBool);

impl ChangeListener for CancelFirst {
    fn changed(&self, _: Changes) {}
    fn activity_changed(&self) {
        let task = self.0.list().into_iter().find(|t| t.kind == "restore");
        if let Some(task) = task.filter(|_| !self.1.swap(true, Ordering::Relaxed)) {
            self.0.cancel(task.id).unwrap();
        }
    }
}

/// Cancels the backup as soon as it is listed.
struct CancelAtOnce(Arc<Core>, &'static str, AtomicBool);

impl ChangeListener for CancelAtOnce {
    fn changed(&self, _: Changes) {}
    fn activity_changed(&self) {
        let (core, kind) = (self.0.clone(), self.1);
        if !self.2.swap(true, Ordering::Relaxed) {
            std::thread::spawn(move || {
                while !core.tasks().iter().any(|t| t.kind == kind && core.cancel_task(t.id)) {
                    std::thread::yield_now();
                }
            });
        }
    }
}

#[test]
fn a_backup_that_stops_midway_leaves_the_last_one_whole_and_the_next_goes_on() {
    let dir = tempfile::tempdir().unwrap();
    let drive = dir.path().join("drive");
    let core = library_of(dir.path(), 3);
    expose(&core, ids(&core)[0], 1.0);
    let before = picture(&core, ids(&core)[0]);
    backup(&core, &drive);

    super::tests::card(&dir.path().join("card"), 30);
    core.import_photos(json!({"paths": [dir.path().join("card")], "mode": "copy"}).to_string(), None).unwrap();
    expose(&core, ids(&core)[0], -2.0);

    let whole = || {
        let there = dir.path().join("there/Library");
        let _ = std::fs::remove_dir_all(dir.path().join("there"));
        let other = open(&there);
        assert_eq!(other.restore_backup(text(&drive)).unwrap().photos, 3);
        assert_eq!(picture(&other, ids(&other)[0]), before);
    };

    core.listen(Arc::new(CancelAtOnce(core.clone(), "backup", AtomicBool::new(false))));
    let cancelled = core.back_up(text(&drive)).unwrap();
    assert!(cancelled.cancelled && cancelled.copied < 27, "{cancelled:?}");
    whole();

    // (the disk is full once this many bytes of a file are written)
    let full = {
        let _full = lightcraft_engine::catalog::safe_file::fail_writes_after(1000);
        core.back_up(text(&drive)).unwrap_err()
    };
    assert!(matches!(full, CoreError::Library(_)), "{full}");
    whole();

    let rest = core.back_up(text(&drive)).unwrap();
    assert_eq!(rest.copied + cancelled.copied, 27, "{rest:?}");
    assert_eq!(backup_info(text(&drive)).unwrap().unwrap().photos, 30);
}

#[test]
fn a_restore_that_cannot_work_leaves_the_library_as_it_was() {
    let dir = tempfile::tempdir().unwrap();
    let drive = dir.path().join("drive");
    let core = library_of(&dir.path().join("app"), 3);
    backup(&core, &drive);
    expose(&core, ids(&core)[0], 1.0);
    let (photos, now, files) = (ids(&core), picture(&core, ids(&core)[0]), paths(&core));
    let folder = drive.join("LightCraft Backup");
    let unchanged = |why: &str| {
        assert_eq!((ids(&core), picture(&core, photos[0]), paths(&core)), (photos.clone(), now.clone(), files.clone()), "{why}");
        let there: Vec<_> = std::fs::read_dir(dir.path().join("app")).unwrap().map(|e| e.unwrap().file_name()).collect();
        assert_eq!(there.len(), 2, "{why}: nothing left over: {there:?}");
    };

    assert!(core.restore_backup(text(&dir.path().join("app"))).is_err());
    unchanged("no backup");

    let manifest = std::fs::read_to_string(folder.join("backup.json")).unwrap();
    for (why, damaged) in [
        ("not JSON", "{".to_owned()),
        ("a path that leads out", manifest.replacen("1/Library/Originals", "../../Originals", 1)),
        ("too many photos", manifest.replace("\"photos\":3", "\"photos\":4")),
    ] {
        assert_ne!(damaged, manifest);
        std::fs::write(folder.join("backup.json"), damaged).unwrap();
        assert!(core.restore_backup(text(&drive)).is_err(), "{why}");
        unchanged(why);
    }
    std::fs::write(folder.join("backup.json"), &manifest).unwrap();

    let activity = core.lock().activity.clone();
    core.listen(Arc::new(CancelFirst(activity, AtomicBool::new(false))));
    assert!(core.restore_backup(text(&drive)).unwrap().cancelled);
    unchanged("cancelled");

    let log = folder.join("1/Library/catalog.log");
    let mut bytes = std::fs::read(&log).unwrap();
    let middle = bytes.len() / 2;
    bytes[middle] ^= 1;
    std::fs::write(&log, &bytes).unwrap();
    assert!(core.restore_backup(text(&drive)).unwrap_err().to_string().contains("damaged"));
    unchanged("a damaged catalog");
}

#[test]
fn a_damaged_original_in_the_backup_is_named_and_the_rest_comes_back() {
    let dir = tempfile::tempdir().unwrap();
    let drive = dir.path().join("drive");
    let core = library_of(&dir.path().join("app"), 3);
    backup(&core, &drive);
    let mut kept = Vec::new();
    super::backup::files_in(&drive, &mut kept).unwrap();
    let photo = kept.iter().find(|p| p.extension().is_some_and(|e| e == "jpg")).unwrap();
    let mut bytes = std::fs::read(photo).unwrap();
    bytes[5000] ^= 1;
    std::fs::write(photo, bytes).unwrap();
    let summary = core.restore_backup(text(&drive)).unwrap();
    assert_eq!((summary.photos, summary.failed.len()), (3, 1), "{summary:?}");
    assert_eq!(paths(&core).iter().filter(|p| p.exists()).count(), 2);
}

#[test]
fn one_folder_keeps_the_backup_of_one_library() {
    let dir = tempfile::tempdir().unwrap();
    let drive = dir.path().join("drive");
    backup(&library_of(&dir.path().join("a"), 2), &drive);
    let other = library_of(&dir.path().join("b"), 1);
    assert!(other.back_up(text(&drive)).unwrap_err().to_string().contains("another library"));
    assert_eq!(backup_info(text(&drive)).unwrap().unwrap().photos, 2);
    assert!(other.back_up(text(&dir.path().join("b/Library"))).is_err(), "inside the library");
    assert!(Core::demo().back_up(text(&drive)).is_err());
}

#[test]
fn an_app_killed_while_a_restore_swaps_the_libraries_opens_the_restored_one() {
    let dir = tempfile::tempdir().unwrap();
    let library = dir.path().join("Library");
    drop(library_of(dir.path(), 2));
    copy_all(&library, &dir.path().join("Library (restored)"));
    std::fs::rename(&library, dir.path().join("Library (set aside 1)")).unwrap();
    let core = open(&library);
    assert_eq!(core.grid().len(), 2);
    assert!(core.execute("library.info".into(), Value::Null.to_string()).is_ok());
}

#[test]
fn the_info_of_many_photos_tells_equal_values_from_mixed_ones() {
    let core = Core::demo();
    let two: Vec<u64> = ids(&core)[..2].to_vec();
    run(&core, "photo.setMeta", json!({"ids": two, "creator": "A. Person", "keywords": ["Travel|Alps"], "gps": [46.5, 8.0]}));
    run(&core, "photo.setMeta", json!({"ids": [two[0]], "title": "One", "addKeywords": ["Snow"]}));
    let info = core.photo_info(two.clone());
    let text = |id: &str| info.texts.iter().find(|f| f.id == id).unwrap().clone();
    assert_eq!((text("creator").value.as_str(), text("creator").mixed), ("A. Person", false));
    assert!(text("title").mixed);
    assert_eq!(info.keywords.iter().map(|k| (k.path.as_str(), k.photos)).collect::<Vec<_>>(), [("Snow", 1), ("Travel|Alps", 2)]);
    assert_eq!((info.count, info.placed, info.places.len()), (2, 2, 2));

    // every text the panel shows is one the command takes, and reads back as it was written
    for field in info.texts.iter().filter(|f| f.id != "copyrightStatus") {
        run(&core, "photo.setMeta", json!({"ids": two, field.id.as_str(): "New"}));
        let now = core.photo_info(two.clone()).texts.into_iter().find(|f| f.id == field.id).unwrap();
        assert_eq!((now.value.as_str(), now.mixed), ("New", false), "{}", field.id);
    }
}

fn export(core: &Core, id: u64, to: &Path) -> Vec<u8> {
    std::fs::create_dir_all(to).unwrap();
    let summary = core.export_photos(vec![id], json!({"format": "png", "longEdge": 600}).to_string(), text(to)).unwrap();
    assert!(summary.failed.is_empty(), "{summary:?}");
    std::fs::read(&summary.files[0]).unwrap()
}

#[test]
fn a_photo_edited_while_its_drive_is_away_exports_as_if_it_had_been_there() {
    let dir = tempfile::tempdir().unwrap();
    let (drive, away, elsewhere) = (dir.path().join("SSD/Shoot"), dir.path().join("away"), dir.path().join("SSD 1/Shoot"));
    super::tests::card(&drive, 2);
    let core = open(&dir.path().join("app/Library"));
    core.import_photos(json!({"paths": [drive], "mode": "add"}).to_string(), None).unwrap();
    let photos = ids(&core);
    run(&core, "library.smartPreviews", json!({"ids": [photos[0]]}));
    let drive_photos = |offline: bool| {
        let mut all = core.drive_photos();
        all.sort_by_key(|p| p.id != photos[0]);
        assert_eq!(all.iter().map(|p| (p.offline, p.smart_preview)).collect::<Vec<_>>(), [(offline, true), (offline, false)], "{all:?}");
    };
    drive_photos(false);

    let edit = |ev: f64| {
        expose(&core, photos[0], ev);
        core.set_control("light.shadows".into(), 40.0).unwrap();
    };
    edit(1.0);
    let online = export(&core, photos[0], &dir.path().join("online"));
    edit(-1.0);

    std::fs::rename(&drive, &away).unwrap();
    core.free_memory();
    drive_photos(true);
    let dark = picture(&core, photos[0]);
    edit(1.0);
    assert_ne!(picture(&core, photos[0]), dark, "the edit shows on the smart preview");

    // back, at another path
    std::fs::create_dir_all(elsewhere.parent().unwrap()).unwrap();
    std::fs::rename(&away, &elsewhere).unwrap();
    assert!(core.folder_moved(text(&drive), text(&dir.path().join("app"))).is_err(), "not that folder");
    assert_eq!(core.folder_moved(text(&drive), text(&elsewhere)).unwrap(), 2);
    drive_photos(false);
    assert!(paths(&core).iter().all(|p| p.starts_with(&elsewhere)));
    assert!(export(&core, photos[0], &dir.path().join("back")) == online, "the export is that of the original");
}

#[test]
fn people_and_places_narrow_the_grid() {
    let core = Core::demo();
    let photos = ids(&core);
    let face = |id: u64, name: &str| {
        let mut s = core.lock();
        let photo = lightcraft_engine::catalog::PhotoId(id);
        let mut meta = Box::new(s.catalog.photo(photo).unwrap().meta.clone());
        let rect = json!({"x0": 0.4, "y0": 0.3, "x1": 0.6, "y1": 0.5});
        meta.regions = serde_json::from_value(json!([{"rect": rect, "kind": "Face", "name": name, "description": null}])).unwrap();
        s.commit("Name Face", lightcraft_engine::catalog::Op::SetMeta { id: photo, meta }).unwrap();
    };
    face(photos[0], "Emmy");
    face(photos[1], "Emmy");
    face(photos[2], "Grace");
    let mut people = core.people();
    people.retain(|p| ["Emmy", "Grace"].contains(&p.name.as_str()));
    people.sort_by(|a, b| a.name.cmp(&b.name));
    assert_eq!(people.iter().map(|p| (p.name.as_str(), p.photos)).collect::<Vec<_>>(), [("Emmy", 2), ("Grace", 1)]);
    assert!(people[0].face.x < 0.5 && people[0].face.x + people[0].face.width > 0.5, "{people:?}");

    let picture = core.face_picture(people[0].photo, people[0].face, 120).unwrap();
    assert!(picture.width > 0 && picture.width <= 240 && picture.width == picture.height, "{}x{}", picture.width, picture.height);

    run(&core, "library.filter", json!({"person": "Emmy"}));
    assert_eq!(core.grid().len(), 2);
    run(&core, "library.clearFilter", json!({}));
    run(&core, "library.filter", json!({"only": [photos[2], photos[3]]}));
    assert_eq!(core.grid().len(), 2);
    run(&core, "library.clearFilter", json!({}));
    assert_eq!(core.grid().len(), photos.len());
}

/// The app's export against the calls `lightcraft-cli export` makes, byte for byte.
#[test]
fn an_export_is_what_the_desktop_makes_for_a_raw_and_a_jpeg() {
    let dir = tempfile::tempdir().unwrap();
    let card_dir = dir.path().join("card");
    std::fs::create_dir_all(&card_dir).unwrap();
    let raw = card_dir.join("raw.dng");
    std::fs::write(&raw, &lightcraft_merge::synth::bracket_dngs(320, 240, &[0.0]).unwrap()[0]).unwrap();
    let jpeg = card(&card_dir, 1).remove(0);
    let edits = json!({"values": {"light.exposure": 0.7, "light.highlights": -40.0, "color.vibrance": 30.0}});
    let options = json!({"format": "png", "longEdge": 200});

    let core = open(&dir.path().join("ipad"));
    let mut desktop = lightcraft_engine::Session::new().with_fs();
    for (i, file) in [raw, jpeg].iter().enumerate() {
        let import = json!({"paths": [text(file)], "mode": "add"});
        let id = run(&core, "library.import", import.clone())["imported"][0].as_u64().unwrap();
        run(&core, "library.select", json!({"ids": [id]}));
        run(&core, "develop.set", edits.clone());
        let to = dir.path().join(format!("out{i}"));
        std::fs::create_dir_all(&to).unwrap();
        let summary = core.export_photos(vec![id], options.to_string(), text(&to)).unwrap();
        assert!(summary.failed.is_empty(), "{summary:?}");

        let id = desktop.execute("library.import", &import).unwrap()["imported"][0].as_u64().unwrap();
        desktop.execute("library.select", &json!({"ids": [id]})).unwrap();
        desktop.execute("develop.set", &edits).unwrap();
        let options = lightcraft_engine::export::ExportOptions::from_params(&options).unwrap();
        let golden = lightcraft_engine::export::export_photo(&mut desktop, lightcraft_engine::catalog::PhotoId(id), &options, 1).unwrap();
        assert!(std::fs::read(&summary.files[0]).unwrap() == golden.bytes, "{} differs", file.display());
    }
}

#[test]
fn a_found_subject_is_a_mask_every_render_uses_and_one_undo_step() {
    let core = Core::demo();
    let id = ids(&core)[0];
    run(&core, "library.select", json!({"ids": [id]}));
    let source = core.mask_source(id, 256).unwrap();
    assert_eq!(source.width.max(source.height), 256);
    let before = core.loupe(id, 200, 200, false).unwrap();

    // the left half
    let values = (0..64 * 32).map(|i| if i % 64 < 32 { 255 } else { 0 }).collect();
    let found = super::Coverage { width: 64, height: 32, values };
    for (kind, inside) in [(super::FoundKind::Subject, true), (super::FoundKind::Background, false)] {
        core.add_found_mask(id, kind, None, None, "Found".into(), found.clone()).unwrap();
        // the same settings in another session, as the desktop reads them
        let develop = run(&core, "develop.get", json!({}));
        let mask = develop["masks"][0].clone();
        assert!(mask["components"][0]["shape"].to_string().contains("\"seg\""), "{mask}");
        let masks = {
            let mut s = core.lock();
            let photo = lightcraft_engine::catalog::PhotoId(id);
            let mut settings = s.catalog.photo(photo).unwrap().develop.clone();
            Arc::make_mut(&mut settings).masks[0].adjust.exposure = 2.0;
            let edited = None;
            s.commit("Brighten", lightcraft_engine::catalog::Op::SetDevelop { id: photo, settings, label: "Brighten".into(), edited }).unwrap();
            s.catalog.photo(photo).unwrap().develop.masks.len()
        };
        assert_eq!(masks, 1);
        let after = core.loupe(id, 200, 200, false).unwrap();
        let (w, h) = (after.width as usize, after.height as usize);
        let change = |x: usize| {
            let at = |p: &super::Pixels| p.rgba[(h / 2 * w + x) * 4..][..3].iter().map(|v| i32::from(*v)).sum::<i32>();
            at(&after) - at(&before)
        };
        let (left, right) = (change(w / 4), change(w * 3 / 4));
        assert!(if inside { left > 0 && right == 0 } else { left == 0 && right > 0 }, "{kind:?}: {left} {right}");
        run(&core, "edit.undo", json!({}));
        run(&core, "edit.undo", json!({}));
        assert_eq!(run(&core, "develop.get", json!({}))["masks"].as_array().map_or(0, Vec::len), 0);
    }
    let nothing = super::Coverage { width: 2, height: 2, values: vec![0; 4] };
    assert!(core.add_found_mask(id, super::FoundKind::People, None, None, "Found".into(), nothing).is_err());

    // Taken from a mask over everything, only the rest is left.
    run(&core, "mask.add", json!({"kind": "luminanceRange", "lo": 0.0, "hi": 1.0}));
    core.add_found_mask(id, super::FoundKind::Background, Some("intersect".into()), None, String::new(), found).unwrap();
    let mask = run(&core, "develop.get", json!({}))["masks"][0].clone();
    assert_eq!((&mask["components"][1]["op"], &mask["components"][1]["invert"]), (&json!("intersect"), &json!(true)));
    run(&core, "edit.undo", json!({}));
    assert_eq!(run(&core, "develop.get", json!({}))["masks"][0]["components"].as_array().unwrap().len(), 1);
}

/// More taps on an object change what is selected, and nothing else of the mask.
#[test]
fn a_corrected_object_keeps_the_rest_of_its_mask() {
    let core = Core::demo();
    let id = ids(&core)[0];
    run(&core, "library.select", json!({"ids": [id]}));
    let half = |left: bool| super::Coverage { width: 2, height: 1, values: if left { vec![255, 0] } else { vec![255, 255] } };
    let at = |x: f64| super::Position { x, y: 0.5 };
    core.add_found_mask(id, super::FoundKind::Object, None, Some(at(0.2)), "Object".into(), half(true)).unwrap();
    let mask = || run(&core, "develop.get", json!({}))["masks"][0].clone();
    let number = mask()["id"].as_u64().unwrap() as u32;
    run(&core, "mask.adjust", json!({"id": number, "values": {"exposure": 1.5}}));
    let mut shape = mask()["components"][0]["shape"].clone();
    shape["edge"] = json!(20.0);
    run(&core, "mask.update", json!({"id": number, "component": 0, "shape": shape}));
    let before = mask();

    core.correct_found_object(id, number, 0, vec![at(0.2), at(0.8)], vec![at(0.5)], half(false)).unwrap();
    let after = mask();
    let shape = &after["components"][0]["shape"];
    assert_eq!((shape["hint"].as_array().unwrap().len(), shape["exclude"].as_array().unwrap().len()), (2, 1));
    assert_ne!(shape["seg"], before["components"][0]["shape"]["seg"]);
    assert_eq!((&shape["edge"], &after["adjust"], &after["name"]), (&json!(20.0), &before["adjust"], &before["name"]));
    run(&core, "edit.undo", json!({}));
    assert_eq!(mask(), before);
    assert!(core.correct_found_object(id, number, 1, vec![at(0.2)], vec![], half(true)).is_err());
}

/// What was found on the picture stays on it however the photo is turned and cropped.
#[test]
fn a_found_mask_lies_where_it_was_found_on_a_turned_and_cropped_photo() {
    let core = Core::demo();
    let id = ids(&core)[0];
    run(&core, "library.select", json!({"ids": [id]}));
    let upright = core.mask_source(id, 64).unwrap();
    run(&core, "photo.rotateRight", json!({"ids": [id]}));
    run(&core, "photo.flipHorizontal", json!({"ids": [id]}));
    run(&core, "crop.set", json!({"rect": [0.1, 0.2, 0.9, 0.9], "angle": 5.0}));
    let source = core.mask_source(id, 64).unwrap();
    let (w, h) = (source.width, source.height);
    assert_eq!((w, h), (upright.height, upright.width), "the photo is seen turned");
    // the upper left quarter of the picture that was looked at
    let values = (0..w * h).map(|i| if i % w < w / 2 && i / w < h / 2 { 255 } else { 0 }).collect();
    core.add_found_mask(id, super::FoundKind::Subject, None, None, "Found".into(), super::Coverage { width: w, height: h, values }).unwrap();
    // The same picture again, now with the mask drawn into it, shows a change in that quarter alone.
    let look = |core: &Core| {
        let mut s = core.lock();
        let photo = lightcraft_engine::catalog::PhotoId(id);
        let mut look = (*s.catalog.photo(photo).unwrap().develop).clone();
        (look.crop, look.geometry) = Default::default();
        let job = s.preview_job(photo, 64, 64, false, &look).unwrap();
        drop(s);
        core.finish(job.run()).unwrap()
    };
    let before = look(&core);
    run(&core, "mask.adjust", json!({"values": {"exposure": 3.0}}));
    let after = look(&core);
    assert_eq!((after.width, after.height), (w, h));
    let changed = |x: u32, y: u32| {
        let i = ((y * w + x) * 4) as usize;
        (0..3).any(|c| before.rgba[i + c].abs_diff(after.rgba[i + c]) > 6)
    };
    let (near, far) = (|v: u32| v / 4, |v: u32| v * 3 / 4);
    assert!(changed(near(w), near(h)));
    assert!(!changed(far(w), near(h)) && !changed(near(w), far(h)) && !changed(far(w), far(h)));
}

#[test]
fn a_mask_joins_those_of_other_photos_and_leaves_with_one_undo() {
    let core = Core::demo();
    let [a, b, c] = ids(&core)[..3] else { panic!("too few photos") };
    let masks = |id: u64| {
        run(&core, "library.select", json!({"ids": [id]}));
        run(&core, "develop.get", json!({}))["masks"].as_array().unwrap().clone()
    };
    let had = (masks(b).len(), masks(c).len());
    run(&core, "library.select", json!({"ids": [b]}));
    run(&core, "mask.add", json!({"kind": "radial", "center": [0.5, 0.5], "rx": 0.2, "ry": 0.2}));
    run(&core, "library.select", json!({"ids": [a]}));
    run(&core, "mask.add", json!({"kind": "linear", "start": [0.5, 0.2], "end": [0.5, 0.8], "name": "Sky"}));
    run(&core, "mask.adjust", json!({"values": {"exposure": -1.0}}));
    let mask = masks(a).last().unwrap().clone();
    let id = mask["id"].as_u64().unwrap() as u32;
    assert_eq!(core.copy_mask(a, id, vec![a, b, c]).unwrap(), 2);
    let (on_b, on_c) = (masks(b), masks(c));
    assert_eq!((on_b.len(), on_c.len()), (had.0 + 2, had.1 + 1));
    for copy in [on_b.last().unwrap(), on_c.last().unwrap()] {
        assert_eq!((&copy["name"], &copy["components"], &copy["adjust"]), (&mask["name"], &mask["components"], &mask["adjust"]));
    }
    assert_ne!(on_b[on_b.len() - 1]["id"], on_b[on_b.len() - 2]["id"]);
    run(&core, "edit.undo", json!({}));
    assert_eq!((masks(b).len(), masks(c).len()), (had.0 + 1, had.1));
    assert!(core.copy_mask(a, 999, vec![b]).is_err());
}

#[test]
fn own_crop_ratios_are_there_after_reopening_the_library() {
    let dir = tempfile::tempdir().unwrap();
    let core = open(dir.path());
    run(&core, "crop.customAspect.save", json!({"name": "Cinema", "aspect": [2.39, 1.0]}));
    run(&core, "crop.builtinAspect.hide", json!({"aspect": "8.5x11"}));
    let list = run(&core, "crop.aspects", json!({}));
    drop(core);
    assert_eq!(run(&open(dir.path()), "crop.aspects", json!({})), list);
}

/// Every kind of mask the app makes, exported by the app and by the engine alone as `lightcraft-cli` runs it: the same file.
#[test]
fn masks_made_here_render_the_same_in_the_desktop_app() {
    let dir = tempfile::tempdir().unwrap();
    let card_dir = dir.path().join("card");
    std::fs::create_dir_all(&card_dir).unwrap();
    let file = card(&card_dir, 1).remove(0);
    let import = json!({"paths": [text(&file)], "mode": "add"});
    let options = json!({"format": "png", "longEdge": 200});
    let export = |core: &Core, id: u64, name: &str| {
        let to = dir.path().join(name);
        std::fs::create_dir_all(&to).unwrap();
        let summary = core.export_photos(vec![id], options.to_string(), text(&to)).unwrap();
        std::fs::read(&summary.files[0]).unwrap()
    };

    let core = open(&dir.path().join("ipad"));
    let id = run(&core, "library.import", import.clone())["imported"][0].as_u64().unwrap();
    run(&core, "library.select", json!({"ids": [id]}));
    let plain = export(&core, id, "plain");
    let values = (0..64 * 32).map(|i| if i % 64 < 20 { 255 } else { 0 }).collect();
    core.add_found_mask(id, super::FoundKind::Subject, None, None, "Subject".into(), super::Coverage { width: 64, height: 32, values }).unwrap();
    run(&core, "mask.adjust", json!({"values": {"exposure": 2.0}}));
    let subject = export(&core, id, "subject");
    assert!(subject != plain);
    run(&core, "mask.add", json!({"kind": "linear", "start": [0.5, 0.2], "end": [0.5, 0.8]}));
    run(&core, "mask.adjust", json!({"values": {"saturation": -80.0}}));
    run(&core, "mask.brushStroke", json!({"points": [[0.2, 0.2], [0.7, 0.6]], "size": 0.1, "feather": 60, "flow": 100, "density": 100}));
    let here = export(&core, id, "here");
    let masks = run(&core, "develop.get", json!({}))["masks"].clone();

    let mut desktop = lightcraft_engine::Session::new().with_fs();
    let id = desktop.execute("library.import", &import).unwrap()["imported"][0].as_u64().unwrap();
    let photo = lightcraft_engine::catalog::PhotoId(id);
    desktop.execute("library.select", &json!({"ids": [id]})).unwrap();
    let mut settings = desktop.catalog.photo(photo).unwrap().develop.clone();
    Arc::make_mut(&mut settings).masks = serde_json::from_value(masks).unwrap();
    desktop.commit("Masks", lightcraft_engine::catalog::Op::SetDevelop { id: photo, settings, label: "Masks".into(), edited: None }).unwrap();
    let options = lightcraft_engine::export::ExportOptions::from_params(&options).unwrap();
    let there = lightcraft_engine::export::export_photo(&mut desktop, photo, &options, 1).unwrap();
    assert!(here == there.bytes && here != subject);
}

const SERVER_KEY: &str = "not-for-the-library";

/// A photo server: answers what `reply` gives for a path, and closes the connection.
fn photo_server(reply: impl Fn(&str) -> Option<(u16, Vec<u8>)> + Send + 'static) -> Arc<super::PhotoServer> {
    use std::io::{Read, Write};
    let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let address = format!("http://{}", listener.local_addr().unwrap());
    std::thread::spawn(move || {
        for mut stream in listener.incoming().flatten() {
            let mut head = Vec::new();
            let mut byte = [0u8; 1];
            while !head.ends_with(b"\r\n\r\n") && stream.read(&mut byte).unwrap_or(0) == 1 {
                head.push(byte[0]);
            }
            let head = String::from_utf8_lossy(&head).into_owned();
            let length = head.lines().find_map(|l| l.to_ascii_lowercase().strip_prefix("content-length:").and_then(|n| n.trim().parse().ok()));
            let _ = stream.read_exact(&mut vec![0; length.unwrap_or(0)]);
            // (`None`: the connection breaks)
            if let Some((status, body)) = reply(head.split_whitespace().nth(1).unwrap_or_default()) {
                let _ = write!(stream, "HTTP/1.1 {status} X\r\nContent-Length: {}\r\nConnection: close\r\n\r\n", body.len());
                let _ = stream.write_all(&body);
            }
        }
    });
    super::PhotoServer::new(address, SERVER_KEY.into()).unwrap()
}

fn answers(photos: &[std::path::PathBuf]) -> impl Fn(&str) -> Option<(u16, Vec<u8>)> + Send + 'static {
    let files: Vec<_> = photos.iter().map(|p| std::fs::read(p).unwrap()).collect();
    move |path| {
        let asset = |i: usize| json!({"id": i.to_string(), "originalFileName": "same.jpg", "type": "IMAGE"});
        let body = match path {
            "/api/server/ping" => json!({"res": "pong"}),
            "/api/server/version" => json!({"major": 2, "minor": 1, "patch": 0}),
            "/api/albums" => json!([{"id": "a", "albumName": "Trip", "assetCount": 2}]),
            "/api/search/metadata" => json!({"assets": {"items": [asset(0), asset(1)], "nextPage": null}}),
            "/api/assets/0/original" => return Some((200, files[0].clone())),
            "/api/assets/1/original" => return Some((200, files[1].clone())),
            _ => return Some((404, Vec::new())),
        };
        Some((200, body.to_string().into_bytes()))
    }
}

#[test]
fn photos_come_from_a_photo_server_and_a_bad_key_or_lost_connection_is_told() {
    let dir = tempfile::tempdir().unwrap();
    let card_dir = dir.path().join("card");
    std::fs::create_dir_all(&card_dir).unwrap();
    let files = card(&card_dir, 2);
    let core = open(&dir.path().join("library"));

    let expired = photo_server(|_| Some((401, Vec::new())));
    assert!(matches!(expired.check(), Err(super::ServerError::KeyRejected)));

    let server = photo_server(answers(&files));
    assert_eq!(server.check().unwrap(), "2.1.0");
    assert_eq!(server.albums().unwrap()[0].name, "Trip");
    let page = server.photos(Some("a".into()), 1).unwrap();
    assert_eq!((page.photos.len(), page.more), (2, false));

    let all = answers(&files);
    let breaks = photo_server(move |path| if path == "/api/assets/1/original" { None } else { all(path) });
    let summary = core.import_from_server(breaks, page.photos.clone(), None).unwrap();
    assert_eq!(summary.imported.len(), 1, "{summary:?}");
    assert!(summary.stopped.is_some(), "{summary:?}");

    let summary = core.import_from_server(server, page.photos, Some("From the server".into())).unwrap();
    assert_eq!((summary.imported.len(), summary.duplicates), (1, 1), "{summary:?}");
    assert_eq!(core.grid().len(), 2);
    assert!(paths(&core).iter().all(|p| p.starts_with(dir.path().join("library")) && p.exists()));
    let mut kept = Vec::new();
    super::backup::files_in(&dir.path().join("library"), &mut kept).unwrap();
    let holds_key = |f: &std::path::PathBuf| std::fs::read(f).unwrap().windows(SERVER_KEY.len()).any(|w| w == SERVER_KEY.as_bytes());
    assert!(!kept.is_empty() && !kept.iter().any(holds_key), "the key stays out of the library");
}

#[test]
fn a_damaged_library_is_replaced_by_its_backup_without_opening_it() {
    let dir = tempfile::tempdir().unwrap();
    let (drive, library) = (dir.path().join("drive"), dir.path().join("app/Library"));
    let core = documents(&dir.path().join("app"));
    let photo = ids(&core)[0];
    expose(&core, photo, 1.5);
    let before = picture(&core, photo);
    backup(&core, &drive);
    drop(core);
    std::fs::write(library.join("catalog.snap"), b"{ damaged").unwrap();
    let refused = Core::open(text(&library)).map(drop);
    assert!(matches!(refused, Err(CoreError::Library(_))), "{refused:?}");

    let rescue = Rescue::new();
    assert!(rescue.restore(text(dir.path()), text(&library)).is_err(), "no backup there");
    assert_eq!(std::fs::read(library.join("catalog.snap")).unwrap(), b"{ damaged", "left as it was");
    let done = rescue.restore(text(&drive), text(&library)).unwrap();
    assert!(done.failed.is_empty() && !done.cancelled && rescue.task().is_none(), "{done:?}");
    assert_eq!(std::fs::read(Path::new(&done.set_aside).join("catalog.snap")).unwrap(), b"{ damaged", "kept aside");
    let core = open(&library);
    assert_eq!(core.grid().len(), 2);
    assert!(picture(&core, photo) == before);
}

#[test]
fn edits_ratings_and_masks_go_to_the_desktop_in_sidecars_and_come_back() {
    let dir = tempfile::tempdir().unwrap();
    let core = library_of(dir.path(), 1);
    let id = ids(&core)[0];
    expose(&core, id, 0.8);
    run(&core, "mask.add", json!({"kind": "linear"}));
    run(&core, "mask.adjust", json!({"values": {"exposure": -1.2}}));
    run(&core, "photo.rate", json!({"ids": [id], "rating": 4}));
    run(&core, "photo.setMeta", json!({"ids": [id], "title": "Lake", "addKeywords": ["Travel|Alps"]}));
    assert_eq!(run(&core, "photo.saveMetadataToFile", json!({"ids": [id]}))["failed"], json!([]));
    let sent = picture(&core, id);

    let mut desktop = lightcraft_engine::Session::new().with_fs();
    let files = paths(&core);
    let there = desktop.execute("library.import", &json!({"paths": files, "mode": "add"})).unwrap()["imported"][0].as_u64().unwrap();
    let options = lightcraft_engine::export::ExportOptions::from_params(&json!({"format": "png", "longEdge": 200})).unwrap();
    let render = |s: &mut lightcraft_engine::Session| {
        lightcraft_engine::export::export_photo(s, lightcraft_engine::catalog::PhotoId(there), &options, 1).unwrap().bytes
    };
    let photo = |s: &lightcraft_engine::Session| s.catalog.photo(lightcraft_engine::catalog::PhotoId(there)).unwrap().clone();
    let got = photo(&desktop);
    assert_eq!((got.rating, got.develop.masks.len(), got.meta.title.as_str()), (4, 1, "Lake"));
    assert_eq!(got.meta.keywords, ["Travel|Alps"]);
    assert!(render(&mut desktop) == sent, "the desktop shows the iPad's edit");

    desktop.execute("library.select", &json!({"ids": [there]})).unwrap();
    desktop.execute("develop.set", &json!({"control": "light.contrast", "value": 40.0})).unwrap();
    desktop.execute("photo.rate", &json!({"ids": [there], "rating": 5})).unwrap();
    desktop.execute("photo.saveMetadataToFile", &json!({"ids": [there]})).unwrap();
    assert_eq!(run(&core, "photo.readMetadataFromFile", json!({"ids": [id]}))["failed"], json!([]));
    assert_eq!(core.grid()[0].rating, 5);
    assert_eq!(run(&core, "develop.get", json!({}))["masks"].as_array().unwrap().len(), 1);
    assert!(picture(&core, id) == render(&mut desktop), "the iPad shows the desktop's edit");
}

#[test]
fn face_boxes_are_named_moved_and_removed_one_by_one() {
    let core = Core::demo();
    let photo = core.people().into_iter().find(|p| p.name == "Berta").unwrap().photo;
    let face = |x: f64| json!({"x0": x, "y0": 0.1, "x1": x + 0.1, "y1": 0.2});
    run(&core, "photo.setRegion", json!({"id": photo, "index": 0, "rect": face(0.7)}));
    assert!((core.faces(photo)[0].at.x - 0.7).abs() < 1e-9);
    run(&core, "faces.setName", json!({"id": photo, "index": 0, "name": "Clara"}));
    assert_eq!(core.faces(photo)[0].name.as_deref(), Some("Clara"));
    let upright = core.face_photo(photo, 300).unwrap();
    run(&core, "photo.rotateRight", json!({"ids": [photo]}));
    let turned = core.face_photo(photo, 300).unwrap();
    assert_eq!((upright.width, upright.height), (turned.width, turned.height), "boxes lie on the photo as it was taken");
    run(&core, "photo.removeRegion", json!({"id": photo, "index": 0}));
    assert!(core.faces(photo).is_empty());
}

#[test]
fn a_loaded_track_can_be_drawn_and_tells_which_part_tags_photos() {
    let core = Core::demo();
    assert!(core.track_lines().is_empty());
    let point = |lat: f64, minute: u32| format!("<trkpt lat=\"{lat}\" lon=\"8\"><time>2026-05-01T10:{minute:02}:00Z</time></trkpt>");
    let track = |lat: f64| format!("<trk><trkseg>{}{}</trkseg></trk>", point(lat, 0), point(lat + 0.1, 30));
    let gpx = format!("<gpx version=\"1.1\">{}{}</gpx>", track(46.0), track(47.0));
    run(&core, "map.trackLog", json!({"gpx": gpx, "active": 1}));
    let lines = core.track_lines();
    assert_eq!(lines.iter().map(|l| (l.active, l.points.len())).collect::<Vec<_>>(), [(false, 2), (true, 2)]);
    assert!((lines[1].points[0].latitude - 47.0).abs() < 1e-9);
}

#[test]
fn a_file_that_is_no_catalog_is_refused_and_changes_nothing() {
    let dir = tempfile::tempdir().unwrap();
    let core = library_of(dir.path(), 1);
    let file = dir.path().join("a.lrcat");
    std::fs::write(&file, b"not a catalog").unwrap();
    assert!(core.import_catalog(text(&file), false).is_err());
    assert!(core.tasks().is_empty());
    assert_eq!(core.grid().len(), 1);
}

/// A catalog as another app keeps it: an SQLite file with two photos, of which one is where it says, and an album.
#[cfg(target_os = "macos")]
#[test]
fn a_catalog_brings_ratings_and_albums_and_names_what_it_cannot_find() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::create_dir_all(dir.path().join("Photos")).unwrap();
    let from = card(&dir.path().join("Photos"), 1).remove(0);
    let name = from.file_name().unwrap().to_string_lossy();
    let catalog = dir.path().join("Trip.lrcat");
    let sql = format!(
        "create table AgLibraryRootFolder (id_local INTEGER PRIMARY KEY, absolutePath, name, relativePathFromCatalog);
         insert into AgLibraryRootFolder values (1, '{root}/', 'Photos', '');
         create table AgLibraryFolder (id_local INTEGER PRIMARY KEY, rootFolder, pathFromRoot);
         insert into AgLibraryFolder values (1, 1, 'Photos/');
         create table AgLibraryFile (id_local INTEGER PRIMARY KEY, folder, idx_filename);
         insert into AgLibraryFile values (1, 1, '{name}'), (2, 1, 'gone.jpg');
         create table Adobe_images (id_local INTEGER PRIMARY KEY, id_global, rootFile, fileFormat, fileWidth, fileHeight, rating, pick, captureTime);
         insert into Adobe_images values (1, 'image-1', 1, 'JPG', 20, 10, 4, 1, '2026-02-03T04:05:06'), (2, 'image-2', 2, 'JPG', 20, 10, 2, 0, '2026-02-03T04:05:07');
         create table AgLibraryCollection (id_local INTEGER PRIMARY KEY, creationId, name, parent, systemOnly);
         insert into AgLibraryCollection values (1, 'com.adobe.ag.library.collection', 'Keepers', null, 0);
         create table AgLibraryCollectionImage (id_local INTEGER PRIMARY KEY, collection, image);
         insert into AgLibraryCollectionImage values (1, 1, 1);
         create table Adobe_variablesTable (id_local INTEGER PRIMARY KEY, id_global, name, type, value);
         insert into Adobe_variablesTable values (1, 'v', 'Adobe_storeProviderID', null, '968AF29B-EEE2-481E-8AF9-55DD82965F49');",
        root = text(dir.path())
    );
    assert!(std::process::Command::new("sqlite3").arg(&catalog).arg(sql).status().unwrap().success());

    let core = open(&dir.path().join("library"));
    let done = core.import_catalog(text(&catalog), false).unwrap();
    assert_eq!((done.photos, done.albums, done.cancelled), (2, 1, false), "{done:?}");
    assert_eq!(done.missing.len(), 1, "{done:?}");
    let mut ratings: Vec<_> = core.grid().iter().map(|p| p.rating).collect();
    ratings.sort_unstable();
    assert_eq!(ratings, [2, 4]);
    let again = core.import_catalog(text(&catalog), false).unwrap();
    assert_eq!((again.added, core.grid().len()), (0, 2), "{again:?}");
}
