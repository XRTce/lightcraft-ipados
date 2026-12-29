//! What a card holds, told from names, sizes and dates alone, so choosing can begin at once. Which files the library
//! has already is a good guess here; the import compares the contents of what was chosen.

use std::collections::{HashMap, HashSet};
use std::path::Path;
use std::time::{SystemTime, UNIX_EPOCH};

use lightcraft_engine::Session;
use lightcraft_engine::catalog::{MediaKind, Source};
use lightcraft_engine::import::{ImportCandidate, is_supported, local_civil, local_instant};

use crate::import::{Candidate, CandidateState};

/// The engine's formats that are no raws.
const PICTURES: [&str; 14] = ["jpg", "jpeg", "png", "tif", "tiff", "webp", "psd", "psb", "jxl", "gif", "bmp", "heic", "heif", "avif"];

/// Clocks of the same shot differ by a time zone or summer time at most.
const SAME_DAY: u64 = 24 * 3600;

/// A file as a folder or a camera lists it.
#[derive(Debug, Clone, uniffi::Record)]
pub struct ListedFile {
    /// Where it is, or for a camera any text that names it.
    pub path: String,
    pub bytes: u64,
    /// `YYYY-MM-DDThh:mm:ss`, local time.
    pub taken: Option<String>,
}

/// Whether an import takes files of this name: photos and videos, not the camera's own files beside them.
#[uniffi::export]
pub fn can_import(name: String) -> bool {
    let file = Path::new(&name);
    is_supported(file) || crate::videos::is_video(file)
}

/// The date of a file, as `ListedFile.taken`.
pub(crate) fn date(modified: SystemTime) -> Option<String> {
    Some(local_civil(i64::try_from(modified.duration_since(UNIX_EPOCH).ok()?.as_secs()).ok()?))
}

struct Has {
    id: u64,
    taken: Option<String>,
}

/// The library's photos and videos, to look up files of a card in.
#[derive(Default)]
pub(crate) struct Library {
    by_name: HashMap<(String, u64), Vec<Has>>,
    /// With their names.
    by_date: HashMap<(String, u64), Vec<(u64, String)>>,
    by_path: HashMap<(String, u64), u64>,
    /// How many photos have a size.
    sizes: HashMap<u64, usize>,
}

impl Library {
    pub(crate) fn of(s: &Session, files: &[ListedFile]) -> Self {
        let sizes: HashSet<u64> = files.iter().map(|f| f.bytes).collect();
        let paths: HashSet<&str> = files.iter().map(|f| f.path.as_str()).collect();
        let mut library = Self::default();
        for p in s.catalog.photos().filter(|p| p.in_library() && p.copy_of.is_none()) {
            if let Source::File { path } = &p.source
                && paths.contains(path.as_str())
            {
                library.by_path.insert((path.clone(), p.file_size), p.id.0);
            }
            if sizes.contains(&p.file_size) {
                *library.sizes.entry(p.file_size).or_default() += 1;
                library.by_name.entry((p.file_name.to_lowercase(), p.file_size)).or_default().push(Has { id: p.id.0, taken: p.captured.clone() });
                if let Some(taken) = &p.captured {
                    library.by_date.entry((second(taken).to_owned(), p.file_size)).or_default().push((p.id.0, p.file_name.clone()));
                }
            }
        }
        library
    }

    /// The photo that `file` seems to be. In doubt there is none: a known photo offered again does no harm, but a card may
    /// be erased because all on it seemed known. `twins`: how many files of the list have its size and second; `alone`: no
    /// other has its size.
    fn find(&self, file: &ListedFile, twins: usize, alone: bool) -> Option<u64> {
        if let Some(id) = self.by_path.get(&(file.path.clone(), file.bytes)) {
            return Some(*id);
        }
        // Cameras count from the start again, and some write every raw at the same size: the day must agree too. Without
        // a date the size has to be one of a kind.
        let alone = alone && self.sizes.get(&file.bytes) == Some(&1);
        let name = name(&file.path);
        let named = self.by_name.get(&(name.to_lowercase(), file.bytes)).into_iter().flatten();
        if let Some(has) = named.into_iter().find(|h| same_day(h.taken.as_deref(), file.taken.as_deref()).unwrap_or(alone)) {
            return Some(has.id);
        }
        // Renamed by an earlier import. (One that is still named the way this camera does is another shot: of a burst, or
        // of a second camera.) Of a burst within one second either all are there, or it is not known which.
        let same = self.by_date.get(&(second(file.taken.as_deref()?).to_owned(), file.bytes))?;
        let mut renamed = same.iter().filter(|(_, n)| pattern(n) != pattern(&name)).map(|(id, _)| *id);
        let first = renamed.next()?;
        (1 + renamed.count() >= twins).then_some(first)
    }
}

/// How a file is named, whatever its number.
fn pattern(name: &str) -> String {
    name.to_lowercase().chars().map(|c| if c.is_ascii_digit() { '0' } else { c }).collect()
}

fn second(taken: &str) -> &str {
    taken.get(..19).unwrap_or(taken)
}

/// `None`: one of them has no date.
fn same_day(a: Option<&str>, b: Option<&str>) -> Option<bool> {
    let at = |taken: Option<&str>| taken.and_then(|t| local_instant(second(t)));
    Some(at(a)?.abs_diff(at(b)?) <= SAME_DAY)
}

fn name(path: &str) -> String {
    Path::new(path).file_name().unwrap_or_default().to_string_lossy().into_owned()
}

/// `files` as an import offers them. Nothing is read.
pub(crate) fn candidates(files: &[ListedFile], library: &Library) -> Vec<Candidate> {
    let mut twins: HashMap<(&str, u64), usize> = HashMap::new();
    let mut sizes: HashMap<u64, usize> = HashMap::new();
    for file in files {
        *sizes.entry(file.bytes).or_default() += 1;
        if let Some(taken) = &file.taken {
            *twins.entry((second(taken), file.bytes)).or_default() += 1;
        }
    }
    let offer = |file: &ListedFile| {
        let extension = Path::new(&file.path).extension().unwrap_or_default().to_string_lossy().to_lowercase();
        let video = crate::videos::is_video(Path::new(&file.path));
        let twins = file.taken.as_ref().and_then(|t| twins.get(&(second(t), file.bytes))).copied().unwrap_or(1);
        Candidate {
            path: file.path.clone(),
            name: name(&file.path),
            format: extension.to_uppercase(),
            raw: !video && !PICTURES.contains(&extension.as_str()),
            video,
            width: 0,
            height: 0,
            bytes: file.bytes,
            captured: file.taken.clone(),
            state: match library.find(file, twins, sizes.get(&file.bytes) == Some(&1)) {
                Some(id) => CandidateState::Duplicate { existing: Some(id) },
                None => CandidateState::New,
            },
        }
    };
    files.iter().map(offer).collect()
}

/// What the engine needs to make a picture of a file it has not read.
pub(crate) fn unread(c: &Candidate) -> ImportCandidate {
    ImportCandidate {
        path: c.path.clone(),
        name: c.name.clone(),
        format: c.format.clone(),
        kind: if c.raw { MediaKind::Raw } else { MediaKind::Image },
        file_size: c.bytes,
        ..Default::default()
    }
}
