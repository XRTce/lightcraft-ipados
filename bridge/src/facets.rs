//! What the library's photos have in common, for filters that are chosen from a list instead of typed.

use std::collections::BTreeMap;

use lightcraft_engine::catalog::Photo;

use crate::{Core, CoreError};

/// One value of a filter and how many photos of the library have it.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FacetValue {
    pub value: String,
    pub photos: u32,
}

#[uniffi::export]
impl Core {
    /// The values of `field` in the library, most frequent first. `field` is one of `library.filter`'s: `camera`, `lens`, `person`,
    /// `filmStock`, `filmCamera` or `filmLens`.
    pub fn facet_values(&self, field: String) -> Result<Vec<FacetValue>, CoreError> {
        let of: fn(&Photo) -> &str = match field.as_str() {
            "camera" => |p| &p.meta.camera,
            "lens" => |p| &p.meta.lens,
            "filmStock" => |p| &p.meta.film_stock,
            "filmCamera" => |p| &p.meta.film_camera,
            "filmLens" => |p| &p.meta.film_lens,
            "person" => return Ok(self.people().into_iter().map(|p| FacetValue { value: p.name, photos: p.photos }).collect()),
            _ => return Err(CoreError::Command(format!("no list of values for `{field}`"))),
        };
        let s = self.lock();
        // (the filter ignores case, so names that differ only in it are one value)
        let mut found: BTreeMap<String, (String, u32)> = BTreeMap::new();
        for photo in s.catalog.photos().filter(|p| p.in_library()) {
            let value = of(photo).trim();
            if !value.is_empty() {
                found.entry(value.to_lowercase()).or_insert_with(|| (value.to_owned(), 0)).1 += 1;
            }
        }
        let mut values: Vec<_> = found.into_values().map(|(value, photos)| FacetValue { value, photos }).collect();
        values.sort_by_key(|v| std::cmp::Reverse(v.photos));
        Ok(values)
    }
}
