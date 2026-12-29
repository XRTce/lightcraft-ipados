//! The people of the library: the names given to faces.

use lightcraft_engine::catalog::PhotoId;
use lightcraft_engine::develop::DevelopSettings;
use lightcraft_engine::memory;
use lightcraft_geom::Rect;

use crate::{Core, CoreError, Part, Pixels};

#[derive(Debug, Clone, uniffi::Record)]
pub struct Person {
    pub name: String,
    /// Photos they are in.
    pub photos: u32,
    /// The photo with their largest face, and where in it that is.
    pub photo: u64,
    pub face: Part,
}

#[uniffi::export]
impl Core {
    pub fn people(&self) -> Vec<Person> {
        let s = self.lock();
        let people = s.catalog.people().into_iter();
        people
            .map(|p| {
                let face = s.face_view(p.photo, p.face);
                Person {
                    name: p.name,
                    photos: p.count as u32,
                    photo: p.photo.0,
                    face: Part { x: face.x0, y: face.y0, width: face.x1 - face.x0, height: face.y1 - face.y0 },
                }
            })
            .collect()
    }

    /// A square picture around a face, at least `edge` pixels wide. `face`: the `view` box the face commands give, from the
    /// top left corner of the upright photo.
    pub fn face_picture(&self, photo: u64, face: Part, edge: u32) -> Result<Pixels, CoreError> {
        let rect = Rect { x0: face.x, y0: face.y, x1: face.x + face.width, y1: face.y + face.height };
        let job = self.lock().face_job(PhotoId(photo), rect, edge as usize).ok_or(CoreError::NoPhoto(photo))?;
        self.finish(memory::in_background(|| job.run()))
    }
}

/// A face or pet marked in a photo.
#[derive(Debug, Clone, uniffi::Record)]
pub struct FaceBox {
    /// What `photo.setRegion`, `photo.removeRegion` and `faces.setName` call it by. Changes when one before it is removed.
    pub index: u32,
    pub name: Option<String>,
    pub pet: bool,
    /// On the upright photo, uncropped.
    pub at: Part,
}

#[uniffi::export]
impl Core {
    pub fn faces(&self, photo: u64) -> Vec<FaceBox> {
        let s = self.lock();
        let regions = s.catalog.photo(PhotoId(photo)).map(|p| p.meta.regions.as_slice()).unwrap_or_default();
        let boxes = regions.iter().enumerate().filter_map(|(index, r)| {
            let kind = serde_json::to_value(&r.kind).ok()?;
            let pet = kind == "Pet";
            (pet || kind == "Face").then(|| FaceBox {
                index: index as u32,
                name: r.name.clone().filter(|n| !n.trim().is_empty()),
                pet,
                at: Part { x: r.rect.x0, y: r.rect.y0, width: r.rect.x1 - r.rect.x0, height: r.rect.y1 - r.rect.y0 },
            })
        });
        boxes.collect()
    }

    /// The upright photo without crop, turning and masks: what ``FaceBox`` lies on.
    pub fn face_photo(&self, photo: u64, long_edge: u32) -> Result<Pixels, CoreError> {
        let job = {
            let mut s = self.lock();
            let develop = &s.catalog.photo(PhotoId(photo)).ok_or(CoreError::NoPhoto(photo))?.develop;
            let mut look = DevelopSettings {
                masks: Vec::new(),
                crop: Default::default(),
                geometry: Default::default(),
                orientation: Default::default(),
                ..(**develop).clone()
            };
            look.optics.lens_profile = false;
            look.optics.distortion = 0.0;
            s.preview_job(PhotoId(photo), long_edge as usize, long_edge as usize, false, &look).ok_or(CoreError::NoPhoto(photo))?
        };
        self.finish(memory::in_background(|| job.run()))
    }
}
