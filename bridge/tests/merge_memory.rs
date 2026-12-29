//! What a merge takes, measured in a process of its own: iPadOS ends an app that takes too much, so the estimate that
//! refuses a merge must not be below the truth.
//!
//! `MERGE_MEGAPIXELS=45 cargo test --release --test merge_memory -- --nocapture` measures frames of another size.

use std::sync::atomic::{AtomicBool, Ordering};

use lightcraft_ipad::Core;
use serde_json::json;

/// What this process has in memory now, in bytes.
fn resident() -> u64 {
    let out = std::process::Command::new("ps").args(["-o", "rss=", "-p", &std::process::id().to_string()]).output().unwrap();
    String::from_utf8_lossy(&out.stdout).trim().parse::<u64>().unwrap() * 1024
}

#[test]
fn an_hdr_merge_takes_no_more_memory_than_it_is_refused_for() {
    let megapixels: f64 = std::env::var("MERGE_MEGAPIXELS").ok().map_or(12.0, |v| v.parse().unwrap());
    let height = ((megapixels * 1e6 / 1.5).sqrt() / 2.0) as usize * 2;
    let width = height * 3 / 4 * 2;
    let dir = tempfile::tempdir().unwrap();
    let card = dir.path().join("card");
    std::fs::create_dir(&card).unwrap();
    for (i, dng) in lightcraft_merge::synth::bracket_dngs(width, height, &[-2.0, 0.0, 2.0]).unwrap().into_iter().enumerate() {
        std::fs::write(card.join(format!("B{i}.dng")), dng).unwrap();
    }
    let core = Core::open(dir.path().join("Library").to_string_lossy().into_owned()).unwrap();
    core.import_photos(json!({"paths": [card], "mode": "copy"}).to_string(), None).unwrap();
    let bracket: Vec<u64> = core.grid().iter().map(|p| p.id).collect();
    core.free_memory();

    let estimate = estimate_of(&core, &bracket);

    let before = resident();
    let done = AtomicBool::new(false);
    let peak = std::thread::scope(|threads| {
        let watch = threads.spawn(|| {
            let mut peak = 0;
            while !done.load(Ordering::Relaxed) {
                peak = peak.max(resident());
                std::thread::sleep(std::time::Duration::from_millis(10));
            }
            peak
        });
        let merged = core.merge_photos("merge.hdr".into(), bracket.clone(), json!({"deghost": "medium"}).to_string(), 0);
        done.store(true, Ordering::Relaxed);
        merged.unwrap();
        watch.join().unwrap()
    });
    let took = peak.saturating_sub(before);
    let pixels = (width * height) as f64;
    println!(
        "3 × {:.1} MP: {:.2} GB on top of {:.2} GB, {:.1} bytes per source pixel; refused below {:.2} GB",
        pixels / 1e6,
        took as f64 / 1e9,
        before as f64 / 1e9,
        took as f64 / pixels / 3.0,
        estimate as f64 / 1e9
    );
    assert!(took <= estimate, "a merge took {took} bytes and is let through with {estimate}");
}

/// The number of bytes in the refusal's words, rounded up to what it shows.
fn estimate_of(core: &Core, bracket: &[u64]) -> u64 {
    let refused = core.merge_photos("merge.hdr".into(), bracket.to_vec(), "{}".into(), 1).unwrap_err().to_string();
    let words: Vec<&str> = refused.split_whitespace().collect();
    let gb: f64 = words[words.iter().position(|w| *w == "GB").unwrap() - 1].parse().unwrap();
    ((gb + 0.05) * 1e9) as u64
}
