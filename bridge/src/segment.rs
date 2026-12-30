//! Masks from a selection the iPad made itself (Apple's Vision framework), kept the way the engine keeps those of its
//! own model: with the photo, so every LightCraft renders them alike and needs no model for it.

use std::sync::Arc;

use lightcraft_engine::catalog::{Op, PhotoId};
use lightcraft_engine::develop::{DevelopSettings, Mask, MaskShape, SegMask};
use lightcraft_engine::memory;
use lightcraft_engine::segment::SUBJECT_PROMPT;
use lightcraft_geom::Point;
use serde_json::json;

use crate::{Core, CoreError, Pixels, Position};

/// Finer than what Vision finds, half the most the engine takes.
const SIDE: usize = 512;
/// How the engine is asked for people.
const PEOPLE: &str = "person";

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FoundKind {
    Subject,
    /// Everything but the subject.
    Background,
    People,
    /// What was tapped.
    Object,
}

/// How much of each pixel is selected, 0 to 255, row by row from the top left corner of [`Core::mask_source`]'s picture.
#[derive(Debug, Clone, uniffi::Record)]
pub struct Coverage {
    pub width: u32,
    pub height: u32,
    pub values: Vec<u8>,
}

/// Average the coverage over the cells of a square grid, as the engine's logits.
fn logits(c: &Coverage) -> Vec<f32> {
    let (w, h) = (c.width as usize, c.height as usize);
    let cells = |i: usize, size: usize| {
        let from = (i * size / SIDE).min(size - 1);
        from..((i + 1) * size).div_ceil(SIDE).clamp(from + 1, size)
    };
    let mut out = Vec::with_capacity(SIDE * SIDE);
    for y in 0..SIDE {
        for x in 0..SIDE {
            let (mut sum, mut count) = (0u32, 0u32);
            for row in cells(y, h) {
                for v in c.values.get(row * w..(row + 1) * w).into_iter().flatten().skip(cells(x, w).start).take(cells(x, w).len()) {
                    sum += u32::from(*v);
                    count += 1;
                }
            }
            let part = (sum as f32 / (count.max(1) as f32 * 255.0)).clamp(1e-6, 1.0 - 1e-6);
            out.push((part / (1.0 - part)).ln());
        }
    }
    out
}

fn segmentation(found: &Coverage) -> Result<SegMask, CoreError> {
    if found.width == 0 || found.height == 0 || found.values.len() != found.width as usize * found.height as usize {
        return Err(CoreError::Command("The selection has the wrong size.".into()));
    }
    // (half selected: what the engine takes for the edge)
    if !found.values.iter().any(|v| *v > 127) {
        return Err(CoreError::Command("Nothing was found in this photo.".into()));
    }
    Ok(SegMask::from_logits(SIDE, &logits(found)))
}

#[uniffi::export]
impl Core {
    /// The picture to look for a selection in: the photo with its tones, but without crop, masks and lens corrections, so a
    /// mask found in it stays on its content when those change.
    pub fn mask_source(&self, photo: u64, long_edge: u32) -> Result<Pixels, CoreError> {
        let id = PhotoId(photo);
        let edge = long_edge as usize;
        let job = {
            let mut s = self.lock();
            let develop = &s.catalog.photo(id).ok_or(CoreError::NoPhoto(photo))?.develop;
            let mut look = DevelopSettings { masks: Vec::new(), crop: Default::default(), geometry: Default::default(), ..(**develop).clone() };
            look.optics.lens_profile = false;
            look.optics.distortion = 0.0;
            s.preview_job(id, edge, edge, false, &look).ok_or(CoreError::NoPhoto(photo))?
        };
        self.finish(memory::in_background(|| job.run()))
    }

    /// Add a mask over what was found in the selected photo, or with `op` (`add`, `subtract`, `intersect`) a part of the
    /// selected mask. `at`: where an object was tapped, on [`Core::mask_source`]'s picture. One undo step.
    pub fn add_found_mask(
        &self,
        photo: u64,
        kind: FoundKind,
        op: Option<String>,
        at: Option<Position>,
        name: String,
        found: Coverage,
    ) -> Result<(), CoreError> {
        let seg = segmentation(&found)?;
        let mut mask = match kind {
            FoundKind::Object => {
                let p = at.unwrap_or(Position { x: 0.5, y: 0.5 });
                json!({"kind": "object", "points": [[p.x, p.y]], "seg": seg})
            }
            FoundKind::People => json!({"kind": "prompt", "text": PEOPLE, "seg": seg}),
            FoundKind::Subject | FoundKind::Background => json!({"kind": "prompt", "text": SUBJECT_PROMPT, "seg": seg}),
        };
        let inverted = kind == FoundKind::Background;
        self.change(|s| {
            // (the person can have gone on to another photo while Vision was looking)
            if s.active() != Some(PhotoId(photo)) {
                return (Err(CoreError::Command("Another photo is open now, so no mask was added.".into())), None);
            }
            let done = if let Some(op) = op {
                mask["op"] = json!(op);
                mask["invert"] = json!(inverted);
                s.execute("mask.addComponent", &mask)
            } else {
                mask["name"] = json!(name);
                let added = s.execute("mask.add", &mask);
                if inverted && added.is_ok() {
                    let done = s.execute("mask.component", &json!({"component": 0, "action": "invert"}));
                    if done.is_ok() {
                        s.merge_undo(2, "Add Mask");
                    }
                    done
                } else {
                    added
                }
            };
            (done.map(drop).map_err(|e| CoreError::Command(e.to_string())), None)
        })
    }

    /// Another selection for the object that is component `component` of mask `mask`: `points` lie on it and `exclude` do not, on
    /// [`Core::mask_source`]'s picture. The rest of the mask stays. One undo step.
    pub fn correct_found_object(
        &self,
        photo: u64,
        mask: u32,
        component: u32,
        points: Vec<Position>,
        exclude: Vec<Position>,
        found: Coverage,
    ) -> Result<(), CoreError> {
        let new = segmentation(&found)?;
        let on = |p: Vec<Position>| p.into_iter().map(|p| Point::new(p.x, p.y)).collect();
        self.change(|s| {
            if s.active() != Some(PhotoId(photo)) {
                return (Err(CoreError::Command("Another photo is open now, so the mask was not changed.".into())), None);
            }
            let shape = s.develop_of(PhotoId(photo)).and_then(|d| {
                let shape = &d.masks.iter().find(|m| m.id == mask)?.components.get(component as usize)?.shape;
                let MaskShape::Object { edge, .. } = shape else { return None };
                Some(MaskShape::Object { hint: on(points), exclude: on(exclude), seg: Some(new), detail: Vec::new(), edge: *edge })
            });
            let Some(shape) = shape else { return (Err(CoreError::Command("The mask is gone.".into())), None) };
            let done = s.execute("mask.update", &json!({"id": mask, "component": component, "shape": shape}));
            (done.map(drop).map_err(|e| CoreError::Command(e.to_string())), None)
        })
    }

    /// Put a copy of mask `mask` of photo `from` on the photos `to`, beside the masks they have. One undo step. Returns how
    /// many got it. What was found in the photo (`seg`) is not looked for again: it stays in the same place.
    pub fn copy_mask(&self, from: u64, mask: u32, to: Vec<u64>) -> Result<u32, CoreError> {
        self.change(|s| {
            let copy = s.catalog.photo(PhotoId(from)).and_then(|p| p.develop.masks.iter().find(|m| m.id == mask).cloned());
            let Some(copy) = copy else { return (Err(CoreError::Command("The mask is gone.".into())), None) };
            let ops: Vec<Op> = to
                .iter()
                .filter(|id| **id != from)
                .filter_map(|id| s.catalog.photo(PhotoId(*id)))
                .map(|photo| {
                    let mut settings = photo.develop.clone();
                    let edits = Arc::make_mut(&mut settings);
                    let id = edits.next_mask_id();
                    edits.masks.push(Mask { id, ..copy.clone() });
                    Op::SetDevelop { id: photo.id, settings, label: "Copy Mask".into(), edited: photo.edited.clone() }
                })
                .collect();
            let count = ops.len() as u32;
            let done = if ops.is_empty() { Ok(()) } else { s.commit("Copy Mask", Op::Batch { ops }).map(drop) };
            (done.map(|()| count).map_err(|e| CoreError::Command(e.to_string())), None)
        })
    }
}
