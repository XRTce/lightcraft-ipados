//! Soft proof: how a photo would look in another colour space or on a printer's paper. The engine has no command for it,
//! because it is a way to look at a photo and no edit.

use lightcraft_engine::pipeline::{OutputSpace, Proof};
use lightcraft_engine::proof::{self, ProofIntent};

use crate::{Core, CoreError};

/// What [`crate::ViewRequest`] proofs against.
#[derive(Debug, Clone, uniffi::Record)]
pub struct SoftProof {
    /// `srgb`, `displayP3`, `adobeRgb`, `proPhoto` or `rec2020`.
    pub space: String,
    /// A printer's profile instead of `space`, from [`Core::load_proof_profile`]; 0: none.
    pub profile: u64,
    /// Paint red what `space` or the printer cannot hold.
    pub warns_output: bool,
    /// Paint blue what the iPad's screen cannot show.
    pub warns_screen: bool,
}

impl SoftProof {
    pub(crate) fn for_engine(&self) -> Result<Proof, CoreError> {
        let space = OutputSpace::parse(&self.space).ok_or_else(|| CoreError::Render(format!("unknown color space {:?}", self.space)))?;
        Ok(Proof { space, dest_warning: self.warns_output, display_warning: self.warns_screen, profile: self.profile })
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct ProofProfile {
    pub id: u64,
    /// As the profile calls itself.
    pub name: String,
}

#[uniffi::export]
impl Core {
    /// Read the ICC profile of a printer and paper. `relative`: keep the colours it can print and clip the rest, instead of
    /// moving all closer together. `paper`: show also the paper's white and the ink's black.
    pub fn load_proof_profile(&self, path: String, relative: bool, paper: bool) -> Result<ProofProfile, CoreError> {
        let intent = if relative { ProofIntent::Relative } else { ProofIntent::Perceptual };
        // (needs no library, so nothing is locked)
        proof::load(&path, intent, paper).map(|p| ProofProfile { id: p.id, name: p.name }).map_err(CoreError::Command)
    }
}

#[cfg(test)]
mod tests {
    use lightcraft_codecs::{NamedSpace, icc};

    use super::*;
    use crate::{Overlay, ViewRequest};

    #[test]
    fn a_proof_changes_the_view_and_never_the_photo() {
        let core = Core::demo();
        let photo = core.grid()[0].id;
        core.execute("library.select".into(), format!(r#"{{"ids": [{photo}]}}"#)).unwrap();
        core.set_control("color.saturation".into(), 100.0).unwrap();
        let shown = |proof: Option<SoftProof>| {
            let request = ViewRequest {
                photo,
                max_width: 200,
                max_height: 200,
                draft: false,
                cropped: true,
                before: false,
                overlay: Overlay::None,
                part: None,
                proof,
            };
            core.view(request).map(|v| v.pixels.rgba)
        };
        let proof = |space: &str, warns| SoftProof { space: space.into(), profile: 0, warns_output: warns, warns_screen: false };
        let plain = shown(None).unwrap();
        let red = |p: &[u8]| p.chunks(4).filter(|c| c[0] > 230 && c[1] < 60 && c[2] < 60).count();
        let marked = shown(Some(proof("srgb", true))).unwrap();
        assert!(red(&marked) > red(&plain), "{} {}", red(&marked), red(&plain));
        assert_ne!(shown(Some(proof("srgb", false))).unwrap(), plain);
        assert_eq!(shown(None).unwrap(), plain);
        assert!(shown(Some(proof("nowhere", false))).is_err());

        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("paper.icc");
        std::fs::write(&file, icc::write_named(NamedSpace::Srgb)).unwrap();
        let load = |path: &std::path::Path| core.load_proof_profile(path.to_string_lossy().into_owned(), true, false);
        let printer = load(&file).unwrap();
        assert!(!printer.name.is_empty());
        assert_ne!(shown(Some(SoftProof { profile: printer.id, ..proof("displayP3", false) })).unwrap(), plain);
        assert!(load(&dir.path().join("gone.icc")).is_err());
    }
}
