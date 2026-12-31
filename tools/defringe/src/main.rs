//! Makes the training pictures for the defringe model, writes the trained weights as ONNX, and measures the result with
//! LightCraft's own code. Every picture is generated here: no photo is involved.
//!
//!     defringe-model data <file> <tiles> <seed>
//!     defringe-model onnx <weights> <model.onnx>
//!     defringe-model eval <model.onnx> <folder for pictures>

mod onnx;
mod picture;

use lightcraft_denoise::defringe::{Model, clip_mask, oklab};
use picture::{Fringe, Rng, TILE};
use rayon::prelude::*;
use std::io::Write;
use std::sync::atomic::AtomicBool;

type Rgb = [f32; 3];

fn chroma(p: Rgb) -> f32 {
    p[1].hypot(p[2])
}

fn distance(a: Rgb, b: Rgb) -> f32 {
    (a[1] - b[1]).hypot(a[2] - b[2])
}

/// The eight planes of a tile: OkLab L, a, b, log luminance, clip mask; the a and b wanted; how near an edge.
fn planes(seen: &[Rgb], wanted: &[Rgb]) -> Vec<half::f16> {
    let (lab, want): (Vec<Rgb>, Vec<Rgb>) = seen.iter().zip(wanted).map(|(&s, &w)| (oklab(s), oklab(w))).unzip();
    let clip = clip_mask(seen, TILE, TILE, 1.0);
    let mut out = vec![half::f16::ZERO; 8 * TILE * TILE];
    for i in 0..TILE * TILE {
        let (x, y) = (i % TILE, i / TILE);
        let (mut lo, mut hi) = (f32::MAX, f32::MIN);
        for yy in y.saturating_sub(3)..(y + 4).min(TILE) {
            for xx in x.saturating_sub(3)..(x + 4).min(TILE) {
                let l = lab[yy * TILE + xx][0];
                (lo, hi) = (lo.min(l), hi.max(l));
            }
        }
        let t = ((hi - lo - 0.05) / 0.15).clamp(0.0, 1.0);
        let light = (0.2627 * seen[i][0] + 0.6780 * seen[i][1] + 0.0593 * seen[i][2]).max(0.0);
        // (the same colour is weaker in OkLab when it is darker, and the lightness stays the fringe's)
        let same = (lab[i][0] / want[i][0].max(1e-3)).clamp(0.0, 1.5);
        let all = [
            lab[i][0],
            lab[i][1],
            lab[i][2],
            (light + 2f32.powi(-12)).log2() / 12.0,
            f32::from(u8::from(clip[i])),
            want[i][1] * same,
            want[i][2] * same,
            t * t * (3.0 - 2.0 * t),
        ];
        for (c, v) in all.into_iter().enumerate() {
            out[c * TILE * TILE + i] = half::f16::from_f32(v);
        }
    }
    out
}

fn data(path: &str, count: usize, seed: u64) -> std::io::Result<()> {
    let scenes = picture::scenes(seed as u32, 40, 1800);
    let mut file = std::io::BufWriter::new(std::fs::File::create(path)?);
    for start in (0..count).step_by(256) {
        let some: Vec<_> = (start..(start + 256).min(count))
            .into_par_iter()
            .map(|i| {
                let mut rng = Rng::new(seed << 32 | i as u64);
                let fringe = if rng.chance(0.35) { Fringe::none() } else { Fringe::any(&mut rng) };
                let (seen, wanted) = picture::pair(&mut rng, &scenes, &fringe, TILE, TILE);
                planes(&seen, &wanted)
            })
            .collect();
        for tile in some {
            let bytes: Vec<u8> = tile.iter().flat_map(|v| v.to_le_bytes()).collect();
            file.write_all(&bytes)?;
        }
    }
    file.flush()
}

fn save(path: &std::path::Path, rows: &[&[Rgb]], w: usize, h: usize) {
    let mut out = image::RgbImage::new((w * rows.len()) as u32, h as u32);
    for (k, rgb) in rows.iter().enumerate() {
        for (i, p) in rgb.iter().enumerate() {
            // linear Rec.2020 as sRGB
            let m = [[1.6605, -0.5876, -0.0728], [-0.1246, 1.1329, -0.0083], [-0.0182, -0.1006, 1.1187f32]];
            let px = m.map(|r| {
                let v = (r[0] * p[0] + r[1] * p[1] + r[2] * p[2]).clamp(0.0, 1.0);
                (if v <= 0.003_130_8 { v * 12.92 } else { 1.055 * v.powf(1.0 / 2.4) - 0.055 } * 255.0).round() as u8
            });
            out.put_pixel((k * w + i % w) as u32, (i / w) as u32, image::Rgb(px));
        }
    }
    if let Err(e) = out.save(path) {
        eprintln!("{}: {e}", path.display());
    }
}

/// Pictures the training never saw, corrected by the code the app uses.
fn eval(model: &str, folder: &str) -> Result<(), Box<dyn std::error::Error>> {
    let model = Model::new(&lightcraft_denoise::onnx::read(model.as_ref())?)?;
    std::fs::create_dir_all(folder)?;
    let scenes = picture::scenes(900_001, 20, 1800);
    let (w, h) = (768, 512);
    for (name, count) in [("purple", 24), ("green", 24), ("sideways", 24), ("none", 48)] {
        // (sums over all pictures: fringe left before and after; harm to pixels without one)
        let (mut before, mut after, mut fringed) = (0f64, 0f64, 0usize);
        let (mut harm, mut worst, mut calm) = (0f64, Vec::new(), 0usize);
        for k in 0..count {
            let mut rng = Rng::new(0xE0_0000_0000 + k * 7 + name.len() as u64 * 1000);
            let fringe = match name {
                "purple" => Fringe::purple(&mut rng),
                "green" => Fringe::green(&mut rng),
                "sideways" => Fringe::sideways(&mut rng),
                _ => Fringe::none(),
            };
            let (seen, wanted) = picture::pair(&mut rng, &scenes, &fringe, w, h);
            let clip = clip_mask(&seen, w, h, 1.0);
            let mut out = seen.clone();
            for (i, p) in model.correct(&seen, &clip, w, h, &|_, _| {}, &AtomicBool::new(false))? {
                out[i as usize] = p;
            }
            for i in 0..w * h {
                let (s, t, o) = (oklab(seen[i]), oklab(wanted[i]), oklab(out[i]));
                let same = (s[0] / t[0].max(1e-3)).clamp(0.0, 1.5);
                let t = [s[0], t[1] * same, t[2] * same];
                if distance(s, t) > 0.02 {
                    before += f64::from(distance(s, t));
                    after += f64::from(distance(o, t));
                    fringed += 1;
                } else {
                    let d = distance(s, o);
                    harm += f64::from(d);
                    calm += 1;
                    if chroma(s) > 0.05 {
                        worst.push(d)
                    }
                }
            }
            if k < 6 {
                save(&std::path::Path::new(folder).join(format!("{name}-{k}.png")), &[&seen, &out, &wanted], w, h)
            }
        }
        worst.sort_by(f32::total_cmp);
        let part = |q: f64| worst.get(((worst.len() as f64) * q) as usize).copied().unwrap_or(0.0);
        println!(
            "{name:9} fringe {:.4} -> {:.4} ({:.0} % gone, {:.2} % of pixels)   elsewhere moved {:.5}; of colourful pixels 99 % {:.4}, 99.9 % {:.4}",
            before / fringed.max(1) as f64,
            after / fringed.max(1) as f64,
            100.0 * (1.0 - after / before.max(1e-9)),
            100.0 * fringed as f64 / (fringed + calm) as f64,
            harm / calm.max(1) as f64,
            part(0.99),
            part(0.999)
        );
    }
    Ok(())
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    match args.iter().map(String::as_str).collect::<Vec<_>>()[..] {
        ["data", path, count, seed] => Ok(data(path, count.parse()?, seed.parse()?)?),
        ["onnx", weights, out] => Ok(std::fs::write(out, onnx::write(&std::fs::read(weights)?)?)?),
        ["eval", model, folder] => eval(model, folder),
        _ => Err("see the top of src/main.rs".into()),
    }
}
