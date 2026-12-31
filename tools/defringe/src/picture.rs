//! Generated pictures with colour fringes, and the same pictures without. Light is linear and goes on above white, so a lens that
//! brings one colour less sharp than another makes what it makes in a camera: a coloured rim where bright meets dark.

use rayon::prelude::*;

pub const TILE: usize = 256;
type Rgb = [f32; 3];

pub struct Rng(u64);
impl Rng {
    pub fn new(seed: u64) -> Self {
        let mut r = Self(seed ^ 0x9E37_79B9_7F4A_7C15);
        for _ in 0..4 {
            r.next();
        }
        r
    }
    fn next(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }
    pub fn unit(&mut self) -> f32 {
        (self.next() >> 40) as f32 / (1u64 << 24) as f32
    }
    pub fn range(&mut self, a: f32, b: f32) -> f32 {
        a + (b - a) * self.unit()
    }
    pub fn chance(&mut self, p: f32) -> bool {
        self.unit() < p
    }
    fn below(&mut self, n: usize) -> usize {
        (self.next() % n.max(1) as u64) as usize
    }
    fn normal(&mut self) -> f32 {
        (-2.0 * self.unit().max(1e-7).ln()).sqrt() * (std::f32::consts::TAU * self.unit()).cos()
    }
}

pub struct Scene {
    w: usize,
    h: usize,
    data: Vec<Rgb>,
}

/// LightCraft's own generated demo scenes, with other seeds than it shows.
pub fn scenes(seed: u32, count: usize, edge: usize) -> Vec<Scene> {
    let all = lightcraft_scenes::demo_library();
    (0..count)
        .into_par_iter()
        .map(|i| {
            let mut scene = all[i % all.len()].clone();
            scene.seed = scene.seed.wrapping_add(seed.wrapping_mul(977)).wrapping_add(i as u32 * 131) % 100_000;
            let img = scene.render_fit(edge);
            let w = (edge as f32 * scene.aspect().min(1.0)).round() as usize;
            Scene { w, h: img.data.len() / w, data: img.data }
        })
        .collect()
}

/// How much less sharp red, green and blue are (as a blur's radius in pixels), a wide weak halo of blue and red, and how far red and
/// blue lie beside green.
pub struct Fringe {
    blur: Rgb,
    halo: (f32, f32),
    shift: ([f32; 2], [f32; 2]),
}
impl Fringe {
    pub fn none() -> Self {
        Self { blur: [0.0; 3], halo: (0.0, 1.0), shift: ([0.0; 2], [0.0; 2]) }
    }
    /// Behind the focus and wide open: red and blue spread over dark edges.
    pub fn purple(r: &mut Rng) -> Self {
        let blue = r.range(0.7, 3.2);
        let red = blue * r.range(0.2, 1.0);
        let halo = if r.chance(0.5) { (r.range(0.01, 0.08), r.range(3.0, 7.0)) } else { (0.0, 1.0) };
        Self { blur: [red, 0.0, blue], halo, ..Self::none() }
    }
    pub fn green(r: &mut Rng) -> Self {
        let green = r.range(0.7, 2.6);
        Self { blur: [r.range(0.0, 0.3) * green, green, r.range(0.0, 0.5) * green], ..Self::none() }
    }
    /// What is left after the correction of lateral colour: red and blue beside each other.
    pub fn sideways(r: &mut Rng) -> Self {
        let (angle, far) = (r.range(0.0, std::f32::consts::TAU), r.range(0.4, 1.6));
        let part = r.range(-1.0, 0.3);
        let to = [angle.cos() * far, angle.sin() * far];
        Self { shift: (to, [to[0] * part, to[1] * part]), ..Self::none() }
    }
    pub fn any(r: &mut Rng) -> Self {
        let mut f = match r.below(10) {
            0..5 => Self::purple(r),
            5..8 => Self::green(r),
            _ => Self::sideways(r),
        };
        if r.chance(0.3) {
            f.shift = Self::sideways(r).shift;
        }
        f
    }
}

/// A colour: mostly dull, sometimes strong, of any hue; purple and green ones too, which must stay as they are.
fn colour(r: &mut Rng, light: f32) -> Rgb {
    if r.chance(0.55) {
        let t = r.range(-0.12, 0.12);
        return [light * (1.0 + t), light, light * (1.0 - t * r.range(0.5, 1.5))];
    }
    let hue = if r.chance(0.35) { r.range(0.68, 0.92) } else { r.unit() } * 6.0;
    let strong = r.range(0.3, 0.95);
    let wave = |k: f32| 1.0 - strong * (1.0 - (((hue + k) % 6.0 - 3.0).abs() - 1.0).clamp(0.0, 1.0));
    [wave(0.0) * light, wave(4.0) * light, wave(2.0) * light]
}

struct Canvas {
    w: usize,
    h: usize,
    data: Vec<Rgb>,
}
impl Canvas {
    fn cover(&mut self, x: usize, y: usize, c: Rgb, part: f32) {
        let p = &mut self.data[y * self.w + x];
        for k in 0..3 {
            p[k] += (c[k] - p[k]) * part;
        }
    }
    /// A soft-edged line that gets thinner.
    fn line(&mut self, a: [f32; 2], b: [f32; 2], from: f32, to: f32, c: Rgb) {
        let reach = from.max(to) + 1.0;
        let (x0, x1) = ((a[0].min(b[0]) - reach).max(0.0) as usize, ((a[0].max(b[0]) + reach).max(0.0) as usize).min(self.w));
        let (y0, y1) = ((a[1].min(b[1]) - reach).max(0.0) as usize, ((a[1].max(b[1]) + reach).max(0.0) as usize).min(self.h));
        let d = [b[0] - a[0], b[1] - a[1]];
        let long = (d[0] * d[0] + d[1] * d[1]).max(1e-6);
        for y in y0..y1 {
            for x in x0..x1 {
                let p = [x as f32 + 0.5 - a[0], y as f32 + 0.5 - a[1]];
                let t = ((p[0] * d[0] + p[1] * d[1]) / long).clamp(0.0, 1.0);
                let away = (p[0] - t * d[0]).hypot(p[1] - t * d[1]);
                let part = (from + (to - from) * t - away + 0.5).clamp(0.0, 1.0);
                if part > 0.0 {
                    self.cover(x, y, c, part);
                }
            }
        }
    }
    fn branch(&mut self, r: &mut Rng, at: [f32; 2], angle: f32, [long, thick]: [f32; 2], c: Rgb, depth: usize) {
        if depth == 0 || thick < 0.25 {
            return;
        }
        let to = [at[0] + angle.cos() * long, at[1] + angle.sin() * long];
        self.line(at, to, thick, thick * 0.75, c);
        for _ in 0..1 + r.below(3) {
            let (turn, part) = (r.range(-0.9, 0.9), r.range(0.55, 0.9));
            let thinner = thick * r.range(0.45, 0.8);
            self.branch(r, to, angle + turn, [long * part, thinner], c, depth - 1);
        }
    }
    /// A shape with 3 to 8 corners, or nearly round.
    fn blob(&mut self, r: &mut Rng, at: [f32; 2], size: f32, c: Rgb) {
        let n = 3 + r.below(8);
        let (turn, squeeze) = (r.range(0.0, 6.3), r.range(0.3, 1.0));
        let round = r.chance(0.4);
        let far: Vec<f32> = (0..n).map(|_| size * if round { 1.0 } else { r.range(0.5, 1.2) }).collect();
        let reach = size * 1.3 + 2.0;
        let grain = r.range(0.0, 0.35);
        let seed = r.next() as u32;
        for y in (at[1] - reach).max(0.0) as usize..((at[1] + reach).max(0.0) as usize).min(self.h) {
            for x in (at[0] - reach).max(0.0) as usize..((at[0] + reach).max(0.0) as usize).min(self.w) {
                let (dx, dy) = (x as f32 + 0.5 - at[0], (y as f32 + 0.5 - at[1]) / squeeze);
                let a = (dy.atan2(dx) + turn).rem_euclid(std::f32::consts::TAU) / std::f32::consts::TAU * n as f32;
                let (i, f) = (a as usize % n, a.fract());
                let part = (far[i] * (1.0 - f) + far[(i + 1) % n] * f - dx.hypot(dy) + 0.5).clamp(0.0, 1.0);
                if part > 0.0 {
                    let g = 1.0 + grain * (lattice(x as f32 / 3.0, y as f32 / 3.0, seed) - 0.5);
                    self.cover(x, y, c.map(|v| v * g), part);
                }
            }
        }
    }
}

fn hash(x: i32, y: i32, seed: u32) -> f32 {
    let mut v = (x as u32).wrapping_mul(0x9E37_79B1) ^ (y as u32).wrapping_mul(0x85EB_CA77) ^ seed;
    v = (v ^ (v >> 15)).wrapping_mul(0x2C1B_3C6D);
    v = (v ^ (v >> 12)).wrapping_mul(0x297A_2D39);
    (v ^ (v >> 15)) as f32 / u32::MAX as f32
}
fn lattice(x: f32, y: f32, seed: u32) -> f32 {
    let (i, j) = (x.floor(), y.floor());
    let (u, v) = (x - i, y - j);
    let (u, v) = (u * u * (3.0 - 2.0 * u), v * v * (3.0 - 2.0 * v));
    let at = |a: i32, b: i32| hash(i as i32 + a, j as i32 + b, seed);
    (at(0, 0) * (1.0 - u) + at(1, 0) * u) * (1.0 - v) + (at(0, 1) * (1.0 - u) + at(1, 1) * u) * v
}

fn draw(r: &mut Rng, scenes: &[Scene], w: usize, h: usize) -> Canvas {
    let mut c = Canvas { w, h, data: vec![[0.0; 3]; w * h] };
    let kind = r.below(10);
    if kind < 4 {
        // a part of a scene
        let s = &scenes[r.below(scenes.len())];
        let step = if s.w > w * 2 && s.h > h * 2 && r.chance(0.5) { 2 } else { 1 };
        let (x0, y0) = (r.below(s.w.saturating_sub(w * step).max(1)), r.below(s.h.saturating_sub(h * step).max(1)));
        let light = r.range(-1.2, 1.6).exp2();
        for y in 0..h {
            for x in 0..w {
                c.data[y * w + x] = s.data[(y0 + y * step).min(s.h - 1) * s.w + (x0 + x * step).min(s.w - 1)].map(|v| v * light);
            }
        }
        if r.chance(0.35) {
            return c;
        }
    } else {
        // sky, wall, or something far out of focus
        let light = if r.chance(0.65) { r.range(-0.5, 3.0).exp2() } else { r.range(-5.0, -0.5).exp2() };
        let other = light * r.range(0.4, 1.3);
        let (a, b) = (colour(r, light), colour(r, other));
        let (seed, size, way) = (r.next() as u32, r.range(20.0, 160.0), r.range(0.0, 6.3));
        let plain = r.chance(0.5);
        for y in 0..h {
            for x in 0..w {
                let t = if plain {
                    ((x as f32 / w as f32 - 0.5) * way.cos() + (y as f32 / h as f32 - 0.5) * way.sin() + 0.5).clamp(0.0, 1.0)
                } else {
                    lattice(x as f32 / size, y as f32 / size, seed)
                };
                c.data[y * w + x] = [0, 1, 2].map(|k| a[k] + (b[k] - a[k]) * t);
            }
        }
    }
    let area = (w * h) as f32 / 65536.0;
    for _ in 0..1 + r.below(4) {
        let light = if r.chance(0.7) { r.range(-7.0, -1.5).exp2() } else { r.range(-2.0, 3.0).exp2() };
        let tint = colour(r, light);
        let (wf, hf) = (w as f32, h as f32);
        match r.below(7) {
            0 | 1 => {
                for _ in 0..1 + r.below((3.0 * area) as usize + 1) {
                    let (at, angle) = ([r.range(0.0, wf), if r.chance(0.5) { hf } else { r.range(0.0, hf) }], r.range(-2.8, -0.3));
                    let (long, thick) = (r.range(25.0, 90.0), r.range(1.0, 9.0));
                    c.branch(r, at, angle, [long, thick], tint, 6);
                }
            }
            2 => {
                // leaves, blossoms, specks
                let size = r.range(1.5, 18.0);
                for _ in 0..((r.range(300.0, 2500.0) / size) * area) as usize {
                    let own = if r.chance(0.2) { colour(r, light) } else { tint.map(|v| v * 1.2) };
                    let (at, s) = ([r.range(0.0, wf), r.range(0.0, hf)], size * r.range(0.5, 1.5));
                    c.blob(r, at, s, own);
                }
            }
            3 => {
                for _ in 0..1 + r.below((4.0 * area) as usize + 1) {
                    let (at, s) = ([r.range(0.0, wf), r.range(0.0, hf)], r.range(15.0, 110.0));
                    let own = colour(r, light);
                    c.blob(r, at, s, own);
                }
            }
            4 => {
                // wires, hair, grass
                for _ in 0..((r.range(4.0, 40.0)) * area) as usize {
                    let (a, turn, long, thick) = ([r.range(0.0, wf), r.range(0.0, hf)], r.range(0.0, 6.3), r.range(30.0, 260.0), r.range(0.4, 2.5));
                    c.line(a, [a[0] + turn.cos() * long, a[1] + turn.sin() * long], thick, thick * r.range(0.2, 1.0), tint);
                }
            }
            5 => {
                // bars: windows, fences, letters
                let (step, thick, turn) = (r.range(8.0, 60.0), r.range(1.0, 10.0), r.range(-0.3, 0.3));
                let upright = r.chance(0.5);
                for k in 0..((wf.max(hf) * 1.4) / step) as usize {
                    let p = k as f32 * step;
                    let (a, b) = if upright { ([p, 0.0], [p + turn * hf, hf]) } else { ([0.0, p], [wf, p + turn * wf]) };
                    c.line(a, b, thick * 0.5, thick * 0.5, tint);
                }
            }
            _ => {
                // lamps and glints
                for _ in 0..((r.range(1.0, 14.0)) * area) as usize {
                    let l = r.range(1.0, 5.0).exp2();
                    let (at, s, own) = ([r.range(0.0, wf), r.range(0.0, hf)], r.range(0.6, 7.0), colour(r, l));
                    c.blob(r, at, s, own.map(|v| v * 0.4 + l * 0.6));
                }
            }
        }
    }
    c
}

/// One plane less sharp, by a round (`disc`) or a soft spot, or moved.
fn spread(p: &[f32], w: usize, h: usize, size: f32, disc: bool) -> Vec<f32> {
    if size < 0.15 {
        return p.to_vec();
    }
    let reach = if disc { size * 1.6 } else { size * 2.6 }.ceil() as i32;
    let mut spot = Vec::new();
    for y in -reach..=reach {
        for x in -reach..=reach {
            let d = (x as f32).hypot(y as f32);
            let v = if disc { (size * 1.4 - d + 0.5).clamp(0.0, 1.0) } else { (-d * d / (2.0 * size * size)).exp() };
            if v > 0.003 {
                spot.push((x, y, v));
            }
        }
    }
    let all: f32 = spot.iter().map(|s| s.2).sum();
    (0..w * h)
        .map(|i| {
            let (x, y) = ((i % w) as i32, (i / w) as i32);
            spot.iter()
                .map(|&(dx, dy, v)| v * p[((y + dy).clamp(0, h as i32 - 1) * w as i32 + (x + dx).clamp(0, w as i32 - 1)) as usize])
                .sum::<f32>()
                / all
        })
        .collect()
}

fn moved(p: &[f32], w: usize, h: usize, by: [f32; 2]) -> Vec<f32> {
    if by == [0.0; 2] {
        return p.to_vec();
    }
    (0..w * h)
        .map(|i| {
            let (x, y) = ((i % w) as f32 + by[0], (i / w) as f32 + by[1]);
            let (x0, y0) = (x.floor(), y.floor());
            let at = |a: f32, b: f32| p[(b.clamp(0.0, h as f32 - 1.0) as usize) * w + a.clamp(0.0, w as f32 - 1.0) as usize];
            let (u, v) = (x - x0, y - y0);
            (at(x0, y0) * (1.0 - u) + at(x0 + 1.0, y0) * u) * (1.0 - v) + (at(x0, y0 + 1.0) * (1.0 - u) + at(x0 + 1.0, y0 + 1.0) * u) * v
        })
        .collect()
}

fn inverse(m: [Rgb; 3]) -> [Rgb; 3] {
    let c = |r: usize, k: usize| {
        let (a, b, x, y) = ((r + 1) % 3, (r + 2) % 3, (k + 1) % 3, (k + 2) % 3);
        m[a][x] * m[b][y] - m[a][y] * m[b][x]
    };
    let all: f32 = (0..3).map(|k| m[0][k] * c(0, k)).sum();
    [0, 1, 2].map(|i| [0, 1, 2].map(|j| c(j, i) / all))
}
fn times(m: &[Rgb; 3], p: Rgb) -> Rgb {
    [0, 1, 2].map(|i| m[i][0] * p[0] + m[i][1] * p[1] + m[i][2] * p[2])
}

/// A picture with `fringe`, and the same one without: linear Rec.2020, white at 1.
pub fn pair(r: &mut Rng, scenes: &[Scene], fringe: &Fringe, w: usize, h: usize) -> (Vec<Rgb>, Vec<Rgb>) {
    // (a margin, so that what lies outside plays its part)
    const M: usize = 12;
    let (ww, hh) = (w + 2 * M, h + 2 * M);
    let canvas = draw(r, scenes, ww, hh);
    // A camera's colours are not the picture's: each sees some of its neighbours.
    let mut to = [[0.0f32; 3]; 3];
    for (i, row) in to.iter_mut().enumerate() {
        for (k, v) in row.iter_mut().enumerate() {
            *v = if i == k { 1.0 } else { r.range(0.0, 0.22) };
        }
        let all: f32 = row.iter().sum();
        row.iter_mut().for_each(|v| *v /= all);
    }
    let from = inverse(to);
    let seen: Vec<Rgb> = canvas.data.iter().map(|&p| times(&to, p)).collect();
    let plane = |k: usize| -> Vec<f32> { seen.iter().map(|p| p[k]).collect() };
    // (sharpness of the lens, the filter before the sensor and demosaicing: the same for all colours)
    let base = r.range(0.35, 1.1);
    let disc = r.chance(0.4);
    let sharp: Vec<Vec<f32>> = (0..3).map(|k| spread(&plane(k), ww, hh, base, false)).collect();
    let bad: Vec<Vec<f32>> = (0..3)
        .map(|k| {
            let mut p = spread(&sharp[k], ww, hh, fringe.blur[k], disc);
            if k != 1 && fringe.halo.0 > 0.0 {
                let part = fringe.halo.0 * if k == 0 { 0.6 } else { 1.0 };
                for (v, far) in p.iter_mut().zip(spread(&sharp[k], ww, hh, fringe.halo.1, false)) {
                    *v += (far - *v) * part;
                }
            }
            moved(&p, ww, hh, [fringe.shift.0, [0.0; 2], fringe.shift.1][k])
        })
        .collect();
    let noise = if r.chance(0.6) { r.range(0.0, 0.012) } else { 0.0 };
    let (mut a, mut b) = (Vec::with_capacity(w * h), Vec::with_capacity(w * h));
    for y in M..M + h {
        for x in M..M + w {
            let i = y * ww + x;
            let (mut p, mut q) = ([0.0f32; 3], [0.0f32; 3]);
            for k in 0..3 {
                let n = r.normal() * noise * (bad[k][i].min(1.0) + 0.01).sqrt();
                (p[k], q[k]) = ((bad[k][i] + n).clamp(0.0, 1.0), (sharp[k][i] + n).clamp(0.0, 1.0));
            }
            a.push(times(&from, p).map(|v| v.max(0.0)));
            b.push(times(&from, q).map(|v| v.max(0.0)));
        }
    }
    (a, b)
}
