//! The Edit panel's half of the bridge, against a library on disk and the demo library.

use std::time::{Duration, Instant};

use lightcraft_engine::catalog::{Op, PhotoId};
use serde_json::{Value, json};

use super::tests::run;
use super::{Core, Pace};

fn editing() -> (std::sync::Arc<Core>, u64) {
    let core = Core::demo();
    let id = core.grid()[0].id;
    run(&core, "library.select", json!({"ids": [id]}));
    (core, id)
}

/// What a camera with a Bayer sensor writes: noise around a gradient.
pub(crate) fn bayer_dng(width: usize, height: usize) -> Vec<u8> {
    use lightcraft_raw::{BlackLevel, Cfa, ColorData, DngWriteOptions, Orientation, RawData, RawFormat, RawImage, Rect, write_dng};
    let mut noise = 1u32;
    let sample = |i: usize| {
        noise = noise.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
        (1000 + (i % width) * 8000 / width + (noise >> 23) as usize) as u16
    };
    let color = ColorData {
        illuminant: [21, 0],
        color_matrix: [Some(lightcraft_color::Mat3([[0.7, 0.3, -0.1], [-0.35, 1.3, 0.1], [0.05, -0.2, 1.0]])), None],
        as_shot_neutral: Some([0.5, 1.0, 0.7]),
        ..Default::default()
    };
    let raw = RawImage {
        format: RawFormat::Dng,
        width,
        height,
        cpp: 1,
        data: RawData::U16((0..width * height).map(sample).collect()),
        cfa: Some(Cfa::bayer("RGGB").unwrap()),
        bits: 14,
        black: BlackLevel::uniform(256.0),
        white: vec![16000.0],
        active_area: Rect::new(0, 0, width, height),
        crop: Rect::new(0, 0, width, height),
        orientation: Orientation::Normal,
        color,
        wb_multipliers: None,
        linearized: false,
        pixel_aspect: 1.0,
        opcodes: Default::default(),
        metadata: Default::default(),
        lens_metadata: Default::default(),
    };
    write_dng(&raw, &DngWriteOptions::default()).unwrap()
}

/// With the built-in method, which needs no model: a photo that would take a while is let go of at once.
#[test]
fn cancelling_denoise_stops_it_within_moments() {
    let dir = tempfile::tempdir().unwrap();
    let file = dir.path().join("night.dng");
    std::fs::write(&file, bayer_dng(4000, 3000)).unwrap();
    let core = Core::open(dir.path().join("Library").to_string_lossy().into_owned()).unwrap();
    core.import_photos(json!({"paths": [file]}).to_string(), None).unwrap();
    let id = core.grid()[0].id;
    run(&core, "library.select", json!({"ids": [id]}));
    let state = || run(&core, "denoise.status", json!({"id": id}));
    run(&core, "denoise.toggle", json!({"id": id, "enabled": true}));
    run(&core, "denoise.queue", json!({"ids": [id], "retry": true}));
    let end = Instant::now() + Duration::from_secs(60);
    // (well under way: the first parts are done)
    while state()["running"]["done"].as_u64().unwrap_or(0) == 0 {
        assert!(Instant::now() < end, "never started: {}", state());
        core.tick(Pace::Normal).unwrap();
        std::thread::sleep(Duration::from_millis(5));
    }
    // (as the panel's Cancel does)
    run(&core, "denoise.toggle", json!({"id": id, "enabled": false}));
    run(&core, "denoise.cancel", json!({"id": id}));
    let asked = Instant::now();
    while core.tick(Pace::Normal).unwrap() {
        assert!(asked.elapsed() < Duration::from_secs(5), "still busy: {} {:?}", state(), core.tasks());
        std::thread::sleep(Duration::from_millis(5));
    }
    println!("denoise stopped after {:?}", asked.elapsed());
    let photo = state()["photo"].clone();
    assert!(photo["state"] != "ready" && photo["state"] != "failed", "{photo}");
}

#[test]
fn the_focus_area_follows_the_crop() {
    let (core, id) = editing();
    assert!(core.focus_area(id).is_none());
    {
        let mut s = core.lock();
        let mut meta = s.catalog.photo(PhotoId(id)).unwrap().meta.clone();
        meta.focus = Some(serde_json::from_value(json!({"rect": {"x0": 0.7, "y0": 0.4, "x1": 0.8, "y1": 0.6}})).unwrap());
        s.catalog.apply(Op::SetMeta { id: PhotoId(id), meta: Box::new(meta) }).unwrap();
    }
    let area = core.focus_area(id).unwrap();
    assert!((area.x - 0.7).abs() < 1e-6 && (area.width - 0.1).abs() < 1e-6, "{area:?}");
    run(&core, "crop.set", json!({"rect": [0.5, 0.0, 1.0, 1.0]}));
    let area = core.focus_area(id).unwrap();
    assert!((area.x - 0.4).abs() < 1e-6 && (area.width - 0.2).abs() < 1e-6, "{area:?}");
    run(&core, "crop.set", json!({"rect": [0.0, 0.0, 0.5, 1.0]}));
    assert!(core.focus_area(id).is_none(), "cropped away");
}

#[test]
fn auto_sync_edits_the_other_selected_photos_until_it_is_off() {
    let (core, id) = editing();
    let other = core.grid()[1].id;
    run(&core, "library.select", json!({"ids": [id, other], "active": id}));
    let contrast = |id: u64| {
        run(&core, "library.select", json!({"ids": [id]}));
        let value = run(&core, "develop.get", Value::Null)["light"]["contrast"].as_f64().unwrap();
        run(&core, "library.select", json!({"ids": [id, other], "active": id}));
        value
    };
    assert!(!core.develop().unwrap().auto_sync);
    run(&core, "develop.autoSync", json!({"on": true}));
    assert!(core.develop().unwrap().auto_sync);
    core.set_control("light.contrast".into(), 30.0).unwrap();
    assert_eq!(contrast(other), 30.0);
    run(&core, "library.select", json!({"ids": [id, other], "active": id}));
    run(&core, "develop.autoSync", json!({"on": false}));
    core.set_control("light.contrast".into(), 50.0).unwrap();
    assert_eq!(contrast(other), 30.0);
}

#[test]
fn preset_groups_stay_while_empty_and_can_be_favorites() {
    let core = Core::demo();
    run(&core, "preset.createGroup", json!({"name": "Weddings"}));
    run(&core, "preset.favoriteGroup", json!({"name": "Weddings", "favorite": true}));
    let groups = core.preset_groups();
    assert_eq!((groups.created, groups.favorites), (vec!["Weddings".to_owned()], vec!["Weddings".to_owned()]));
}

/// Every step of a slider reuses what came before it; the picture is the one a fresh start would give. The key says when a
/// picture is still right.
#[test]
fn reused_stages_give_the_same_picture_as_fresh_ones() {
    use crate::view::{Overlay, Part, ViewRequest};
    let (core, photo) = editing();
    let part = Some(Part { x: 0.25, y: 0.25, width: 0.25, height: 0.25 });
    let whole = ViewRequest {
        photo,
        max_width: 400,
        max_height: 400,
        draft: false,
        cropped: true,
        before: false,
        overlay: Overlay::None,
        part: None,
        proof: None,
    };
    let requests = [whole.clone(), ViewRequest { part, max_width: 1600, max_height: 1600, ..whole.clone() }];
    let mut last = 0;
    for (command, params) in [
        ("develop.set", json!({"control": "light.exposure", "value": 0.7})),
        ("develop.set", json!({"control": "effects.clarity", "value": 40})),
        ("develop.set", json!({"control": "grain.amount", "value": 30})),
        ("mask.add", json!({"kind": "radial", "values": {"exposure": 1.0}})),
        ("develop.set", json!({"control": "color.vibrance", "value": 20})),
        ("crop.set", json!({"rect": [0.1, 0.1, 0.9, 0.8]})),
        ("develop.treatment", json!({"bw": true})),
    ] {
        run(&core, command, params);
        for request in &requests {
            let reused = core.view(request.clone()).unwrap();
            core.stages.clear();
            assert!(reused.pixels.rgba == core.view(request.clone()).unwrap().pixels.rgba, "{command}");
        }
        let key = core.view_key(whole.clone(), false).unwrap();
        assert_ne!(key, last, "{command}");
        assert_eq!(key, core.view(whole.clone()).unwrap().key);
        last = key;
    }
    run(&core, "photo.rate", json!({"ids": [photo], "rating": 3}));
    assert_eq!(core.view_key(whole.clone(), false).unwrap(), last, "stars are not in the picture");
    assert_ne!(core.view_key(ViewRequest { draft: true, ..whole }, false).unwrap(), last);
}

/// After an edit the app reads only the edited photos' rows. They are what the whole grid would say, and an edit is told apart
/// from a change of the grid.
#[test]
fn an_edit_changes_one_row() {
    let (core, id) = editing();
    let before = core.grid();
    core.set_control("light.contrast".into(), 30.0).unwrap();
    let (rows, after) = (core.grid_photos(vec![id, u64::MAX]), core.grid());
    assert_eq!(rows.len(), 1);
    let changed: Vec<_> = before.iter().zip(&after).filter(|(a, b)| format!("{a:?}") != format!("{b:?}")).map(|(_, b)| format!("{b:?}")).collect();
    assert_eq!(changed, [format!("{:?}", rows[0])]);
}

/// What makes sliders fast is kept only as long as somebody edits, and within the memory there is.
#[test]
fn stages_go_when_nobody_needs_them() {
    use std::time::{Duration, Instant};
    let (core, photo) = editing();
    core.set_control("effects.clarity".into(), 40.0).unwrap();
    let request = crate::view::ViewRequest {
        photo,
        max_width: 600,
        max_height: 600,
        draft: false,
        cropped: true,
        before: false,
        overlay: crate::view::Overlay::None,
        part: None,
        proof: None,
    };
    core.view(request.clone()).unwrap();
    let kept = core.stages.bytes();
    assert!(kept > 0);
    core.stages.rest(Instant::now() + Duration::from_secs(20));
    assert_eq!(core.stages.bytes(), kept, "a pause between two sliders");
    core.stages.rest(Instant::now() + Duration::from_secs(600));
    assert_eq!(core.stages.bytes(), 0);
    core.view(request).unwrap();
    assert!(core.stages.bytes() > 0, "and they come back");
    core.free_stages();
    assert_eq!(core.stages.bytes(), 0);
}

/// What iPadOS would say, and how often it was asked.
struct Meter(std::sync::atomic::AtomicU64, std::sync::atomic::AtomicUsize);

impl super::MemoryMeter for Meter {
    fn available(&self) -> u64 {
        self.1.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        self.0.load(std::sync::atomic::Ordering::Relaxed)
    }
}

/// iPadOS ends an app that takes too much: the original of a zoomed view is loaded once, smaller when there is little room, and
/// shows the same as all of it does.
#[test]
fn a_zoomed_view_makes_do_with_the_memory_there_is() {
    use super::{Overlay, Part, ViewRequest};
    let dir = tempfile::tempdir().unwrap();
    let file = dir.path().join("large.dng");
    std::fs::write(&file, bayer_dng(6000, 4000)).unwrap();
    let core = Core::open(dir.path().join("Library").to_string_lossy().into_owned()).unwrap();
    core.import_photos(json!({"paths": [file]}).to_string(), None).unwrap();
    let id = core.grid()[0].id;
    run(&core, "library.select", json!({"ids": [id]}));
    let meter = std::sync::Arc::new(Meter(u64::MAX.into(), 0.into()));
    core.measure_memory(meter.clone());
    let asked = || meter.1.swap(0, std::sync::atomic::Ordering::Relaxed);
    let show = |part: Option<Part>| {
        let request = ViewRequest {
            photo: id,
            max_width: 3200,
            max_height: 3200,
            draft: false,
            cropped: true,
            before: false,
            overlay: Overlay::None,
            part,
            proof: None,
        };
        core.view(request).unwrap().pixels
    };
    let view = |x: f64| show(Some(Part { x, y: 0.3, width: 0.25, height: 0.25 }));
    let sharp = view(0.3);
    assert!(asked() > 0);
    let loaded = core.original.image().unwrap();
    view(0.4);
    assert!(asked() > 0, "what is at the new place may need more");
    assert!(std::sync::Arc::ptr_eq(&loaded, &core.original.image().unwrap()), "a pan reads nothing from the file");
    core.free_memory();
    meter.0.store(1_000_000_000, std::sync::atomic::Ordering::Relaxed);
    // (the whole picture leaves the original in the engine's memory)
    show(None);
    asked();
    let small = view(0.3);
    assert!(asked() > 0);
    let loaded = core.original.image().unwrap();
    view(0.4);
    assert!(std::sync::Arc::ptr_eq(&loaded, &core.original.image().unwrap()), "nor here");
    assert_eq!((small.width, small.height), (sharp.width, sharp.height));
    let mean = |p: &super::Pixels| p.rgba.iter().map(|v| f64::from(*v)).sum::<f64>() / p.rgba.len() as f64;
    assert!((mean(&small) - mean(&sharp)).abs() < 2.0, "{} and {}", mean(&small), mean(&sharp));
    assert!(small.rgba != sharp.rgba, "made from fewer pixels");
}

/// Exported part by part, a photo is the one exported whole: no seam, the same size, a name of its own.
#[test]
fn an_export_without_much_memory_is_the_same() {
    let dir = tempfile::tempdir().unwrap();
    let file = dir.path().join("photo.dng");
    std::fs::write(&file, bayer_dng(3600, 2400)).unwrap();
    let core = Core::open(dir.path().join("Library").to_string_lossy().into_owned()).unwrap();
    core.import_photos(json!({"paths": [file]}).to_string(), None).unwrap();
    let id = core.grid()[0].id;
    run(&core, "library.select", json!({"ids": [id]}));
    for (control, value) in [("effects.clarity", 40.0), ("effects.dehaze", 20.0), ("light.shadows", 60.0), ("vignette.amount", -30.0)] {
        core.set_control(control.into(), value).unwrap();
    }
    run(&core, "mask.add", json!({"kind": "radial", "center": [0.5, 0.5], "rx": 0.3, "ry": 0.3, "feather": 50.0}));
    let mask = run(&core, "develop.get", json!({}))["masks"][0]["id"].clone();
    run(&core, "mask.adjust", json!({"id": mask, "values": {"exposure": 1.0, "clarity": 30}}));
    // (with pixels from far away, which not every part of the photo holds)
    for (i, mode) in ["heal", "clone", "remove"].into_iter().enumerate() {
        let y = 0.2 + 0.2 * i as f64;
        run(&core, "spot.add", json!({"mode": mode, "points": [[0.12, y]], "size": 0.03, "feather": 50, "opacity": 100}));
        run(&core, "spot.update", json!({"index": i, "source": [0.55, y]}));
    }
    // (across where two parts meet)
    run(&core, "mask.adjust", json!({"id": mask, "values": {"lens_blur": 40}}));
    run(&core, "develop.hdr", json!({"enabled": true}));
    let out = dir.path().join("out");
    std::fs::create_dir(&out).unwrap();
    let meter = std::sync::Arc::new(Meter(0.into(), 0.into()));
    core.measure_memory(meter.clone());
    for settings in [json!({"format": "png"}), json!({"format": "png", "bitDepth": 16}), json!({"format": "jpeg", "hdr": true, "quality": 95})] {
        let export = |available: u64| {
            meter.0.store(available, std::sync::atomic::Ordering::Relaxed);
            let made = core.export_photos(vec![id], settings.to_string(), out.to_string_lossy().into_owned()).unwrap();
            assert!(made.failed.is_empty(), "{:?}", made.failed);
            assert_eq!(made.bytes, std::fs::metadata(&made.files[0]).unwrap().len());
            (image::open(&made.files[0]).unwrap().into_rgb16(), std::fs::read(&made.files[0]).unwrap(), made.files[0].clone())
        };
        let ((whole, whole_file, name), (parts, parts_file, other)) = (export(0), export(2_000_000_000));
        assert_ne!(name, other);
        assert_eq!(whole.dimensions(), parts.dimensions());
        let apart: Vec<_> = whole.as_raw().iter().zip(parts.as_raw()).map(|(a, b)| a.abs_diff(*b) / 257).collect();
        let (far, mean) = (apart.iter().max().unwrap(), apart.iter().map(|v| f64::from(*v)).sum::<f64>() / apart.len() as f64);
        // (a JPEG makes more of the least difference, here and there)
        assert!(*far <= if settings["format"] == "jpeg" { 16 } else { 2 } && mean < 0.2, "{settings}: {far} of 255, {mean} on average");
        let has_gain_map = |file: &[u8]| file.windows(5).any(|w| w == b"21496");
        assert_eq!(has_gain_map(&whole_file), has_gain_map(&parts_file));
    }
}

/// Many retouched spots close together, each reading where the next one is, under a brush that follows the edges: the engine renders most of
/// the photo for each part of it.
fn retouched(dir: &std::path::Path) -> (std::sync::Arc<Core>, u64) {
    let file = dir.join("photo.dng");
    std::fs::write(&file, bayer_dng(3600, 2400)).unwrap();
    let core = Core::open(dir.join("Library").to_string_lossy().into_owned()).unwrap();
    core.import_photos(json!({"paths": [file]}).to_string(), None).unwrap();
    let id = core.grid()[0].id;
    run(&core, "library.select", json!({"ids": [id]}));
    core.set_control("light.shadows".into(), 60.0).unwrap();
    for i in 0..30 {
        let (x, y) = (0.05 + 0.03 * f64::from(i), 0.3 + 0.1 * f64::from(i % 3));
        run(&core, "spot.add", json!({"mode": "remove", "points": [[x, y]], "size": 0.012, "feather": 50, "opacity": 100}));
        run(&core, "spot.update", json!({"index": i, "source": [x + 0.03, y + 0.02]}));
    }
    let stroke = json!({"points": [[0.1, 0.6], [0.5, 0.62], [0.9, 0.6]], "size": 0.02, "feather": 60, "flow": 100, "density": 100, "autoMask": true});
    run(&core, "mask.add", json!({"kind": "brush"}));
    run(&core, "mask.brushStroke", stroke);
    let develop = run(&core, "develop.get", json!({}));
    assert_eq!(develop["masks"][0]["components"][0]["shape"]["strokes"][0]["auto_mask"], true, "{}", develop["masks"]);
    run(&core, "mask.adjust", json!({"id": develop["masks"][0]["id"], "values": {"exposure": -1.5, "clarity": 30}}));
    (core, id)
}

/// How far two pictures are apart: at most, and on average.
fn apart(a: &[u8], b: &[u8]) -> (u8, f64) {
    assert_eq!(a.len(), b.len());
    let each = a.iter().zip(b).map(|(a, b)| a.abs_diff(*b));
    (each.clone().max().unwrap_or(0), each.map(f64::from).sum::<f64>() / a.len() as f64)
}

#[test]
fn a_part_of_a_much_retouched_photo_is_as_in_the_whole() {
    use super::{Overlay, Part, ViewRequest};
    let dir = tempfile::tempdir().unwrap();
    let (core, id) = retouched(dir.path());
    let view = |part: Option<Part>| {
        let request = ViewRequest {
            photo: id,
            max_width: 3600,
            max_height: 2400,
            draft: false,
            cropped: true,
            before: false,
            overlay: Overlay::None,
            part,
            proof: None,
        };
        core.view(request).unwrap().pixels
    };
    let whole = view(None);
    for (x, y) in [(0.0, 0.25), (0.25, 0.25), (0.5, 0.5)] {
        let part = view(Some(Part { x, y, width: 0.25, height: 0.25 }));
        let (left, top) = ((x * f64::from(whole.width)) as usize, (y * f64::from(whole.height)) as usize);
        let same: Vec<u8> = (0..part.height as usize)
            .flat_map(|row| {
                let at = ((top + row) * whole.width as usize + left) * 4;
                whole.rgba[at..at + part.width as usize * 4].iter().copied()
            })
            .collect();
        let (most, mean) = apart(&same, &part.rgba);
        assert!(most <= 8 && mean < 0.3, "at {x}, {y}: {most} of 255, {mean} on average");
    }
}

#[test]
fn a_much_retouched_photo_is_exported_with_little_memory() {
    let dir = tempfile::tempdir().unwrap();
    let (core, id) = retouched(dir.path());
    let meter = std::sync::Arc::new(Meter(0.into(), 0.into()));
    core.measure_memory(meter.clone());
    let export = |available: u64| {
        meter.0.store(available, std::sync::atomic::Ordering::Relaxed);
        let made = core.export_photos(vec![id], json!({"format": "png"}).to_string(), dir.path().to_string_lossy().into_owned()).unwrap();
        assert!(made.failed.is_empty(), "{:?}", made.failed);
        image::open(&made.files[0]).unwrap().into_rgb8().into_raw()
    };
    let (most, mean) = apart(&export(0), &export(1_100_000_000));
    assert!(most <= 8 && mean < 0.05, "{most} of 255, {mean} on average");
}

/// The middle of a photo, as large as its own pixels, for sharpness and noise.
fn middle(core: &Core, photo: u64) -> Vec<u8> {
    use super::{Overlay, Part, ViewRequest};
    let part = Some(Part { x: 0.2, y: 0.2, width: 0.6, height: 0.6 });
    let request =
        ViewRequest { photo, max_width: 900, max_height: 900, draft: false, cropped: true, before: false, overlay: Overlay::None, part, proof: None };
    core.view(request).unwrap().pixels.rgba
}

/// Each slider, to its middle and both its ends (a hue is the same at both): it changes the picture, or says that it does nothing yet. With what it shapes, it does.
#[test]
fn every_slider_does_something() {
    let core = Core::demo();
    let open = |photo: usize| run(&core, "library.select", json!({"ids": [core.grid()[photo].id]}));
    let look = || middle(&core, core.develop().unwrap().photo);
    // (one with fringes)
    open(3);
    let check = |now: &str, wanted: &dyn Fn(&str) -> bool| {
        let (base, mut wrong) = (look(), vec![]);
        for c in core.develop().unwrap().controls.into_iter().filter(|c| wanted(&c.id)) {
            let changes = [c.min, f64::midpoint(c.min, c.max), c.max].into_iter().filter(|v| *v != c.value).any(|v| {
                core.set_control(c.id.clone(), v).unwrap();
                look() != base
            });
            core.set_control(c.id.clone(), c.value).unwrap();
            if changes != c.works {
                wrong.push(format!("{now}: {} {changes}", c.id));
            }
        }
        assert!(wrong.is_empty(), "{wrong:?}");
    };
    // What needs more than a slider: a switch of its own (below), a lens profile, a model, a screen that shows HDR.
    let is_elsewhere = |id: &str| {
        ["hdr.", "bw.", "lensBlur.", "negative.", "enhance.", "optics.profile", "optics.aiDefringe", "profile."].iter().any(|p| id.starts_with(p))
    };
    check("untouched", &|id| !is_elsewhere(id));
    for (control, value) in [
        ("curve.highlights", 40.0),
        ("curve.shadows", -40.0),
        ("grading.shadows.sat", 50.0),
        ("grading.midtones.sat", 40.0),
        ("grading.highlights.sat", 50.0),
        ("grading.highlights.hue", 200.0),
        ("grading.global.sat", 30.0),
        ("vignette.amount", -60.0),
        ("grain.amount", 50.0),
        ("detail.sharpenAmount", 80.0),
        ("detail.nrLuminance", 50.0),
        ("detail.nrColor", 50.0),
        ("optics.vignetting", 50.0),
        ("optics.defringePurple", 15.0),
        ("optics.defringeGreen", 15.0),
    ] {
        core.set_control(control.into(), value).unwrap();
    }
    check("edited", &|id| !is_elsewhere(id));
    run(&core, "develop.hdr", json!({"enabled": true}));
    check("HDR", &|id| id.starts_with("hdr.sdr"));
    run(&core, "develop.merge", json!({"settings": {"lens_blur": {"enabled": true, "amount": 60}}}));
    check("lens blur", &|id| id.starts_with("lensBlur."));
    // Black and white: each colour in one of the photos that have it.
    let mut idle: Vec<_> = core.develop().unwrap().controls.into_iter().map(|c| c.id).filter(|id| id.starts_with("bw.")).collect();
    assert!(!idle.is_empty());
    for photo in 0..4 {
        open(photo);
        run(&core, "develop.treatment", json!({"bw": true}));
        let base = look();
        idle.retain(|id| {
            core.set_control(id.clone(), 100.0).unwrap();
            let is_idle = look() == base;
            core.set_control(id.clone(), 0.0).unwrap();
            is_idle
        });
    }
    assert!(idle.is_empty(), "{idle:?}");
}

#[test]
fn every_slider_of_a_mask_does_something() {
    let (core, id) = editing();
    let look = || middle(&core, id);
    for hdr in [false, true] {
        run(&core, "develop.hdr", json!({"enabled": hdr}));
        // (the second of two, as the last one made is the easy one)
        for x in [0.4, 0.6] {
            run(&core, "mask.add", json!({"kind": "radial", "center": [x, 0.5], "rx": 0.4, "ry": 0.4, "feather": 50.0}));
        }
        let masks = run(&core, "develop.get", json!({}))["masks"].clone();
        for mask in masks.as_array().unwrap() {
            let set = |key: &str, value: f64| run(&core, "mask.adjust", json!({"id": mask["id"], "values": {key: value}}));
            for key in [
                "exposure",
                "contrast",
                "highlights",
                "shadows",
                "whites",
                "blacks",
                "temp",
                "tint",
                "hue",
                "saturation",
                "texture",
                "clarity",
                "dehaze",
                "sharpness",
                "noise",
                "moire",
                "defringe",
                "grain",
                "color_sat",
                "lens_blur",
            ] {
                let base = look();
                set(key, 100.0);
                assert!(look() != base, "{key}, HDR {hdr}");
                set(key, 0.0);
                assert!(look() == base, "{key} back, HDR {hdr}");
            }
            for (key, shaped) in
                [("color_hue", "color_sat"), ("lens_blur_boost", "lens_blur"), ("lens_blur_transition", "lens_blur"), ("amount", "exposure")]
            {
                set(shaped, 60.0);
                let base = look();
                set(key, 50.0);
                assert!(look() != base, "{key}, HDR {hdr}");
                set(shaped, 0.0);
            }
        }
        for mask in masks.as_array().unwrap() {
            run(&core, "mask.delete", json!({"id": mask["id"]}));
        }
    }
}

/// Several at once without much memory: each file is its own photo, and one that can't be read stops none of the others.
#[test]
fn many_exports_without_much_memory_are_each_their_own() {
    let dir = tempfile::tempdir().unwrap();
    let photos = [("a", 1200, 800), ("b", 800, 1200), ("gone", 900, 900), ("c", 1000, 600)];
    let file = |name: &str| dir.path().join(format!("{name}.dng"));
    for (name, w, h) in photos {
        std::fs::write(file(name), bayer_dng(w, h)).unwrap();
    }
    let core = Core::open(dir.path().join("Library").to_string_lossy().into_owned()).unwrap();
    core.import_photos(json!({"paths": photos.map(|p| file(p.0))}).to_string(), None).unwrap();
    std::fs::remove_file(file("gone")).unwrap();
    core.free_memory();
    let ids: Vec<_> = core.grid().iter().map(|p| p.id).collect();
    assert_eq!(ids.len(), 4);
    let out = dir.path().join("out");
    std::fs::create_dir(&out).unwrap();
    core.measure_memory(std::sync::Arc::new(Meter(400_000_000.into(), 0.into())));
    for round in 1..=2 {
        let made = core.export_photos(ids.clone(), json!({"format": "jpeg"}).to_string(), out.to_string_lossy().into_owned()).unwrap();
        assert_eq!((made.files.len(), made.failed.len()), (3, 1), "{made:?}");
        for path in &made.files {
            let name = std::path::Path::new(path).file_name().unwrap().to_string_lossy().into_owned();
            let (_, w, h) = photos.iter().find(|p| name.starts_with(p.0)).unwrap();
            assert_eq!(image::image_dimensions(path).unwrap(), (*w as u32, *h as u32), "{name}");
        }
        assert_eq!(std::fs::read_dir(&out).unwrap().count(), 3 * round, "nothing replaced, nothing left over");
    }
}
