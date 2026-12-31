//! Import, export, print and slideshow: what must hold when things go wrong, and that previews tell the truth.

use std::path::{Path, PathBuf};
use std::sync::Arc;

use serde_json::{Value, json};

use super::tests::{card, ids, library_of, paths, run};
use super::{CandidateState, Core, ImportSupply, ListedFile, Part, slide_motion};

fn text(p: &Path) -> String {
    p.to_string_lossy().into_owned()
}

fn files(dir: &Path) -> Vec<PathBuf> {
    let mut all = Vec::new();
    for entry in std::fs::read_dir(dir).into_iter().flatten().map(Result::unwrap) {
        if entry.file_type().unwrap().is_dir() { all.extend(files(&entry.path())) } else { all.push(entry.path()) }
    }
    all
}

/// A drive of `megabytes`, gone again when dropped.
#[cfg(target_os = "macos")]
struct SmallDrive {
    at: PathBuf,
}

#[cfg(target_os = "macos")]
impl SmallDrive {
    fn new(dir: &Path, megabytes: u32) -> Self {
        let (image, at) = (dir.join("small.dmg"), dir.join("small"));
        std::fs::create_dir(&at).unwrap();
        hdiutil(&["create", "-quiet", "-size", &format!("{megabytes}m"), "-fs", "HFS+", "-volname", "LightCraftTest", &text(&image)]);
        hdiutil(&["attach", "-quiet", "-nobrowse", "-mountpoint", &text(&at), &text(&image)]);
        Self { at }
    }
}

#[cfg(target_os = "macos")]
impl Drop for SmallDrive {
    fn drop(&mut self) {
        let _ = std::process::Command::new("hdiutil").args(["detach", "-quiet", "-force"]).arg(&self.at).status();
    }
}

#[cfg(target_os = "macos")]
fn hdiutil(args: &[&str]) {
    let out = std::process::Command::new("hdiutil").args(args).output().unwrap();
    assert!(out.status.success(), "hdiutil {args:?}: {}", String::from_utf8_lossy(&out.stderr));
}

#[cfg(target_os = "macos")]
#[test]
fn a_full_disk_stops_an_import_with_a_reason_and_whole_photos_only() {
    let dir = tempfile::tempdir().unwrap();
    let shots = card(&dir.path().join("card"), 60);
    let size = std::fs::metadata(&shots[0]).unwrap().len();
    let drive = SmallDrive::new(dir.path(), 12);
    assert!(size * 60 > 12 << 20, "the card must not fit");

    // (the photos go to the small drive, removed from the card once they are safe)
    let core = Core::open(text(&drive.at.join("Library"))).unwrap();
    let summary = core.import_photos(json!({"paths": [dir.path().join("card")], "mode": "move"}).to_string(), None).unwrap();
    assert!(!summary.imported.is_empty() && summary.imported.len() < 60, "{summary:?}");
    let reasons: String = summary.failed.iter().map(|f| f.reason.clone()).chain(summary.stopped.clone()).collect();
    assert!(reasons.to_lowercase().contains("space"), "the reason is told: {summary:?}");
    assert_eq!(core.grid().len(), summary.imported.len());
    for photo in paths(&core) {
        // (the photos differ in the digits at their end)
        let bytes = std::fs::metadata(&photo).unwrap().len();
        assert!((size..size + 2).contains(&bytes), "{photo:?} is not whole: {bytes}");
    }
    // no photo is lost: each is on the card or in the library
    let left = shots.iter().filter(|p| p.exists()).count();
    assert!(left + core.grid().len() >= 60, "{left} left on the card, {} in the library", core.grid().len());

    let out = drive.at.join("out");
    let made = core.export_photos(ids(&core), json!({"format": "tiff"}).to_string(), {
        let _ = std::fs::create_dir(&out);
        text(&out)
    });
    let written = made.map(|s| (s.files, s.failed.len())).unwrap_or_default();
    assert_eq!(files(&out).len(), written.0.len(), "no part of a file is left: {:?}", files(&out));
    drop(core);
}

#[test]
fn an_original_without_a_proven_second_copy_stays_on_the_card_and_is_reported_apart() {
    let dir = tempfile::tempdir().unwrap();
    let shots = card(&dir.path().join("card"), 3);
    let backup = dir.path().join("backup");
    std::fs::create_dir(&backup).unwrap();
    let core = Core::open(text(&dir.path().join("Library"))).unwrap();
    let import = |paths: Value| {
        let options = json!({"paths": paths, "mode": "move", "organize": "flat", "backup": backup});
        core.import_photos(options.to_string(), None).unwrap()
    };

    let good = import(json!([shots[0]]));
    assert_eq!((good.imported.len(), good.backed_up, good.no_backup.len(), good.kept.len()), (1, 1, 0, 0), "{good:?}");
    assert!(!shots[0].exists());
    let copies = files(&backup);
    assert_eq!(std::fs::read(&copies[0]).unwrap(), std::fs::read(&paths(&core)[0]).unwrap());

    // the second drive goes: a file is where its folder was
    std::fs::remove_dir_all(&backup).unwrap();
    std::fs::write(&backup, b"in the way").unwrap();
    match core.import_photos(json!({"paths": [shots[1], shots[2]], "mode": "move", "organize": "flat", "backup": backup}).to_string(), None) {
        Ok(bad) => {
            assert_eq!((bad.backed_up, bad.no_backup.len()), (0, bad.imported.len()), "{bad:?}");
            assert_eq!(bad.kept.len(), bad.imported.len(), "{bad:?}");
        }
        Err(why) => assert!(!why.to_string().is_empty()),
    }
    assert!(shots[1].exists() && shots[2].exists(), "nothing is removed without its second copy");
}

/// The part of a picture that differs between two PNG files.
fn difference(a: &[u8], b: &[u8]) -> Part {
    let (a, b) = (image::load_from_memory(a).unwrap().to_rgb8(), image::load_from_memory(b).unwrap().to_rgb8());
    assert_eq!(a.dimensions(), b.dimensions());
    let (w, h) = a.dimensions();
    let (mut x0, mut y0, mut x1, mut y1) = (w, h, 0, 0);
    for (x, y, p) in a.enumerate_pixels() {
        if p != b.get_pixel(x, y) {
            (x0, y0, x1, y1) = (x0.min(x), y0.min(y), x1.max(x + 1), y1.max(y + 1));
        }
    }
    let part = |v: u32, of: u32| f64::from(v) / f64::from(of);
    Part { x: part(x0, w), y: part(y0, h), width: part(x1 - x0, w), height: part(y1 - y0, h) }
}

#[test]
fn the_preview_shows_the_watermark_where_the_file_has_it() {
    let dir = tempfile::tempdir().unwrap();
    let core = library_of(dir.path(), 1);
    run(&core, "photo.setMeta", json!({"ids": ids(&core), "creator": "A. Person"}));
    let export = |options: &Value| {
        let out = core.export_photos(ids(&core), options.to_string(), text(dir.path())).unwrap();
        std::fs::read(&out.files[0]).unwrap()
    };
    for (anchor, rotation) in [("bottomRight", 0), ("topLeft", 90), ("center", 0)] {
        let plain = json!({"format": "png"});
        let mark = json!({"text": "© {creator}", "photoTags": true, "anchor": anchor, "rotation": rotation, "insetX": 0.1, "insetY": 0.04, "size": 0.08, "opacity": 1});
        let marked = json!({"format": "png", "watermark": mark});
        let in_file = difference(&export(&plain), &export(&marked));
        let sample = core.export_sample(ids(&core), marked.to_string()).unwrap();
        let told = sample.watermark.unwrap();
        let in_sample = difference(&core.export_sample(ids(&core), plain.to_string()).unwrap().file, &sample.file);
        for (what, part) in [("told", told), ("in the preview", in_sample)] {
            for (a, b) in [(part.x, in_file.x), (part.y, in_file.y), (part.width, in_file.width), (part.height, in_file.height)] {
                assert!((a - b).abs() < 0.01, "{anchor}, {what}: {part:?}, in the file {in_file:?}");
            }
        }
    }
    assert!(core.export_sample(ids(&core), "{}".into()).unwrap().watermark.is_none());
}

#[test]
fn a_contact_sheet_is_the_one_the_engine_makes() {
    let dir = tempfile::tempdir().unwrap();
    let core = Core::demo();
    let photos: Vec<_> = ids(&core).into_iter().take(7).collect();
    let (ours, theirs) = (dir.path().join("ours.pdf"), dir.path().join("theirs.pdf"));
    let options = json!({"paper": "letter", "landscape": true, "columns": 3, "rows": 2, "captions": true});
    core.contact_sheet_pdf(photos.clone(), options.to_string(), text(&ours)).unwrap();
    let mut all = options;
    (all["ids"], all["path"]) = (json!(photos), json!(theirs));
    run(&core, "export.contactSheet", all);
    assert!(std::fs::read(ours).unwrap() == std::fs::read(theirs).unwrap());
}

#[test]
fn slides_follow_the_layout_a_template_and_the_title_screens() {
    let dir = tempfile::tempdir().unwrap();
    let core: Arc<Core> = Core::demo();
    core.lock().slide_templates_dir = Some(dir.path().join("templates"));
    let photo = ids(&core)[0];
    let slide = |template: Option<String>| core.slide(photo, 640, 400, template).unwrap();
    let before = slide(None);
    let area = |p: Part| p.width * p.height;
    assert!(area(before.moving) > 0.3);

    run(&core, "slideshow.layout", json!({"margins": 0.3, "backdropColor": "#204060"}));
    let small = slide(None);
    assert!(area(small.moving) < area(before.moving) && small.pixels.rgba[..3] == [0x20, 0x40, 0x60]);
    let mine = run(&core, "slideshow.templates.save", json!({"name": "Mine"}))["id"].as_str().unwrap().to_owned();
    run(&core, "slideshow.overlays", json!({"addText": {}}));
    assert_eq!(area(slide(None).moving), 1.0, "text over the photo moves with it");
    assert_eq!(slide(Some(mine)).pixels.rgba, small.pixels.rgba, "a template shows without being applied");
    assert!(core.slide(photo, 640, 400, Some("user:none".into())).is_err());

    run(&core, "slideshow.titles", json!({"intro": {"enabled": true, "content": "text", "text": "Hello", "color": "#102030"}}));
    let title = core.slide_title(false, 320, 200);
    assert_eq!((title.width, title.height, &title.rgba[..3]), (320, 200, &[0x10, 0x20, 0x30][..]));
    assert_ne!(core.slide_title(true, 320, 200).rgba, title.rgba);

    let way = slide_motion(photo, 1.0);
    for part in [way.start, way.end] {
        assert!(part.x >= 0.0 && part.y >= 0.0 && part.x + part.width <= 1.0001 && part.y + part.height <= 1.0001, "{part:?}");
    }
    assert!((way.start.width - way.end.width).abs() > 0.01);
}

#[test]
fn videos_are_copied_with_the_same_care_as_photos() {
    let dir = tempfile::tempdir().unwrap();
    let (source, second) = (dir.path().join("card"), dir.path().join("second"));
    card(&source, 1);
    std::fs::create_dir(&second).unwrap();
    let clips = [source.join("A.MOV"), source.join("DCIM/A.MOV")];
    std::fs::create_dir(source.join("DCIM")).unwrap();
    for (n, clip) in clips.iter().enumerate() {
        std::fs::write(clip, vec![n as u8; 3 << 20]).unwrap();
        // (dated as a camera does)
        let filmed = lightcraft_engine::import::local_instant("2026-05-12T10:00:00").unwrap();
        let filmed = std::time::UNIX_EPOCH + std::time::Duration::from_secs(filmed as u64);
        std::fs::File::options().write(true).open(clip).unwrap().set_modified(filmed).unwrap();
    }
    let core = Core::open(text(&dir.path().join("Library"))).unwrap();
    let offered = |core: &Core| {
        let found = core.review_import(vec![text(&source)]).unwrap().candidates();
        found.into_iter().filter(|c| c.video && c.state == CandidateState::New).map(|c| c.path).collect::<Vec<_>>()
    };
    assert_eq!(offered(&core).len(), 2);

    let videos: Vec<Value> =
        clips.iter().map(|c| json!({"path": c, "width": 64, "height": 36, "duration": 2.5, "captured": "2026-05-12T10:00:00"})).collect();
    let params = |mode: &str| json!({"paths": [source.join("IMG_0000.jpg")], "videos": videos, "mode": mode, "albumName": "Clips", "backup": second, "keywords": ["trip"]});
    let summary = core.import_photos(params("copy").to_string(), None).unwrap();
    assert_eq!((summary.failed.len(), summary.no_backup.len(), &summary.stopped), (0, 0, &None), "{summary:?}");
    let films: Vec<_> = core.grid().into_iter().filter(|p| p.video).collect();
    assert_eq!((films.len(), films[0].width, films[0].captured.as_deref()), (2, 64, Some("2026-05-12T10:00:00")));
    let stored: Vec<Vec<u8>> = films.iter().map(|f| std::fs::read(core.video_file(f.id).unwrap()).unwrap()).collect();
    assert!(stored.iter().all(|s| s.len() == 3 << 20) && stored[0] != stored[1], "two clips of one name are two files");
    assert_eq!(files(&second).iter().filter(|f| f.extension().is_some_and(|e| e == "MOV")).count(), 2);
    assert_eq!(offered(&core), Vec::<String>::new(), "the library has them");
    let again = core.import_photos(json!({"paths": [], "videos": videos, "mode": "move"}).to_string(), None).unwrap();
    assert_eq!((again.imported.len(), again.duplicates), (0, 2));
    assert!(clips.iter().all(|c| c.exists()), "nothing is removed that was not copied now");

    // one undo step takes the whole import back
    run(&core, "edit.undo", json!({}));
    assert!(core.grid().is_empty());
}

#[test]
fn a_moved_video_leaves_the_card_only_with_its_second_copy() {
    let dir = tempfile::tempdir().unwrap();
    let (source, blocked) = (dir.path().join("card"), dir.path().join("blocked"));
    std::fs::create_dir(&source).unwrap();
    std::fs::write(&blocked, b"not a folder").unwrap();
    let clip = source.join("B.MP4");
    std::fs::write(&clip, vec![7; 1 << 20]).unwrap();
    let core = Core::open(text(&dir.path().join("Library"))).unwrap();
    let import =
        |backup: Value| core.import_photos(json!({"paths": [], "videos": [{"path": clip}], "mode": "move", "backup": backup}).to_string(), None);
    match import(json!(blocked)) {
        Ok(summary) => assert_eq!((summary.no_backup.len(), summary.kept.len()), (1, 1), "{summary:?}"),
        Err(_) => assert!(core.grid().is_empty()),
    }
    assert!(clip.exists());

    let core = Core::open(text(&dir.path().join("Other"))).unwrap();
    let summary = core.import_photos(json!({"paths": [], "videos": [{"path": clip}], "mode": "move"}).to_string(), None).unwrap();
    assert_eq!((summary.imported.len(), summary.kept.len()), (1, 0), "{summary:?}");
    assert!(!clip.exists() && std::fs::read(core.video_file(summary.imported[0]).unwrap()).unwrap() == vec![7; 1 << 20]);
}

fn listed(path: &str, bytes: u64, taken: &str) -> ListedFile {
    ListedFile { path: path.into(), bytes, taken: Some(taken.into()) }
}

/// Which of `files` are offered as new.
fn new_ones(core: &Core, files: &[ListedFile]) -> Vec<bool> {
    core.look_up(files.to_vec()).into_iter().map(|c| c.state == CandidateState::New).collect()
}

#[test]
fn files_are_known_by_name_size_and_day_and_renamed_ones_by_their_second() {
    let dir = tempfile::tempdir().unwrap();
    let source = dir.path().join("card");
    let shots = card(&source, 2);
    let earlier = std::time::SystemTime::now() - std::time::Duration::from_secs(60);
    std::fs::File::options().write(true).open(&shots[1]).unwrap().set_modified(earlier).unwrap();
    let core = Core::open(text(&dir.path().join("Library"))).unwrap();
    core.import_photos(json!({"paths": [shots[0]], "mode": "copy", "rename": "trip-{seq:3}"}).to_string(), None).unwrap();
    core.import_photos(json!({"paths": [shots[1]], "mode": "copy"}).to_string(), None).unwrap();
    let photos = core.grid();
    let of = |name: &str| photos.iter().find(|p| p.name.starts_with(name)).unwrap().captured.clone().unwrap();
    let (renamed, kept) = (of("trip"), of("IMG_0001"));
    let size = std::fs::metadata(&shots[0]).unwrap().len();
    let other_year = format!("1999{}", &kept[4..]);

    assert_eq!(new_ones(&core, &[listed("100/IMG_0001.jpg", size, &kept)]), [false]);
    assert_eq!(new_ones(&core, &[listed("100/img_0001.JPG", size, &kept)]), [false]);
    assert_eq!(new_ones(&core, &[listed("100/IMG_0001.jpg", size, &other_year)]), [true], "the camera counted from the start again");
    let twin = listed("100/OTHER.jpg", size, &other_year);
    assert_eq!(new_ones(&core, &[listed("100/IMG_0001.jpg", size, &other_year), twin]), [true, true]);
    assert_eq!(new_ones(&core, &[listed("100/IMG_0001.jpg", size + 1, &kept)]), [true]);
    assert_eq!(new_ones(&core, &[listed("100/P1.jpg", size, &renamed)]), [false], "it was renamed when it was imported");
    let burst: Vec<_> = (0..5).map(|n| listed(&format!("100/B{n}.jpg"), size, &renamed)).collect();
    assert_eq!(new_ones(&core, &burst), [true; 5], "not all of the burst are there, so none is left out");

    let odd = source.join("ODD.jpg");
    std::fs::write(&odd, [std::fs::read(&shots[0]).unwrap(), vec![0; 77]].concat()).unwrap();
    core.import_photos(json!({"paths": [odd], "mode": "copy"}).to_string(), None).unwrap();
    // A new photo taken for a known one is lost when the card is erased; the other way round the import finds out.
    assert_eq!(new_ones(&core, &[listed("ODD.jpg", size + 77, &other_year)]), [true], "the same number and size years apart");
    let undated = |path: &str, bytes| ListedFile { taken: None, ..listed(path, bytes, "") };
    assert_eq!(new_ones(&core, &[undated("ODD.jpg", size + 77)]), [false], "no date, and the only one of its size");
    assert_eq!(new_ones(&core, &[undated("ODD.jpg", size + 77), undated("ODD2.jpg", size + 77)]), [true, true]);
    assert_eq!(new_ones(&core, &[listed("100/IMG_0007.jpg", size, &kept)]), [true], "a second camera, in the same second");
}

#[test]
fn a_card_is_listed_without_opening_its_files() {
    use std::os::unix::fs::PermissionsExt;
    let dir = tempfile::tempdir().unwrap();
    let shots = card(&dir.path().join("card"), 2);
    for shot in &shots {
        std::fs::set_permissions(shot, std::fs::Permissions::from_mode(0o000)).unwrap();
    }
    let core = Core::open(text(&dir.path().join("Library"))).unwrap();
    let found = core.review_import(vec![text(&dir.path().join("card"))]).unwrap().candidates();
    assert!(found.len() == 2 && found.iter().all(|c| c.state == CandidateState::New && c.bytes > 0 && c.captured.is_some()), "{found:?}");
}

/// A camera whose files are copied from `from`, and that is unplugged before file number `lasts`.
struct Tethered {
    from: PathBuf,
    lasts: usize,
    asked: std::sync::Mutex<Vec<String>>,
}

impl ImportSupply for Tethered {
    fn bring(&self, path: String) -> Option<String> {
        let mut asked = self.asked.lock().unwrap();
        asked.push(path.clone());
        if asked.len() > self.lasts {
            return Some("The camera was disconnected.".into());
        }
        let to = Path::new(&path);
        std::fs::copy(self.from.join(to.file_name().unwrap()), to).err().map(|e| e.to_string())
    }
    fn video(&self, path: String) -> String {
        json!({"path": path, "width": 64, "height": 36, "duration": 2.0}).to_string()
    }
}

#[test]
fn photos_of_a_camera_are_brought_during_the_import_and_an_unplugged_one_keeps_what_came() {
    let dir = tempfile::tempdir().unwrap();
    let (from, staging) = (dir.path().join("camera"), dir.path().join("staging"));
    std::fs::create_dir(&staging).unwrap();
    let mut names: Vec<String> = card(&from, 9).iter().map(|f| f.file_name().unwrap().to_string_lossy().into_owned()).collect();
    std::fs::write(from.join("CLIP.MOV"), vec![3; 1 << 20]).unwrap();
    let here = |name: &String| text(&staging.join(name));
    let import = |lasts: usize, names: &[String]| {
        let core = Core::open(text(&dir.path().join(format!("Library {lasts}")))).unwrap();
        let source = Arc::new(Tethered { from: from.clone(), lasts, asked: Default::default() });
        let params = json!({
            "paths": names.iter().map(here).collect::<Vec<_>>(), "videos": [{"path": here(&"CLIP.MOV".into())}], "mode": "move", "albumName": "Trip",
        });
        (core.import_photos(params.to_string(), Some(source)).unwrap(), core)
    };

    let (all, core) = import(100, &names);
    assert_eq!((all.imported.len(), all.failed.len(), all.album.is_some()), (10, 0, true), "{all:?}");
    assert!(core.grid().iter().any(|p| p.video && p.width == 64));
    assert_eq!(files(&staging), Vec::<PathBuf>::new(), "nothing is left twice");
    run(&core, "edit.undo", json!({}));
    assert!(core.grid().is_empty(), "one import is one undo step");

    names.reverse();
    let (some, core) = import(6, &names);
    assert_eq!((some.imported.len(), some.failed.len(), core.grid().len()), (6, 4, 6), "{some:?}");
    assert!(some.failed.iter().all(|f| f.reason.contains("disconnected")));
}

#[test]
fn a_photo_the_sync_brings_is_no_undo_step() {
    let dir = tempfile::tempdir().unwrap();
    let shots = card(&dir.path().join("card"), 3);
    let core = library_of(&dir.path().join("library"), 0);
    let add =
        |shot: &Path, quiet: bool| core.import_photos(json!({"paths": [text(shot)], "mode": "copy", "quiet": quiet}).to_string(), None).unwrap();
    let first = add(&shots[0], false).imported[0];
    run(&core, "library.select", json!({"ids": [first]}));
    run(&core, "photo.rate", json!({"ids": [first], "rating": 3}));
    run(&core, "photo.rate", json!({"ids": [first], "rating": 5}));
    run(&core, "edit.undo", json!({}));
    let before = core.history();

    let brought = add(&shots[1], true);
    assert_eq!(brought.imported.len(), 1, "{brought:?}");
    assert_eq!((core.history().undo, core.history().redo), (before.undo, before.redo));
    run(&core, "edit.undo", json!({}));
    assert_eq!(ids(&core).len(), 2, "undo takes back the stars, not the photo");
}
