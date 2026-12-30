//! The photos the person probably goes to next, decoded before they do.

use lightcraft_engine::catalog::PhotoId;
use lightcraft_engine::memory;
use lightcraft_engine::prep::{Mode, NeighbourCost, NeighbourPlan, Scope, marked};

use crate::{Core, recycle};

#[uniffi::export]
impl Core {
    /// Decode the photos after `photo` (before it with `backward`), so that they open at once for editing: as many as the
    /// library's preparation settings say (`prefs.backgroundPrep`) and `available_memory` (bytes, 0: not known) allows. For a
    /// view of `max_width` x `max_height`, and no more than `most`. Blocks; stops when another photo becomes the active one.
    /// Returns those that are ready.
    pub fn prepare_ahead(&self, photo: u64, backward: bool, most: u32, max_width: u32, max_height: u32, available_memory: u64) -> Vec<u64> {
        let (w, h) = (max_width.max(1) as usize, max_height.max(1) as usize);
        let photos = {
            let mut s = self.lock();
            let settings = s.prep_settings();
            let (_, ids) = s.visible_shared();
            let Some(at) = ids.iter().position(|id| id.0 == photo) else { return vec![] };
            let next: Box<dyn Iterator<Item = &PhotoId>> = if backward { Box::new(ids[..at].iter().rev()) } else { Box::new(ids[at + 1..].iter()) };
            let near: Vec<_> = next
                .take(settings.ahead(Mode::Develop).min(most as usize))
                .filter_map(|id| s.catalog.photo(*id))
                .filter(|p| !p.is_video() && (settings.scope(Mode::Develop) != Scope::Marked || marked(&s, p.id)))
                .map(|p| (p.id, NeighbourCost::of(p, false, None)))
                .collect();
            let room = memory::neighbour_room(memory::budget() as u64, (available_memory > 0).then_some(available_memory), 0);
            let costs: Vec<_> = near.iter().map(|n| n.1).collect();
            NeighbourPlan::new(&costs, room).decode.into_iter().map(|i| near[i].0).collect::<Vec<_>>()
        };
        let mut ready = vec![];
        for id in photos {
            let job = {
                let mut s = self.lock();
                if s.active() != Some(PhotoId(photo)) {
                    break;
                }
                s.neighbour_job(id, w, h, true, true)
            };
            let Some(job) = job else { continue };
            // (a photo that cannot be read says so when it is opened)
            if self.finish(memory::in_background(|| job.run())).is_ok() {
                ready.push(id.0);
            }
        }
        ready
    }

    /// How much memory the engine's caches may take: a quarter of what the app may use, as on the desktop. The engine cannot
    /// find that out on iPadOS and would always take its maximum.
    pub fn set_memory_limit(&self, bytes: u64) {
        let budget = (bytes / 4).clamp(64 << 20, 1536 << 20);
        self.lock().set_memory_budget(budget as usize);
        recycle(bytes);
    }
}
