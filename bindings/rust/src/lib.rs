//! Safe-ish Rust wrapper over the `blood-metal` C ABI (`libbloodmetal.dylib`).
//!
//! Opaque Metal handles are wrapped in RAII types that release themselves on drop.
//! A nonzero status becomes an [`Error`] carrying the shim's thread-local Metal
//! message. No external crates are used.
//!
//! Linking: `#[link(name = "bloodmetal")]` resolves `libbloodmetal.dylib` from the
//! search path emitted by `build.rs` (`BLOOD_METAL_LIB_DIR`, `BLOOD_METAL_LIB`, or
//! `../../capi`). `build.rs` also adds an rpath so `cargo run --example smoke`
//! works after building `capi/libbloodmetal.dylib`.

use std::fmt;

/// Status codes returned by the C ABI (see `metal/shim/metal_shim.h`).
pub const OK: i32 = 0;
pub const ERR_NO_DEVICE: i32 = 1;
pub const ERR_COMPILE: i32 = 2;
pub const ERR_API: i32 = 3;
pub const ERR_RANGE: i32 = 4;
pub const ERR_COMMAND: i32 = 5;
pub const ERR_INVALID: i32 = 6;
pub const ERR_UNSUPPORTED: i32 = 7;

/// Storage modes for buffers, textures and heaps.
pub const STORAGE_SHARED: u32 = 0;
pub const STORAGE_PRIVATE: u32 = 1;

/// Resource usage bitmask for compute encoders (`use_buffer` / `use_texture`).
pub const USAGE_READ: u32 = 1;
pub const USAGE_WRITE: u32 = 2;
pub const USAGE_SAMPLE: u32 = 4;

/// MSL language versions for `CompileOptions::set_language_version`.
pub const LANGUAGE_VERSION_3_0: u32 = 0;
pub const LANGUAGE_VERSION_3_1: u32 = 1;
pub const LANGUAGE_VERSION_3_2: u32 = 2;
pub const LANGUAGE_VERSION_4_0: u32 = 3;
pub const LANGUAGE_VERSION_4_1: u32 = 4;

/// Texture pixel formats for `Device::new_texture`.
pub const TEXTURE_FORMAT_RGBA8_UNORM: u32 = 0;
pub const TEXTURE_FORMAT_R32_FLOAT: u32 = 1;
pub const TEXTURE_FORMAT_RGBA16_FLOAT: u32 = 2;
pub const TEXTURE_FORMAT_RGBA32_FLOAT: u32 = 3;
pub const TEXTURE_FORMAT_BGRA8_UNORM: u32 = 4;
pub const TEXTURE_FORMAT_R16_FLOAT: u32 = 5;
pub const TEXTURE_FORMAT_RG16_FLOAT: u32 = 6;

/// GPU family codes for `Device::supports_family`.
pub const FAMILY_APPLE1: u32 = 0;
pub const FAMILY_APPLE2: u32 = 1;
pub const FAMILY_APPLE3: u32 = 2;
pub const FAMILY_APPLE4: u32 = 3;
pub const FAMILY_APPLE5: u32 = 4;
pub const FAMILY_APPLE6: u32 = 5;
pub const FAMILY_APPLE7: u32 = 6;
pub const FAMILY_APPLE8: u32 = 7;
pub const FAMILY_APPLE9: u32 = 8;
pub const FAMILY_APPLE10: u32 = 9;
pub const FAMILY_APPLE11: u32 = 10;
pub const FAMILY_MAC2: u32 = 11;
pub const FAMILY_COMMON1: u32 = 12;
pub const FAMILY_COMMON2: u32 = 13;
pub const FAMILY_COMMON3: u32 = 14;
pub const FAMILY_METAL3: u32 = 15;
pub const FAMILY_METAL4: u32 = 16;

/// Argument descriptor kinds / access values for 20-byte descriptor entries.
pub const ARG_KIND_POINTER: u32 = 0;
pub const ARG_KIND_TEXTURE: u32 = 1;
pub const ARG_KIND_SAMPLER: u32 = 2;
pub const ARG_ACCESS_READ_ONLY: u32 = 0;
pub const ARG_ACCESS_READ_WRITE: u32 = 1;
pub const ARG_ACCESS_WRITE_ONLY: u32 = 2;

/// Function constant type codes packed into the C ABI 16-byte records.
pub const FUNCTION_CONSTANT_BOOL: u32 = 0;
pub const FUNCTION_CONSTANT_UINT: u32 = 1;
pub const FUNCTION_CONSTANT_INT: u32 = 2;
pub const FUNCTION_CONSTANT_FLOAT: u32 = 3;

/// Compute memory barrier scope for [`Encoder::memory_barrier`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum BarrierScope {
    Buffers,
    Textures,
    BuffersAndTextures,
}

impl BarrierScope {
    pub fn bits(self) -> u32 {
        match self {
            BarrierScope::Buffers => 1,
            BarrierScope::Textures => 2,
            BarrierScope::BuffersAndTextures => 3,
        }
    }
}

/// A scalar value for an indexed Metal function constant.
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum FunctionConstantValue {
    Bool(bool),
    Uint(u32),
    Int(i32),
    Float(f32),
}

/// One indexed function constant for [`Library::new_function_with_constants`].
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct FunctionConstant {
    pub index: u32,
    pub value: FunctionConstantValue,
}

impl FunctionConstant {
    pub fn new(index: u32, value: FunctionConstantValue) -> Self {
        Self { index, value }
    }

    pub fn boolean(index: u32, value: bool) -> Self {
        Self::new(index, FunctionConstantValue::Bool(value))
    }

    pub fn uint(index: u32, value: u32) -> Self {
        Self::new(index, FunctionConstantValue::Uint(value))
    }

    pub fn int(index: u32, value: i32) -> Self {
        Self::new(index, FunctionConstantValue::Int(value))
    }

    pub fn float(index: u32, value: f32) -> Self {
        Self::new(index, FunctionConstantValue::Float(value))
    }

    /// Little-endian 16-byte record consumed by the C ABI.
    pub fn to_bytes(self) -> [u8; 16] {
        let (kind, raw) = match self.value {
            FunctionConstantValue::Bool(value) => {
                (FUNCTION_CONSTANT_BOOL, if value { 1u64 } else { 0u64 })
            }
            FunctionConstantValue::Uint(value) => (FUNCTION_CONSTANT_UINT, value as u64),
            FunctionConstantValue::Int(value) => (FUNCTION_CONSTANT_INT, (value as u32) as u64),
            FunctionConstantValue::Float(value) => {
                (FUNCTION_CONSTANT_FLOAT, value.to_bits() as u64)
            }
        };
        let mut out = [0u8; 16];
        out[0..4].copy_from_slice(&self.index.to_le_bytes());
        out[4..8].copy_from_slice(&kind.to_le_bytes());
        out[8..16].copy_from_slice(&raw.to_le_bytes());
        out
    }
}

/// One 20-byte argument descriptor entry for `Device::new_argument_encoder`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ArgumentDescriptor {
    pub kind: u32,
    pub access: u32,
    pub index: u32,
    pub array_length: u32,
    pub texture_type: u32,
}

impl ArgumentDescriptor {
    pub fn pointer(index: u32, access: u32) -> Self {
        Self {
            kind: ARG_KIND_POINTER,
            access,
            index,
            array_length: 0,
            texture_type: 0,
        }
    }

    pub fn texture(index: u32, access: u32) -> Self {
        Self {
            kind: ARG_KIND_TEXTURE,
            access,
            index,
            array_length: 0,
            texture_type: 0,
        }
    }

    pub fn sampler(index: u32, access: u32) -> Self {
        Self {
            kind: ARG_KIND_SAMPLER,
            access,
            index,
            array_length: 0,
            texture_type: 0,
        }
    }

    /// Little-endian 5 x u32 encoding consumed by the C ABI.
    pub fn to_bytes(self) -> [u8; 20] {
        let mut out = [0u8; 20];
        out[0..4].copy_from_slice(&self.kind.to_le_bytes());
        out[4..8].copy_from_slice(&self.access.to_le_bytes());
        out[8..12].copy_from_slice(&self.index.to_le_bytes());
        out[12..16].copy_from_slice(&self.array_length.to_le_bytes());
        out[16..20].copy_from_slice(&self.texture_type.to_le_bytes());
        out
    }
}

/// `MTLCommandBufferStatus` values returned by `blood_metal_cb_status`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CmdStatus {
    NotEnqueued,
    Enqueued,
    Committed,
    Scheduled,
    Completed,
    Error,
    Unknown,
}

impl CmdStatus {
    pub fn from_raw(value: i32) -> Self {
        match value {
            0 => CmdStatus::NotEnqueued,
            1 => CmdStatus::Enqueued,
            2 => CmdStatus::Committed,
            3 => CmdStatus::Scheduled,
            4 => CmdStatus::Completed,
            5 => CmdStatus::Error,
            _ => CmdStatus::Unknown,
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            CmdStatus::NotEnqueued => "NotEnqueued",
            CmdStatus::Enqueued => "Enqueued",
            CmdStatus::Committed => "Committed",
            CmdStatus::Scheduled => "Scheduled",
            CmdStatus::Completed => "Completed",
            CmdStatus::Error => "Error",
            CmdStatus::Unknown => "Unknown",
        }
    }
}

impl fmt::Display for CmdStatus {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.as_str())
    }
}

/// A failed Metal/shim call: `code` is the C ABI status, `message` is Metal's message.
#[derive(Debug, Clone)]
pub struct Error {
    pub code: i32,
    pub message: String,
}

impl Error {
    fn last(code: i32) -> Self {
        let message = last_error();
        Self {
            code,
            message: if message.is_empty() {
                "Metal call failed".to_string()
            } else {
                message
            },
        }
    }
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{} (status {})", self.message, self.code)
    }
}

impl std::error::Error for Error {}

pub type Result<T> = std::result::Result<T, Error>;

#[link(name = "bloodmetal")]
unsafe extern "C" {
    fn blood_metal_last_error(buf: *mut u8, len: usize) -> u64;

    fn blood_metal_device_default(out: *mut u64) -> i32;
    fn blood_metal_device_name(dev: u64, buf: *mut u8, len: usize) -> u64;
    fn blood_metal_device_has_unified_memory(dev: u64) -> i32;
    fn blood_metal_device_recommended_working_set(dev: u64) -> u64;

    fn blood_metal_device_new_buffer(dev: u64, len: u64, out: *mut u64) -> i32;
    fn blood_metal_device_new_queue(dev: u64, out: *mut u64) -> i32;
    fn blood_metal_device_new_library_source(
        dev: u64,
        src: *const u8,
        src_len: usize,
        out: *mut u64,
    ) -> i32;
    fn blood_metal_library_new_function(
        lib: u64,
        name: *const u8,
        name_len: usize,
        out: *mut u64,
    ) -> i32;
    #[allow(clippy::too_many_arguments)]
    fn blood_metal_library_new_function_with_constants(
        lib: u64,
        name: *const u8,
        name_len: usize,
        constants: *const u8,
        constants_len: usize,
        out: *mut u64,
    ) -> i32;
    fn blood_metal_device_new_pipeline(dev: u64, func: u64, out: *mut u64) -> i32;
    fn blood_metal_library_new_pipeline_cache(lib: u64, out: *mut u64) -> i32;
    fn blood_metal_pipeline_cache_get(
        cache: u64,
        name: *const u8,
        len: usize,
        out: *mut u64,
    ) -> i32;
    fn blood_metal_pipeline_cache_count(cache: u64) -> u64;
    fn blood_metal_pipeline_max_threads(pipe: u64) -> u64;

    fn blood_metal_buffer_length(buf: u64) -> u64;
    fn blood_metal_buffer_write(buf: u64, offset: u64, src: *const u8, len: usize) -> i32;
    fn blood_metal_buffer_read(buf: u64, offset: u64, dst: *mut u8, len: usize) -> i32;
    fn blood_metal_buffer_write_u16(buf: u64, offset: u64, src: *const u16, count: usize) -> i32;
    fn blood_metal_buffer_read_u16(buf: u64, offset: u64, dst: *mut u16, count: usize) -> i32;
    fn blood_metal_buffer_counter_value(buf: u64, out: *mut u64) -> i32;
    fn blood_metal_buffer_write_f32(
        buf: u64,
        elem_offset: u64,
        src: *const f32,
        count: usize,
    ) -> i32;
    fn blood_metal_buffer_read_f32(buf: u64, elem_offset: u64, dst: *mut f32, count: usize) -> i32;

    fn blood_metal_queue_new_command_buffer(queue: u64, out: *mut u64) -> i32;
    fn blood_metal_cb_new_compute_encoder(cb: u64, out: *mut u64) -> i32;
    fn blood_metal_encoder_set_pipeline(enc: u64, pipe: u64) -> i32;
    fn blood_metal_encoder_memory_barrier(enc: u64, scope: u32) -> i32;
    fn blood_metal_encoder_set_buffer(enc: u64, index: u64, buf: u64, offset: u64) -> i32;
    fn blood_metal_encoder_set_buffers(enc: u64, first: u64, pairs: *const u64, len: usize) -> i32;
    fn blood_metal_encoder_set_u32s(enc: u64, index: u64, src: *const u32, len: usize) -> i32;
    fn blood_metal_encoder_set_u64s(enc: u64, index: u64, src: *const u64, len: usize) -> i32;
    fn blood_metal_encoder_set_bytes(enc: u64, index: u64, src: *const u8, len: usize) -> i32;
    fn blood_metal_encoder_dispatch(
        enc: u64,
        gx: u64,
        gy: u64,
        gz: u64,
        tx: u64,
        ty: u64,
        tz: u64,
    ) -> i32;
    fn blood_metal_encoder_end(enc: u64) -> i32;
    fn blood_metal_cb_commit(cb: u64) -> i32;
    fn blood_metal_cb_wait(cb: u64) -> i32;
    fn blood_metal_cb_status(cb: u64) -> i32;

    fn blood_metal_device_supports_family(dev: u64, family: u32) -> i32;
    fn blood_metal_device_argument_buffer_tier(dev: u64) -> u32;
    fn blood_metal_device_max_buffer_length(dev: u64) -> u64;
    fn blood_metal_device_current_allocated_size(dev: u64) -> u64;
    fn blood_metal_device_supports_residency_sets(dev: u64) -> i32;

    fn blood_metal_device_new_buffer_mode(dev: u64, len: u64, storage: u32, out: *mut u64) -> i32;
    fn blood_metal_device_new_buffer_no_copy(
        dev: u64,
        addr: u64,
        len: u64,
        storage: u32,
        out: *mut u64,
    ) -> i32;
    fn blood_metal_buffer_storage_mode(buf: u64) -> u32;
    fn blood_metal_buffer_contents_ptr(buf: u64) -> u64;

    fn blood_metal_compile_options_new() -> u64;
    fn blood_metal_compile_options_set_fast_math(opts: u64, enabled: i32);
    fn blood_metal_compile_options_set_language_version(opts: u64, version: u32) -> i32;
    fn blood_metal_device_new_library_with_options(
        dev: u64,
        src: *const u8,
        src_len: usize,
        opts: u64,
        out: *mut u64,
    ) -> i32;
    fn blood_metal_pipeline_thread_execution_width(pipe: u64) -> u64;

    fn blood_metal_device_new_heap_mode(dev: u64, size: u64, storage: u32, out: *mut u64) -> i32;

    fn blood_metal_device_new_texture_2d_mode(
        dev: u64,
        width: u64,
        height: u64,
        format: u32,
        storage: u32,
        out: *mut u64,
    ) -> i32;
    fn blood_metal_texture_storage_mode(tex: u64) -> u32;
    fn blood_metal_device_new_event(dev: u64, out: *mut u64) -> i32;
    fn blood_metal_cb_encode_signal(cb: u64, event: u64, value: u64) -> i32;
    fn blood_metal_cb_encode_wait(cb: u64, event: u64, value: u64) -> i32;

    fn blood_metal_encoder_dispatch_threads(
        enc: u64,
        gx: u64,
        gy: u64,
        gz: u64,
        tx: u64,
        ty: u64,
        tz: u64,
    ) -> i32;
    fn blood_metal_encoder_set_threadgroup_memory_length(enc: u64, index: u64, len: u64) -> i32;
    fn blood_metal_encoder_use_buffer(enc: u64, buf: u64, usage: u32) -> i32;
    fn blood_metal_encoder_use_texture(enc: u64, tex: u64, usage: u32) -> i32;
    fn blood_metal_encoder_use_heap(enc: u64, heap: u64) -> i32;

    fn blood_metal_cb_new_blit_encoder(cb: u64, out: *mut u64) -> i32;
    fn blood_metal_blit_fill_buffer(blit: u64, buf: u64, offset: u64, len: u64, value: u8) -> i32;
    fn blood_metal_blit_copy_buffer(
        blit: u64,
        src: u64,
        src_offset: u64,
        dst: u64,
        dst_offset: u64,
        len: u64,
    ) -> i32;
    fn blood_metal_blit_copy_buffer_to_texture(
        blit: u64,
        buf: u64,
        buf_offset: u64,
        bytes_per_row: u64,
        bytes_per_image: u64,
        tex: u64,
        width: u64,
        height: u64,
    ) -> i32;
    fn blood_metal_blit_copy_texture_to_buffer(
        blit: u64,
        tex: u64,
        buf: u64,
        buf_offset: u64,
        bytes_per_row: u64,
        bytes_per_image: u64,
        width: u64,
        height: u64,
    ) -> i32;
    fn blood_metal_blit_end(blit: u64) -> i32;

    fn blood_metal_device_new_argument_encoder(
        dev: u64,
        entries: *const u8,
        entries_len: usize,
        out: *mut u64,
    ) -> i32;
    fn blood_metal_argument_encoder_encoded_length(enc: u64) -> u64;
    fn blood_metal_argument_encoder_alignment(enc: u64) -> u64;
    fn blood_metal_argument_encoder_set_argument_buffer(enc: u64, buf: u64, offset: u64) -> i32;
    fn blood_metal_argument_encoder_set_buffer(enc: u64, index: u64, buf: u64, offset: u64) -> i32;
    fn blood_metal_argument_encoder_set_texture(enc: u64, index: u64, tex: u64) -> i32;
    fn blood_metal_argument_encoder_set_sampler(enc: u64, index: u64, sampler: u64) -> i32;
    fn blood_metal_encoder_set_argument_buffer(enc: u64, buf: u64, offset: u64, index: u64) -> i32;

    fn blood_metal_device_new_residency_set(dev: u64, out: *mut u64) -> i32;
    fn blood_metal_residency_set_add_buffer(set: u64, buf: u64) -> i32;
    fn blood_metal_residency_set_commit(set: u64) -> i32;
    fn blood_metal_residency_set_request(set: u64) -> i32;
    fn blood_metal_residency_set_end(set: u64) -> i32;
    fn blood_metal_residency_set_allocation_count(set: u64) -> u64;
    fn blood_metal_queue_add_residency_set(queue: u64, set: u64) -> i32;
    fn blood_metal_queue_remove_residency_set(queue: u64, set: u64) -> i32;

    fn blood_metal_queue_new_command_buffer_unretained(queue: u64, out: *mut u64) -> i32;
    fn blood_metal_queue_new_command_buffer_with_descriptor(
        queue: u64,
        retained: i32,
        out: *mut u64,
    ) -> i32;
    fn blood_metal_cb_wait_until_scheduled(cb: u64) -> i32;
    fn blood_metal_cb_add_completed_buffer(cb: u64, buffer: u64) -> i32;
    fn blood_metal_capture_supported() -> i32;
    fn blood_metal_device_start_capture(dev: u64, path: *const u8, path_len: usize) -> i32;
    fn blood_metal_stop_capture() -> i32;

    fn blood_metal_release(handle: u64);
}

/// Returns the calling thread's last shim error message (`""` if none).
pub fn last_error() -> String {
    let mut buf = vec![0u8; 1024];
    let n = unsafe { blood_metal_last_error(buf.as_mut_ptr(), buf.len()) } as usize;
    if n == 0 {
        return String::new();
    }
    if n > buf.len() {
        buf.resize(n + 1, 0);
        unsafe {
            blood_metal_last_error(buf.as_mut_ptr(), buf.len());
        }
    }
    let take = n.min(buf.len());
    String::from_utf8_lossy(&buf[..take]).into_owned()
}

fn check(rc: i32) -> Result<()> {
    if rc == OK {
        Ok(())
    } else {
        Err(Error::last(rc))
    }
}

fn new_handle(f: impl FnOnce(*mut u64) -> i32) -> Result<u64> {
    let mut out: u64 = 0;
    check(f(&mut out))?;
    if out == 0 {
        return Err(Error {
            code: ERR_INVALID,
            message: "Metal returned a null handle".to_string(),
        });
    }
    Ok(out)
}

macro_rules! handle_type {
    ($name:ident) => {
        #[derive(Debug)]
        pub struct $name(u64);

        impl $name {
            /// Raw handle token (for interop with the C ABI).
            pub fn handle(&self) -> u64 {
                self.0
            }

            /// Release the handle now instead of at drop.
            pub fn close(mut self) {
                self.release_now();
            }

            fn release_now(&mut self) {
                if self.0 != 0 {
                    unsafe {
                        blood_metal_release(self.0);
                    }
                    self.0 = 0;
                }
            }
        }

        impl Drop for $name {
            fn drop(&mut self) {
                self.release_now();
            }
        }
    };
}

handle_type!(Device);
handle_type!(Buffer);
handle_type!(Queue);
handle_type!(Library);
handle_type!(Function);
handle_type!(Pipeline);
handle_type!(PipelineCache);
handle_type!(CommandBuffer);
handle_type!(Encoder);
handle_type!(BlitEncoder);
handle_type!(CompileOptions);
handle_type!(ArgumentEncoder);
handle_type!(ResidencySet);
handle_type!(Event);
handle_type!(Texture);
handle_type!(Heap);

impl Device {
    /// Creates the system default `MTLDevice`.
    pub fn system_default() -> Result<Self> {
        Ok(Self(new_handle(|out| unsafe {
            blood_metal_device_default(out)
        })?))
    }

    pub fn name(&self) -> String {
        let mut buf = vec![0u8; 256];
        let n = unsafe { blood_metal_device_name(self.0, buf.as_mut_ptr(), buf.len()) } as usize;
        if n > buf.len() {
            buf.resize(n + 1, 0);
            unsafe {
                blood_metal_device_name(self.0, buf.as_mut_ptr(), buf.len());
            }
        }
        let take = n.min(buf.len());
        String::from_utf8_lossy(&buf[..take]).into_owned()
    }

    pub fn has_unified_memory(&self) -> bool {
        unsafe { blood_metal_device_has_unified_memory(self.0) == 1 }
    }

    pub fn recommended_working_set(&self) -> u64 {
        unsafe { blood_metal_device_recommended_working_set(self.0) }
    }

    pub fn new_buffer(&self, length: u64) -> Result<Buffer> {
        new_handle(|out| unsafe { blood_metal_device_new_buffer(self.0, length, out) }).map(Buffer)
    }

    pub fn new_queue(&self) -> Result<Queue> {
        new_handle(|out| unsafe { blood_metal_device_new_queue(self.0, out) }).map(Queue)
    }

    /// Compiles Metal Shading Language source at runtime.
    pub fn new_library(&self, source: &str) -> Result<Library> {
        let bytes = source.as_bytes();
        new_handle(|out| unsafe {
            blood_metal_device_new_library_source(self.0, bytes.as_ptr(), bytes.len(), out)
        })
        .map(Library)
    }

    pub fn new_pipeline(&self, function: &Function) -> Result<Pipeline> {
        new_handle(|out| unsafe { blood_metal_device_new_pipeline(self.0, function.0, out) })
            .map(Pipeline)
    }

    /// Whether the device supports the given `MTLGPUFamily` code.
    pub fn supports_family(&self, family: u32) -> bool {
        unsafe { blood_metal_device_supports_family(self.0, family) == 1 }
    }

    /// 0 = Tier1, 1 = Tier2.
    pub fn argument_buffer_tier(&self) -> u32 {
        unsafe { blood_metal_device_argument_buffer_tier(self.0) }
    }

    pub fn max_buffer_length(&self) -> u64 {
        unsafe { blood_metal_device_max_buffer_length(self.0) }
    }

    pub fn current_allocated_size(&self) -> u64 {
        unsafe { blood_metal_device_current_allocated_size(self.0) }
    }

    pub fn supports_residency_sets(&self) -> bool {
        unsafe { blood_metal_device_supports_residency_sets(self.0) == 1 }
    }

    /// Creates a buffer with explicit storage mode (`STORAGE_SHARED` / `STORAGE_PRIVATE`).
    pub fn new_buffer_with_storage(&self, length: u64, storage: u32) -> Result<Buffer> {
        new_handle(|out| unsafe {
            blood_metal_device_new_buffer_mode(self.0, length, storage, out)
        })
        .map(Buffer)
    }

    /// Wraps caller-owned page-aligned host memory (no copy); keep the memory alive while the
    /// buffer exists.
    pub fn new_buffer_no_copy(&self, address: u64, length: u64, storage: u32) -> Result<Buffer> {
        new_handle(|out| unsafe {
            blood_metal_device_new_buffer_no_copy(self.0, address, length, storage, out)
        })
        .map(Buffer)
    }

    pub fn new_library_with_options(
        &self,
        source: &str,
        options: &CompileOptions,
    ) -> Result<Library> {
        let bytes = source.as_bytes();
        new_handle(|out| unsafe {
            blood_metal_device_new_library_with_options(
                self.0,
                bytes.as_ptr(),
                bytes.len(),
                options.0,
                out,
            )
        })
        .map(Library)
    }

    pub fn new_heap_with_storage(&self, size: u64, storage: u32) -> Result<Heap> {
        new_handle(|out| unsafe { blood_metal_device_new_heap_mode(self.0, size, storage, out) })
            .map(Heap)
    }

    pub fn new_texture(
        &self,
        width: u64,
        height: u64,
        format: u32,
        storage: u32,
    ) -> Result<Texture> {
        new_handle(|out| unsafe {
            blood_metal_device_new_texture_2d_mode(self.0, width, height, format, storage, out)
        })
        .map(Texture)
    }

    pub fn new_event(&self) -> Result<Event> {
        new_handle(|out| unsafe { blood_metal_device_new_event(self.0, out) }).map(Event)
    }

    /// Builds an argument encoder from structured 20-byte descriptor entries.
    pub fn new_argument_encoder(
        &self,
        descriptors: &[ArgumentDescriptor],
    ) -> Result<ArgumentEncoder> {
        let mut entries = Vec::with_capacity(descriptors.len() * 20);
        for d in descriptors {
            entries.extend_from_slice(&d.to_bytes());
        }
        self.new_argument_encoder_raw(&entries)
    }

    /// Raw packed descriptor entries (20 bytes each) for `new_argument_encoder`.
    pub fn new_argument_encoder_raw(&self, entries: &[u8]) -> Result<ArgumentEncoder> {
        new_handle(|out| unsafe {
            blood_metal_device_new_argument_encoder(self.0, entries.as_ptr(), entries.len(), out)
        })
        .map(ArgumentEncoder)
    }

    pub fn new_residency_set(&self) -> Result<ResidencySet> {
        new_handle(|out| unsafe { blood_metal_device_new_residency_set(self.0, out) })
            .map(ResidencySet)
    }
}

impl Buffer {
    pub fn length(&self) -> u64 {
        unsafe { blood_metal_buffer_length(self.0) }
    }

    pub fn write(&self, offset: u64, data: &[u8]) -> Result<()> {
        check(unsafe { blood_metal_buffer_write(self.0, offset, data.as_ptr(), data.len()) })
    }

    pub fn read(&self, offset: u64, length: usize) -> Result<Vec<u8>> {
        let mut out = vec![0u8; length];
        self.read_into(offset, &mut out)?;
        Ok(out)
    }

    pub fn read_into(&self, offset: u64, dst: &mut [u8]) -> Result<()> {
        check(unsafe { blood_metal_buffer_read(self.0, offset, dst.as_mut_ptr(), dst.len()) })
    }

    pub fn write_u16(&self, offset: u64, data: &[u16]) -> Result<()> {
        check(unsafe { blood_metal_buffer_write_u16(self.0, offset, data.as_ptr(), data.len()) })
    }

    pub fn read_u16_into(&self, offset: u64, dst: &mut [u16]) -> Result<()> {
        check(unsafe { blood_metal_buffer_read_u16(self.0, offset, dst.as_mut_ptr(), dst.len()) })
    }

    pub fn read_u16(&self, offset: u64, count: usize) -> Result<Vec<u16>> {
        let mut out = vec![0; count];
        self.read_u16_into(offset, &mut out)?;
        Ok(out)
    }

    pub fn counter_value(&self) -> Result<u64> {
        let mut value = 0;
        check(unsafe { blood_metal_buffer_counter_value(self.0, &mut value) })?;
        Ok(value)
    }

    pub fn write_f32(&self, elem_offset: u64, data: &[f32]) -> Result<()> {
        check(unsafe {
            blood_metal_buffer_write_f32(self.0, elem_offset, data.as_ptr(), data.len())
        })
    }

    pub fn read_f32(&self, elem_offset: u64, count: usize) -> Result<Vec<f32>> {
        let mut out = vec![0.0f32; count];
        self.read_f32_into(elem_offset, &mut out)?;
        Ok(out)
    }

    pub fn read_f32_into(&self, elem_offset: u64, dst: &mut [f32]) -> Result<()> {
        check(unsafe {
            blood_metal_buffer_read_f32(self.0, elem_offset, dst.as_mut_ptr(), dst.len())
        })
    }

    /// 0 = shared, 1 = private.
    pub fn storage_mode(&self) -> u32 {
        unsafe { blood_metal_buffer_storage_mode(self.0) }
    }

    /// CPU-visible contents address of a shared buffer; 0 for private buffers.
    pub fn contents_address(&self) -> u64 {
        unsafe { blood_metal_buffer_contents_ptr(self.0) }
    }
}

impl Library {
    pub fn new_pipeline_cache(&self) -> Result<PipelineCache> {
        new_handle(|out| unsafe { blood_metal_library_new_pipeline_cache(self.0, out) })
            .map(PipelineCache)
    }

    pub fn function(&self, name: &str) -> Result<Function> {
        let bytes = name.as_bytes();
        new_handle(|out| unsafe {
            blood_metal_library_new_function(self.0, bytes.as_ptr(), bytes.len(), out)
        })
        .map(Function)
    }

    pub fn new_function_with_constants(
        &self,
        name: &str,
        constants: &[FunctionConstant],
    ) -> Result<Function> {
        let bytes = name.as_bytes();
        let mut records = Vec::with_capacity(constants.len() * 16);
        for constant in constants {
            records.extend_from_slice(&constant.to_bytes());
        }
        new_handle(|out| unsafe {
            blood_metal_library_new_function_with_constants(
                self.0,
                bytes.as_ptr(),
                bytes.len(),
                records.as_ptr(),
                records.len(),
                out,
            )
        })
        .map(Function)
    }
}

impl PipelineCache {
    pub fn get(&self, name: &str) -> Result<Pipeline> {
        new_handle(|out| unsafe {
            blood_metal_pipeline_cache_get(self.0, name.as_ptr(), name.len(), out)
        })
        .map(Pipeline)
    }

    pub fn count(&self) -> u64 {
        unsafe { blood_metal_pipeline_cache_count(self.0) }
    }
}

impl Pipeline {
    pub fn max_threads(&self) -> u64 {
        unsafe { blood_metal_pipeline_max_threads(self.0) }
    }

    pub fn thread_execution_width(&self) -> u64 {
        unsafe { blood_metal_pipeline_thread_execution_width(self.0) }
    }
}

impl Queue {
    pub fn new_command_buffer(&self) -> Result<CommandBuffer> {
        new_handle(|out| unsafe { blood_metal_queue_new_command_buffer(self.0, out) })
            .map(CommandBuffer)
    }

    pub fn new_command_buffer_unretained(&self) -> Result<CommandBuffer> {
        new_handle(|out| unsafe { blood_metal_queue_new_command_buffer_unretained(self.0, out) })
            .map(CommandBuffer)
    }

    pub fn new_command_buffer_with_descriptor(&self, retained: bool) -> Result<CommandBuffer> {
        new_handle(|out| unsafe {
            blood_metal_queue_new_command_buffer_with_descriptor(
                self.0,
                if retained { 1 } else { 0 },
                out,
            )
        })
        .map(CommandBuffer)
    }

    pub fn add_residency_set(&self, set: &ResidencySet) -> Result<()> {
        check(unsafe { blood_metal_queue_add_residency_set(self.0, set.0) })
    }

    pub fn remove_residency_set(&self, set: &ResidencySet) -> Result<()> {
        check(unsafe { blood_metal_queue_remove_residency_set(self.0, set.0) })
    }
}

impl CommandBuffer {
    pub fn compute_encoder(&self) -> Result<Encoder> {
        new_handle(|out| unsafe { blood_metal_cb_new_compute_encoder(self.0, out) }).map(Encoder)
    }

    pub fn blit_encoder(&self) -> Result<BlitEncoder> {
        new_handle(|out| unsafe { blood_metal_cb_new_blit_encoder(self.0, out) }).map(BlitEncoder)
    }

    pub fn encode_signal(&self, event: &Event, value: u64) -> Result<()> {
        check(unsafe { blood_metal_cb_encode_signal(self.0, event.0, value) })
    }

    pub fn encode_wait(&self, event: &Event, value: u64) -> Result<()> {
        check(unsafe { blood_metal_cb_encode_wait(self.0, event.0, value) })
    }

    pub fn commit(&self) -> Result<()> {
        check(unsafe { blood_metal_cb_commit(self.0) })
    }

    pub fn wait(&self) -> Result<()> {
        check(unsafe { blood_metal_cb_wait(self.0) })
    }

    pub fn wait_until_scheduled(&self) -> Result<()> {
        check(unsafe { blood_metal_cb_wait_until_scheduled(self.0) })
    }

    /// Increments the little-endian u64 at the start of a shared 8-byte counter buffer on
    /// completion.
    pub fn add_completed_counter(&self, counter: &Buffer) -> Result<()> {
        check(unsafe { blood_metal_cb_add_completed_buffer(self.0, counter.0) })
    }

    pub fn status(&self) -> CmdStatus {
        CmdStatus::from_raw(unsafe { blood_metal_cb_status(self.0) })
    }
}

impl Encoder {
    pub fn set_pipeline(&self, pipeline: &Pipeline) -> Result<()> {
        check(unsafe { blood_metal_encoder_set_pipeline(self.0, pipeline.0) })
    }

    pub fn memory_barrier(&self, scope: BarrierScope) -> Result<()> {
        check(unsafe { blood_metal_encoder_memory_barrier(self.0, scope.bits()) })
    }

    pub fn set_buffer(&self, index: u64, buffer: &Buffer, offset: u64) -> Result<()> {
        check(unsafe { blood_metal_encoder_set_buffer(self.0, index, buffer.0, offset) })
    }

    pub fn set_buffers(&self, first: u64, bindings: &[(&Buffer, u64)]) -> Result<()> {
        if bindings.len() > 31 {
            return Err(Error {
                code: ERR_RANGE,
                message: "expected at most 31 buffer bindings".into(),
            });
        }
        let mut pairs = [0; 62];
        for (pair, &(buf, offset)) in pairs.chunks_exact_mut(2).zip(bindings) {
            pair.copy_from_slice(&[buf.0, offset]);
        }
        check(unsafe {
            blood_metal_encoder_set_buffers(self.0, first, pairs.as_ptr(), bindings.len() * 2)
        })
    }

    pub fn set_u32s(&self, index: u64, data: &[u32]) -> Result<()> {
        check(unsafe { blood_metal_encoder_set_u32s(self.0, index, data.as_ptr(), data.len()) })
    }

    pub fn set_u64s(&self, index: u64, data: &[u64]) -> Result<()> {
        check(unsafe { blood_metal_encoder_set_u64s(self.0, index, data.as_ptr(), data.len()) })
    }

    /// Binds inline bytes at buffer `index` (Metal allows at most 4096 bytes).
    pub fn set_bytes(&self, index: u64, data: &[u8]) -> Result<()> {
        check(unsafe { blood_metal_encoder_set_bytes(self.0, index, data.as_ptr(), data.len()) })
    }

    pub fn set_argument_buffer(&self, buffer: &Buffer, offset: u64, index: u64) -> Result<()> {
        check(unsafe { blood_metal_encoder_set_argument_buffer(self.0, buffer.0, offset, index) })
    }

    pub fn set_threadgroup_memory_length(&self, index: u64, length: u64) -> Result<()> {
        check(unsafe { blood_metal_encoder_set_threadgroup_memory_length(self.0, index, length) })
    }

    /// Declares resource usage with a `USAGE_*` bitmask.
    pub fn use_buffer(&self, buffer: &Buffer, usage: u32) -> Result<()> {
        check(unsafe { blood_metal_encoder_use_buffer(self.0, buffer.0, usage) })
    }

    /// Declares resource usage with a `USAGE_*` bitmask.
    pub fn use_texture(&self, texture: &Texture, usage: u32) -> Result<()> {
        check(unsafe { blood_metal_encoder_use_texture(self.0, texture.0, usage) })
    }

    pub fn use_heap(&self, heap: &Heap) -> Result<()> {
        check(unsafe { blood_metal_encoder_use_heap(self.0, heap.0) })
    }

    #[allow(clippy::too_many_arguments)]
    pub fn dispatch(&self, gx: u64, gy: u64, gz: u64, tx: u64, ty: u64, tz: u64) -> Result<()> {
        check(unsafe { blood_metal_encoder_dispatch(self.0, gx, gy, gz, tx, ty, tz) })
    }

    #[allow(clippy::too_many_arguments)]
    pub fn dispatch_threads(
        &self,
        gx: u64,
        gy: u64,
        gz: u64,
        tx: u64,
        ty: u64,
        tz: u64,
    ) -> Result<()> {
        check(unsafe { blood_metal_encoder_dispatch_threads(self.0, gx, gy, gz, tx, ty, tz) })
    }

    pub fn end(&self) -> Result<()> {
        check(unsafe { blood_metal_encoder_end(self.0) })
    }
}

impl CompileOptions {
    pub fn new() -> Result<Self> {
        let handle = unsafe { blood_metal_compile_options_new() };
        if handle == 0 {
            return Err(Error {
                code: ERR_API,
                message: "failed to create compile options".to_string(),
            });
        }
        Ok(Self(handle))
    }

    pub fn set_fast_math(&self, enabled: bool) {
        unsafe { blood_metal_compile_options_set_fast_math(self.0, if enabled { 1 } else { 0 }) }
    }

    pub fn set_language_version(&self, version: u32) -> Result<()> {
        check(unsafe { blood_metal_compile_options_set_language_version(self.0, version) })
    }
}

impl BlitEncoder {
    pub fn fill_buffer(&self, buffer: &Buffer, offset: u64, length: u64, value: u8) -> Result<()> {
        check(unsafe { blood_metal_blit_fill_buffer(self.0, buffer.0, offset, length, value) })
    }

    pub fn copy_buffer(
        &self,
        src: &Buffer,
        src_offset: u64,
        dst: &Buffer,
        dst_offset: u64,
        length: u64,
    ) -> Result<()> {
        check(unsafe {
            blood_metal_blit_copy_buffer(self.0, src.0, src_offset, dst.0, dst_offset, length)
        })
    }

    #[allow(clippy::too_many_arguments)]
    pub fn copy_buffer_to_texture(
        &self,
        buffer: &Buffer,
        buffer_offset: u64,
        bytes_per_row: u64,
        bytes_per_image: u64,
        texture: &Texture,
        width: u64,
        height: u64,
    ) -> Result<()> {
        check(unsafe {
            blood_metal_blit_copy_buffer_to_texture(
                self.0,
                buffer.0,
                buffer_offset,
                bytes_per_row,
                bytes_per_image,
                texture.0,
                width,
                height,
            )
        })
    }

    #[allow(clippy::too_many_arguments)]
    pub fn copy_texture_to_buffer(
        &self,
        texture: &Texture,
        buffer: &Buffer,
        buffer_offset: u64,
        bytes_per_row: u64,
        bytes_per_image: u64,
        width: u64,
        height: u64,
    ) -> Result<()> {
        check(unsafe {
            blood_metal_blit_copy_texture_to_buffer(
                self.0,
                texture.0,
                buffer.0,
                buffer_offset,
                bytes_per_row,
                bytes_per_image,
                width,
                height,
            )
        })
    }

    pub fn end(&self) -> Result<()> {
        check(unsafe { blood_metal_blit_end(self.0) })
    }
}

impl ArgumentEncoder {
    pub fn encoded_length(&self) -> u64 {
        unsafe { blood_metal_argument_encoder_encoded_length(self.0) }
    }

    pub fn alignment(&self) -> u64 {
        unsafe { blood_metal_argument_encoder_alignment(self.0) }
    }

    pub fn set_argument_buffer(&self, buffer: &Buffer, offset: u64) -> Result<()> {
        check(unsafe { blood_metal_argument_encoder_set_argument_buffer(self.0, buffer.0, offset) })
    }

    pub fn set_buffer(&self, index: u64, buffer: &Buffer, offset: u64) -> Result<()> {
        check(unsafe { blood_metal_argument_encoder_set_buffer(self.0, index, buffer.0, offset) })
    }

    pub fn set_texture(&self, index: u64, texture: &Texture) -> Result<()> {
        check(unsafe { blood_metal_argument_encoder_set_texture(self.0, index, texture.0) })
    }

    /// Binds a raw sampler handle (no sampler creation is exported by this C ABI).
    pub fn set_sampler(&self, index: u64, sampler_handle: u64) -> Result<()> {
        check(unsafe { blood_metal_argument_encoder_set_sampler(self.0, index, sampler_handle) })
    }
}

impl ResidencySet {
    pub fn add_buffer(&self, buffer: &Buffer) -> Result<()> {
        check(unsafe { blood_metal_residency_set_add_buffer(self.0, buffer.0) })
    }

    pub fn commit(&self) -> Result<()> {
        check(unsafe { blood_metal_residency_set_commit(self.0) })
    }

    pub fn request_residency(&self) -> Result<()> {
        check(unsafe { blood_metal_residency_set_request(self.0) })
    }

    pub fn end_residency(&self) -> Result<()> {
        check(unsafe { blood_metal_residency_set_end(self.0) })
    }

    pub fn allocation_count(&self) -> u64 {
        unsafe { blood_metal_residency_set_allocation_count(self.0) }
    }
}

impl Texture {
    /// 0 = shared, 1 = private.
    pub fn storage_mode(&self) -> u32 {
        unsafe { blood_metal_texture_storage_mode(self.0) }
    }
}

/// Whether GPU trace capture to a document is supported in this process.
pub fn capture_supported() -> bool {
    unsafe { blood_metal_capture_supported() == 1 }
}

/// Starts GPU trace capture for `device` to `path` (a `.gputrace` document).
pub fn start_capture(device: &Device, path: &str) -> Result<()> {
    let bytes = path.as_bytes();
    check(unsafe { blood_metal_device_start_capture(device.0, bytes.as_ptr(), bytes.len()) })
}

/// Stops a capture started by [`start_capture`].
pub fn stop_capture() -> Result<()> {
    check(unsafe { blood_metal_stop_capture() })
}
