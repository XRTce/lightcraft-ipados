//! The loupe's pictures for the app's Metal layer: a texture of the engine's own device where it rendered on the GPU, so
//! the pixels never pass through host memory, else the pixels where they are, to be uploaded once.
//!
//! A GPU texture is handed over only when the device has finished it: the app reads it from a command queue of its own.

use std::sync::{Arc, OnceLock};

use lightcraft_engine::gpu::{self, wgpu};
use lightcraft_engine::pipeline::DeepSamples;

use crate::look::Look;
use crate::view::{Part, Render, ViewRequest};
use crate::{Core, CoreError, Pixels};

type Device = (wgpu::Device, wgpu::Queue);

/// The device whose textures the app can draw. `None` where Metal or a suitable GPU is missing: then all is pixels.
static DEVICE: OnceLock<Option<Device>> = OnceLock::new();

/// Give the engine a device to render on whose textures we may use. Once per process, before the first render.
pub(crate) fn offer_device() {
    DEVICE.get_or_init(|| {
        if !cfg!(target_vendor = "apple") || gpu::env_off_reason().is_some() {
            return None;
        }
        let device = create_device();
        if let Some((device, queue, info)) = device.clone() {
            gpu::offer_window_device(device, queue, info, || ());
            // (its kernels take a second to build; until then the CPU renders)
            gpu::warm_up();
        }
        device.map(|(device, queue, _)| (device, queue))
    });
}

fn create_device() -> Option<(wgpu::Device, wgpu::Queue, wgpu::AdapterInfo)> {
    let mut desc = wgpu::InstanceDescriptor::new_without_display_handle();
    desc.backends = wgpu::Backends::METAL;
    let adapter = gpu::backend::pick_adapter(&wgpu::Instance::new(desc), wgpu::Backends::METAL).ok()?;
    let limits = wgpu::DeviceDescriptor { label: Some("loupe"), required_limits: adapter.limits(), ..Default::default() };
    let (device, queue) = ready(adapter.request_device(&limits))?.ok()?;
    Some((device, queue, adapter.get_info()))
}

/// wgpu's Metal futures are done when they are made.
fn ready<T>(future: impl Future<Output = T>) -> Option<T> {
    let mut context = std::task::Context::from_waker(std::task::Waker::noop());
    match std::pin::pin!(future).poll(&mut context) {
        std::task::Poll::Ready(value) => Some(value),
        std::task::Poll::Pending => None,
    }
}

enum Content {
    Texture(wgpu::Texture),
    Rgba8(Vec<[u8; 4]>),
    HalfFloat(Vec<[u16; 4]>),
}

/// Where a frame's picture is. All three stay valid as long as the [`Frame`] lives.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FrameSource {
    /// An `MTLTexture` of the system's default device, `rgba8Unorm`, Display P3.
    Texture { object: u64 },
    /// Rows of `width` × 4 bytes, Display P3.
    Rgba8 { address: u64 },
    /// Rows of `width` × 8 bytes, half floats, linear Display P3: 1 is the white of an SDR picture, above it is HDR.
    HalfFloat { address: u64 },
}

/// One rendered picture, for the screen.
#[derive(uniffi::Object)]
pub struct Frame {
    width: u32,
    height: u32,
    content: Content,
}

#[derive(Clone, uniffi::Record)]
pub struct ViewFrame {
    pub frame: Arc<Frame>,
    /// As in [`crate::RenderedView`].
    pub histogram: Vec<f32>,
    /// The part this really is: the one asked for, widened to whole pixels.
    pub part: Option<Part>,
    /// As in [`Core::view_key`], of what this really shows.
    pub key: u64,
}

#[uniffi::export]
impl Frame {
    pub fn width(&self) -> u32 {
        self.width
    }

    pub fn height(&self) -> u32 {
        self.height
    }

    pub fn source(&self) -> FrameSource {
        match &self.content {
            Content::Texture(texture) => FrameSource::Texture { object: metal_object(texture).unwrap_or(0) },
            Content::Rgba8(pixels) => FrameSource::Rgba8 { address: pixels.as_ptr().expose_provenance() as u64 },
            Content::HalfFloat(pixels) => FrameSource::HalfFloat { address: pixels.as_ptr().expose_provenance() as u64 },
        }
    }

    /// A copy as 8-bit pixels, Display P3, for what is not drawn by Metal. Waits for the GPU.
    pub fn pixels(&self) -> Result<Pixels, CoreError> {
        let rgba = match &self.content {
            Content::Rgba8(pixels) => pixels.as_flattened().to_vec(),
            Content::Texture(texture) => {
                let (device, queue) = DEVICE.get().and_then(Option::as_ref).ok_or_else(|| CoreError::Render("the GPU is gone".into()))?;
                let image = gpu::read_texture(device, queue, texture, self.width as usize, self.height as usize).map_err(CoreError::Render)?;
                image.data.into_flattened()
            }
            Content::HalfFloat(_) => return Err(CoreError::Render("an HDR picture has no 8-bit pixels".into())),
        };
        Ok(Pixels { width: self.width, height: self.height, rgba })
    }
}

#[cfg(target_vendor = "apple")]
#[allow(unsafe_code)]
fn metal_object(texture: &wgpu::Texture) -> Option<u64> {
    // SAFETY: the handle is only read here and neither destroyed nor written to; the app retains the object before it uses it.
    let raw = unsafe { texture.as_hal::<wgpu::hal::api::Metal>() }?;
    Some(std::ptr::from_ref(raw.raw_handle()).cast::<()>().expose_provenance() as u64)
}

#[cfg(not(target_vendor = "apple"))]
fn metal_object(_: &wgpu::Texture) -> Option<u64> {
    None
}

/// The nearest half float of `v`, which is not negative. Too large becomes the largest.
fn half(v: f32) -> u16 {
    if v.is_nan() || v <= 0.0 {
        return 0;
    }
    let bits = v.min(65504.0).to_bits();
    let exponent = (bits >> 23) as i32 - 127 + 15;
    let mantissa = bits & 0x7f_ffff;
    // (rounding up into the next exponent is what the carry does by itself)
    if exponent > 0 {
        ((((exponent as u32) << 23 | mantissa) + 0x1000) >> 13).min(0x7bff) as u16
    } else if exponent > -11 {
        let shift = (14 - exponent) as u32;
        (((mantissa | 0x80_0000) + (1 << (shift - 1))) >> shift) as u16
    } else {
        0
    }
}

#[uniffi::export]
impl Core {
    /// [`Core::view`] for the screen. `hdr`: what an HDR edit has above white too, unless an overlay lies over it.
    pub fn frame(&self, request: ViewRequest, hdr: bool) -> Result<ViewFrame, CoreError> {
        on_screen(self.render(&request, true, hdr)?)
    }

    /// [`Core::try_look`] for the screen, as fast as [`Core::frame`]. `draft`: faster, while its amount is dragged.
    pub fn look_frame(&self, photo: u64, look: Look, max_width: u32, max_height: u32, draft: bool) -> Result<ViewFrame, CoreError> {
        let job = self.look_job(photo, look, max_width, max_height)?;
        on_screen(self.render_look(job, draft)?)
    }
}

/// Hand a picture to the app where it is.
fn on_screen(result: Render) -> Result<ViewFrame, CoreError> {
    let (histogram, part, key) = (result.histogram, result.part, result.key);
    let (width, height, content) = if let Some(frame) = result.frame {
        // (another queue of the device reads it next, which does not wait for this one)
        if let Some((device, _)) = DEVICE.get().and_then(Option::as_ref) {
            device.poll(wgpu::PollType::wait_indefinitely()).map_err(|e| CoreError::Render(e.to_string()))?;
        }
        if metal_object(&frame.texture).is_none() {
            return Err(CoreError::Render("the GPU's picture is not Metal's".into()));
        }
        (frame.width, frame.height, Content::Texture(frame.texture))
    } else if let Some((deep, DeepSamples::F32(samples))) = result.rendered.deep.map(|d| ((d.width, d.height), d.samples)) {
        let (one, width) = (half(1.0), deep.0.max(1));
        let samples = samples.as_chunks::<3>().0;
        let mut halves = vec![[one; 4]; samples.len()];
        lightcraft_raster::par_rows(&mut halves, width, |y, row| {
            for (to, p) in row.iter_mut().zip(samples.get(y * width..).unwrap_or_default()) {
                *to = [half(p[0]), half(p[1]), half(p[2]), one];
            }
        });
        (deep.0, deep.1, Content::HalfFloat(halves))
    } else {
        let image = result.rendered.image;
        (image.width, image.height, Content::Rgba8(image.data))
    };
    Ok(ViewFrame { frame: Arc::new(Frame { width: width as u32, height: height as u32, content }), histogram, part, key })
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;
    use crate::view::Overlay;

    fn open() -> (Arc<Core>, ViewRequest) {
        let core = Core::demo();
        let photo = core.grid()[0].id;
        core.execute("library.select".into(), json!({"ids": [photo]}).to_string()).unwrap();
        core.execute("develop.set".into(), json!({"control": "light.exposure", "value": 1.0}).to_string()).unwrap();
        gpu::wait_warm_up(std::time::Duration::from_secs(60));
        let request = ViewRequest {
            photo,
            max_width: 500,
            max_height: 400,
            draft: false,
            cropped: true,
            before: false,
            overlay: Overlay::None,
            part: None,
            proof: None,
        };
        (core, request)
    }

    /// What Metal draws is what the pixels path gives, in the same colour space, whole or in part, draft or not.
    #[test]
    fn a_frame_shows_what_the_view_shows() {
        let (core, request) = open();
        let part = Some(Part { x: 0.25, y: 0.5, width: 0.3, height: 0.25 });
        let cases = [
            request.clone(),
            ViewRequest { draft: true, ..request.clone() },
            ViewRequest { part, max_width: 2000, max_height: 1600, ..request.clone() },
            ViewRequest { overlay: Overlay::Clipping, ..request },
        ];
        for request in cases {
            let view = core.view(request.clone()).unwrap();
            let shown = core.frame(request.clone(), false).unwrap();
            let pixels = shown.frame.pixels().unwrap();
            assert_eq!((pixels.width, pixels.height), (view.pixels.width, view.pixels.height));
            let far = view.pixels.rgba.iter().zip(&pixels.rgba).filter(|(a, b)| a.abs_diff(**b) > 3).count();
            assert!(far * 200 < pixels.rgba.len(), "{far} of {} values differ in {request:?}", pixels.rgba.len());
            assert_eq!(view.histogram.is_empty(), shown.histogram.is_empty());
            if let (Some(asked), Some(got)) = (request.part, shown.part) {
                assert!(got.x <= asked.x && got.x + got.width >= asked.x + asked.width && got.width < asked.width + 0.01);
            }
            // On a Mac with a GPU the plain views really are textures: that is what saves the copies.
            if gpu::on_window_device() && matches!(request.overlay, Overlay::None) {
                assert!(matches!(shown.frame.source(), FrameSource::Texture { object } if object != 0));
            }
        }
    }

    /// An HDR edit goes above white on the screen; an ordinary one has nothing there and stays 8-bit.
    #[test]
    fn an_hdr_edit_has_more_than_white() {
        let (core, request) = open();
        assert!(!matches!(core.frame(request.clone(), true).unwrap().frame.source(), FrameSource::HalfFloat { .. }));
        core.execute("develop.hdr".into(), json!({"enabled": true}).to_string()).unwrap();
        core.execute("develop.set".into(), json!({"control": "light.exposure", "value": 3.0}).to_string()).unwrap();
        let shown = core.frame(request.clone(), true).unwrap().frame;
        let Content::HalfFloat(pixels) = &shown.content else { panic!("not HDR") };
        assert!(pixels.iter().any(|p| p[1] > half(1.5)));
        assert_eq!(pixels.len(), (shown.width * shown.height) as usize);
        let tinted = core.frame(ViewRequest { overlay: Overlay::Clipping, ..request }, true).unwrap().frame;
        assert!(!matches!(tinted.content, Content::HalfFloat(_)), "overlays are 8-bit");
    }

    #[test]
    fn half_floats_are_the_nearest() {
        for (v, h) in [(0.0, 0), (1.0, 0x3c00), (0.5, 0x3800), (2.0, 0x4000), (65504.0, 0x7bff), (1e9, 0x7bff), (6.0e-8, 1), (-1.0, 0), (f32::NAN, 0)]
        {
            assert_eq!(half(v), h, "{v}");
        }
        let mut last = 0;
        for i in 0..20_000 {
            let h = half(i as f32 / 5_000.0);
            assert!(h >= last);
            last = h;
        }
        assert_eq!(half(1.0 + 0.75 / 1024.0), 0x3c01);
    }
}
