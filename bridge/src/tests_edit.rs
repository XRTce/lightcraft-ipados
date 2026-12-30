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
