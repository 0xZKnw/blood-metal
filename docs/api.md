# blood-metal API reference

Typed Apple Metal compute bindings for Blood 0.0.19 (macOS / Apple Silicon). This document
describes the public surface of `metal/metal.blood` and `metal/compute.blood` plus the behaviour enforced by the
Objective-C shim (`metal/shim/metal_shim.m`).

Source of truth: `metal/*.blood`, `metal/shim/metal_shim.h`. If the code
and this document disagree, the code wins. `metal/package.blood` compiles
`metal/shim/metal_shim.m` with `-fobjc-arc` and links `Metal` and `Foundation`.

## Ownership, errors, and calling conventions

- **Opaque handles.** `Device`, `Buffer`, `Queue`, `Library`, `Function`, `Pipeline`, `PipelineCache`,
  `CommandBuffer`, `Encoder`, `Blit`, `Heap`, `Texture`, `Sampler`, `SharedEvent`, `Event`,
  `CompileOptions`, `ArgumentEncoder`, and `ResidencySet` each wrap a private `handle: u64`.
  The handle is a retained Objective-C object pointer (`__bridge_retained`); Blood never sees a
  raw pointer.
- **Explicit close.** Every handle type has `close(move x)`. `move` consumes the value, so the
  compiler rejects use-after-close and double-close. `close` calls `bm_release`, which drops the
  retain (`__bridge_transfer`). Close in reverse creation order, after GPU work has completed.
  Keep referenced resources (`Pipeline`, `Buffer`, `Texture`, `Sampler`, `SharedEvent`, `Event`,
  `Heap`, `ResidencySet`, ...) alive until the command buffer has finished.
- **Intentional affine handles.** Handle structs are deliberately not `@derive(Copy)`;
  `blood lint` reports advisory `unmarked_copy` findings for them. Keep them affine — a copied
  handle would allow double `close`/double release. Pass handles as read borrows (e.g.
  `set_buffer(0, buf, 0)` borrows `buf`) and use `close(move x)` once.
- **System service.** All calls need `MetalSys`. Wrap them in
  `provide { metal.MetalSys } { ... }` (inside namespace `metal`, `provide { MetalSys } { ... }`).
- **Fallible calls.** Calls that can fail are declared `fails { metal.Error }` and return
  `T` with `?`:
  `let dev = metal.Device.system_default()?`. Inside a function with
  `fails { metal.Error }`, `?` propagates. Otherwise use `try`/`catch`:

  ```blood
  let ok: bool = try {
      let dev = metal.Device.system_default()?
      dev.close()
      true
  } catch {
      metal.Error { message } => {
          std.sys.Stdio.eprintln("metal error: $message")
          false
      }
  }
  ```

  `fails` calls never abort on their own. `metal.Error { message }` holds the shim's
  thread-local last error (UTF-8, read via `bm_last_error` into a 1024-byte buffer and truncated
  to fit). Successful calls do not clear the stored message; wrappers only read it after a
  non-zero status.
- **Command-buffer errors are reported twice.** `CommandBuffer.wait(cb)` fails with
  `metal.Error` if the command buffer did not reach `Completed`; `CommandBuffer.status(cb)` and
  `CommandBuffer.error_message(cb)` inspect the same state without failing (useful after a
  caught `wait` failure).
- **Threads.** The shim's last-error string is `_Thread_local`: one error slot per thread.
  Metal objects may be used from multiple threads per Apple's rules, but the wrapper values are
  plain handles with no shared ownership: coordinate `close` yourself and never close a
  resource another thread (or an in-flight command buffer) is still using. Buffers, textures,
  and heaps can be shared or private storage; only shared-storage resources can be read/written
  from the CPU (`write`/`read` reject private ones). Do not read/write shared resources from the
  CPU while the GPU is using them without synchronization (`wait`, events, or your own
  scheduling); use a blit encoder for private-resource transfers.

## Getting started

Method-style calls start from `Device.system_default()`:

```blood
provide { metal.MetalSys } {
    let dev = metal.Device.system_default()?
    let queue = dev.new_queue()?
    let lib = dev.new_library(MSL_SOURCE)?
    let fn_add = lib.new_function("add_f32")?
    let pipe = dev.new_pipeline(fn_add)?

    let n: u64 = 1024
    let bytes: u64 = n * 4
    let a = dev.new_buffer(bytes)?
    let b = dev.new_buffer(bytes)?
    let out = dev.new_buffer(bytes)?
    a.write_f32(0, xs)?
    b.write_f32(0, ys)?

    let cb = queue.new_command_buffer()?
    let enc = cb.compute_encoder()?
    enc.set_pipeline(pipe)?
    enc.set_buffer(0, a, 0)?
    enc.set_buffer(1, b, 0)?
    enc.set_buffer(2, out, 0)?
    enc.dispatch(16, 1, 1, 64, 1, 1)?  // 16*64 = 1024 threads
    enc.end()?
    cb.commit()?
    cb.wait()?
    assert cb.status() == metal.Status.Completed

    let got: [f32; 1024] = [0.0; 1024]
    out.read_f32(0, mut got)?
    // close in reverse order
    enc.close()
    cb.close()
    a.close()
    b.close()
    out.close()
    pipe.close()
    fn_add.close()
    lib.close()
    queue.close()
    dev.close()
}
```

## Type and constructor summary

| Type | Constructed by | Closed by | Notes |
| --- | --- | --- | --- |
| `Error` | `take_error()`, `fail` | — | `struct { pub message: str }`, `Eq`, `Show` |
| `Status` | `CommandBuffer.status` | — | `Copy` enum, mirrors `MTLCommandBufferStatus` |
| `Device` | `Device.system_default()` | `Device.close(move)` | System default `MTLDevice` |
| `Buffer` | `Device.new_buffer`, `Device.new_buffer_with_storage`, `Device.new_buffer_no_copy`, `Heap.new_buffer` | `Buffer.close(move)` | Shared- or private-storage `MTLBuffer` |
| `Queue` | `Device.new_queue()` | `Queue.close(move)` | `MTLCommandQueue` |
| `Library` | `Device.new_library`, `Device.new_library_with_options`, `Device.new_library_from_file`, `Device.new_library_from_bytes` | `Library.close(move)` | `MTLLibrary` |
| `Function` | `Library.new_function` | `Function.close(move)` | `MTLFunction` |
| `Pipeline` | `Device.new_pipeline` | `Pipeline.close(move)` | `MTLComputePipelineState` |
| `CompileOptions` | `CompileOptions.new` | `CompileOptions.close(move)` | `MTLCompileOptions` |
| `CommandBuffer` | `Queue.new_command_buffer`, `Queue.new_command_buffer_unretained`, `Queue.new_command_buffer_with_descriptor` | `CommandBuffer.close(move)` | `MTLCommandBuffer` |
| `Encoder` | `CommandBuffer.compute_encoder` | `Encoder.close(move)` | `MTLComputeCommandEncoder` |
| `Blit` | `CommandBuffer.blit_encoder` | `Blit.close(move)` | `MTLBlitCommandEncoder` |
| `Heap` | `Device.new_heap`, `Device.new_heap_with_storage` | `Heap.close(move)` | Shared- or private-storage `MTLHeap` |
| `Texture` | `Device.new_texture`, `Device.new_texture_with_storage` | `Texture.close(move)` | Shared- or private-storage 2D `MTLTexture`, mip level 0 only |
| `Sampler` | `Device.new_sampler` | `Sampler.close(move)` | `MTLSamplerState` |
| `SharedEvent` | `Device.new_shared_event` | `SharedEvent.close(move)` | `MTLSharedEvent` |
| `Event` | `Device.new_event` | `Event.close(move)` | `MTLEvent` (GPU signal/wait only) |
| `ArgumentEncoder` | `Device.new_argument_encoder` | `ArgumentEncoder.close(move)` | `MTLArgumentEncoder` (Tier2 required) |
| `ResidencySet` | `Device.new_residency_set` | `ResidencySet.close(move)` | `MTLResidencySet` |

## Enums and small types

```blood
@derive(Eq, Show)
pub struct Error {
    pub message: str,
}

@derive(Eq, Show, Copy)
pub enum Status {
    NotEnqueued,
    Enqueued,
    Committed,
    Scheduled,
    Completed,
    Error,
    Unknown,
}

@derive(Eq, Show, Copy)
pub enum TextureFormat {
    Rgba8Unorm,
    R32Float,
    Rgba16Float,
    Rgba32Float,
    Bgra8Unorm,
    R16Float,
    Rg16Float,
}

@derive(Eq, Show, Copy)
pub enum Filter {
    Nearest,
    Linear,
}

@derive(Eq, Show, Copy)
pub enum AddressMode {
    ClampToEdge,
    Repeat,
    MirrorRepeat,
}

@derive(Eq, Show, Copy)
pub enum StorageMode {
    Shared,
    Private,
}

@derive(Eq, Show, Copy)
pub enum GpuFamily {
    Apple1,
    Apple2,
    Apple3,
    Apple4,
    Apple5,
    Apple6,
    Apple7,
    Apple8,
    Apple9,
    Apple10,
    Apple11,
    Mac2,
    Common1,
    Common2,
    Common3,
    Metal3,
    Metal4,
}

@derive(Eq, Show, Copy)
pub enum LanguageVersion {
    V3_0,
    V3_1,
    V3_2,
    V4_0,
    V4_1,
}

@derive(Eq, Show, Copy)
pub enum ResourceUsage {
    Read,
    Write,
    ReadWrite,
    Sample,
}

@derive(Eq, Show, Copy)
pub enum BarrierScope {
    Buffers,
    Textures,
    BuffersAndTextures,
}

@derive(Copy)
pub enum FunctionConstantValue {
    Bool(bool),
    Uint(u32),
    Int(i32),
    Float(f32),
}

pub struct FunctionConstant {
    pub index: u32,
    pub value: FunctionConstantValue,
}

@derive(Eq, Show, Copy)
pub enum ArgumentKind {
    BufferPointer,
    Texture,
    Sampler,
}

@derive(Eq, Show, Copy)
pub enum BindingAccess {
    ReadOnly,
    ReadWrite,
    WriteOnly,
}

@derive(Eq, Show, Copy)
pub struct ArgumentDescriptor {
    pub kind: ArgumentKind,
    pub access: BindingAccess,
    pub index: u32,
    pub array_length: u32,
    pub texture_type: u32,
}
```

- `Status` maps the shim's integer to `.NotEnqueued` (0), `.Enqueued` (1), `.Committed` (2),
  `.Scheduled` (3), `.Completed` (4), `.Error` (5), anything else to `.Unknown` (including the
  invalid-handle result).
- `TextureFormat` bytes per pixel: `Rgba8Unorm` = 4, `R32Float` = 4, `Rgba16Float` = 8,
  `Rgba32Float` = 16, `Bgra8Unorm` = 4, `R16Float` = 2, `Rg16Float` = 4. Format codes are
  converted privately (`0..6`) and are not part of the public API.
- `Filter` maps to `MTLSamplerMinMagFilter` (nearest = 0, linear = 1). `AddressMode` maps to
  `MTLSamplerAddressMode` for all of `s`/`t`/`r` (clamp to edge = 0, repeat = 1, mirror repeat = 2).
- `StorageMode` is converted privately to storage codes (shared = 0, private = 1); the shim
  accepts only those two codes and reports `"unsupported ... storage mode"` otherwise.
- `GpuFamily` maps privately to `MTLGPUFamily`: `Apple1..Apple11` (0..10), `Mac2` (11),
  `Common1..Common3` (12..14), `Metal3` (15), `Metal4` (16).
- `LanguageVersion` maps privately to `MTLLanguageVersion`: `V3_0..V3_2` (0..2) and
  `V4_0`/`V4_1` (3..4, mapped to the Metal 4 version encoding `(4 << 16) + minor`). The 4.x
  versions require macOS 26 or newer (`set_language_version` fails otherwise).
- `ResourceUsage` maps to `MTLResourceUsage` bits: `Read` = read, `Write` = write, `ReadWrite` =
  read + write, `Sample` = sample.
- `BarrierScope` maps to `MTLBarrierScope` bits for `Encoder.memory_barrier`: `Buffers` = 1
  (buffer writes), `Textures` = 2 (texture writes), `BuffersAndTextures` = 3 (both).
- `FunctionConstantValue` is one scalar value for an indexed `[[function_constant(n)]]`:
  `Bool(bool)` -> `MTLDataTypeBool`, `Uint(u32)` -> `MTLDataTypeUInt`, `Int(i32)` ->
  `MTLDataTypeInt`, `Float(f32)` -> `MTLDataTypeFloat`. `FunctionConstant.index` is the Metal
  constant index (not a buffer slot). The wrapper serializes each constant to a 16-byte
  little-endian record `[index: u32, type: u32, value: u64]` (`type` 0/1/2/3 = bool/uint/int/float;
  the value occupies the low 32 bits, with upper 32 bits zero). Indices must be unique.
- `ArgumentDescriptor` attributes are serialized by the wrapper into a contiguous byte array of
  20-byte records: five little-endian `u32`s in declaration order (`kind`, `access`, `index`,
  `array_length`, `texture_type`). Private codes: `kind` 0/1/2 =
  `BufferPointer`/`Texture`/`Sampler`, `access` 0/1/2 = `ReadOnly`/`ReadWrite`/`WriteOnly`.
  `array_length` 0 or 1 means non-array (larger values describe an array); `texture_type` 0 means
  2D, other raw `MTLTextureType` values are passed through for texture descriptors.

## Device

```blood
pub fn Device.system_default() -> Device needs { MetalSys } fails { Error }
pub fn Device.name(d: Device) -> str needs { MetalSys }
pub fn Device.has_unified_memory(d: Device) -> bool needs { MetalSys }
pub fn Device.recommended_working_set(d: Device) -> u64 needs { MetalSys }
pub fn Device.new_buffer(d: Device, length: u64) -> Buffer needs { MetalSys } fails { Error }
pub fn Device.new_buffer_with_storage(d: Device, length: u64, mode: StorageMode) -> Buffer needs { MetalSys } fails { Error }
pub fn Device.new_buffer_no_copy(d: Device, address: u64, length: u64, mode: StorageMode) -> Buffer needs { MetalSys } fails { Error }
pub fn Device.supports_family(d: Device, f: GpuFamily) -> bool needs { MetalSys }
pub fn Device.argument_buffer_tier(d: Device) -> u32 needs { MetalSys }
pub fn Device.max_buffer_length(d: Device) -> u64 needs { MetalSys }
pub fn Device.current_allocated_size(d: Device) -> u64 needs { MetalSys }
pub fn Device.supports_residency_sets(d: Device) -> bool needs { MetalSys }
pub fn Device.new_queue(d: Device) -> Queue needs { MetalSys } fails { Error }
pub fn Device.new_library(d: Device, source: str) -> Library needs { MetalSys } fails { Error }
pub fn Device.new_library_with_options(d: Device, source: str, options: CompileOptions) -> Library needs { MetalSys } fails { Error }
pub fn Device.new_library_from_file(d: Device, path: str) -> Library needs { MetalSys } fails { Error }
pub fn Device.new_library_from_bytes(d: Device, data: [u8]) -> Library needs { MetalSys } fails { Error }
pub fn Device.new_pipeline(d: Device, f: Function) -> Pipeline needs { MetalSys } fails { Error }
pub fn Device.close(move d: Device) needs { MetalSys }
pub fn Device.new_heap(d: Device, size: u64) -> Heap needs { MetalSys } fails { Error }
pub fn Device.new_heap_with_storage(d: Device, size: u64, mode: StorageMode) -> Heap needs { MetalSys } fails { Error }
pub fn Device.new_texture(d: Device, width: u64, height: u64, format: TextureFormat) -> Texture needs { MetalSys } fails { Error }
pub fn Device.new_texture_with_storage(d: Device, width: u64, height: u64, format: TextureFormat, mode: StorageMode) -> Texture needs { MetalSys } fails { Error }
pub fn Device.new_sampler(d: Device, filter: Filter, address: AddressMode) -> Sampler needs { MetalSys } fails { Error }
pub fn Device.new_shared_event(d: Device) -> SharedEvent needs { MetalSys } fails { Error }
pub fn Device.new_event(d: Device) -> Event needs { MetalSys } fails { Error }
pub fn Device.new_argument_encoder(d: Device, descriptors: [ArgumentDescriptor]) -> ArgumentEncoder needs { MetalSys } fails { Error }
pub fn Device.new_residency_set(d: Device) -> ResidencySet needs { MetalSys } fails { Error }
```

- `system_default`: `MTLCreateSystemDefaultDevice`. Fails with `"no Metal device available"`
  when there is none.
- `name`: UTF-8 device name, truncated to 256 bytes. Returns `""` for an invalid handle or
  non-UTF-8 output. Never fails.
- `has_unified_memory`: `true` only when `hasUnifiedMemory` is true; invalid handle yields
  `false`. Never fails.
- `recommended_working_set`: `recommendedMaxWorkingSetSize` in **bytes**; `0` on invalid handle.
- `new_buffer`: allocates a shared-storage `MTLBuffer` of `length` **bytes**. A requested length
  of `0` is coerced to `1` by the shim, so `length()` is then 1, not 0. Failure message:
  `"newBufferWithLength failed"`.
- `new_buffer_with_storage`: same as `new_buffer`, with `mode` selecting shared or private
  `MTLStorageMode` (length `0` is still coerced to `1`; invalid device fails with
  `"invalid device handle"`; allocation failure `"newBufferWithLength failed"`). Private buffers
  have `contents_address() == 0` and reject CPU `write`/`read`; transfer to/from them with a
  blit encoder.
- `new_buffer_no_copy`: wraps caller-owned page-aligned host memory without copying
  (`newBufferWithBytesNoCopy:length:options:deallocator:nil`). `address` and `length` must both
  be nonzero (`"no-copy buffer requires a non-null pointer and nonzero length"`). `mode`
  selects shared or private storage options; host memory is normally wrapped as `.Shared`, and
  a private buffer still reports `contents_address() == 0`. The caller must keep the host
  memory alive (and not move/free it) until the buffer is closed and GPU work is done; failure
  is `"newBufferWithBytesNoCopy failed (pointer/length alignment?)"`. A typical address comes
  from another shared buffer's `contents_address()`. Prefer `new_buffer_with_storage`.
- `supports_family`: whether the device supports a `GpuFamily` (`supportsFamily:`); invalid
  handle yields `false`. Never fails.
- `argument_buffer_tier`: `argumentBuffersSupport` as `0` (Tier1) or `1` (Tier2); `0` for an
  invalid handle. `new_argument_encoder` requires Tier2 (`1`).
- `max_buffer_length`: `maxBufferLength` in **bytes**; `0` on invalid handle.
- `current_allocated_size`: `currentAllocatedSize` in **bytes**; `0` on invalid handle.
- `supports_residency_sets`: `true` only when the device responds to
  `newResidencySetWithDescriptor:error:`; invalid handle yields `false`. Never fails. Guard
  residency-set creation with this.
- `new_queue`: `MTLCommandQueue`. Failure: `"newCommandQueue failed"`.
- `new_library`: compiles Metal Shading Language source at runtime
  (`newLibraryWithSource:options:error:`). `source` is encoded as UTF-8 bytes. Failures:
  `"shader source is not valid UTF-8"` (invalid encoding), or the `NSError` localized
  description from Metal (fallback `"Metal shader compilation failed"`).
- `new_library_with_options`: like `new_library`, but passes the `MTLCompileOptions` held by
  `options` (fast-math mode and language version). Invalid `options` fails with
  `"invalid compile options handle"`; other failures match `new_library`. The options handle can
  be reused for subsequent compilations and closed after the library is created.
- `new_library_from_file`: loads a precompiled `.metallib` from `path`
  (`newLibraryWithURL:error:`). `path` is UTF-8. Empty path is rejected
  (`BM_ERR_INVALID`; empty paths are not passed to Metal); invalid UTF-8 is rejected; load
  errors report the `NSError` description (fallback `"newLibraryWithURL failed"`).
- `new_library_from_bytes`: loads a precompiled `.metallib` from an in-memory byte slice
  (`newLibraryWithData:error:`). Empty `data` is rejected; load errors report the `NSError`
  description (fallback `"newLibraryWithData failed"`).
- `new_pipeline`: builds a compute pipeline state from a function and this device. Invalid
  device/function handles fail; pipeline creation errors report the `NSError` description
  (fallback `"newComputePipelineStateWithFunction failed"`).
- `new_heap`: shared-storage heap of `size` bytes (`storageMode = Shared`). `size == 0` fails
  with `"heap size must be nonzero"`.
- `new_heap_with_storage`: same, with `MTLHeapDescriptor.storageMode` set to shared or private.
  Buffers later allocated with `Heap.new_buffer` inherit the heap's storage mode (private heap
  buffers reject CPU access).
- `new_texture`: shared-storage 2D texture, no mipmaps, usage shader read + shader write.
  `width` and `height` are pixels and must be `1..=16384`; otherwise fails with
  `"texture dimensions must be nonzero"` or `"texture dimensions exceed 16384"`. Allocation
  failure: `"newTextureWithDescriptor failed"`.
- `new_texture_with_storage`: same as `new_texture`, with storage mode shared or private (usage
  is still shader read + write; no mipmaps). Private textures reject CPU `write`/`read` and use
  blit copies.
- `new_sampler`: nearest/linear min+mag filter, address mode applied to `s`, `t`, and `r`.
  No mip filter, border color, or anisotropy options are exposed.
- `new_shared_event`: `MTLSharedEvent` whose signaled value starts at 0.
- `new_event`: `MTLEvent` for GPU-side signal/wait synchronization (failure:
  `"newEvent failed"`). Unlike `SharedEvent`, it has no CPU signaled-value get/set or timed CPU
  wait; use `CommandBuffer.encode_signal` / `encode_wait`.
- `new_argument_encoder`: builds an `MTLArgumentEncoder` from `descriptors` (see Argument
  buffers below). Empty descriptor array fails with `"argument encoder requires at least one
  20-byte descriptor entry"`; Tier1-only devices fail with `"argument buffer tier 2 is
  required"` (`BM_ERR_UNSUPPORTED`); allocation failure `"newArgumentEncoderWithArguments
  failed"`.
- `new_residency_set`: creates an `MTLResidencySet`. On a device that does not support it,
  fails with `"residency sets are unavailable on this device"` (`BM_ERR_UNSUPPORTED`); creation
  errors report the `NSError` description (fallback `"newResidencySetWithDescriptor failed"`).
  Check `supports_residency_sets()` first and see Residency sets below.

## Buffer

```blood
pub fn Buffer.length(b: Buffer) -> u64 needs { MetalSys }
pub fn Buffer.storage_mode(b: Buffer) -> StorageMode needs { MetalSys }
pub fn Buffer.contents_address(b: Buffer) -> u64 needs { MetalSys }
pub fn Buffer.write(b: Buffer, offset: u64, data: [u8]) needs { MetalSys } fails { Error }
pub fn Buffer.read(b: Buffer, offset: u64, mut dst: [u8]) needs { MetalSys } fails { Error }
pub fn Buffer.write_u16(b: Buffer, elem_offset: u64, data: [u16]) needs { MetalSys } fails { Error }
pub fn Buffer.read_u16(b: Buffer, elem_offset: u64, mut dst: [u16]) needs { MetalSys } fails { Error }
pub fn Buffer.counter_value(b: Buffer) -> u64 needs { MetalSys } fails { Error }
pub fn Buffer.write_f32(b: Buffer, elem_offset: u64, data: [f32]) needs { MetalSys } fails { Error }
pub fn Buffer.read_f32(b: Buffer, elem_offset: u64, mut dst: [f32]) needs { MetalSys } fails { Error }
pub fn Buffer.close(move b: Buffer) needs { MetalSys }
```

- **Units:** byte methods use a byte `offset`; `f32` methods use a **f32 element** `elem_offset`
  (converted to `elem_offset * 4` bytes; the shim also checks for multiplication overflow).
  Buffer lengths and offsets are `u64`.
- `length`: allocation size in bytes (`0` for an invalid handle).
- `storage_mode`: `.Private` for private storage, otherwise `.Shared` (including for an invalid
  handle). Never fails.
- `contents_address`: raw host address of the buffer's `contents` for a shared buffer; `0` for
  a private buffer or invalid handle. For interop only (for example passing to
  `Device.new_buffer_no_copy`); do not read/write through it from Blood, use `write`/`read`.
- `write`/`read`: direct `memcpy` of `data.len` / `dst.len` bytes into/out of shared storage.
  Private buffers are rejected before the range check with `"buffer storage is private; CPU
  access unavailable"`. Range check: requires `offset <= length` and `len <= length - offset`;
  otherwise fails with `"buffer access out of range"`. Invalid handle: `"invalid buffer handle"`.
  A shared buffer with null contents fails with `"buffer has no CPU-visible contents"`.
  A zero-length operation returns success immediately, before handle, private, and range checks.
  Use a blit encoder (`Blit.copy_buffer`/`fill_buffer`) to populate or read back private buffers.
- `write_u16`/`read_u16`: offsets and lengths count 16-bit words. Bits are copied unchanged,
  including signed, FP16 and BF16 bit patterns. The shim checks multiplication and byte bounds.
- `counter_value`: atomic load of the first shared `u64`. See `add_completed_counter` below.
- `write_f32`/`read_f32`: `data`/`dst` length is the number of f32 elements (4 bytes each).
  Overflow failures: `"bm_buffer_write_f32: element offset overflow"`, `"bm_buffer_write_f32:
  count overflow"` (and the `read_f32` equivalents), then the same byte checks/messages. A
  zero-element call with a non-overflowing `elem_offset` delegates a zero-length byte operation
  and returns success before handle/private/range checks.
- Passing a `Vec<f32>` or `Vec<u8>` where a slice is expected borrows it; for reading into a
  fixed array pass `mut arr` (for example `bo.read_f32(0, mut got)?`). Out slices are written in
  place.
- CPU/GPU synchronization: these access shared memory from the CPU. Do not read results before
  `CommandBuffer.wait` (or an event) says the GPU is done; do not mutate while the GPU reads.

## Queue

```blood
pub fn Queue.new_command_buffer(q: Queue) -> CommandBuffer needs { MetalSys } fails { Error }
pub fn Queue.new_command_buffer_unretained(q: Queue) -> CommandBuffer needs { MetalSys } fails { Error }
pub fn Queue.new_command_buffer_with_descriptor(q: Queue, retained: bool) -> CommandBuffer needs { MetalSys } fails { Error }
pub fn Queue.add_residency_set(q: Queue, s: ResidencySet) needs { MetalSys } fails { Error }
pub fn Queue.remove_residency_set(q: Queue, s: ResidencySet) needs { MetalSys } fails { Error }
pub fn Queue.close(move q: Queue) needs { MetalSys }
```

- `new_command_buffer`: creates an uncommitted `MTLCommandBuffer` from the queue (`commandBuffer`,
  retaining referenced resources). Failure: `"commandBuffer failed"`.
- `new_command_buffer_unretained`: creates an uncommitted command buffer with
  `commandBufferWithUnretainedReferences`. It does not retain resources it references; keep every
  buffer/texture/sampler/pipeline alive until the command buffer completes. Failure:
  `"commandBufferWithUnretainedReferences failed"`.
- `new_command_buffer_with_descriptor(q, retained)`: creates a command buffer with a
  `MTLCommandBufferDescriptor` whose `retainedReferences` is `retained` (`commandBufferWithDescriptor:`).
  `retained = true` retains referenced resources; `retained = false` behaves like the unretained
  variant. Failure: `"commandBufferWithDescriptor failed"`.
- `add_residency_set` / `remove_residency_set`: attach or detach an `MTLResidencySet` on the
  queue (`addResidencySet:` / `removeResidencySet:`). Invalid handles fail with
  `"invalid queue or residency set handle"`; if the selector is unavailable, fails with
  `"queue residency sets unavailable"` (`BM_ERR_UNSUPPORTED`). See Residency sets for the
  required lifecycle.

## Library and Function

```blood
pub fn Library.new_function(lib: Library, name: str) -> Function needs { MetalSys } fails { Error }
pub fn Library.new_function_with_constants(lib: Library, name: str, constants: [FunctionConstant]) -> Function needs { MetalSys } fails { Error }
pub fn Library.close(move lib: Library) needs { MetalSys }
pub fn Function.close(move f: Function) needs { MetalSys }
```

- `new_function`: looks up a kernel by name (`newFunctionWithName:`). Empty name/invalid UTF-8
  fails; a missing function fails with `"Metal function not found in library"`.
- `new_function_with_constants`: compiles one kernel specialized with indexed scalar function
  constants (`newFunctionWithName:constantValues:error:`), covering bool, uint, int and float.
  The shader declares namespace-scope constants such as
  `constant bool NEGATE [[function_constant(0)]];` and the caller passes
  `FunctionConstant { index: 0, value: .Bool(true) }` (and similarly `.Uint`, `.Int`, `.Float`).
  Missing function names fail with `"Metal function not found in library"`. Malformed records
  fail before Metal: non-16-byte-multiple records (`"function constant records must be 16
  bytes each"`), duplicate indices (`"duplicate function constant index"`), unknown type codes
  (`"unknown function constant type code"`), bool values other than 0/1 (`"bool function
  constant value must be 0 or 1"`), and values above 32 bits (`"function constant value must
  fit in 32 bits"`).
  The shim then checks every supplied index and type against the function's Metal reflection
  (`MTLFunction.functionConstantsDictionary`) **before applying any value**: indices must be
  `< 65536` (`"function constant index must be < 65536"`; extreme `u32` indices are rejected
  without reaching a Metal assertion), declared by the kernel (`"unknown function constant
  index"`), and match the supported scalar type and the supplied variant (`"function constant
  type mismatch"`; unsupported declared types fail with `"unsupported function constant type"`).
  Validation covers the whole input before `MTLFunctionConstantValues` is populated, so an
  unknown index is never silently ignored. Optional constants (`required == false`, e.g.
  guarded in MSL with `is_function_constant_defined`) may be omitted or supplied and are
  validated/applied the same way. An empty `constants` slice is valid for ordinary lookup
  through the same path. Build each specialized function's pipeline explicitly with
  `Device.new_pipeline`; see `PipelineCache` below for cache semantics.

## PipelineCache

```blood
pub fn Library.new_pipeline_cache(lib: Library) -> PipelineCache needs { MetalSys } fails { Error }
pub fn PipelineCache.get(cache: PipelineCache, name: str) -> Pipeline needs { MetalSys } fails { Error }
pub fn PipelineCache.count(cache: PipelineCache) -> u64 needs { MetalSys }
pub fn PipelineCache.close(move cache: PipelineCache) needs { MetalSys }
```

Each cache retains one library. `get` looks up an ordinary compute function by name
and creates its pipeline on first use. Calls are synchronized within a cache. Failed
lookups do not change `count()`. Close each returned pipeline once, even on a hit.
Closing the cache releases its entries; previously returned handles stay valid.
No global state, file writes or cross-library sharing. For repeated dispatches of
the same kernel, keep the returned pipeline outside the loop.

**Specialized functions are not part of the name-only cache.** `PipelineCache` has no
constants API and never sees `Library.new_function_with_constants` calls. Construct
specialized functions explicitly and compile each with `Device.new_pipeline`; that path
does not read or insert cache entries, so `cache.count()` is unchanged and a cache hit for
the bare function name remains the unspecialized pipeline.

## Pipeline

```blood
pub fn Device.new_pipeline(d: Device, f: Function) -> Pipeline needs { MetalSys } fails { Error }
pub fn Pipeline.max_threads(p: Pipeline) -> u64 needs { MetalSys }
pub fn Pipeline.thread_execution_width(p: Pipeline) -> u64 needs { MetalSys }
pub fn Pipeline.close(move p: Pipeline) needs { MetalSys }
```

- `Device.new_pipeline`: creates an `MTLComputePipelineState` from any `Function`, including
  functions returned by `Library.new_function_with_constants`. Specialized pipelines are
  explicit objects (not cached by name); create them once and reuse the returned handle.
- `max_threads`: `maxTotalThreadsPerThreadgroup` for this pipeline (e.g. 1024 on M5). Use it to
  choose a threadgroup size: the shim does **not** validate `tx * ty * tz` against this limit,
  so keep `tx * ty * tz <= pipe.max_threads()` yourself. `0` for an invalid handle.
- `thread_execution_width`: `threadExecutionWidth` (SIMD/execution width in threads); `0` for
  an invalid handle. Never fails.

## CompileOptions

```blood
pub fn CompileOptions.new() -> CompileOptions needs { MetalSys }
pub fn CompileOptions.set_fast_math(o: CompileOptions, enabled: bool) needs { MetalSys }
pub fn CompileOptions.set_language_version(o: CompileOptions, version: LanguageVersion) needs { MetalSys } fails { Error }
pub fn CompileOptions.close(move o: CompileOptions) needs { MetalSys }
```

- `new`: allocates an `MTLCompileOptions` handle. Never fails (returns a zero handle only if
  allocation failed).
- `set_fast_math`: sets `mathMode` to fast (`MTLMathModeFast`) when `true` and safe
  (`MTLMathModeSafe`) when `false`. Never fails; a no-op for an invalid handle.
- `set_language_version`: sets `languageVersion` for MSL 3.0, 3.1, 3.2, 4.0, or 4.1. Invalid
  options handle fails with `"invalid compile options handle"`. `V4_0`/`V4_1` require macOS 26
  or newer; on older systems fails with `"Metal 4.x language version requires macOS 26 or newer"`
  (`BM_ERR_UNSUPPORTED`).
- `close`: releases the options handle. Options can be reused across `new_library_with_options`
  calls; close after the last library is created.

## CommandBuffer

```blood
pub fn CommandBuffer.compute_encoder(cb: CommandBuffer) -> Encoder needs { MetalSys } fails { Error }
pub fn CommandBuffer.blit_encoder(cb: CommandBuffer) -> Blit needs { MetalSys } fails { Error }
pub fn CommandBuffer.commit(cb: CommandBuffer) needs { MetalSys } fails { Error }
pub fn CommandBuffer.wait(cb: CommandBuffer) needs { MetalSys } fails { Error }
pub fn CommandBuffer.wait_until_scheduled(cb: CommandBuffer) needs { MetalSys } fails { Error }
pub fn CommandBuffer.status(cb: CommandBuffer) -> Status needs { MetalSys }
pub fn CommandBuffer.gpu_time_ns(cb: CommandBuffer) -> u64 needs { MetalSys }
pub fn CommandBuffer.error_message(cb: CommandBuffer) -> str needs { MetalSys }
pub fn CommandBuffer.close(move cb: CommandBuffer) needs { MetalSys }
pub fn CommandBuffer.encode_signal_event(cb: CommandBuffer, e: SharedEvent, value: u64) needs { MetalSys } fails { Error }
pub fn CommandBuffer.encode_wait_event(cb: CommandBuffer, e: SharedEvent, value: u64) needs { MetalSys } fails { Error }
pub fn CommandBuffer.encode_signal(cb: CommandBuffer, e: Event, value: u64) needs { MetalSys } fails { Error }
pub fn CommandBuffer.encode_wait(cb: CommandBuffer, e: Event, value: u64) needs { MetalSys } fails { Error }
pub fn CommandBuffer.add_completed_counter(cb: CommandBuffer, counter: Buffer) needs { MetalSys } fails { Error }
```

- `compute_encoder`: creates a compute encoder (`computeCommandEncoder`). Only one encoder
  should be active at a time; finish with `Encoder.end` before creating another. Failure:
  `"computeCommandEncoder failed"`.
- `blit_encoder`: creates a blit encoder (`blitCommandEncoder`). Finish with `Blit.end` before
  creating another encoder or committing; invalid command buffer fails with
  `"invalid command buffer handle"`, creation failure `"blitCommandEncoder failed"`.
- `commit`: enqueues the command buffer (`commit`). Returns success if the handle is valid;
  GPU/runtime failures surface from `wait`, `status`, and `error_message`.
- `wait`: blocks in `waitUntilCompleted` until the command buffer finishes. Succeeds only if
  the final status is `Completed`. Otherwise fails with the command buffer's `NSError`
  localized description, or fallback `"command buffer failed"` (status `Error`) /
  `"command buffer did not complete"` (any other non-completed status). `wait` is synchronous;
  the only asynchronous completion hook exposed is `add_completed_counter` (no arbitrary Blood
  callback closures).
- `wait_until_scheduled`: blocks in `waitUntilScheduled` until the command buffer is scheduled
  for execution (call after `commit`). Invalid handle fails with `"invalid command buffer
  handle"`. It does not check the final status or error (Metal's method returns void); call
  `wait` or inspect `status` / `error_message` for completion and failures.
- `status`: non-failing snapshot of `MTLCommandBufferStatus` mapped to `Status`.
- `gpu_time_ns`: GPU execution time Metal reports for a completed command buffer, in
  **nanoseconds**: `(GPUEndTime - GPUStartTime) * 1e9`, truncated to `u64`. Returns `0` when
  unavailable (invalid handle, either timestamp `<= 0`, or end not after start). Never fails.
  Call after `wait` (or once status is `Completed`) for a meaningful value; it measures GPU
  time, not CPU wall time or queue wait.
- `error_message`: localized description of the command buffer's error, truncated to 1024
  bytes; `""` when there is no error or the handle is invalid. Never fails.
- `encode_signal_event` / `encode_wait_event`: record `encodeSignalEvent:value:` /
  `encodeWaitForEvent:value:` on the command buffer. Call these between creating the command
  buffer and committing it (typically after `Encoder.end`). Invalid command buffer/event
  handles fail with `"invalid command buffer or event handle"`. The GPU signals/waits on the
  `SharedEvent` reaching `value` (Metal waits for `signaledValue >= value`). The shim entry
  points cast the event to `id<MTLEvent>`, so both event kinds work internally; Blood keeps
  the typed methods separate (`SharedEvent` here, `Event` with `encode_signal`/`encode_wait`).
- `encode_signal` / `encode_wait`: the `MTLEvent` counterparts, using the same shim entry points
  and calling `encodeSignalEvent:value:` / `encodeWaitForEvent:value:`. Call between creation
  and commit; invalid handles fail with `"invalid command buffer or event handle"`. Plain
  `MTLEvent` has no CPU signaled-value get/set or timed CPU wait.
- `add_completed_counter`: registers a Metal completion handler (`addCompletedHandler`) that
  atomically increments the first `u64` of `counter` by 1 when the command buffer completes.
  `counter` must be a shared-storage buffer with CPU-visible contents (at least 8 bytes; zero
  the first `u64` to start). The handler retains the buffer even on an unretained command
  buffer. For no-copy memory, keep the backing allocation alive through completion.
  Register before `commit`. Poll via `counter.counter_value()?`; avoid ordinary reads
  and writes while a handler might be updating the counter.

### Command buffer lifecycle

1. `let cb = queue.new_command_buffer()?` (or `new_command_buffer_unretained()` /
   `new_command_buffer_with_descriptor(retained)`)
2. Create one encoder: `let enc = cb.compute_encoder()?` or `let blit = cb.blit_encoder()?`
3. For compute: `enc.set_pipeline(pipe)?`, bind buffers/textures/samplers/bytes or use
   `set_argument_buffer`, declare resources with `use_buffer`/`use_texture`/`use_heap`, set
   threadgroup memory, then `enc.dispatch(...)?` or `enc.dispatch_threads(...)?`. You can
   insert `enc.memory_barrier(scope)?` between dependent dispatches. For blit:
   call `fill_buffer` / `copy_buffer` / `copy_buffer_to_texture` / `copy_texture_to_buffer`.
4. End the encoder: `enc.end()?` or `blit.end()?` (must happen before commit)
5. Optionally encode synchronization: `cb.encode_signal_event(ev, value)?` /
   `cb.encode_wait_event(ev, value)?` for `SharedEvent`, or `cb.encode_signal(ev, value)?` /
   `cb.encode_wait(ev, value)?` for `Event`
6. Optionally `cb.add_completed_counter(counter)?` before commit
7. `cb.commit()?`
8. `cb.wait()?` (optionally `cb.wait_until_scheduled()?` first; or poll `cb.status()` /
   inspect `cb.error_message()`; after completion `cb.gpu_time_ns()` reports GPU duration in
   nanoseconds, or 0 if unavailable)
9. Close the encoder (`enc` or `blit`), then `cb`, then remaining resources in reverse creation
   order.

## Encoder

### Batch binding and grid helpers

```blood
pub fn Buffer.at(b: Buffer, offset: u64) -> BufferBinding
pub fn Encoder.set_buffers(enc: Encoder, first: u64, bindings: [BufferBinding]) needs { MetalSys } fails { Error }
pub fn Encoder.set_u32s(enc: Encoder, index: u64, data: [u32]) needs { MetalSys } fails { Error }
pub fn Encoder.set_u64s(enc: Encoder, index: u64, data: [u64]) needs { MetalSys } fails { Error }
pub fn Encoder.dispatch_1d(enc: Encoder, p: Pipeline, count: u64) needs { MetalSys } fails { Error }
pub fn Encoder.dispatch_2d(enc: Encoder, p: Pipeline, width: u64, height: u64) needs { MetalSys } fails { Error }
```

- `enc.set_buffers(1, [src.at(16), dst.at(0)])?` binds slots 1 and 2. A binding
  borrows its buffer and stores a **byte** offset. The batch must be nonempty,
  fit slots 0–30 and have each offset strictly below the buffer length. Validation
  precedes a single `setBuffers:offsets:withRange:` call. Match the shader's alignment.
- `set_u32s` and `set_u64s` copy 1–1024 or 1–512 native-endian elements into one
  slot (4 KiB maximum). These are contiguous scalars; supply padding yourself for
  vector and struct layouts. Example: `enc.set_u32s(0, [37u32, 11u32])?`.
- `dispatch_1d` and `dispatch_2d` bind `p`, then dispatch the exact **thread** grid.
  Each dimension must fit a positive `u32`. They cap groups at 256 threads and
  the pipeline maximum, using one SIMD width along X for multi-row grids. Edge
  groups can be smaller. Use explicit groups for algorithms with fixed geometry.

### Explicit commands

```blood
pub fn Encoder.set_pipeline(enc: Encoder, p: Pipeline) needs { MetalSys } fails { Error }
pub fn Encoder.memory_barrier(enc: Encoder, scope: BarrierScope) needs { MetalSys } fails { Error }
pub fn Encoder.set_buffer(enc: Encoder, index: u64, b: Buffer, offset: u64) needs { MetalSys } fails { Error }
pub fn Encoder.set_bytes(enc: Encoder, index: u64, data: [u8]) needs { MetalSys } fails { Error }
pub fn Encoder.dispatch(
    enc: Encoder,
    gx: u64,
    gy: u64,
    gz: u64,
    tx: u64,
    ty: u64,
    tz: u64,
) needs { MetalSys } fails { Error }
pub fn Encoder.dispatch_threads(enc: Encoder, gx: u64, gy: u64, gz: u64, tx: u64, ty: u64, tz: u64) needs { MetalSys } fails { Error }
pub fn Encoder.set_threadgroup_memory_length(enc: Encoder, index: u64, length: u64) needs { MetalSys } fails { Error }
pub fn Encoder.use_buffer(enc: Encoder, b: Buffer, usage: ResourceUsage) needs { MetalSys } fails { Error }
pub fn Encoder.use_texture(enc: Encoder, t: Texture, usage: ResourceUsage) needs { MetalSys } fails { Error }
pub fn Encoder.use_heap(enc: Encoder, h: Heap) needs { MetalSys } fails { Error }
pub fn Encoder.set_argument_buffer(enc: Encoder, b: Buffer, offset: u64, index: u64) needs { MetalSys } fails { Error }
pub fn Encoder.end(enc: Encoder) needs { MetalSys } fails { Error }
pub fn Encoder.set_texture(enc: Encoder, index: u64, t: Texture) needs { MetalSys } fails { Error }
pub fn Encoder.set_sampler(enc: Encoder, index: u64, s: Sampler) needs { MetalSys } fails { Error }
pub fn Encoder.close(move enc: Encoder) needs { MetalSys }
```

- `set_pipeline`: `setComputePipelineState:`. Invalid encoder/pipeline fails with
  `"invalid encoder or pipeline handle"`.
- `memory_barrier(scope)`: encodes `memoryBarrierWithScope:` for a compute encoder, ordering
  currently dispatched kernels before subsequent dispatches and making their side effects
  visible for the selected `.Buffers`, `.Textures`, or `.BuffersAndTextures` scope.
  The serial encoder returned by `compute_encoder` already orders dispatches.
  A barrier is valid there and provides explicit ordering for dependent dispatches
  on concurrent encoders. Invalid encoder
  fails with `"invalid encoder handle"`; the shim rejects zero or unknown scope bits with
  `"barrier scope must be buffers (1), textures (2), or both (3)"` (typed `BarrierScope`
  cannot produce an invalid code). The call requires macOS 10.14+.
- `set_buffer`: binds buffer `b` at argument-table `index` with byte `offset`
  (`setBuffer:offset:atIndex:`). Checks, in order: handles valid; `index < 31` (else
  `"buffer index must be < 31"`); `offset <= b.length()` (else `"buffer offset out of range"`).
  Note `offset` is bytes, not elements, and the check is only on the offset, not on how much
  the kernel reads.
- `set_bytes`: binds an inline byte payload at buffer `index` (`setBytes:length:atIndex:`).
  Checks: source non-null when non-empty; `data.len <= 4096` (else `"setBytes supports at most
  4096 bytes"`); `index < 31`. Zero-length data is allowed. No alignment check is done; keep
  payloads naturally aligned for the MSL parameter type (e.g. 4-byte payload for `float`).
  The payload is copied by Metal when encoding, so the Blood slice can be reused afterwards.
- `dispatch(gx, gy, gz, tx, ty, tz)`: `dispatchThreadgroups:threadsPerThreadgroup:`.
  `gx, gy, gz` are **threadgroup counts** per grid dimension; `tx, ty, tz` are **threads per
  threadgroup** per dimension. All six must be nonzero, otherwise it fails with
  `"threadgroup and grid dimensions must be nonzero"`. Total threads in flight per dimension
  are `gx*tx`, `gy*ty`, `gz*tz`. The shim does not check `tx*ty*tz` against
  `Pipeline.max_threads()`; do that in host code:

  ```blood
  let max_t: u64 = pipe.max_threads()
  let tx: u64 = if max_t >= 64 { 64 } else { max_t }
  // For n elements processed one per thread, with tx threads per group:
  let groups: u64 = (n + tx - 1) / tx
  enc.dispatch(groups, 1, 1, tx, 1, 1)?
  ```

  Existing tests: 256 threads as `dispatch(4, 1, 1, 64, 1, 1)`; example: 1024 threads as
  `dispatch(16, 1, 1, 64, 1, 1)`. A 1D grid is `dispatch(groups, 1, 1, tx, 1, 1)`.
- `dispatch_threads(gx, gy, gz, tx, ty, tz)`: `dispatchThreads:threadsPerThreadgroup:`. Here
  `gx, gy, gz` are **total threads per grid dimension** (not threadgroup counts), and
  `tx, ty, tz` are threads per threadgroup. All six must be nonzero, otherwise fails with
  `"threadgroup and grid dimensions must be nonzero"`. Metal may run non-uniform threadgroups
  to cover the requested grid. Contrast `dispatch` (threadgroup counts). The test's
  `dispatch_threads(100, 1, 1, 64, 1, 1)` launches 100 threads in 64-thread groups.
- `set_threadgroup_memory_length(index, length)`: declares dynamic threadgroup memory of
  `length` **bytes** at threadgroup buffer `index` (`setThreadgroupMemoryLength:atIndex:`,
  matching `[[threadgroup(index)]]`). `length` must be nonzero (`"threadgroup memory length
  must be nonzero"`); `index < 32` (`"threadgroup memory index must be < 32"`); invalid encoder
  fails with `"invalid encoder handle"`. Call before dispatch.
- `use_buffer` / `use_texture` / `use_heap`: tell the encoder which resources it uses
  (`useResource:usage:` / `useHeap:`), with `ResourceUsage` mapped to `MTLResourceUsage`
  (read/write/sample; `ReadWrite` is both). Useful for resources referenced by heaps or
  argument buffers, and the argument-buffer test calls `use_buffer(a, .Read)` /
  `use_buffer(out, .Write)`. Invalid handles fail with `"invalid encoder or buffer handle"` /
  `"invalid encoder or texture handle"` / `"invalid encoder or heap handle"`. The shim also
  rejects zero/unknown usage flags with `"invalid resource usage flags"` (unreachable from the
  typed enum).
- `set_argument_buffer(b, offset, index)`: binds a compute argument buffer as an ordinary
  buffer at `buffer(index)` (`setBuffer:offset:atIndex:`; compute argument buffers are bound
  through the regular buffer API). Checks: invalid handles `"invalid encoder or argument buffer
  handle"`; `index < 31` (`"buffer index must be < 31"`); `offset <= b.length()` (else
  `"argument buffer offset out of range"`). Bind it at the kernel's `[[buffer(index)]]` slot;
  resources encoded inside the argument buffer must also be made available to the encoder (see
  Argument buffers and `use_buffer`/`use_texture`/`use_heap`).
- `set_texture`: binds texture at argument-table texture `index`. Index must be `< 32`
  (`"texture index must be < 32"`); invalid handles fail.
- `set_sampler`: binds sampler at argument-table sampler `index`. Index must be `< 16`
  (`"sampler index must be < 16"`); invalid handles fail.
- `end`: `endEncoding`. Must be called before committing the command buffer. Subsequent
  encoding on the same encoder is invalid (the shim only checks the handle, not encoder state).
- `close`: releases the encoder handle. Call `end()` first and follow the lifecycle above.
- Argument-table index limits are independent: buffers `< 31`, textures `< 32`, samplers `< 16`,
  threadgroup memory `< 32`. The shim gives messages `"buffer index must be < 31"`,
  `"texture index must be < 32"`, `"sampler index must be < 16"`, `"threadgroup memory index
  must be < 32"`.

## Blit

```blood
pub fn CommandBuffer.blit_encoder(cb: CommandBuffer) -> Blit needs { MetalSys } fails { Error }
pub fn Blit.fill_buffer(b: Blit, buffer: Buffer, offset: u64, length: u64, value: u8) needs { MetalSys } fails { Error }
pub fn Blit.copy_buffer(b: Blit, src: Buffer, src_offset: u64, dst: Buffer, dst_offset: u64, length: u64) needs { MetalSys } fails { Error }
pub fn Blit.copy_buffer_to_texture(
    b: Blit,
    buffer: Buffer,
    buffer_offset: u64,
    bytes_per_row: u64,
    bytes_per_image: u64,
    texture: Texture,
    width: u64,
    height: u64,
) needs { MetalSys } fails { Error }
pub fn Blit.copy_texture_to_buffer(
    b: Blit,
    texture: Texture,
    buffer: Buffer,
    buffer_offset: u64,
    bytes_per_row: u64,
    bytes_per_image: u64,
    width: u64,
    height: u64,
) needs { MetalSys } fails { Error }
pub fn Blit.end(b: Blit) needs { MetalSys } fails { Error }
pub fn Blit.close(move b: Blit) needs { MetalSys }
```

- `CommandBuffer.blit_encoder`: creates an `MTLBlitCommandEncoder` (`blitCommandEncoder`).
  Only one encoder may be active on a command buffer at a time; finish with `Blit.end` before
  creating another encoder or committing. Invalid command buffer fails with `"invalid command
  buffer handle"`; creation failure `"blitCommandEncoder failed"`.
- `fill_buffer(buffer, offset, length, value)`: fills `length` **bytes** starting at byte
  `offset` in `buffer` with the byte `value` (`fillBuffer:range:value:`). Bounds: `offset <=
  buffer.length()` and `length <= buffer.length() - offset`, else fails with `"blit fill range
  out of bounds"`. Zero `length` is allowed (and skipped when calling Metal). Invalid handles
  fail with `"invalid blit encoder or buffer handle"`. Works on shared and private buffers.
- `copy_buffer(src, src_offset, dst, dst_offset, length)`: copies `length` **bytes** from `src`
  at byte `src_offset` to `dst` at byte `dst_offset` (`copyFromBuffer:sourceOffset:toBuffer:
  destinationOffset:size:`). Both ranges are checked: `src_offset <= src.length()`, `length <=
  src.length() - src_offset`, `dst_offset <= dst.length()`, `length <= dst.length() -
  dst_offset`; failure message `"blit copy range out of bounds"`. Zero `length` is allowed.
  Invalid handles fail with `"invalid blit encoder or buffer handle"`. Shared/private source
  and destination combinations are permitted by Metal; keep the two buffers alive until
  completion.
- `copy_buffer_to_texture(buffer, buffer_offset, bytes_per_row, bytes_per_image, texture,
  width, height)`: copies a 2D region `width`×`height` from `buffer` into `texture` mip level
  **0**, slice **0**, origin `(0, 0)` (`copyFromBuffer:sourceOffset:sourceBytesPerRow:
  sourceBytesPerImage:sourceSize:toTexture:destinationSlice:destinationLevel:
  destinationOrigin:`).
  - `width` and `height` are pixels and must be nonzero and `<= texture.width()` /
    `<= texture.height()`; otherwise `"blit texture region out of bounds"`. The format must
    have a known bytes-per-pixel (`"texture has unsupported pixel format"`).
  - `bytes_per_row` is the source row stride in bytes and must be `>= width *
    bytes_per_pixel` (`"bytes_per_row is smaller than width * bytes_per_pixel"`).
  - `bytes_per_image` is the source image stride. Passing `0` uses `bytes_per_row * height`;
    a nonzero value must still be `>= bytes_per_row * height`, otherwise `"bytes_per_image is
    smaller than bytes_per_row * height"`. The effective image size is that `bytes_per_image`
    (or computed `bytes_per_row * height` when `0`).
  - Buffer range: `buffer_offset <= buffer.length()` and effective image bytes `<=
    buffer.length() - buffer_offset`; else `"blit source buffer range out of bounds"`.
  - Invalid handles fail with `"invalid blit encoder, buffer or texture handle"`. Uploads into
    private or shared textures (the usual way to populate a private texture).
- `copy_texture_to_buffer(texture, buffer, buffer_offset, bytes_per_row, bytes_per_image,
  width, height)`: the reverse copy, reading texture slice **0**, mip level **0**, region
  `(0, 0, width, height)` into `buffer` at `buffer_offset`, with destination row stride
  `bytes_per_row` and destination image stride `bytes_per_image` (`copyFromTexture:sourceSlice:
  sourceLevel:sourceOrigin:sourceSize:toBuffer:destinationOffset:destinationBytesPerRow:
  destinationBytesPerImage:`).
  - Same region check (`"blit texture region out of bounds"`), format check, row-stride check
    (`"bytes_per_row is smaller than width * bytes_per_pixel"`), and `bytes_per_image` rule
    (`0` -> `bytes_per_row * height`; nonzero must be `>= bytes_per_row * height`, else
    `"bytes_per_image is smaller than bytes_per_row * height"`).
  - Buffer range uses effective image bytes: `buffer_offset <= buffer.length()` and image
    bytes `<= buffer.length() - buffer_offset`; else `"blit destination buffer range out of
    bounds"`.
  - Invalid handles fail with `"invalid blit encoder, buffer or texture handle"`. Use this to
    read back a private texture into a shared buffer.
- `end`: `endEncoding`. Must be called before committing the command buffer; without it the
  command buffer remains open/committing may fail. Invalid handle fails with `"invalid blit
  encoder handle"`.
- `close`: releases the blit encoder handle. Call `end()` first, keep resources alive until the
  command buffer completes, and close the blit encoder before closing the command buffer.
- Neither copy takes a texture origin, slice, or mip level: source/destination region starts at
  `(0, 0)`, slice 0, mip level 0. There is no mipmap-generation helper or texture-to-texture
  copy.

## Heap

```blood
pub fn Device.new_heap(d: Device, size: u64) -> Heap needs { MetalSys } fails { Error }
pub fn Device.new_heap_with_storage(d: Device, size: u64, mode: StorageMode) -> Heap needs { MetalSys } fails { Error }
pub fn Heap.size(h: Heap) -> u64 needs { MetalSys }
pub fn Heap.used_size(h: Heap) -> u64 needs { MetalSys }
pub fn Heap.max_available_size(h: Heap) -> u64 needs { MetalSys }
pub fn Heap.new_buffer(h: Heap, length: u64) -> Buffer needs { MetalSys } fails { Error }
pub fn Heap.close(move h: Heap) needs { MetalSys }
```

- `Device.new_heap` uses `MTLStorageModeShared`; `Device.new_heap_with_storage` selects shared
  or private storage. Both reject `size == 0` (`"heap size must be nonzero"`); allocation
  failure reports `"newHeapWithDescriptor failed"`.
- `size`: requested heap size in bytes. `used_size`: currently allocated bytes
  (`usedSize`). `max_available_size`: `maxAvailableSizeWithAlignment:16` in bytes (alignment 16).
  All return `0` for an invalid handle.
- `new_buffer`: sub-allocates an `MTLBuffer` of `length` **bytes** from the heap using the
  heap's storage mode (so a private heap yields private buffers). Like `Device.new_buffer`,
  `length == 0` becomes `1`. It never grows the heap: when the allocation does not fit, it
  fails with `"heap buffer allocation failed (heap full?)"`.
- Buffers allocated from a heap are ordinary `Buffer` values (same `length`/`storage_mode`/
  `contents_address`/read/write/close APIs; CPU read/write only works on shared-storage heap
  buffers). The repo's tests close heap buffers before closing the heap. Use
  `Encoder.use_heap(enc, h)` when a compute encoder needs heap-backed resources; keep the heap
  and its buffers alive until GPU work finishes.

## Texture

```blood
pub fn Device.new_texture(d: Device, width: u64, height: u64, format: TextureFormat) -> Texture needs { MetalSys } fails { Error }
pub fn Device.new_texture_with_storage(d: Device, width: u64, height: u64, format: TextureFormat, mode: StorageMode) -> Texture needs { MetalSys } fails { Error }
pub fn Texture.width(t: Texture) -> u64 needs { MetalSys }
pub fn Texture.height(t: Texture) -> u64 needs { MetalSys }
pub fn Texture.byte_size(t: Texture) -> u64 needs { MetalSys }
pub fn Texture.storage_mode(t: Texture) -> StorageMode needs { MetalSys }
pub fn Texture.write(t: Texture, data: [u8]) needs { MetalSys } fails { Error }
pub fn Texture.read(t: Texture, mut dst: [u8]) needs { MetalSys } fails { Error }
pub fn Texture.close(move t: Texture) needs { MetalSys }
pub fn Encoder.set_texture(enc: Encoder, index: u64, t: Texture) needs { MetalSys } fails { Error }
```

- Dimensions are pixels, `width`/`height` in `1..=16384` at creation. 2D, mipmapped `NO`,
  shader read/write usage, format from `TextureFormat`. `new_texture` uses shared storage;
  `new_texture_with_storage` selects shared or private storage (same dimension/format checks
  and `"newTextureWithDescriptor failed"` allocation failure).
- `storage_mode`: `.Private` for private storage, otherwise `.Shared` (including for an invalid
  handle). Never fails.
- Bytes per pixel and total byte size (`width * height * bytes_per_pixel`):

  | Format | Bytes/pixel | Example 4x4 | Example 2x2 |
  | --- | --- | --- | --- |
  | `Rgba8Unorm` | 4 | 64 | 16 |
  | `R32Float` | 4 | 64 | 16 |
  | `Rgba16Float` | 8 | 128 | 32 |
  | `Rgba32Float` | 16 | 256 | 64 |
  | `Bgra8Unorm` | 4 | 64 | 16 |
  | `R16Float` | 2 | 32 | 8 |
  | `Rg16Float` | 4 | 64 | 16 |

- `width`, `height`, `byte_size`: return `0` for an invalid handle. `byte_size` is computed
  from the width/height/format.
- `write`/`read`: full-surface replace/read of mip level 0, rows tightly packed
  (`bytesPerRow = width * bytes_per_pixel`). Shared storage only: a private texture fails with
  `"texture storage is private; use a blit encoder for upload"` (`write`) or `"texture storage
  is private; use a blit encoder for readback"` (`read`), checked before the length test. The
  slice length must equal `byte_size` exactly; otherwise fails with `"texture byte length does
  not match width*height*format"`. Invalid handles fail with `"invalid texture handle"`.
  Typical use: encode pixel bytes into a `Vec<u8>`/`[u8]` for `write`, pass a zeroed buffer of
  `byte_size` bytes for `read`. For private textures, upload with
  `Blit.copy_buffer_to_texture` and read back with `Blit.copy_texture_to_buffer`.
- `set_texture`: binds the texture to the compute encoder at texture index `< 32`. The kernel
  declares e.g. `texture2d<float, access::read> tex [[texture(0)]]`; creation grants both read
  and write usage. Shared and private textures can be bound.
- CPU `write`/`read` work on shared-storage textures; synchronize with `wait` before reading
  GPU-written textures. Private textures are transferred only through a blit encoder (and then
  `wait`/read the shared staging buffer).

## Sampler

```blood
pub fn Device.new_sampler(d: Device, filter: Filter, address: AddressMode) -> Sampler needs { MetalSys } fails { Error }
pub fn Encoder.set_sampler(enc: Encoder, index: u64, s: Sampler) needs { MetalSys } fails { Error }
pub fn Sampler.close(move s: Sampler) needs { MetalSys }
```

- `new_sampler`: sets both min and mag filter to `filter` and `sAddressMode`, `tAddressMode`,
  `rAddressMode` all to `address`. Failure: `"newSamplerStateWithDescriptor failed"`.
- `set_sampler`: binds at sampler index `< 16`; invalid encoder/sampler fails. The kernel
  declares e.g. `sampler s [[sampler(0)]]`.

## SharedEvent

```blood
pub fn Device.new_shared_event(d: Device) -> SharedEvent needs { MetalSys } fails { Error }
pub fn SharedEvent.signaled_value(e: SharedEvent) -> u64 needs { MetalSys }
pub fn SharedEvent.set_signaled_value(e: SharedEvent, value: u64) needs { MetalSys }
pub fn SharedEvent.wait_until(e: SharedEvent, value: u64, timeout_ms: u64) -> bool needs { MetalSys } fails { Error }
pub fn SharedEvent.close(move e: SharedEvent) needs { MetalSys }
pub fn CommandBuffer.encode_signal_event(cb: CommandBuffer, e: SharedEvent, value: u64) needs { MetalSys } fails { Error }
pub fn CommandBuffer.encode_wait_event(cb: CommandBuffer, e: SharedEvent, value: u64) needs { MetalSys } fails { Error }
```

- `MTLSharedEvent` synchronization. New events start at signaled value `0`.
- `signaled_value`: current `signaledValue`; `0` for an invalid handle (never fails).
- `set_signaled_value`: CPU-side update (`setSignaledValue:`); no error path and a no-op for an
  invalid handle.
- `wait_until(e, value, timeout_ms)`: CPU blocks in `waitUntilSignaledValue:timeoutMS:` for up
  to `timeout_ms` **milliseconds** until the event reaches `value` (`>= value`). On success it
  returns `true` (the current shim never returns `false`: timeout and invalid handle fail
  through `fails { Error }`, with `"timed out waiting for shared event"` or `"invalid event
  handle"`).
- `encode_signal_event(cb, e, value)`: when the GPU command buffer reaches this point, it
  signals `value`.
- `encode_wait_event(cb, e, value)`: the GPU command buffer waits there until the event is at
  least `value` (another command buffer, or the CPU via `set_signaled_value`, can satisfy it).
- `MTLEvent` (non-shared) is exposed separately as `Event` (GPU signal/wait only; use
  `Device.new_event` and `CommandBuffer.encode_signal`/`encode_wait`).
- Typical CPU/GPU test flow: `ev.set_signaled_value(3)` → `ev.wait_until(3, 100)?`; then
  `cb.encode_signal_event(ev, 11)?`, `cb.commit()?`, `cb.wait()?`, after which
  `ev.signaled_value() == 11`.

## Event

```blood
pub fn Device.new_event(d: Device) -> Event needs { MetalSys } fails { Error }
pub fn Event.close(move e: Event) needs { MetalSys }
pub fn CommandBuffer.encode_signal(cb: CommandBuffer, e: Event, value: u64) needs { MetalSys } fails { Error }
pub fn CommandBuffer.encode_wait(cb: CommandBuffer, e: Event, value: u64) needs { MetalSys } fails { Error }
```

- `Event` wraps an `MTLEvent` for GPU-side signal/wait synchronization across command buffers
  and queues on the same device. `new_event` calls `[device newEvent]`; failure is
  `"newEvent failed"`. It has no CPU signaled-value get/set or timed CPU wait; use `SharedEvent`
  when the CPU needs to observe or satisfy the event.
- `encode_signal(cb, e, value)` / `encode_wait(cb, e, value)`: record GPU signal/wait steps
  on the command buffer. Call them between creating the command buffer and committing it
  (typically after ending the encoder). The waiting GPU command buffer blocks until the event
  reaches `value`; another command buffer's signal or another queue can satisfy it. Invalid
  command buffer/event handles fail with `"invalid command buffer or event handle"`. Keep the
  event alive until all command buffers using it complete.
- **Shared vs typed methods:** `encode_signal_event`/`encode_wait_event` are typed for
  `SharedEvent`, while `encode_signal`/`encode_wait` are typed for `Event`. Internally both
  pairs call the same shim entry points (`bm_cb_encode_signal_event` / `bm_cb_encode_wait_event`),
  which treat the event handle as `id<MTLEvent>`; because `MTLSharedEvent` also conforms to
  `MTLEvent`, the shim accepts either event kind, but Blood keeps the typed methods separate.

## Argument buffers and ArgumentEncoder

```blood
pub fn Device.new_argument_encoder(d: Device, descriptors: [ArgumentDescriptor]) -> ArgumentEncoder needs { MetalSys } fails { Error }
pub fn ArgumentEncoder.encoded_length(e: ArgumentEncoder) -> u64 needs { MetalSys }
pub fn ArgumentEncoder.alignment(e: ArgumentEncoder) -> u64 needs { MetalSys }
pub fn ArgumentEncoder.set_argument_buffer(e: ArgumentEncoder, b: Buffer, offset: u64) needs { MetalSys } fails { Error }
pub fn ArgumentEncoder.set_buffer(e: ArgumentEncoder, index: u64, b: Buffer, offset: u64) needs { MetalSys } fails { Error }
pub fn ArgumentEncoder.set_texture(e: ArgumentEncoder, index: u64, t: Texture) needs { MetalSys } fails { Error }
pub fn ArgumentEncoder.set_sampler(e: ArgumentEncoder, index: u64, s: Sampler) needs { MetalSys } fails { Error }
pub fn ArgumentEncoder.close(move e: ArgumentEncoder) needs { MetalSys }
```

- `Device.new_argument_encoder`: builds an `MTLArgumentEncoder` from at least one
  `ArgumentDescriptor`. The wrapper serializes descriptors into 20-byte records (field order
  and private codes in "Enums and small types"); the shim rejects empty/misaligned descriptor
  bytes with `"argument encoder requires at least one 20-byte descriptor entry"`, invalid
  kind/access with `"invalid argument kind"`/`"invalid argument access kind"`, and devices that
  are not Tier2 with `"argument buffer tier 2 is required"` (`BM_ERR_UNSUPPORTED`). Guard
  tier-dependent tests with `dev.argument_buffer_tier() >= 1`; creation failure reports
  `"newArgumentEncoderWithArguments failed"`. A `BufferPointer` descriptor maps to
  `MTLDataTypePointer`, `Texture` to `MTLDataTypeTexture` (with `texture_type` 0 => 2D),
  `Sampler` to `MTLDataTypeSampler`; `access` maps to `MTLBindingAccess`.
- `encoded_length` / `alignment`: `encodedLength` and `alignment` in **bytes**; `0` for an
  invalid handle. Never fail. Allocate an argument buffer of at least `encoded_length()` bytes
  (plus room for `offset`), respecting `alignment()` for the offset.
- **Ordering requirement:** call `set_argument_buffer(b, offset)` **before** any
  `set_buffer`/`set_texture`/`set_sampler` calls (Metal needs the destination argument buffer
  set on the encoder first; the shim does not enforce the order). `offset` is a byte offset
  into a CPU-visible `b`; it must respect `alignment()` and leave room for
  `encoded_length()` bytes. Invalid
  handles fail with `"invalid argument encoder or buffer handle"`. Then encode each slot with
  `set_buffer(index, buffer, offset)`, `set_texture(index, texture)`, or
  `set_sampler(index, sampler)` matching the descriptor's `index`; invalid handles fail with
  `"invalid argument encoder or buffer handle"`, `"invalid argument encoder or texture handle"`,
  or `"invalid argument encoder or sampler handle"` respectively (buffer offsets also check
  `offset <= buffer.length()` with `"argument buffer offset out of range"`). The shim does not
  range-check `index` itself; it must match the kernel's binding layout.
- `close`: releases the argument encoder handle. Close after encoding; keep the argument
  buffer and all resources written into it alive until GPU work completes.
- **Binding for compute:** bind the filled argument buffer with
  `Encoder.set_argument_buffer(argbuf, offset, buffer_index)` (or `Encoder.set_buffer`).
  Compute argument buffers are bound as ordinary buffers at the kernel's `[[buffer(buffer_index)]]`
  slot; e.g. a kernel taking `constant Args& args [[buffer(0)]]` uses
  `enc.set_argument_buffer(argbuf, 0, 0)`. Also make the resources referenced through the
  argument buffer available to the encoder via `Encoder.use_buffer` / `use_texture` /
  `use_heap` (as the test does with `use_buffer(a, .Read)` and `use_buffer(out, .Write)`).

## ResidencySet

```blood
pub fn Device.new_residency_set(d: Device) -> ResidencySet needs { MetalSys } fails { Error }
pub fn ResidencySet.add_buffer(s: ResidencySet, b: Buffer) needs { MetalSys } fails { Error }
pub fn ResidencySet.commit(s: ResidencySet) needs { MetalSys } fails { Error }
pub fn ResidencySet.request_residency(s: ResidencySet) needs { MetalSys } fails { Error }
pub fn ResidencySet.end_residency(s: ResidencySet) needs { MetalSys } fails { Error }
pub fn ResidencySet.allocation_count(s: ResidencySet) -> u64 needs { MetalSys }
pub fn ResidencySet.close(move s: ResidencySet) needs { MetalSys }
pub fn Queue.add_residency_set(q: Queue, s: ResidencySet) needs { MetalSys } fails { Error }
pub fn Queue.remove_residency_set(q: Queue, s: ResidencySet) needs { MetalSys } fails { Error }
```

- Guard residency sets with `Device.supports_residency_sets()` (returns `false` for invalid
  handles): if unsupported, `new_residency_set` fails with `"residency sets are unavailable on
  this device"` (`BM_ERR_UNSUPPORTED`), and queue add/remove can fail with `"queue residency
  sets unavailable"` (`BM_ERR_UNSUPPORTED`). `new_residency_set` uses a default
  `MTLResidencySetDescriptor`; creation errors report the `NSError` description (fallback
  `"newResidencySetWithDescriptor failed"`).
- `add_buffer`: adds a buffer allocation to the set (`addAllocation:`); invalid handles fail
  with `"invalid residency set or buffer handle"`. `allocation_count`: current
  `allocationCount` (`0` for invalid handle), e.g. 2 after adding two buffers.
- `commit`: commits pending set changes (`commit`). `request_residency`: asks Metal to make
  committed allocations resident (`requestResidency`). `end_residency`: ends residency
  (`endResidency`). All three fail with `"invalid residency set handle"` on an invalid set.
- `Queue.add_residency_set` / `remove_residency_set`: attach/detach the set on a queue
  (`addResidencySet:`/`removeResidencySet:`); invalid queue/set fails with `"invalid queue or
  residency set handle"`, unsupported selector with `"queue residency sets unavailable"`.
- **Correct order:** add buffers -> `commit` -> `request_residency` -> queue
  `add_residency_set` / `remove_residency_set` -> `end_residency` -> `close`:

  ```blood
  if dev.supports_residency_sets() {
      let rs = dev.new_residency_set()?
      rs.add_buffer(a)?
      rs.add_buffer(out)?
      rs.commit()?
      rs.request_residency()?
      assert rs.allocation_count() == 2
      queue.add_residency_set(rs)?
      queue.remove_residency_set(rs)?
      rs.end_residency()?
      rs.close()
  }
  ```

  Keep added buffers alive while the set/GPU references them; close the set only after
  `end_residency()`.

## Capture

```blood
pub fn capture_supported() -> bool needs { MetalSys }
pub fn start_capture(d: Device, path: str) needs { MetalSys } fails { Error }
pub fn stop_capture() needs { MetalSys }
```

- These are free functions in namespace `metal` (not `Device` methods): call
  `metal.capture_supported()`, `metal.start_capture(dev, path)?`, and
  `metal.stop_capture()` outside the namespace, or unqualified inside namespace `metal` (as the
  tests do). All need `MetalSys` via `provide { metal.MetalSys } { ... }` (or
  `provide { MetalSys }` inside the namespace).
- `capture_supported()`: returns whether `MTLCaptureManager`'s shared manager reports
  `supportsDestination:MTLCaptureDestinationGPUTraceDocument`; never fails. Capture support
  depends on the process/environment (for example `MTL_CAPTURE_ENABLED` / GPU capture
  availability), not just the device; guard `start_capture` with this check when capture is
  optional.
- `start_capture(d, path)`: starts a GPU trace capture targeting device `d`, writing a
  `.gputrace` document at UTF-8 filesystem path `path` (the path is wrapped in
  `[NSURL fileURLWithPath:]`). Empty path fails with `"bm_device_start_capture: empty path"`;
  invalid UTF-8 fails with `"capture path is not valid UTF-8"`; invalid device fails with
  `"invalid device handle"`; if the process does not support GPU-trace documents, fails with
  `"GPU trace capture is not supported in this process"` (`BM_ERR_UNSUPPORTED`). Start errors
  map the `NSError` localized description (fallback `"startCaptureWithDescriptor failed"`).
- `stop_capture()`: calls `[MTLCaptureManager sharedCaptureManager] stopCapture]` to finalize
  the trace; the shim returns success and the wrapper never fails. Call it after the captured
  GPU work has completed (`cb.wait()`) so the trace includes finished work. The capture manager
  is process-global; the shim does not check capture state and always returns success from
  `stop_capture`.
- Typical guarded flow (as in the test): check `capture_supported()`, call
  `start_capture(dev, "/tmp/trace.gputrace")?`, submit and `wait()` the work, then call
  `stop_capture()` and close resources.

## Profiling labels, debug groups and kernel timing

```blood
pub fn Queue.set_label(q: Queue, label: str) needs { MetalSys } fails { Error }
pub fn CommandBuffer.set_label(cb: CommandBuffer, label: str) needs { MetalSys } fails { Error }
pub fn CommandBuffer.push_debug_group(cb: CommandBuffer, label: str) needs { MetalSys } fails { Error }
pub fn CommandBuffer.pop_debug_group(cb: CommandBuffer) needs { MetalSys } fails { Error }
pub fn CommandBuffer.kernel_time_ns(cb: CommandBuffer) -> u64 needs { MetalSys }
pub fn Encoder.set_label(enc: Encoder, label: str) needs { MetalSys } fails { Error }
pub fn Encoder.insert_debug_signpost(enc: Encoder, label: str) needs { MetalSys } fails { Error }
pub fn Encoder.push_debug_group(enc: Encoder, label: str) needs { MetalSys } fails { Error }
pub fn Encoder.pop_debug_group(enc: Encoder) needs { MetalSys } fails { Error }
// same four methods on Blit (delegate to the common MTLCommandEncoder selectors)
pub fn Blit.set_label(b: Blit, label: str) needs { MetalSys } fails { Error }
pub fn Blit.insert_debug_signpost(b: Blit, label: str) needs { MetalSys } fails { Error }
pub fn Blit.push_debug_group(b: Blit, label: str) needs { MetalSys } fails { Error }
pub fn Blit.pop_debug_group(b: Blit) needs { MetalSys } fails { Error }
```

- Labels/signposts/groups are UTF-8 `str` converted to `NSString` per call and attached to Metal's
  debug metadata (shown as named passes in Xcode/`xctrace` Metal System Trace). They do not affect
  GPU execution; push/pop groups must be balanced per command buffer/encoder (Metal raises on
  mismatch). Each call allocates only for the string conversion; not part of the zero-alloc hot
  encode path.
- `kernel_time_ns()` returns `(kernelEndTime - kernelStartTime) * 1e9` for a completed command
  buffer (0 if the timestamps are unavailable). Use alongside `gpu_time_ns()` (GPU start→end) to
  separate kernel execution from command-buffer GPU gaps.
- `metal_tests.blood` verifies labels/groups/signposts, `gpu_time_ns() > 0`, `kernel_time_ns() > 0`,
  and a `@budget(max_heap_allocs: 0)` wrapper proving `compute_encoder → set_pipeline → set_buffer
  → dispatch → end → close` performs zero Blood heap allocations on the success path.

## Shim limits and checks at a glance

| Area | Rule / limit | Error text on failure |
| --- | --- | --- |
| Buffer bytes | `offset <= length`, `len <= length - offset`; zero-length ops skip checks | `"buffer access out of range"` |
| f32 indexing | `elem_offset` and slice length are element counts; converted with overflow checks | `"bm_buffer_write_f32: element offset overflow"`, `"bm_buffer_write_f32: count overflow"` (and `read_f32` variants) |
| Private storage | CPU `Buffer.write`/`read` and `Texture.write`/`read` reject private resources | `"buffer storage is private; CPU access unavailable"`, `"texture storage is private; use a blit encoder for upload"` / `"... for readback"` |
| No-copy buffer | pointer and length both nonzero; host memory stays alive | `"no-copy buffer requires a non-null pointer and nonzero length"` |
| Buffer argument index | `< 31` (also `set_argument_buffer`) | `"buffer index must be < 31"` |
| Buffer binding offset | `offset <= buffer.length()`, bytes | `"buffer offset out of range"` |
| Argument encoder destination | CPU-visible storage, aligned offset, `encoded_length()` bytes available | `"argument buffer offset out of range"`, `"argument buffer offset is misaligned"`, `"argument encoder cannot write private storage"` |
| Inline bytes (`set_bytes`) | `<= 4096` bytes, index `< 31` | `"setBytes supports at most 4096 bytes"` |
| Texture argument index | `< 32` | `"texture index must be < 32"` |
| Sampler argument index | `< 16` | `"sampler index must be < 16"` |
| Threadgroup memory | `length > 0`, `index < 32` | `"threadgroup memory length must be nonzero"`, `"threadgroup memory index must be < 32"` |
| Resource usage flags | nonzero and only read/write/sample bits | `"invalid resource usage flags"` |
| Texture dimensions | `1..=16384` pixels | `"texture dimensions must be nonzero"`, `"texture dimensions exceed 16384"` |
| Texture data length | exactly `width * height * bytes_per_pixel` (shared storage) | `"texture byte length does not match width*height*format"` |
| Blit fill | `offset <= buffer.length()`, `length <= buffer.length() - offset` | `"blit fill range out of bounds"` |
| Blit buffer copy | both source and destination ranges valid | `"blit copy range out of bounds"` |
| Blit texture region | `width`/`height` nonzero and `<= texture` dimensions; known pixel format | `"blit texture region out of bounds"`, `"texture has unsupported pixel format"` |
| Blit row stride | `bytes_per_row >= width * bytes_per_pixel` | `"bytes_per_row is smaller than width * bytes_per_pixel"` |
| Blit image stride | `0` -> `bytes_per_row * height`; otherwise must be `>= bytes_per_row * height` | `"bytes_per_image is smaller than bytes_per_row * height"` |
| Blit buffer range | `buffer_offset <= buffer.length()`, effective image bytes fit | `"blit source buffer range out of bounds"` (to texture), `"blit destination buffer range out of bounds"` (from texture) |
| Argument descriptors | at least one 20-byte record, multiple of 20; Tier2 required | `"argument encoder requires at least one 20-byte descriptor entry"`, `"argument buffer tier 2 is required"` |
| Compile options | 4.x language versions need macOS 26+; valid options handle | `"Metal 4.x language version requires macOS 26 or newer"`, `"invalid compile options handle"` |
| Function constants | 16-byte records, unique `u32` index `< 65536`, type code 0..3, 32-bit value (bool 0/1), function present, index declared by function reflection, declared type supported and matching | `"function constant records must be 16 bytes each"`, `"duplicate function constant index"`, `"unknown function constant type code"`, `"bool function constant value must be 0 or 1"`, `"function constant value must fit in 32 bits"`, `"function constant index must be < 65536"`, `"unknown function constant index"`, `"unsupported function constant type"`, `"function constant type mismatch"`, `"Metal function not found in library"` |
| Memory barrier scope | nonzero bitmask within buffers/textures (1, 2, or 3) | `"barrier scope must be buffers (1), textures (2), or both (3)"`, `"invalid encoder handle"` |
| Completion counter | shared buffer of at least 8 bytes; first `u64` incremented | `"buffer access out of range"`, `"buffer storage is private; CPU access unavailable"` |
| Capture path | nonempty valid UTF-8 path; process supports GPU trace document | `"bm_device_start_capture: empty path"`, `"capture path is not valid UTF-8"`, `"GPU trace capture is not supported in this process"` |
| Residency sets | device/queue selectors available | `"residency sets are unavailable on this device"`, `"queue residency sets unavailable"` |
| Dispatch dimensions | all six nonzero (both `dispatch` and `dispatch_threads`) | `"threadgroup and grid dimensions must be nonzero"` |
| Heap size | nonzero | `"heap size must be nonzero"` |
| Zero-length allocations | `Device.new_buffer(0)`, `Device.new_buffer_with_storage(0, ...)`, and `Heap.new_buffer(0)` allocate 1 byte | — |
| Handle validity | each call checks its handles; invalid handles fail (or return 0/empty for infallible getters) | messages such as `"invalid buffer handle"`, `"invalid device handle"`, `"invalid encoder or pipeline handle"` |
| Error storage | thread-local, 1024 bytes, truncated on read | `"Metal call failed"` fallback if empty |
| Device name storage | 256 bytes, truncated | — |

### Shim status codes

The C ABI returns `BM_OK` (0) on success and non-zero codes: `BM_ERR_NO_DEVICE` (1),
`BM_ERR_COMPILE` (2), `BM_ERR_API` (3), `BM_ERR_RANGE` (4), `BM_ERR_COMMAND` (5),
`BM_ERR_INVALID` (6), `BM_ERR_UNSUPPORTED` (7). `BM_ERR_UNSUPPORTED` marks capabilities that
exist in the API but are unavailable at runtime/in this environment (for example MSL 4.x
compile options before macOS 26, Tier2-only argument encoders, residency sets/queue residency,
and GPU trace capture). Blood wrappers do not expose these codes; they turn any non-zero return
into `metal.Error` using the thread-local message. Error messages are plain English strings;
match substrings like `"out of range"` or `"private"` if you must test one (as
`metal_tests.blood` does).

## Exposed vs not exposed

| Capability | Status |
| --- | --- |
| System default device, name, unified memory, recommended working set | Exposed |
| Device capabilities: `supports_family`, `argument_buffer_tier`, `max_buffer_length`, `current_allocated_size`, `supports_residency_sets` | Exposed |
| Shared and private storage buffers, no-copy shared-host wrapping, byte + `u16` + `f32` read/write, range checks, `storage_mode`, `contents_address` | Exposed (private buffers reject CPU access; use blit) |
| Per-library pipeline cache, batch binding, inline integer arrays, automatic 1D/2D grids | Exposed (`PipelineCache` is in memory only) |
| Runtime MSL compilation from `str`, compile options (fast-math, MSL 3.0–4.1), functions, indexed scalar function constants (bool/uint/int/float), compute pipelines, `max_threads`, `thread_execution_width` | Exposed (MSL 4.x requires macOS 26+; specialized functions use explicit `Device.new_pipeline`, not `PipelineCache`) |
| Compute memory barriers (`memoryBarrierWithScope:`) | Exposed for buffer, texture or combined scope |
| Precompiled `.metallib` loading from file path or byte slice | Exposed (source cache not exposed) |
| Command queue and command buffer variants (normal, unretained, descriptor), compute encoder, buffer/bytes binding, `dispatch` (threadgroups) and `dispatch_threads` (total threads), `set_threadgroup_memory_length`, resource usage (`use_buffer`/`use_texture`/`use_heap`), commit/wait/status/error, `wait_until_scheduled`, `gpu_time_ns` | Exposed (plus `gpu_time_ns` from `GPUStartTime`/`GPUEndTime`) |
| Explicit `close(move resource)` ownership and typed `metal.Error` | Exposed |
| Textures: 2D shared or private storage, 7 formats, CPU write/read for shared, encoder binding | Exposed (private uses blit; mipmaps, other formats, 1D/3D/array/cube not exposed) |
| Blit encoder: fill buffer, copy buffer, copy buffer <-> texture | Exposed (mipmap generation, texture-to-texture copies, level/slice selection not exposed) |
| Samplers: nearest/linear filter, clamp/repeat/mirror address modes, encoder binding | Exposed (mip filter, border color, compare, anisotropy not exposed) |
| Heaps: shared or private storage pool, size/used/max available, heap-backed buffers | Exposed |
| Shared events: `MTLSharedEvent` create, get/set value, timed wait, GPU signal/wait on command buffer | Exposed |
| Events: `MTLEvent` create, GPU signal/wait (`encode_signal`/`encode_wait`) | Exposed (no CPU value/wait on `MTLEvent`; cross-process `MTLSharedEventHandle` not exposed) |
| Completion counters and command buffer descriptors: `add_completed_counter` (atomic shared `u64`), unretained/descriptor command buffers | Exposed (only built-in counter handler; arbitrary async Blood callback closures not exposed) |
| Compute argument buffers and `MTLArgumentEncoder` | Exposed (shim requires Tier2; Tier1-only devices unsupported) |
| Residency sets: create, add buffer, commit, request/end residency, queue add/remove, allocation count | Exposed behind `Device.supports_residency_sets()` guard |
| GPU trace capture to `.gputrace` (`capture_supported`, `start_capture`, `stop_capture`) | Exposed when the process/environment supports it (`MTL_CAPTURE_ENABLED=1`) |
| Profiling metadata: queue/command-buffer/encoder/blit labels, debug groups, signposts; `gpu_time_ns`, `kernel_time_ns` | Exposed |
| Render encoders/pipelines, depth-stencil state | Not exposed (compute and blit encoders only) |
| Indirect command buffers | Not exposed |
| Binary/dynamic libraries and archives | Not exposed (runtime source + `.metallib` loading only) |
| Metal 4 (`MTL4*`) command APIs | Not exposed (MSL 4.x compile option only) |
| GPU counter sampling (`MTLCounterSampleBuffer`) | Not exposed; on this M5 only `timestamp`/`GPUTimestamp` exists and dispatch/blit boundary sampling is unsupported |
| Async completion callbacks with arbitrary Blood closures | Not exposed (`add_completed_counter` only) |
| `MTLSharedEventHandle` cross-process events | Not exposed |
| C ABI (`--emit cdylib`) + Rust/Python bindings | Exposed: `capi/` (generated header), `bindings/python`, `bindings/rust` |
| Application kernels and specialized data formats | Separate packages or examples |
