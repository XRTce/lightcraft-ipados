use lightcraft_engine::catalog::PhotoId;
use lightcraft_engine::media::SourceLevel;
use serde_json::json;

use super::Core;
use super::tests::run;

/// `Shortcuts.swift` says of every key of the desktop app what it does on iPad, or why it does nothing.
#[test]
fn every_desktop_shortcut_has_an_answer() {
    let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("..");
    let app = std::fs::read_to_string(root.join("App/Sources/App/Keyboard/Shortcuts.swift")).unwrap();
    let ui = std::fs::read_to_string(root.join("engine/crates/ui-egui/src/menus/ui_commands.rs")).unwrap();
    // (`("id", "Title", Some("Keys"), "Menu")`, one to a line or spread over several)
    let mut wanted: Vec<(String, String)> = vec![];
    for (at, start) in ui.match_indices("Some(\"") {
        let keys = ui[at + start.len()..].split("\")").next().unwrap();
        let entry = &ui[ui[..at].rfind("(\"").unwrap()..at];
        wanted.push((entry.split('"').nth(1).unwrap().into(), keys.into()));
    }
    assert!(wanted.len() > 50, "the desktop's table is read");
    wanted.extend(lightcraft_engine::cmd::command_specs().iter().filter_map(|c| Some((c.id.into(), c.shortcut?.replace('\\', "\\\\")))));
    let missing: Vec<_> = wanted.iter().filter(|(id, keys)| !app.contains(&format!("(\"{id}\", \"{keys}\""))).collect();
    assert!(missing.is_empty(), "no answer in Shortcuts.swift: {missing:?}");
}

#[test]
fn the_next_photos_are_decoded_before_they_are_opened() {
    let core = Core::demo();
    let ids: Vec<u64> = core.grid().iter().map(|p| p.id).collect();
    let (before, here, next, second) = (ids[2], ids[3], ids[4], ids[5]);
    run(&core, "library.select", json!({"ids": [here]}));
    let held = |id: u64| {
        let s = core.lock();
        [SourceLevel::Thumb, SourceLevel::Preview].iter().any(|level| s.media.has_source(PhotoId(id), *level))
    };
    run(&core, "prefs.setBackgroundPrep", json!({"settings": {"develop": {"ahead": 0}}}));
    assert_eq!(core.prepare_ahead(here, false, 9, 800, 600, 0), Vec::<u64>::new(), "switched off");
    run(&core, "prefs.setBackgroundPrep", json!({"settings": {"develop": {"ahead": 1}}}));
    assert_eq!(core.prepare_ahead(here, false, 0, 800, 600, 0), Vec::<u64>::new(), "none wanted");
    assert_eq!(core.prepare_ahead(here, false, 9, 800, 600, 0), [next]);
    assert!(held(next) && !held(second) && !held(before));
    assert_eq!(core.prepare_ahead(here, true, 9, 800, 600, 0), [before]);
    assert!(held(before), "the other way round");
    // The person has gone on: nothing is decoded for where they were.
    run(&core, "library.select", json!({"ids": [second]}));
    assert_eq!(core.prepare_ahead(here, false, 9, 800, 600, 0), Vec::<u64>::new());
}
