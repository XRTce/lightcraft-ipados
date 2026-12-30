use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

use lightcraft_engine::activity::Cancel;
use serde_json::{Value, json};

use super::{ChangeListener, Changes, Core, CoreError, Pace};

pub(crate) fn run(core: &Core, command: &str, params: Value) -> Value {
    serde_json::from_str(&core.execute(command.into(), params.to_string()).unwrap()).unwrap()
}

#[test]
fn an_edit_changes_the_render_and_undo_restores_it() {
    let core = Core::demo();
    let id = core.grid()[0].id;
    let before = core.loupe(id, 256, 256, false).unwrap();
    assert_eq!(before.rgba.len(), (before.width * before.height * 4) as usize);

    run(&core, "library.select", json!({"ids": [id]}));
    run(&core, "develop.set", json!({"control": "light.exposure", "value": 2.0}));
    let brighter = core.loupe(id, 256, 256, false).unwrap();
    let sum = |p: &super::Pixels| p.rgba.iter().map(|b| u64::from(*b)).sum::<u64>();
    assert!(sum(&brighter) > sum(&before), "+2 EV must brighten the render");

    run(&core, "edit.undo", Value::Null);
    assert_eq!(core.loupe(id, 256, 256, false).unwrap().rgba, before.rgba);
}

#[test]
fn an_imported_photo_is_there_after_reopening_the_library() {
    let dir = tempfile::tempdir().unwrap();
    let library = dir.path().join("Library").to_string_lossy().into_owned();
    let photo = concat!(env!("CARGO_MANIFEST_DIR"), "/../engine/docs/images/ba-tetons.jpg");
    {
        let core = Core::open(library.clone()).unwrap();
        assert!(core.grid().is_empty());
        run(&core, "library.import", json!({"paths": [photo], "mode": "copy"}));
        assert_eq!(core.grid().len(), 1);
    }
    let core = Core::open(library).unwrap();
    let photos = core.grid();
    assert_eq!(photos.len(), 1);
    let thumb = core.thumbnail(photos[0].id, 256).unwrap();
    assert!(thumb.width > 0 && thumb.height > 0);
}

#[test]
fn bad_calls_are_errors_not_crashes() {
    let core = Core::demo();
    assert!(matches!(core.execute("nope".into(), String::new()), Err(CoreError::Command(_))));
    assert!(matches!(core.execute("develop.set".into(), "{".into()), Err(CoreError::Command(_))));
    assert!(matches!(core.thumbnail(u64::MAX, 128), Err(CoreError::NoPhoto(_))));
    assert!(matches!(Core::open("relative".into()), Err(CoreError::Library(_))));
}

#[derive(Default)]
struct Recorder {
    changes: Mutex<Vec<Changes>>,
    activity: AtomicBool,
}

impl Recorder {
    fn on(core: &Core) -> Arc<Self> {
        let recorder = Arc::new(Self::default());
        core.listen(recorder.clone());
        recorder
    }

    /// Everything reported since the last call, as one change.
    fn take(&self) -> Changes {
        self.changes.lock().unwrap().drain(..).fold(Changes::default(), |all, c| Changes {
            grid: all.grid || c.grid,
            photos: [all.photos, c.photos].concat(),
            all_photos: all.all_photos || c.all_photos,
            selection: all.selection || c.selection,
            mask: all.mask || c.mask,
            develop: all.develop || c.develop,
            history: all.history || c.history,
            renders: all.renders || c.renders,
        })
    }
}

impl ChangeListener for Recorder {
    fn changed(&self, changes: Changes) {
        self.changes.lock().unwrap().push(changes);
    }
    fn activity_changed(&self) {
        self.activity.store(true, Ordering::Relaxed);
    }
}

#[test]
fn commands_report_what_they_changed_and_only_that() {
    let core = Core::demo();
    let ids: Vec<u64> = core.grid().iter().map(|p| p.id).collect();
    run(&core, "library.select", json!({"ids": [ids[0]]}));
    let seen = Recorder::on(&core);

    run(&core, "library.select", json!({"ids": [ids[1]]}));
    let c = seen.take();
    assert!(c.selection && c.develop && !c.grid && !c.history && c.photos.is_empty(), "{c:?}");

    core.set_control("light.exposure".into(), 1.0).unwrap();
    let c = seen.take();
    assert!(c.develop && c.history && !c.selection, "{c:?}");
    assert_eq!(c.photos, [ids[1]]);

    run(&core, "library.info", Value::Null);
    assert_eq!(seen.take(), Changes::default(), "reading changes nothing");

    // (choosing a mask is no edit, and what shows its sliders must still hear of it)
    run(&core, "mask.add", json!({"kind": "brush"}));
    run(&core, "mask.add", json!({"kind": "brush"}));
    seen.take();
    run(&core, "mask.select", json!({"id": 1}));
    assert_eq!(seen.take(), Changes { mask: true, ..Changes::default() });

    run(&core, "photo.delete", json!({"ids": [ids[1]]}));
    let c = seen.take();
    assert!(c.grid && c.photos.contains(&ids[1]), "{c:?}");
}

#[test]
fn a_drag_is_seen_while_it_goes_on_and_is_one_undo_step() {
    let core = Core::demo();
    run(&core, "library.select", json!({"ids": [core.grid()[0].id]}));
    let before = core.history().undo;
    let seen = Recorder::on(&core);
    run(&core, "develop.beginInteraction", json!({}));
    for v in [0.5, 1.0, 1.5] {
        core.set_control("light.exposure".into(), v).unwrap();
        assert!(seen.take().develop, "the loupe must follow the drag at {v}");
    }
    run(&core, "develop.endInteraction", json!({}));
    assert!(seen.take().history);
    assert!(core.history().undo.is_some());
    run(&core, "edit.undo", Value::Null);
    assert_eq!(core.history().undo, before);
}

#[test]
fn a_long_job_is_listed_and_can_be_cancelled() {
    let core = Core::demo();
    let seen = Recorder::on(&core);
    let job = core.lock().activity.start("export", "Exporting", Cancel::Yes);
    job.progress(3, 25);
    assert!(seen.activity.load(Ordering::Relaxed));
    assert!(core.tick(Pace::Normal).unwrap(), "a running job keeps the heartbeat quick");
    let tasks = core.tasks();
    let task = tasks.iter().find(|t| t.kind == "export").unwrap();
    assert_eq!((task.done, task.total, task.cancelling), (3, 25, false));

    assert!(core.cancel_task(task.id));
    assert!(job.is_cancelled());
    let id = task.id;
    drop(job);
    assert!(!core.cancel_task(id));
}

#[test]
fn develop_controls_match_the_photo_and_set_what_they_show() {
    let core = Core::demo();
    assert!(core.set_control("no.such".into(), 1.0).is_err());
    let mut relative = 0;
    for id in core.grid().iter().map(|p| p.id) {
        run(&core, "library.select", json!({"ids": [id]}));
        let panel = core.develop().unwrap();
        assert_eq!(panel.photo, id);
        for c in &panel.controls {
            assert!(c.min < c.max && (c.min..=c.max).contains(&c.value), "{c:?}");
            assert!((super::develop::slider_value(&c.id, super::develop::slider_position(&c.id, c.value)) - c.value).abs() <= c.step, "{c:?}");
        }
        relative += usize::from(panel.controls.iter().any(|c| c.id == super::develop::RELATIVE_TEMP));
    }
    assert!(relative > 0, "the demo library has rendered photos");
    let id = super::develop::RELATIVE_TEMP;
    if core.develop().unwrap().controls.iter().any(|c| c.id == id) {
        core.set_control(id.into(), 40.0).unwrap();
        let temp = core.develop().unwrap().controls.into_iter().find(|c| c.id == id).unwrap();
        assert!((temp.value - 40.0).abs() < 0.5, "{temp:?}");
    }
}

pub(crate) const PHOTO: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/../engine/docs/images/ba-tetons.jpg");

/// A documents folder with a library of two photos: one copied into it, one lying beside it.
pub(crate) fn documents(at: &std::path::Path) -> Arc<Core> {
    std::fs::create_dir_all(at.join("Card")).unwrap();
    let beside = at.join("Card/beside.png");
    std::fs::copy(concat!(env!("CARGO_MANIFEST_DIR"), "/../engine/assets/app-icon/lightcraft-1024.png"), &beside).unwrap();
    let core = Core::open(at.join("Library").to_string_lossy().into_owned()).unwrap();
    run(&core, "library.import", json!({"paths": [PHOTO], "mode": "copy"}));
    run(&core, "library.import", json!({"paths": [beside], "mode": "add"}));
    assert_eq!(core.grid().len(), 2);
    core
}

pub(crate) fn paths(core: &Core) -> Vec<std::path::PathBuf> {
    let s = core.lock();
    let path = |p: &lightcraft_engine::catalog::Photo| match &p.source {
        lightcraft_engine::catalog::Source::File { path } => path.into(),
        other => panic!("{other:?}"),
    };
    s.catalog.photos().map(|p| path(p)).collect()
}

#[test]
fn a_library_whose_container_moved_finds_its_photos() {
    let dir = tempfile::tempdir().unwrap();
    let (old, new) = (dir.path().join("old"), dir.path().join("new"));
    drop(documents(&old));
    std::fs::rename(&old, &new).unwrap();

    for opening in ["first", "second"] {
        let core = Core::open(new.join("Library").to_string_lossy().into_owned()).unwrap();
        for p in paths(&core) {
            assert!(p.starts_with(&new) && p.exists(), "{opening} opening: {p:?}");
        }
        for p in core.grid() {
            core.loupe(p.id, 128, 128, false).unwrap();
        }
        assert!(core.history().undo.is_none(), "the move is not the person's to undo");
    }
}

#[test]
fn an_app_killed_in_the_background_keeps_an_edit_even_mid_drag() {
    let dir = tempfile::tempdir().unwrap();
    let core = documents(&dir.path().join("app"));
    let id = core.grid()[0].id;
    run(&core, "library.select", json!({"ids": [id]}));
    run(&core, "develop.beginInteraction", json!({}));
    core.set_control("light.exposure".into(), 1.25).unwrap();
    core.save_all().unwrap();

    // what is on disk now, while the library is still open, is all a killed app leaves
    let left = dir.path().join("left");
    copy_all(&dir.path().join("app"), &left);
    let after = Core::open(left.join("Library").to_string_lossy().into_owned()).unwrap();
    assert!(paths(&after).iter().all(|p| p.starts_with(&left)), "a copy must not point into the original");
    run(&after, "library.select", json!({"ids": [id]}));
    let exposure = after.develop().unwrap().controls.into_iter().find(|c| c.id == "light.exposure").unwrap();
    assert!((exposure.value - 1.25).abs() < 1e-9, "{exposure:?}");
}

pub(crate) fn copy_all(from: &std::path::Path, to: &std::path::Path) {
    std::fs::create_dir_all(to).unwrap();
    for entry in std::fs::read_dir(from).unwrap().map(Result::unwrap) {
        let target = to.join(entry.file_name());
        if entry.file_type().unwrap().is_dir() {
            copy_all(&entry.path(), &target);
        } else {
            std::fs::copy(entry.path(), target).unwrap();
        }
    }
}

#[test]
fn a_library_that_cannot_open_says_why_and_can_be_set_aside() {
    let dir = tempfile::tempdir().unwrap();
    let library = dir.path().join("app/Library").to_string_lossy().into_owned();
    let open = documents(&dir.path().join("app"));
    assert!(matches!(Core::open(library.clone()), Err(CoreError::LibraryInUse(_))));
    drop(open);

    let aside = super::set_library_aside(library.clone()).unwrap();
    assert!(Core::open(library).unwrap().grid().is_empty());
    assert_eq!(Core::open(aside).unwrap().grid().len(), 2, "nothing was deleted");
}

#[test]
fn freeing_memory_keeps_the_library_usable() {
    let core = Core::demo();
    let id = core.grid()[0].id;
    let before = core.loupe(id, 128, 128, false).unwrap();
    let budget = lightcraft_engine::memory::budget();
    core.free_memory();
    assert_eq!(lightcraft_engine::memory::budget(), budget);
    assert_eq!(core.loupe(id, 128, 128, false).unwrap().rgba, before.rgba);
}

/// `n` different photos in a new folder, as on a card.
pub(crate) fn card(at: &std::path::Path, n: usize) -> Vec<std::path::PathBuf> {
    std::fs::create_dir_all(at).unwrap();
    let mut jpeg = std::fs::read(PHOTO).unwrap();
    let end = jpeg.len();
    let write = |i| {
        jpeg.truncate(end);
        jpeg.extend_from_slice(format!("{i}").as_bytes());
        let path = at.join(format!("IMG_{i:04}.jpg"));
        std::fs::write(&path, &jpeg).unwrap();
        path
    };
    (0..n).map(write).collect()
}

/// Runs `then` once, after the first batch of an import is in the library.
struct AfterFirstBatch<F: Fn() + Send + Sync>(F, AtomicBool);

impl<F: Fn() + Send + Sync> ChangeListener for AfterFirstBatch<F> {
    fn changed(&self, changes: Changes) {
        if changes.grid && !self.1.swap(true, Ordering::Relaxed) {
            (self.0)();
        }
    }
    fn activity_changed(&self) {}
}

fn import(core: &Core, card: &std::path::Path) -> super::ImportSummary {
    core.import_photos(json!({"paths": [card], "mode": "copy"}).to_string(), None).unwrap()
}

#[test]
fn a_card_pulled_out_mid_import_leaves_the_finished_photos_and_a_second_run_completes() {
    let dir = tempfile::tempdir().unwrap();
    let (slot, pocket) = (dir.path().join("card"), dir.path().join("pocket"));
    let files = card(&slot, 40);
    let core = Core::open(dir.path().join("Library").to_string_lossy().into_owned()).unwrap();
    let (from, to) = (slot.clone(), pocket.clone());
    core.listen(Arc::new(AfterFirstBatch(move || std::fs::rename(&from, &to).unwrap(), AtomicBool::new(false))));

    let first = import(&core, &slot);
    assert!(!first.imported.is_empty() && !first.failed.is_empty(), "{first:?}");
    assert_eq!(first.imported.len() + first.failed.len(), files.len(), "every file is accounted for");
    assert_eq!(core.grid().len(), first.imported.len());
    for p in paths(&core) {
        assert!(p.exists(), "{p:?}");
    }

    std::fs::rename(&pocket, &slot).unwrap();
    let second = import(&core, &slot);
    assert_eq!(second.imported.len(), first.failed.len());
    assert_eq!(second.duplicates as usize, first.imported.len());
    assert_eq!(core.grid().len(), files.len());
}

#[test]
fn an_import_leaves_the_app_usable_and_edits_made_meanwhile_keep_their_undo() {
    let dir = tempfile::tempdir().unwrap();
    card(&dir.path().join("card"), 40);
    let core = Core::open(dir.path().join("Library").to_string_lossy().into_owned()).unwrap();
    let other = core.clone();
    core.listen(Arc::new(AfterFirstBatch(
        move || {
            assert!(matches!(other.import_photos(json!({"paths": ["/x"]}).to_string(), None), Err(CoreError::Command(_))), "one at a time");
            run(&other, "library.select", json!({"ids": [other.grid()[0].id]}));
            other.set_control("light.exposure".into(), 1.0).unwrap();
        },
        AtomicBool::new(false),
    )));
    import(&core, &dir.path().join("card"));
    assert_eq!(core.grid().len(), 40);
    let exposure = || core.develop().unwrap().controls.into_iter().find(|c| c.id == "light.exposure").unwrap().value;
    assert!(exposure() > 0.5, "the selection and the edit stayed");
    while exposure() > 0.5 {
        run(&core, "edit.undo", Value::Null);
    }
    assert!(!core.grid().is_empty(), "undoing the edit does not take the whole import with it");
}

#[test]
fn a_cancelled_import_keeps_what_it_has_as_one_undo_step() {
    let dir = tempfile::tempdir().unwrap();
    card(&dir.path().join("card"), 40);
    let core = Core::open(dir.path().join("Library").to_string_lossy().into_owned()).unwrap();
    let other = core.clone();
    let cancel = move || assert!(other.cancel_task(other.tasks().iter().find(|t| t.kind == "import").unwrap().id));
    core.listen(Arc::new(AfterFirstBatch(cancel, AtomicBool::new(false))));
    let summary = import(&core, &dir.path().join("card"));
    assert!(summary.cancelled && !summary.imported.is_empty() && summary.imported.len() < 40, "{summary:?}");
    assert!(core.tasks().iter().all(|t| t.kind != "import"));
    run(&core, "edit.undo", Value::Null);
    assert!(core.grid().is_empty());
}

#[test]
fn a_review_shows_pictures_and_tells_new_photos_from_known_ones() {
    let dir = tempfile::tempdir().unwrap();
    let slot = dir.path().join("card");
    let files = card(&slot, 3);
    let core = Core::open(dir.path().join("Library").to_string_lossy().into_owned()).unwrap();
    core.import_photos(json!({"paths": [files[0]], "mode": "copy"}).to_string(), None).unwrap();
    std::fs::write(slot.join("broken.jpg"), b"not a photo").unwrap();
    std::fs::write(slot.join("empty.jpg"), b"").unwrap();

    let review = core.review_import(vec![slot.to_string_lossy().into_owned()]).unwrap();
    let state = |name: &str| review.candidates().into_iter().find(|c| c.name.starts_with(name)).unwrap().state;
    assert!(matches!(state("IMG_0000"), super::CandidateState::Duplicate { existing: Some(_) }));
    assert_eq!(state("IMG_0001"), super::CandidateState::New);
    assert!(matches!(state("empty"), super::CandidateState::Unreadable { .. }));
    let new = review.candidates().iter().position(|c| c.state == super::CandidateState::New).unwrap();
    assert!(core.candidate_thumbnail(&review, new as u32, 200).unwrap().width > 0);
    assert!(matches!(core.candidate_thumbnail(&review, 99, 200), Err(CoreError::NoPhoto(_))));

    let summary = core.import_photos(json!({"paths": [slot], "mode": "copy"}).to_string(), None).unwrap();
    assert_eq!((summary.imported.len(), summary.duplicates, summary.failed.len()), (2, 1, 2), "{summary:?}");
}

#[test]
fn copies_that_cannot_be_written_are_reported_and_add_no_photo() {
    let dir = tempfile::tempdir().unwrap();
    card(&dir.path().join("card"), 2);
    let core = Core::open(dir.path().join("Library").to_string_lossy().into_owned()).unwrap();
    std::fs::write(dir.path().join("Library/Originals"), b"in the way").unwrap();
    let summary = import(&core, &dir.path().join("card"));
    assert!(summary.imported.is_empty() && core.grid().is_empty(), "{summary:?}");
    assert!(summary.stopped.is_some() || summary.failed.iter().all(|f| !f.reason.is_empty()) && summary.failed.len() == 2, "{summary:?}");
}

/// A library with `n` photos imported from a card.
pub(crate) fn library_of(dir: &std::path::Path, n: usize) -> Arc<Core> {
    // (the processor and the GPU round differently: a picture made before the GPU is ready is not the one made after)
    lightcraft_engine::gpu::warm_up();
    lightcraft_engine::gpu::wait_warm_up(std::time::Duration::from_secs(60));
    let core = Core::open(dir.join("Library").to_string_lossy().into_owned()).unwrap();
    card(&dir.join("card"), n);
    assert_eq!(import(&core, &dir.join("card")).imported.len(), n);
    core
}

pub(crate) fn ids(core: &Core) -> Vec<u64> {
    core.grid().iter().map(|p| p.id).collect()
}

#[test]
fn an_export_writes_what_was_asked_and_goes_on_past_a_bad_photo() {
    let dir = tempfile::tempdir().unwrap();
    let core = library_of(dir.path(), 3);
    let out = dir.path().join("out");
    std::fs::create_dir(&out).unwrap();
    let folder = out.to_string_lossy().into_owned();
    std::fs::remove_file(&paths(&core)[1]).unwrap();

    let small = json!({"format": "jpeg", "quality": 80, "longEdge": 300}).to_string();
    let summary = core.export_photos(ids(&core), small, folder.clone()).unwrap();
    assert_eq!((summary.files.len(), summary.failed.len()), (2, 1), "{summary:?}");
    assert!(!summary.failed[0].reason.is_empty());
    for f in &summary.files {
        let size = image::image_dimensions(f).unwrap();
        assert_eq!(size.0.max(size.1), 300);
    }

    let deep = json!({"format": "png", "bitDepth": 16, "colorSpace": "displayP3", "longEdge": 200}).to_string();
    let summary = core.export_photos(vec![ids(&core)[0]], deep, folder.clone()).unwrap();
    let bytes = std::fs::read(&summary.files[0]).unwrap();
    assert_eq!(image::load_from_memory(&bytes).unwrap().color().bits_per_pixel(), 48);
    assert!(bytes.windows(4).any(|w| w == b"iCCP" || w == b"cICP"), "the colour space is in the file");

    assert!(core.export_photos(ids(&core), json!({"formt": "jpeg"}).to_string(), folder).is_err(), "a misspelt setting is not ignored");
    assert!(core.export_photos(ids(&core), "{}".into(), "/not/there".into()).is_err(), "a drive that is gone");
    assert!(core.tasks().iter().all(|t| t.kind != "export"));
}

#[test]
fn a_cancelled_export_leaves_only_whole_files() {
    let dir = tempfile::tempdir().unwrap();
    let core = library_of(dir.path(), 12);
    let out = dir.path().join("out");
    std::fs::create_dir(&out).unwrap();
    let (watcher, there) = (core.clone(), out.clone());
    let stop = std::thread::spawn(move || {
        while std::fs::read_dir(&there).unwrap().next().is_none() {
            std::thread::yield_now();
        }
        watcher.tasks().iter().find(|t| t.kind == "export").is_some_and(|t| watcher.cancel_task(t.id))
    });
    let summary = core.export_photos(ids(&core), json!({"longEdge": 1500}).to_string(), out.to_string_lossy().into_owned()).unwrap();
    assert!(stop.join().unwrap() && summary.cancelled && summary.files.len() < 12, "{summary:?}");
    let there: Vec<_> = std::fs::read_dir(&out).unwrap().map(|e| e.unwrap().path()).collect();
    assert_eq!(there.len(), summary.files.len());
    for f in there {
        image::open(f).unwrap();
    }
}

#[test]
fn an_export_can_be_larger_than_its_photo_and_wider_than_srgb() {
    let dir = tempfile::tempdir().unwrap();
    let core = library_of(dir.path(), 1);
    let first = vec![ids(&core)[0]];
    let folder = dir.path().to_string_lossy().into_owned();
    let native = core.export_photos(first.clone(), "{}".into(), folder.clone()).unwrap();
    let before = image::image_dimensions(&native.files[0]).unwrap();
    let larger = json!({"format": "tiff", "bitDepth": 16, "colorSpace": "proPhoto", "percent": 150, "dontEnlarge": false}).to_string();
    let summary = core.export_photos(first, larger, folder).unwrap();
    let bytes = std::fs::read(&summary.files[0]).unwrap();
    let info = lightcraft_codecs::decode(&bytes, Default::default()).unwrap();
    assert!(info.width > before.0 && info.height > before.1);
    assert!(bytes.windows(8).any(|w| w == b"ProPhoto" || w == b"P\0r\0o\0P\0"), "the profile is in the file");
}

#[test]
fn a_sample_tells_how_an_export_looks_and_about_how_large_it_is() {
    let dir = tempfile::tempdir().unwrap();
    let core = library_of(dir.path(), 3);
    let plain = json!({"quality": 85, "longEdge": 900});
    let sample = core.export_sample(ids(&core), plain.to_string()).unwrap();
    let out = core.export_photos(ids(&core), plain.to_string(), dir.path().to_string_lossy().into_owned()).unwrap();
    assert_eq!(sample.file, std::fs::read(&out.files[0]).unwrap(), "at this size the sample is the file");
    assert!(sample.bytes >= out.bytes / 2 && sample.bytes <= out.bytes * 2, "{} for {}", sample.bytes, out.bytes);

    let marked = json!({"quality": 85, "longEdge": 900, "watermark": {"text": "Mine", "size": 0.2}}).to_string();
    assert_ne!(core.export_sample(ids(&core), marked).unwrap().file, sample.file);
    let limited = json!({"limitKb": 20}).to_string();
    assert!(core.export_sample(ids(&core), limited).unwrap().bytes <= 3 * 20 * 1024);
    let originals = core.export_sample(ids(&core), json!({"format": "original"}).to_string()).unwrap();
    assert!(originals.file.is_empty() && originals.bytes > 0);
    assert!(core.export_sample(vec![], "{}".into()).is_err());
}

#[test]
fn pages_and_slides_are_made_beside_other_work() {
    let dir = tempfile::tempdir().unwrap();
    let core = Core::demo();
    let photos: Vec<_> = ids(&core).into_iter().take(5).collect();
    let file = |name: &str| dir.path().join(name).to_string_lossy().into_owned();
    let pages = |path: &str| {
        let bytes = std::fs::read(path).unwrap();
        assert!(bytes.starts_with(b"%PDF"));
        bytes.windows(10).filter(|w| *w == b"/MediaBox ").count()
    };
    run(&core, "print.set", json!({"layout": {"style": "contactSheet", "grid": {"columns": 2, "rows": 2}}, "job": {"ppi": 72}}));
    core.print_pdf(photos.clone(), file("print.pdf"), false).unwrap();
    core.print_pdf(photos.clone(), file("preview.pdf"), true).unwrap();
    assert!(pages(&file("print.pdf")) > pages(&file("preview.pdf")), "a preview is one page");
    core.contact_sheet_pdf(photos.clone(), json!({"columns": 3, "rows": 2}).to_string(), file("sheet.pdf")).unwrap();
    pages(&file("sheet.pdf"));
    assert!(core.contact_sheet_pdf(photos.clone(), json!({"paper": "bark"}).to_string(), file("no.pdf")).is_err());

    let slide = core.slide(photos[0], 640, 360, None).unwrap().pixels;
    assert_eq!((slide.width, slide.height), (640, 360));
    assert!(core.tasks().iter().all(|t| t.kind != "print"));

    assert_eq!(super::name_example("{date:%Y}-{name}".into(), Some("A1.RAF".into()), Some("2026-03-04T05:06:07".into()), 1), "2026-A1");
    assert!(super::name_example("{seq:4}".into(), None, None, 7).contains("0007"));
}

#[test]
fn a_bracket_merges_into_a_new_photo_unless_memory_is_short() {
    let dir = tempfile::tempdir().unwrap();
    let shots = dir.path().join("card");
    std::fs::create_dir(&shots).unwrap();
    for (i, dng) in lightcraft_merge::synth::bracket_dngs(480, 320, &[-2.0, 0.0, 2.0]).unwrap().into_iter().enumerate() {
        std::fs::write(shots.join(format!("B{i}.dng")), dng).unwrap();
    }
    let core = Core::open(dir.path().join("Library").to_string_lossy().into_owned()).unwrap();
    import(&core, &shots);
    let bracket = ids(&core);
    let options = json!({"deghost": "low"}).to_string();

    assert!(core.merge_preview("merge.hdr".into(), bracket.clone(), options.clone()).unwrap().width > 0);
    assert!(core.bracket_sets(vec![bracket[0]]).is_empty());
    let short = core.merge_photos("merge.hdr".into(), bracket.clone(), options.clone(), 1000).unwrap_err().to_string();
    assert!(short.contains("memory"), "{short}");
    assert_eq!(core.grid().len(), 3, "neither made a photo");

    let found = core.all_brackets();
    assert_eq!(found.len(), 1, "long after the import");
    assert!(found[0].photos.len() == 3 && bracket.iter().all(|id| found[0].photos.contains(id)) && found[0].merged.is_none());
    let merged = core.merge_photos("merge.hdr".into(), bracket.clone(), options, 0).unwrap();
    assert_eq!(core.all_brackets().iter().map(|b| (b.photos.len(), b.merged)).collect::<Vec<_>>(), [(3, Some(merged))]);
    assert!(core.grid().iter().any(|p| p.id == merged && p.raw) && !bracket.contains(&merged));
    assert!(core.loupe(merged, 200, 200, false).unwrap().width > 0);
    assert!(core.merge_photos("merge.hdr".into(), vec![merged], "{}".into(), 0).is_err());
    assert!(core.merge_photos("photo.delete".into(), bracket, "{}".into(), 0).is_err(), "only merges");
}

#[test]
fn a_bracket_can_be_split_and_lose_photos_and_stays_so() {
    let dir = tempfile::tempdir().unwrap();
    let shots = dir.path().join("card");
    std::fs::create_dir(&shots).unwrap();
    for (i, dng) in lightcraft_merge::synth::bracket_dngs(48, 32, &[-2.0, 0.0, 2.0, -2.0, 0.0, 2.0]).unwrap().into_iter().enumerate() {
        std::fs::write(shots.join(format!("B{i}.dng")), dng).unwrap();
    }
    let library = dir.path().join("Library").to_string_lossy().into_owned();
    let core = Core::open(library.clone()).unwrap();
    import(&core, &shots);
    let brackets = |core: &Core| core.all_brackets().into_iter().map(|b| b.photos).collect::<Vec<_>>();
    let found = core.all_brackets();
    assert_eq!((found.len(), found[0].photos.len(), found[0].repeats_after), (1, 6, Some(3)));
    let six = found[0].photos.clone();
    let (first, second) = (six[..3].to_vec(), six[3..].to_vec());

    core.edit_brackets(six.clone(), vec![first.clone(), second.clone()]).unwrap();
    assert_eq!(brackets(&core), [first.clone(), second.clone()]);
    assert_eq!(core.bracket_sets(six.clone()), [first.clone(), second.clone()], "a merge of all takes them as they are");
    let undo = core.edit_brackets(first.clone(), vec![first[..2].to_vec()]).unwrap();
    assert_eq!(brackets(&core), [first[..2].to_vec(), second.clone()], "the photo is in no other bracket either");

    drop(core);
    let core = Core::open(library).unwrap();
    assert_eq!(brackets(&core), [first[..2].to_vec(), second.clone()], "after the next start");
    core.restore_bracket_edits(undo).unwrap();
    assert_eq!(brackets(&core), [first, second]);
    core.restore_bracket_edits(String::new()).unwrap();
    assert_eq!(brackets(&core), [six]);
    assert!(!core.has_bracket_edits());
}

#[test]
fn deleting_a_closed_stack_takes_all_of_it_but_not_what_a_filter_hides() {
    let core = Core::demo();
    let all = ids(&core);
    let (stack, other) = (all[..4].to_vec(), all[4]);
    run(&core, "stack.group", json!({"ids": stack}));
    run(&core, "stack.collapseAll", json!({}));
    let shown = ids(&core);
    assert_eq!(shown.len(), all.len() - 3);
    run(&core, "library.select", json!({"ids": [shown[0], other]}));
    run(&core, "photo.delete", json!({"stacks": true}));
    assert!(ids(&core).iter().all(|id| !stack.contains(id) && *id != other), "none of them came back");
    assert_eq!(ids(&core).len(), all.len() - 5);
    run(&core, "edit.undo", json!({}));
    assert_eq!(ids(&core).len(), shown.len(), "one undo step");

    run(&core, "photo.rate", json!({"ids": [stack[1]], "rating": 5}));
    run(&core, "library.filter", json!({"rating": 5}));
    assert!(ids(&core).contains(&stack[1]));
    run(&core, "photo.delete", json!({"ids": [stack[1]], "stacks": true}));
    run(&core, "library.clearFilter", json!({}));
    run(&core, "stack.expandAll", json!({}));
    let left = ids(&core);
    assert!(!left.contains(&stack[1]) && left.contains(&stack[0]) && left.contains(&stack[2]));
}

#[test]
fn a_point_on_screen_finds_its_place_on_the_photo_through_crop_rotation_and_lens() {
    use super::{PhotoSpace, Position};
    let core = Core::demo();
    let id = core.grid()[0].id;
    run(&core, "library.select", json!({"ids": [id]}));
    run(&core, "photo.rotateRight", json!({}));
    run(&core, "crop.set", json!({"rect": [0.2, 0.1, 0.7, 0.8], "angle": 7}));
    run(&core, "develop.set", json!({"control": "geometry.vertical", "value": 20}));
    let points: Vec<_> = [(0.5, 0.5), (0.1, 0.8), (0.9, 0.2)].map(|(x, y)| Position { x, y }).into();
    for space in [PhotoSpace::Image, PhotoSpace::Mask, PhotoSpace::Guide] {
        for cropped in [true, false] {
            let map = core.photo_map(id, cropped).unwrap();
            let there = map.to_photo(space, points.clone());
            let back = map.from_photo(space, there.clone());
            for (a, b) in points.iter().zip(back) {
                let b = b.unwrap();
                assert!((a.x - b.x).abs() < 1e-3 && (a.y - b.y).abs() < 1e-3, "{space:?} {cropped} {a:?} {b:?}");
            }
            assert!(!cropped || (there[1].x - points[1].x).abs() > 0.01, "the crop moved it");
        }
    }
}

#[test]
fn the_editor_can_ask_for_a_part_the_uncropped_photo_and_the_unedited_one() {
    let core = Core::demo();
    let id = core.grid()[0].id;
    run(&core, "library.select", json!({"ids": [id]}));
    run(&core, "develop.set", json!({"control": "light.exposure", "value": 2.0}));
    run(&core, "crop.set", json!({"rect": [0.0, 0.0, 0.5, 1.0]}));
    let all = super::ViewRequest {
        photo: id,
        max_width: 400,
        max_height: 400,
        draft: false,
        cropped: true,
        before: false,
        overlay: super::Overlay::None,
        part: None,
        proof: None,
    };
    let view = core.view(all.clone()).unwrap();
    assert_eq!(view.histogram.len(), 3 * super::view::HISTOGRAM_BINS);
    assert!(view.histogram.iter().all(|v| (0.0..=1.0).contains(v)));

    let aspect = |v: &super::RenderedView| f64::from(v.pixels.width) / f64::from(v.pixels.height);
    let uncropped = core.view(super::ViewRequest { cropped: false, ..all.clone() }).unwrap();
    assert!(aspect(&uncropped) > 1.5 * aspect(&view));

    let mean = |v: &super::RenderedView| v.pixels.rgba.iter().map(|b| f64::from(*b)).sum::<f64>() / v.pixels.rgba.len() as f64;
    let before = core.view(super::ViewRequest { before: true, ..all.clone() }).unwrap();
    assert!(mean(&before) < mean(&view) && (aspect(&before) - aspect(&view)).abs() < 0.02);

    let part = super::Part { x: 0.5, y: 0.5, width: 0.25, height: 0.25 };
    let zoomed = core.view(super::ViewRequest { max_width: 4000, max_height: 4000, part: Some(part), ..all }).unwrap();
    assert!(zoomed.pixels.height > view.pixels.height / 4 && zoomed.pixels.height <= 1001);
}

#[test]
fn the_commands_the_app_uses_exist() {
    let app = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../App/Sources");
    let source = commands_files(&app).iter().map(|f| std::fs::read_to_string(f).unwrap()).collect::<String>();
    // (every "area.name" in quotes in files named …Commands.swift is a command)
    let is_command = |s: &&str| {
        s.split_once('.').is_some_and(|(a, b)| [a, b].iter().all(|x| !x.is_empty() && x.chars().all(|c| c.is_ascii_alphanumeric() || c == '.')))
    };
    let used: std::collections::BTreeSet<_> = source.split('"').skip(1).step_by(2).filter(is_command).collect();
    assert!(!used.is_empty());
    let unknown: Vec<_> = used.into_iter().filter(|id| lightcraft_engine::cmd::command_specs().iter().all(|c| c.id != *id)).collect();
    assert!(unknown.is_empty(), "not in the engine: {unknown:?}");
}

fn commands_files(dir: &std::path::Path) -> Vec<std::path::PathBuf> {
    let entries = std::fs::read_dir(dir).unwrap().map(|e| e.unwrap().path());
    entries.flat_map(|p| if p.is_dir() { commands_files(&p) } else { vec![p] }).filter(|p| p.to_string_lossy().ends_with("Commands.swift")).collect()
}

/// The demo library with its first photo active.
fn editing() -> (Arc<Core>, u64) {
    let core = Core::demo();
    let id = core.grid()[0].id;
    run(&core, "library.select", json!({"ids": [id]}));
    (core, id)
}

#[test]
fn the_crop_stays_inside_the_photo_at_any_angle_and_cancel_puts_everything_back() {
    let (core, id) = editing();
    let photo = core.grid().into_iter().find(|p| p.id == id).unwrap();
    let (w, h) = (f64::from(photo.width), f64::from(photo.height));
    let edits = || run(&core, "develop.get", Value::Null);
    let crop = || edits()["crop"]["geometry"].clone();
    let before = edits();
    // (as the crop tool remembers where to go back to)
    let entry = run(&core, "history.list", Value::Null)["cursor"].as_u64().unwrap_or(0);

    let list = |r: &Value| json!([r["x0"], r["y0"], r["x1"], r["y1"]]);
    let inside = |what: &str| {
        let c = crop();
        let n = |v: &Value| v.as_f64().unwrap();
        let (r, a) = (&c["rect"], -n(&c["angle"]).to_radians());
        for (x, y) in [("x0", "y0"), ("x1", "y0"), ("x1", "y1"), ("x0", "y1")] {
            let (x, y) = ((n(&r[x]) - 0.5) * w, (n(&r[y]) - 0.5) * h);
            let (px, py) = ((x * a.cos() - y * a.sin()) / w, (x * a.sin() + y * a.cos()) / h);
            assert!(px.abs() < 0.502 && py.abs() < 0.502, "{what}: a corner is at {px}, {py} from the middle");
        }
    };
    for step in -9..=9 {
        let angle = f64::from(step) * 5.0;
        run(&core, "crop.reset", Value::Null);
        let now = crop();
        run(&core, "crop.straighten", json!({"angle": angle, "from": {"rect": list(&now["rect"]), "angle": now["angle"]}}));
        inside(&format!("turned to {angle}"));
        for handle in ["topLeft", "right", "move"] {
            let start = crop()["rect"].clone();
            let from = json!([start["x0"], start["y0"]]);
            run(&core, "crop.drag", json!({"handle": handle, "from": from, "to": [-0.4, -0.3], "start": list(&start)}));
            inside(&format!("{handle} pulled out at {angle}"));
        }
    }
    run(&core, "photo.rotateRight", json!({"ids": [id]}));
    run(&core, "history.restore", json!({"index": entry}));
    assert_eq!(edits(), before);
}

#[test]
fn a_recorded_stroke_paints_the_same_mask_again_and_undo_takes_back_one() {
    let (core, _) = editing();
    let masks = || run(&core, "develop.get", Value::Null)["masks"].clone();
    let points: Vec<_> = (0..40).map(|i| [0.2 + f64::from(i) * 0.01, 0.5]).collect();
    let pressure: Vec<_> = (0..40).map(|i| f64::from(i) / 40.0).collect();
    let stroke = json!({"points": points, "pressure": pressure, "size": 0.05, "feather": 60, "flow": 100, "density": 100});
    run(&core, "mask.add", json!({"kind": "brush"}));
    let empty = masks();
    run(&core, "mask.brushStroke", stroke.clone());
    let once = masks();
    assert_ne!(once, empty);
    run(&core, "mask.brushStroke", stroke.clone());
    assert_ne!(masks(), once);
    run(&core, "edit.undo", Value::Null);
    assert_eq!(masks(), once);
    run(&core, "edit.undo", Value::Null);
    assert_eq!(masks(), empty);
    run(&core, "mask.brushStroke", stroke);
    assert_eq!(masks(), once);
}

#[test]
fn a_selection_found_by_the_system_limits_an_edit_to_it() {
    let (core, id) = editing();
    // 16 x 16: the left half is selected. Bare deflate, as Apple's `compressed(using: .zlib)` writes it.
    let found = json!({"side": 16, "data": "q6iAgA4oqBhhfAA="});
    run(&core, "mask.add", json!({"kind": "object", "points": [[0.2, 0.5]], "seg": found}));
    let request = super::ViewRequest {
        photo: id,
        max_width: 200,
        max_height: 200,
        draft: false,
        cropped: true,
        before: false,
        overlay: super::Overlay::None,
        part: None,
        proof: None,
    };
    let before = core.view(request.clone()).unwrap().pixels;
    run(&core, "mask.adjust", json!({"values": {"exposure": 2}}));
    let after = core.view(request).unwrap().pixels;
    let changed = |columns: std::ops::Range<u32>| {
        let at = |x: u32, y: u32| ((y * before.width + x) * 4) as usize;
        (0..before.height).flat_map(|y| columns.clone().map(move |x| at(x, y))).filter(|i| before.rgba[*i].abs_diff(after.rgba[*i]) > 8).count()
    };
    let half = before.width / 2;
    assert!(changed(0..half / 2) > 100);
    assert_eq!(changed(half + half / 2..before.width), 0);
}

#[test]
fn spots_go_to_the_other_selected_photos() {
    let (core, id) = editing();
    let other = core.grid()[1].id;
    run(&core, "spot.add", json!({"mode": "heal", "points": [[0.3, 0.3]], "size": 0.02, "feather": 50, "opacity": 100}));
    run(&core, "library.select", json!({"ids": [id, other], "active": id}));
    run(&core, "develop.sync", json!({"groups": ["spots"]}));
    run(&core, "library.select", json!({"ids": [other]}));
    assert_eq!(run(&core, "develop.get", Value::Null)["spots"].as_array().unwrap().len(), 1);
}

#[test]
fn choosing_a_listed_value_finds_as_many_photos_as_the_list_says() {
    let core = Core::demo();
    for field in ["camera", "lens"] {
        let values = core.facet_values(field.into()).unwrap();
        assert!(values.len() > 1 && values.is_sorted_by(|a, b| a.photos >= b.photos), "{field}: {values:?}");
        for value in values {
            run(&core, "library.filter", json!({field: value.value}));
            assert_eq!(core.grid().len(), value.photos as usize, "{field} {}", value.value);
        }
        run(&core, "library.clearFilter", json!({}));
    }
    assert!(core.facet_values("iso".into()).is_err());
}

#[test]
fn the_grid_knows_which_stack_a_photo_is_in() {
    let core = Core::demo();
    let ids: Vec<u64> = core.grid().iter().take(5).map(|p| p.id).collect();
    run(&core, "stack.group", json!({"ids": ids[..3]}));
    run(&core, "stack.group", json!({"ids": ids[3..]}));
    let places = |core: &Core| -> Vec<crate::StackPlace> { core.grid().iter().filter_map(|p| p.stack).collect() };
    run(&core, "stack.collapseAll", json!({}));
    let closed = places(&core);
    assert_eq!(closed.iter().map(|p| (p.position, p.count, p.open)).collect::<Vec<_>>(), [(1, 3, false), (1, 2, false)]);
    run(&core, "stack.expandAll", json!({}));
    let open = places(&core);
    assert_eq!(
        open.iter().map(|p| (p.position, p.count, p.open)).collect::<Vec<_>>(),
        [(1, 3, true), (2, 3, true), (3, 3, true), (1, 2, true), (2, 2, true)]
    );
    assert!(open[..3].iter().all(|p| p.id == closed[0].id) && open[3..].iter().all(|p| p.id == closed[1].id), "one after the other");
}

/// "Paste to 200 photos": one step for the person, one Undo.
#[test]
fn pasting_to_many_photos_is_one_undo_step() {
    let core = Core::demo();
    while core.grid().len() < 201 {
        let ids: Vec<u64> = core.grid().iter().map(|p| p.id).collect();
        run(&core, "photo.virtualCopy", json!({"ids": ids}));
    }
    let ids: Vec<u64> = core.grid().iter().map(|p| p.id).collect();
    let exposure = |id: u64| run(&core, "photo.inspect", json!({"id": id}))["develop"]["light"]["exposure"].as_f64();
    run(&core, "library.select", json!({"ids": [ids[0]]}));
    run(&core, "develop.set", json!({"control": "light.exposure", "value": 1.25}));
    run(&core, "develop.copy", json!({}));
    let (targets, before) = (&ids[1..201], exposure(ids[200]));
    run(&core, "develop.paste", json!({"ids": targets}));
    assert!(targets.iter().all(|id| exposure(*id) == Some(1.25)));
    run(&core, "edit.undo", json!({}));
    assert_eq!(exposure(ids[200]), before);
    assert!(targets.iter().all(|id| exposure(*id) != Some(1.25)));
}

/// The menu of a photo works while nothing is chosen, and does not choose it.
#[test]
fn commands_that_name_photos_need_no_selection() {
    let core = Core::demo();
    let id = core.grid()[0].id;
    run(&core, "library.select", json!({"ids": []}));
    run(&core, "photo.rate", json!({"ids": [id], "rating": 2}));
    assert_eq!(core.grid().iter().find(|p| p.id == id).unwrap().rating, 2);
    assert_eq!(run(&core, "library.state", json!({}))["selection"]["ids"], json!([]));
    run(&core, "photo.delete", json!({"ids": [id]}));
    assert!(core.grid().iter().all(|p| p.id != id));
    run(&core, "edit.undo", json!({}));
    assert!(core.grid().iter().any(|p| p.id == id));
}
