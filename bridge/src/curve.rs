//! The tone curve as the engine draws it, for the curve editor.

use lightcraft_color::spline::MonotoneCurve;
use lightcraft_engine::pipeline::ParametricGraph;

use crate::Core;
use crate::view::Position;

fn samples(count: u32, at: impl Fn(f64) -> f64) -> Vec<f64> {
    let last = count.max(2) - 1;
    (0..=last).map(|i| at(f64::from(i) / f64::from(last)).clamp(0.0, 1.0)).collect()
}

/// Heights at `count` places from 0 to 1 of the point curve through `points`. Fast enough to call while drawing.
#[uniffi::export]
pub fn point_curve(points: Vec<Position>, count: u32) -> Vec<f64> {
    let curve = MonotoneCurve::new(&points.iter().map(|p| (p.x, p.y)).collect::<Vec<_>>());
    samples(count, |x| curve.eval(x))
}

#[uniffi::export]
impl Core {
    /// The curve the four region sliders make on the active photo. Empty without one.
    pub fn parametric_curve(&self, count: u32) -> Vec<f64> {
        let s = self.lock();
        let Some(d) = s.active().and_then(|id| s.develop_of(id)) else { return Vec::new() };
        let graph = ParametricGraph::new(&d);
        samples(count, |x| graph.at(x))
    }
}

#[cfg(test)]
mod tests {
    use serde_json::{Value, json};

    use super::*;

    #[test]
    fn a_point_curve_passes_through_its_points_and_rises_between_them() {
        let points = [(0.0, 0.1), (0.25, 0.14), (0.5, 0.5), (1.0, 0.9)];
        let curve = point_curve(points.iter().map(|&(x, y)| Position { x, y }).collect(), 101);
        assert_eq!(curve.len(), 101);
        for (x, y) in points {
            assert!((curve[(x * 100.0) as usize] - y).abs() < 1e-9, "at {x}");
        }
        assert!(curve.windows(2).all(|w| w[0] <= w[1]));
    }

    #[test]
    fn the_parametric_curve_follows_its_sliders() {
        let core = Core::demo();
        let before = core.parametric_curve(65);
        core.set_control("curve.lights".into(), 60.0).unwrap();
        let after = core.parametric_curve(65);
        assert!(after[40] > before[40] + 0.01, "{} {}", after[40], before[40]);
        assert!((after[0] - before[0]).abs() < 0.01);
    }

    /// What the eyedropper is for: the spot under it is grey afterwards.
    #[test]
    fn picking_a_spot_for_white_balance_makes_it_neutral() {
        let core = Core::demo();
        let ask = |command: &str| -> Value {
            serde_json::from_str(&core.execute(command.into(), json!({"x": 0.3, "y": 0.6}).to_string()).unwrap()).unwrap()
        };
        let spread = |sample: &Value| {
            let c: Vec<f64> = sample["rgb"].as_array().unwrap().iter().map(|v| v.as_f64().unwrap()).collect();
            c.iter().copied().fold(f64::MIN, f64::max) - c.iter().copied().fold(f64::MAX, f64::min)
        };
        let before = spread(&ask("develop.wbSample"));
        ask("develop.wbPick");
        let after = spread(&ask("develop.wbSample"));
        assert!(after < before && after < 3.0, "{before} → {after}");
    }
}
