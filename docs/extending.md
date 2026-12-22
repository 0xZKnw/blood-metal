# Extending blood-metal

This is the checklist for adding a new Metal binding to the `metal` package. The layers are:

```
Blood wrapper        metal/metal.blood        public, typed API (structs with opaque handle, close, Error)
FFI declaration      metal/sys.blood          priv fns inside `extern service MetalSys`
C ABI header         metal/shim/metal_shim.h  bm_* prototypes and BM_* status codes
Objective-C shim     metal/shim/metal_shim.m  ARC implementation, @autoreleasepool, NSError handling
Link/build manifest  metal/package.blood      compiles shim.m with -fobjc-arc, links Metal + Foundation
```

No `unsafe` is needed in Blood: everything crossing the boundary is a scalar, a slice
(`ptr` + `len`), or an opaque `u64` handle. The `Thing` / `bm_*_thing` names below are an
illustrative placeholder; substitute the real Metal object and API you are binding. Existing
real functions in `metal/shim/metal_shim.m` are the reference implementations for every shape.

## 1. Add the C ABI in the shim

### Header: `metal/shim/metal_shim.h`

Add prototypes inside the existing `extern "C"` block. Follow the conventions already there:

- Fallible calls return `int32_t` status (`BM_OK` = 0, or a `BM_ERR_*` code).
- Handles come back through an out parameter: `uint64_t *out_...`.
- Blood `[u8]` / `[f32]` slices map to `(const uint8_t *src, size_t len)` /
  `(const float *src, size_t count)`; `mut [u8]` / `mut [f32]` use non-`const` pointers.
- Infallible getters return the value directly (`uint64_t`, or `void` with no return).

```c
// Example additions (illustrative names)
int32_t bm_device_new_thing(uint64_t device, uint64_t length, uint64_t *out_thing);
uint64_t bm_thing_length(uint64_t thing);
uint64_t bm_thing_name(uint64_t thing, uint8_t *buf, size_t len);
int32_t bm_thing_write(uint64_t thing, uint64_t offset, const uint8_t *src, size_t len);
int32_t bm_thing_read(uint64_t thing, uint64_t offset, uint8_t *dst, size_t len);
```

Reuse the existing `BM_OK` / `BM_ERR_*` values from the enum at the top of the header. Only add
a new enum value if you genuinely need a distinct status; Blood wrappers collapse every
non-zero status into `metal.Error { message }` anyway. The existing `BM_ERR_UNSUPPORTED` (7)
is for capabilities that compile but are unavailable at runtime/in this process, device, or OS
(Tier2 argument buffers, residency sets/queue residency sets, MSL 4.x compile options before
macOS 26, GPU trace capture): set a clear message with `bm_set_error` and return
`BM_ERR_UNSUPPORTED` rather than misusing `BM_ERR_INVALID` or `BM_ERR_API`.

### Implementation: `metal/shim/metal_shim.m`

Key helpers already in the file:

- `bm_keep(id obj)` — `__bridge_retained`, returns the handle token (`0` for `nil`).
- `bm_release(uint64_t handle)` — `__bridge_transfer`, releases any handle returned by this
  library. All wrapper `close(move x)` methods call it; you do **not** add per-type release
  entry points.
- `bm_set_error(const char *msg)` — stores a message in the thread-local
  `_Thread_local char bm_tls_error[1024]`; truncates to 1023 bytes.
- `bm_set_nserror(NSError *err, const char *fallback)` — uses
  `[[err localizedDescription] UTF8String]` when `err != nil`, otherwise `fallback`.
- `bm_copy_out(const char *src, uint8_t *buf, size_t len)` — copies a NUL-terminated UTF-8
  string into a caller buffer, truncating to `len`, and returns the full untruncated length.

Implementation rules:

1. **Check out pointers first.** If `out_* == NULL`, call `bm_set_error(...)` with a
   `"bm_<fn>: null out_<name>"` message and return `BM_ERR_INVALID`. Initialize `*out_* = 0`
   before doing work.
2. **Validate input handles.** Cast with
   `id<MTL...> obj = (__bridge id<MTL...>)(void *)(uintptr_t)handle;` and reject `nil` with
   `bm_set_error("invalid ... handle")` + `BM_ERR_INVALID`.
3. **Validate ranges before calling Metal or `memcpy`.** Use `BM_ERR_RANGE` and a clear
   message (`"texture dimensions must be nonzero"`, `"buffer access out of range"`, etc.).
   Remember `size_t` / `u64` overflow checks for element-to-byte conversions (see
   `bm_buffer_write_f32`). Decide explicitly what `length == 0` means: existing allocation
   entry points coerce `0` to `1` because Metal rejects zero-length buffers; other entry points
   reject zero where it is invalid (e.g. heap size, texture dimensions).
4. **Guard the Objective-C work with `@autoreleasepool { ... }`.** The file is compiled with
   `-fobjc-arc` (see `metal/package.blood`).
5. **Handle `NSError`.** Pass `NSError *err = nil;` by address to Metal APIs that take
   `error:`, then on `nil` result call `bm_set_nserror(err, "new... failed")` and return
   `BM_ERR_COMPILE` (compilation/pipeline/library creation) or `BM_ERR_API` (other Metal
   object creation). Look at `bm_device_new_library` and `bm_pipeline_max_threads` /
   `bm_device_new_pipeline` for exact patterns. For optional/runtime capabilities, check
   `respondsToSelector:`/`supports...`/`@available` first and return `BM_ERR_UNSUPPORTED` with
   a clear message (see `bm_device_new_residency_set`, `bm_queue_add_residency_set`,
   `bm_device_new_argument_encoder`, `bm_compile_options_set_language_version`,
   `bm_device_start_capture`).
6. **Convert UTF-8 strings coming from Blood.** They arrive as `(const uint8_t *ptr, size_t len)`
   and are not NUL-terminated. Use
   `[[NSString alloc] initWithBytes:ptr length:len encoding:NSUTF8StringEncoding]` and reject
   `nil` (invalid UTF-8). For paths/names, reject empty input before calling Metal (see
   `bm_device_new_library_from_file` and `bm_library_new_function`).
7. **Return handles only through `bm_keep`.** Blood (and `bm_release`) owns the retain; never
   return an unretained object or store an Objective-C pointer in a Blood struct anywhere else.
8. **Keep error state per thread.** `bm_tls_error` is the only global mutable state; do not add
   shared mutable statics. Successful calls need not clear the error; wrappers only read
   `bm_last_error` after a non-zero return.
9. **Output strings / buffers.** For a text getter, write into the caller's buffer with
   `bm_copy_out` and return the full length so the Blood wrapper can clamp and decode UTF-8
   (see `bm_device_name`). For a `mut [u8]` out slice, validate `dst != NULL` when `len > 0`
   and copy only after range checks (see `bm_buffer_read`, `bm_texture_read_bytes`).

Skeleton:

```objc
int32_t bm_device_new_thing(uint64_t device, uint64_t length, uint64_t *out_thing) {
    if (out_thing == NULL) {
        bm_set_error("bm_device_new_thing: null out_thing");
        return BM_ERR_INVALID;
    }
    *out_thing = 0;
    if (length == 0) {
        bm_set_error("thing length must be nonzero");
        return BM_ERR_RANGE;
    }
    @autoreleasepool {
        id<MTLDevice> dev = (__bridge id<MTLDevice>)(void *)(uintptr_t)device;
        if (dev == nil) {
            bm_set_error("invalid device handle");
            return BM_ERR_INVALID;
        }
        id obj = /* create or obtain the Metal object from dev */ nil;
        if (obj == nil) {
            bm_set_error("thing creation failed");
            return BM_ERR_API;
        }
        *out_thing = bm_keep(obj);
    }
    return BM_OK;
}

int32_t bm_thing_write(uint64_t thing, uint64_t offset, const uint8_t *src, size_t len) {
    if (len == 0) return BM_OK;
    if (src == NULL) {
        bm_set_error("bm_thing_write: null source");
        return BM_ERR_INVALID;
    }
    @autoreleasepool {
        id obj = (__bridge id)(void *)(uintptr_t)thing;
        if (obj == nil) {
            bm_set_error("invalid thing handle");
            return BM_ERR_INVALID;
        }
        // validate offset/len against the object's size; return BM_ERR_RANGE on mismatch
        // memcpy/copy into shared storage
    }
    return BM_OK;
}
```

### Existing shim conventions for newer APIs

The Trellis-parity bindings added several patterns worth copying when extending the shim:

- **Storage mode codes and private CPU guards.** `BM_STORAGE_SHARED` (0) and
  `BM_STORAGE_PRIVATE` (1) live in `metal_shim.h`; `bm_storage_options()` maps them to
  `MTLResourceStorageModeShared`/`Private`. Entry points validate the code and return
  `BM_ERR_RANGE` with `"unsupported ... storage mode"`. CPU accessors check
  `[resource storageMode] != MTLStorageModeShared` and reject private resources with a message
  containing `"private"` (`bm_buffer_check`: `"buffer storage is private; CPU access
  unavailable"`; `bm_texture_replace_bytes` / `bm_texture_read_bytes`: `"... use a blit encoder
  for upload/readback"`). `bm_buffer_contents_ptr` returns `0` for private/invalid buffers;
  `bm_heap_new_buffer` allocates with the heap's own storage mode; private resources are
  populated/read through blit encoders. Note `bm_buffer_write`/`bm_buffer_read` early-return on
  zero length before handle/private/range checks, while texture CPU functions check private
  storage before the byte-length check.
- **`BM_ERR_UNSUPPORTED` at runtime.** Use capability guards before calling Metal:
  `respondsToSelector:` (residency sets, queue residency sets), `supportsDestination:` (GPU
  trace document capture), `argumentBuffersSupport == MTLArgumentBuffersTier2` (argument
  encoders), and `@available(macOS 26.0, *)` (MSL 4.x language versions). Set a specific
  message with `bm_set_error` (e.g. `"argument buffer tier 2 is required"`, `"GPU trace capture
  is not supported in this process"`) and return `BM_ERR_UNSUPPORTED`.
- **Compile options handles.** `MTLCompileOptions` is its own retained handle:
  `bm_compile_options_new()` returns a `bm_keep` handle directly (no out parameter or failure
  status), `bm_compile_options_set_fast_math()` is `void` and a no-op on invalid handles, and
  `bm_compile_options_set_language_version()` returns a status, validates the handle, and maps
  `V4_0`/`V4_1` to `(4 << 16) + minor` guarded by `@available(macOS 26.0, *)`. Multi-handle
  entry points such as `bm_device_new_library_with_options` validate the device, options
  handle, and UTF-8 source before calling `newLibraryWithSource:options:error:`. The wrapper
  closes options with the standard `bm_release`; options may be reused across compilations.
- **Flat argument descriptor bytes.** Blood structs cross the ABI as a byte slice, not as a
  struct pointer. `ArgumentDescriptor` is serialized by `argument_descriptor_bytes` into
  20-byte records: five little-endian `u32`s in field order (`kind`, `access`, `index`,
  `array_length`, `texture_type`). `bm_device_new_argument_encoder` takes
  `(const uint32_t *entries, size_t entries_bytes, ...)`, rejects NULL/empty/non-multiple-of-20
  payloads (`BM_ERR_RANGE`), decodes the five fields per record, validates kind/access codes,
  and maps them to `MTLArgumentDescriptor`. Keep the header comment, Blood packing function,
  and shim decoding in lockstep. The resulting argument buffer is bound to a compute encoder
  with `bm_encoder_set_argument_buffer` (implemented as `setBuffer:offset:atIndex:` at the
  kernel's regular buffer index), and `ArgumentEncoder.set_argument_buffer` must run before the
  per-slot `set_buffer`/`set_texture`/`set_sampler` calls (Metal contract; not enforced by the
  shim).
- **Asynchronous completion via a shared buffer address.** Objective-C blocks cannot capture
  arbitrary Blood callbacks. `bm_cb_add_completed_counter(cb, counter_addr)` registers an
  `addCompletedHandler:` block that captures the raw host address and does
  `__atomic_fetch_add((uint64_t *)(uintptr_t)counter_addr, 1, __ATOMIC_SEQ_CST)`. The Blood
  wrapper gets `counter_addr` from `bm_buffer_contents_ptr` and fails early with
  `"completion counter buffer has no CPU-visible contents"` when it is `0` (private/invalid).
  Because the block captures a raw address rather than a retaining reference, callers must
  keep that shared buffer alive and open until the command buffer completes. For future async
  hooks, expose a built-in atomic counter/flag on stable shared memory (and document the
  lifetime) rather than trying to call a Blood closure from Objective-C; arbitrary callback
  closures remain unexposed.
- **Blit encoders need an explicit end.** Any new encoder kind needs create (`[cb
  blitCommandEncoder]` / `[cb computeCommandEncoder]`), encode calls, and an `end` entry point
  wrapping `endEncoding` (`bm_blit_end` / `bm_encoder_end`). Without `Blit.end()` before
  `commit`, the command buffer is left with an open encoder. Only one encoder is active per
  command buffer at a time; callers close the blit encoder before the command buffer. Blit
  validation happens in the shim before calling Metal (fill/copy ranges, texture region
  nonzero and within texture dimensions, `bytes_per_row >= width * bpp`, `bytes_per_image == 0`
  -> `bytes_per_row * height` else must be at least that, and buffer range against the
  effective image size). Texture copies are fixed to slice 0, mip level 0, origin `(0, 0)`.
- **Process-global capture path.** `MTLCaptureManager` is shared per process, so the wrappers
  are namespace-level free functions (`capture_supported`, `start_capture`, `stop_capture`),
  not methods on `Device`. `bm_capture_supported` queries
  `supportsDestination:MTLCaptureDestinationGPUTraceDocument`;
  `bm_device_start_capture` validates a non-empty UTF-8 path and device, checks the same
  support (returning `BM_ERR_UNSUPPORTED` with `"GPU trace capture is not supported in this
  process"`), builds `MTLCaptureDescriptor` with `captureObject = device`, destination
  `MTLCaptureDestinationGPUTraceDocument`, and `outputURL = [NSURL fileURLWithPath:path]`, then
  maps `startCaptureWithDescriptor:error:` failures through `bm_set_nserror`.
  `bm_stop_capture` calls `[MTLCaptureManager sharedCaptureManager] stopCapture]` and is
  effectively infallible; trace paths conventionally end in `.gputrace`. Capture support
  depends on process/environment (for example `MTL_CAPTURE_ENABLED` / GPU capture
  availability), so callers should guard with `capture_supported()`.

No manifest change is needed for new functions in the existing `metal/shim/metal_shim.m`. If
you add a new `.m` file, add it to `macos.c_sources` in `metal/package.blood`. Keep the `bm_`
prefix so it matches `symbols: ["bm_*"]` in `metal/package.blood`.

## 2. Declare the extern function in `metal/sys.blood`

Add a `priv fn` line inside the existing `pub shareable extern service MetalSys { ... }` block:

```blood
priv fn bm_device_new_thing(device: u64, length: u64, mut out_thing: u64) -> i32 = "bm_device_new_thing";
priv fn bm_thing_length(thing: u64) -> u64 = "bm_thing_length";
priv fn bm_thing_name(thing: u64, mut buf: [u8]) -> u64 = "bm_thing_name";
priv fn bm_thing_write(thing: u64, offset: u64, src: [u8]) -> i32 = "bm_thing_write";
priv fn bm_thing_read(thing: u64, offset: u64, mut dst: [u8]) -> i32 = "bm_thing_read";
```

Syntax and mapping:

| Extern declaration | C ABI |
| --- | --- |
| `x: u64`, `x: i32`, `x: u32`, `x: f32` | scalar by value |
| `mut x: u64` (a `mut` scalar) | out pointer, e.g. `uint64_t *` |
| `s: [u8]` | `const uint8_t *, size_t` |
| `mut s: [u8]` | `uint8_t *, size_t` |
| `s: [f32]` | `const float *, size_t` (element count) |
| `mut s: [f32]` | `float *, size_t` (element count) |
| no `-> ...` | `void` (see `bm_release`) |

- The string after `=` is the exact C symbol name looked up in the linked shim; it must match
  the header/implementation spelling. The Blood name need not equal it, but the repo keeps
  them identical (`bm_...`).
- These are declarations only: `= "symbol";` ends the line, no body. They are `priv` so only
  `metal/metal.blood` calls them through `MetalSys`.
- Use the same `mut` marker in the declaration and at the call site. In the wrapper,
  `MetalSys.bm_device_new_thing(d.handle, length, mut handle)` matches the `mut out_thing: u64`
  parameter; for slices, `mut dst` is passed at the call site (see `Buffer.read`).
- Blood also supports `@ptr` for a bare raw pointer when there is no length parameter. None of
  the bindings here need it, and you should avoid it: pass a slice so the shim receives
  `(ptr, len)` and can range-check. Only reach for `@ptr` if a C API takes a pointer with no
  accompanying length (for example a NUL-terminated string), which is not the style of this
  shim.
- If the C function returns `void`, omit the return type and do not mark the wrapper `fails`.

## 3. Add the typed wrapper in `metal/metal.blood`

Add a struct with a private `handle: u64` and doc comment, then wrapper functions in method
style (`pub fn Type.method(x: Type, ...)`). The file is in `namespace metal`, the same namespace
as `MetalSys`, so the extern calls are unqualified.

```blood
/// A shared-storage Example object.
pub struct Thing {
    handle: u64,
}

pub fn Device.new_thing(d: Device, length: u64) -> Thing needs { MetalSys } fails { Error } {
    let handle: u64 = 0
    let rc: i32 = MetalSys.bm_device_new_thing(d.handle, length, mut handle)
    if rc != 0 {
        fail take_error()
    }
    Thing { handle }
}

pub fn Thing.length(t: Thing) -> u64 needs { MetalSys } {
    MetalSys.bm_thing_length(t.handle)
}

pub fn Thing.name(t: Thing) -> str needs { MetalSys } {
    let raw: std.bytes.Bytes = std.bytes.Bytes.zeroed(NAME_BUF_BYTES)
    let dst: [u8] = raw.slice_mut(0, NAME_BUF_BYTES)
    let n: u64 = MetalSys.bm_thing_name(t.handle, mut dst)
    let m: u64 = if n > NAME_BUF_BYTES { NAME_BUF_BYTES } else { n }
    std.text.from_utf8_slice(dst[0..m]) ?? ""
}

pub fn Thing.write(t: Thing, offset: u64, data: [u8]) needs { MetalSys } fails { Error } {
    let rc: i32 = MetalSys.bm_thing_write(t.handle, offset, data)
    if rc != 0 {
        fail take_error()
    }
}

pub fn Thing.read(t: Thing, offset: u64, mut dst: [u8]) needs { MetalSys } fails { Error } {
    let rc: i32 = MetalSys.bm_thing_read(t.handle, offset, mut dst)
    if rc != 0 {
        fail take_error()
    }
}

pub fn Thing.close(move t: Thing) needs { MetalSys } {
    MetalSys.bm_release(t.handle)
}
```

Follow the existing patterns:

- **Clause order** is `needs { MetalSys } fails { Error }` (never `fails` before `needs`).
  Include `fails { Error }` exactly when the extern returns a status (`i32`) that can be
  non-zero. Getters with no error channel omit `fails`.
- **Failure handling** is always:
  ```blood
  let rc: i32 = MetalSys.bm_...(..., mut handle)
  if rc != 0 {
      fail take_error()
  }
  ```
  `take_error()` reads the thread-local message from `bm_last_error` into a 1024-byte buffer and
  builds `Error { message }`. Do not inspect or swallow the numeric code in Blood.
- **Strings to slices:** `str_bytes(s)` (a private helper wrapping `std.bytes.of_str(s)`) turns
  a `str` into `Vec<u8>`; passing the `Vec` where `[u8]` is expected borrows it as a slice (see
  `Device.new_library`, `Device.new_library_from_file`, `Library.new_function`). A `str` itself
  is not a slice and cannot be passed directly.
- **Input slices** (`[u8]`, `[f32]`, `[f32]` element counts) are passed straight through to the
  extern call, e.g. `MetalSys.bm_thing_write(t.handle, offset, data)`.
- **Out slices** take `mut dst: [u8]` (or `mut dst: [f32]`) in the wrapper and pass `mut dst` to
  the extern call. For text or variable-length output, follow the
  `zeroed(N)` + `slice_mut(0, N)` + clamp-returned-length + `std.text.from_utf8_slice(...) ?? ""`
  pattern above (also see `Device.name`, `take_error`, `CommandBuffer.error_message`).
- **Close** consumes the value: `close(move t: Thing)` calls `MetalSys.bm_release(t.handle)`.
  Every handle-owning struct needs one.
- **Small enum codes and booleans:** map public enums with private `match` helpers
  (`filter_code`, `address_code`, `storage_mode_code`, `gpu_family_code`,
  `language_version_code`, `resource_usage_code`, `texture_format_code`, ...) and keep the
  numeric values aligned with the shim/header comments. Convert booleans to C ints explicitly:
  `if retained { 1 } else { 0 }` (see `Queue.new_command_buffer_with_descriptor`,
  `CompileOptions.set_fast_math`).
- **Wrapper-side checks and free functions:** wrappers may reject early before an extern call
  when a raw address/precondition is required, using `fail Error { message: "..." }` (see
  `CommandBuffer.add_completed_counter`). Namespace-level helpers such as `capture_supported`,
  `start_capture`, and `stop_capture` are ordinary `pub fn` functions (not methods) that still
  declare `needs { MetalSys }`; when an extern returns a status but the wrapper has no error
  path (`bm_stop_capture`), ignore it with `let _ = MetalSys.bm_...(...)` and omit `fails`.
- **Typed wrappers over shared C entry points:** `encode_signal_event`/`encode_wait_event`
  (`SharedEvent`) and `encode_signal`/`encode_wait` (`Event`) call the same shim entry points,
  whose Objective-C parameter is `id<MTLEvent>`. Keep the Blood signatures typed to the public
  event kind even when the shim accepts a broader protocol.
- Keep `handle` private, do not derive `Copy`, and keep unit semantics in the wrapper name/doc
  (bytes vs elements vs pixels vs milliseconds); `Buffer.write_f32` is the model for a wrapper
  whose parameter is in `f32` elements rather than bytes.

Callers use the wrapper either inside a `fails { metal.Error }` function with `?`, or via
`try`/`catch` (see `examples/vector_add/main.blood`):

```blood
provide { metal.MetalSys } {
    let dev = metal.Device.system_default()?
    let t = dev.new_thing(64)?
    // ...
    t.close()
    dev.close()
}
```

## 4. Add a test in `metal/metal_tests.blood`

Tests live in namespace `metal` (unqualified `Device`, `Error`, ...), inside
`provide { MetalSys } { ... }`, and may use `?`. Cover the happy path, at least one boundary
check or error path, and close everything in reverse order. Cleanup must still run for the
passing path; if you call `close` inside the `try` body, remember a caught failure skips it.
`metal/metal_tests.blood` currently contains 15 tests.

```blood
test "thing allocates, writes, and reads back" {
    provide { MetalSys } {
        let dev = Device.system_default()?
        let t = dev.new_thing(16)?
        assert t.length() == 16

        let input: [u8; 4] = [1, 2, 3, 4]
        t.write(2, input)?
        let back: [u8; 4] = [0; 4]
        t.read(2, mut back)?
        assert back[0] == 1 && back[3] == 4

        let rejected: bool = try {
            t.write(14, input)?
            false
        } catch {
            Error { message } => message.contains("out of range")
        }
        assert rejected

        t.close()
        dev.close()
        ()
    }
}
```

- `provide { MetalSys } { ... }` supplies the extern service; `?` propagates `Error` to the
  test harness.
- `assert condition` is used throughout the existing tests.
- For expected failures use `try { ... } catch { Error { message } => ... }` and match on the
  message text (see the existing range/compile-error test). `Error` is the local name for
  `metal.Error`.
- Use the existing MSL constants (e.g. `SCALAR_AND_TEXTURE_MSL`, `ADD_MSL`,
  `PARITY_MSL`) or add a new `const ...: str = """..."""` if your binding needs a kernel.
- Guard optional capabilities in tests (`if dev.supports_residency_sets() { ... }`,
  `if dev.argument_buffer_tier() >= 1`, `if capture_supported() { ... }`) and still close any
  resources created inside the guarded block. The argument-buffer test skips (closing the
  device and returning) when Tier2 is unavailable; the capture test only starts a capture when
  supported.
- End every encoder before commit (`enc.end()?` or `blit.end()?`) and close `Blit`/`Encoder`
  before closing the `CommandBuffer`. Private buffer/texture tests assert CPU access fails with
  a message containing `"private"` and use blit copies for the actual transfer.
- Close resources (`t.close()`, `dev.close()`, ...) at the end; movement checks prevent
  double-close but do not clean up for you.

## 5. Build and test

Run from the repository root on macOS with Blood 0.0.19 on `PATH`:

```sh
make test                                # runs: blood test metal
blood test metal                         # package tests (all metal/*_tests.blood; 15 currently)
make example                             # runs: blood build vector_add.main -o vector_add
blood build vector_add.main -o vector_add
./vector_add
```

`make clean` removes `vector_add`, `target`, and `.blood` if you want a clean FFI rebuild.
CI (`.github/workflows`) runs `make test`, then `make example` and `./vector_add`.

## Troubleshooting

- **`needs`/`fails` syntax error.** Clause order is `needs { MetalSys } fails { Error }`. Both
  go before the body. A wrapper that declares `fails` must be called with `?` (or inside
  `try`/`catch`); a wrapper without `fails` must not use `?` on it.
- **Cannot pass a `str` where `[u8]` is expected.** Convert with `std.bytes.of_str(s)` (the
  private `str_bytes(s)` helper in `metal/metal.blood`) and pass the resulting `Vec<u8>`; a
  `Vec<u8>` / `Vec<f32>` auto-borrows as a slice, as in `Device.new_library`.
- **Out buffers.** For bytes, use `std.bytes.Bytes.zeroed(n).slice_mut(0, n)` for a mutable
  `[u8]` view, or a stack array (`let back: [u8; 64] = [0; 64]`) passed as `mut back`. `mut`
  is required at the call site for `mut` slice parameters (e.g. `buf.read_f32(0, mut got)?`).
  Arrays passed as `mut` must be mutable bindings (`let` is fine in the existing code; pass
  `mut arr`).
- **`Result` pattern errors.** Do not `match fn()` on a `fails` call. Use `?` inside a function
  declared `fails { Error }` (or inside a `provide` test), or wrap the call in
  `try { ... } catch { metal.Error { message } => ... }`. The catch arm must destructure
  `Error { message }` (or `metal.Error { message }` outside namespace `metal`).
- **Link error: undefined symbol `bm_...`.** Check that the implementation exists in
  `metal/shim/metal_shim.m`, the `= "bm_..."` string in `metal/sys.blood` matches the header
  and implementation exactly, and the `bm_` prefix matches `symbols: ["bm_*"]` in
  `metal/package.blood`. If you added a new `.m` file, add it to `macos.c_sources`. Rebuild
  cleanly (`make clean`) if a stale artifact persists.
- **Type errors in Blood.** C statuses are `i32`, handles and lengths are `u64`, codes such as
  format/filter are `u32`, and float math needs explicit conversions
  (`i.to_f32()`, `v.to_bits()` + `push_u32_le` for raw float bytes). Match the existing local
  annotations: `let rc: i32 = ...`, `let handle: u64 = 0`, `mut handle` at the call.
- **Runtime `metal.Error` with no obvious cause.** Print `message` in the catch arm. Common
  shim messages: `"buffer access out of range"` (byte offset + length exceeds the buffer),
  `"buffer index must be < 31"`, `"setBytes supports at most 4096 bytes"`, `"texture byte
  length does not match width*height*format"`, `"threadgroup and grid dimensions must be
  nonzero"`, `"threadgroup memory length must be nonzero"`, `"heap size must be nonzero"`,
  `"invalid ... handle"` (a closed/wrong handle), `"blit fill range out of bounds"`,
  `"blit copy range out of bounds"`, `"argument buffer offset out of range"`, and
  `"timed out waiting for shared event"`. The error is thread-local: inspect it on the thread
  that made the failing call.
- **Private storage / no-copy errors.** `"buffer storage is private; CPU access unavailable"`,
  `"texture storage is private; use a blit encoder for upload"`, and `"... for readback"`
  mean the resource was created with `.Private`. Use a `Blit` encoder (`fill_buffer` /
  `copy_buffer`, `copy_buffer_to_texture` / `copy_texture_to_buffer`) with shared staging
  buffers and `wait()` before CPU access; `contents_address()` is `0` for private buffers.
  Heap-backed buffers inherit the heap's storage mode (`new_heap_with_storage`); use
  `new_buffer_with_storage(..., .Shared)` when CPU access is needed. `new_buffer_no_copy`
  requires a nonzero caller-owned page-aligned address and length and the host memory must stay
  alive while the buffer exists (`"no-copy buffer requires a non-null pointer and nonzero
  length"`, `"newBufferWithBytesNoCopy failed (pointer/length alignment?)"`).
- **Unsupported capability (`BM_ERR_UNSUPPORTED`).** Wrappers surface the message text:
  `"argument buffer tier 2 is required"` (guard with `dev.argument_buffer_tier() >= 1`),
  `"residency sets are unavailable on this device"` / `"queue residency sets unavailable"`
  (guard with `dev.supports_residency_sets()`), `"Metal 4.x language version requires macOS
  26 or newer"` (on older macOS use `V3_0..V3_2`), and `"GPU trace capture is not supported
  in this process"` (guard with `capture_supported()`, which depends on the
  process/environment such as `MTL_CAPTURE_ENABLED`/GPU capture availability).
- **Blit errors and missing `end`.** Finish a blit encoder with `blit.end()?` before
  `cb.commit()` (an open encoder is invalid); only one encoder may be active on a command
  buffer at a time, and close `Blit` before closing `CommandBuffer`. Range messages:
  `"blit fill range out of bounds"`, `"blit copy range out of bounds"`, `"blit texture region
  out of bounds"` (width/height must be nonzero and <= the texture dimensions),
  `"bytes_per_row is smaller than width * bytes_per_pixel"`, `"bytes_per_image is smaller
  than bytes_per_row * height"` (`bytes_per_image == 0` defaults to `bytes_per_row * height`),
  and `"blit source/destination buffer range out of bounds"`. Copies always use slice 0, mip
  level 0, origin `(0, 0)`; the shim's buffer check uses the effective image size
  (`bytes_per_image`, or computed `bytes_per_row * height`).
- **Argument buffer setup fails or kernel sees wrong fields.** `Device.new_argument_encoder`
  needs at least one descriptor (`"argument encoder requires at least one 20-byte descriptor
  entry"`) and Tier2 support. Call `encd.set_argument_buffer(argbuf, offset)?` **before**
  `set_buffer`/`set_texture`/`set_sampler`, keep offsets `<= buffer.length()`
  (`"argument buffer offset out of range"`), and bind the filled buffer with
  `enc.set_argument_buffer(argbuf, offset, buffer_index)?` (or `set_buffer`). Also declare
  referenced resources with `enc.use_buffer` / `use_texture` / `use_heap`; a `BufferPointer`
  descriptor's `index` must match the kernel struct `[[id(n)]]` layout. If a new descriptor
  field is added, update the 20-byte packing in `argument_descriptor_bytes` and the shim's
  decoding together.
- **Completion counter stays 0 or crashes.** `add_completed_counter` needs a shared buffer
  with CPU-visible contents of at least 8 bytes (zero the first `u64` first); private buffers
  fail with `"completion counter buffer has no CPU-visible contents"`. Register it after
  creating the command buffer and before `commit`. The Metal completion block captures the raw
  contents address and atomically increments the first `u64` on completion, so keep the
  buffer alive and open until the command buffer completes; closing it early leaves a dangling
  address. Poll after `wait()` or in a bounded loop (as the tests do). Arbitrary Blood
  callback closures are not exposed.
- **Residency set failures.** Check `dev.supports_residency_sets()` before creating one. Use
  the order add buffers -> `commit()` -> `request_residency()` -> queue
  `add_residency_set()`/`remove_residency_set()` -> `end_residency()` -> `close()`; keep added
  buffers alive until GPU use finishes. Unsupported devices report `"residency sets are
  unavailable on this device"` or `"queue residency sets unavailable"` (`BM_ERR_UNSUPPORTED`).
- **Capture fails.** Guard with `capture_supported()`; pass a nonempty UTF-8 path ending in
  `.gputrace` whose parent directory exists/writable (`"bm_device_start_capture: empty path"`,
  `"capture path is not valid UTF-8"`, NSError description or fallback
  `"startCaptureWithDescriptor failed"`). Call `stop_capture()` (never fails) after the
  captured work has completed (`cb.wait()`) to finalize the trace; GPU capture support depends
  on the process/environment (`MTL_CAPTURE_ENABLED` and GPU capture availability), not just
  the device.
- **MTLEvent vs SharedEvent.** For GPU-only cross-queue/command-buffer signal/wait use
  `dev.new_event()?` with `cb.encode_signal(ev, value)?` / `cb.encode_wait(ev, value)?` and
  keep the event alive until both command buffers complete. Use `new_shared_event()` when the
  CPU must set/read `signaled_value` or call `wait_until`; its GPU methods are
  `encode_signal_event`/`encode_wait_event`. Internally the shared encode shim functions accept
  either event kind, but the Blood typed methods are separate.
- **`u64` defaults / element vs byte offsets.** `Buffer.write` / `read` offsets are bytes;
  `write_f32` / `read_f32` offsets and slice lengths are `f32` elements. Allocating
  `n * 4` bytes for `n` f32 values and then calling `write_f32(0, vec)` is the standard pattern
  in `examples/vector_add/main.blood`.
- **GPU results look stale.** `commit()` only enqueues; call `wait()?` (which fails if the
  command buffer did not reach `Completed`) before reading results back from shared buffers or
  textures, and close resources only after the wait. Keep referenced resources alive until
  completion when using `new_command_buffer_unretained()` or
  `new_command_buffer_with_descriptor(false)` (retained references disabled).
