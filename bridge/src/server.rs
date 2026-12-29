//! A self-hosted photo server (Immich). The app keeps the address and the key, in the Keychain, and hands them in: the
//! engine's own list of servers writes keys to a file, so its `immich.*` commands are not used here.

use std::fs::File;
use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::Ordering;

use lightcraft_engine::activity::Cancel;
use lightcraft_immich::{Asset, Client, Error, SearchQuery};
use serde_json::json;

use crate::{Core, CoreError, ImportFailure, ImportSummary};

const PAGE: u32 = 100;

#[derive(Debug, thiserror::Error, uniffi::Error)]
#[uniffi(flat_error)]
pub enum ServerError {
    /// Wrong, expired or not allowed to do this.
    #[error("The server did not accept the API key. Create one on the server, under Account Settings, API Keys.")]
    KeyRejected,
    #[error("{0}")]
    Failed(String),
}

impl From<Error> for ServerError {
    fn from(e: Error) -> Self {
        match e {
            Error::Unauthorized => Self::KeyRejected,
            e => Self::Failed(e.to_string()),
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct ServerAlbum {
    pub id: String,
    pub name: String,
    pub photos: u32,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct ServerPhoto {
    pub id: String,
    pub name: String,
    pub captured: Option<String>,
    pub favorite: bool,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct ServerPage {
    pub photos: Vec<ServerPhoto>,
    pub more: bool,
}

#[derive(uniffi::Object)]
pub struct PhotoServer {
    address: String,
    key: String,
    client: Client,
}

impl PhotoServer {
    fn client(address: &str, key: &str) -> Result<Client, ServerError> {
        Ok(Client::new(address, key, Default::default())?)
    }
}

#[uniffi::export]
impl PhotoServer {
    #[uniffi::constructor]
    pub fn new(address: String, key: String) -> Result<Arc<Self>, ServerError> {
        let client = Self::client(&address, &key)?;
        Ok(Arc::new(Self { address, key, client }))
    }

    /// Is it there, and does it take the key? The server's version.
    pub fn check(&self) -> Result<String, ServerError> {
        self.client.ping()?;
        let version = self.client.version()?;
        self.client.albums()?;
        Ok(version.to_string())
    }

    pub fn albums(&self) -> Result<Vec<ServerAlbum>, ServerError> {
        Ok(self.client.albums()?.into_iter().map(|a| ServerAlbum { id: a.id, name: a.album_name, photos: a.asset_count }).collect())
    }

    /// Photos of an album, or of the whole server, newest first. `page` counts from 1.
    pub fn photos(&self, album: Option<String>, page: u32) -> Result<ServerPage, ServerError> {
        let query =
            SearchQuery { album_ids: album.into_iter().collect(), asset_type: Some("IMAGE".into()), page, page_size: PAGE, ..Default::default() };
        let found = self.client.search(&query)?;
        let photo = |a: Asset| ServerPhoto { id: a.id, name: a.original_file_name, captured: a.file_created_at, favorite: a.is_favorite };
        Ok(ServerPage { photos: found.items.into_iter().filter(Asset::is_image).map(photo).collect(), more: found.maybe_more })
    }

    /// An encoded picture (JPEG or WebP).
    pub fn thumbnail(&self, id: String) -> Result<Vec<u8>, ServerError> {
        let mut bytes = Vec::new();
        self.client.thumbnail(&id, "thumbnail", &mut bytes, |_| {})?;
        Ok(bytes)
    }
}

/// A file name a server gave, safe to use in a folder of ours.
fn safe_name(name: &str) -> String {
    let name: String = name.chars().map(|c| if c == '/' || c == '\\' || c == ':' || c.is_control() { '_' } else { c }).take(120).collect();
    if name.trim_matches(['.', ' ']).is_empty() { "photo".into() } else { name }
}

/// Removes the downloads, whatever happened.
struct Downloads(PathBuf);
impl Drop for Downloads {
    fn drop(&mut self) {
        // (in the system's temporary folder, which it empties itself)
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

#[uniffi::export]
impl Core {
    /// Download originals and import them, as one undo step. What arrived before a cancel or a lost connection is imported,
    /// the rest told. Takes a while, so give it a thread of its own; cancel it through its task.
    pub fn import_from_server(&self, server: Arc<PhotoServer>, photos: Vec<ServerPhoto>, album: Option<String>) -> Result<ImportSummary, CoreError> {
        // (a client of its own: cancelling stops all transfers of a client)
        let client = PhotoServer::client(&server.address, &server.key).map_err(|e| CoreError::Command(e.to_string()))?;
        let cancel = client.cancel_flag();
        let failed = |e: std::io::Error| CoreError::Command(format!("The downloads could not be saved: {e}"));
        let mut failures = Vec::new();
        let mut paths = Vec::new();
        let mut stopped = None;

        let task = self.lock().activity.start("download", "Downloading photos", Cancel::Flag(cancel.clone()));
        let folder = std::env::temp_dir().join(format!("lightcraft-server-{}-{}", std::process::id(), task.id()));
        std::fs::create_dir_all(&folder).map_err(failed)?;
        let _downloads = Downloads(folder.clone());
        for (i, photo) in photos.iter().enumerate() {
            task.progress(i as u64, photos.len() as u64);
            task.detail(&photo.name);
            // (a folder each: two photos of one name are two photos)
            let path = folder.join(i.to_string()).join(safe_name(&photo.name));
            if let Some(dir) = path.parent() {
                std::fs::create_dir_all(dir).map_err(failed)?;
            }
            let mut file = File::create(&path).map_err(failed)?;
            match client.download_original(&photo.id, &mut file, |_, _| {}) {
                Ok(_) => paths.push(path.to_string_lossy().into_owned()),
                Err(Error::Cancelled) => break,
                Err(e @ (Error::Transport(_) | Error::Unauthorized)) => {
                    stopped = Some(ServerError::from(e).to_string());
                    break;
                }
                Err(e) => failures.push(ImportFailure { path: photo.name.clone(), reason: e.to_string() }),
            }
        }
        let cancelled = cancel.load(Ordering::Relaxed);
        drop(task);

        let mut summary = if paths.is_empty() {
            ImportSummary::default()
        } else {
            // (moved: the library is on the same disk, so nothing is held twice)
            self.import_photos(json!({"paths": paths, "mode": "move", "albumName": album}).to_string(), None)?
        };
        summary.failed.extend(failures);
        summary.cancelled |= cancelled;
        summary.stopped = summary.stopped.or(stopped);
        Ok(summary)
    }
}
