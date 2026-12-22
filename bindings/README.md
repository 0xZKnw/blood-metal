# blood-metal bindings

Language bindings over the `capi/` C ABI (`libbloodmetal.dylib`). Build the C ABI first from the
repository root:

```sh
mkdir -p capi/include
blood build metal_capi --release --emit cdylib \
  --emit-header capi/include/blood_metal.h \
  -o capi/libbloodmetal.dylib
```

Both bindings expose `Library.new_pipeline_cache()`, `PipelineCache.get(name)` and
`count` (a property in Python, a method in Rust). Every `get` returns an owned
pipeline. Batch contiguous slots with `Encoder.set_buffers(first, bindings)`,
where bindings are `(buffer, byte_offset)` pairs. `set_u32s` and `set_u64s` pass
inline integer arrays. `Buffer.write_u16` and `read_u16` use word offsets.
Use `counter.counter_value()` for an atomic read after registering a shared buffer
with `add_completed_counter`. Rebuild the dylib when updating the bindings.

## Python (`bindings/python`)

Standard library only (`ctypes`). No build step and no third-party packages.

- `blood_metal.py` — loader + classes (`Device`, `Buffer`, `Queue`, `Library`, `Function`,
  `Pipeline`, `CommandBuffer`, `Encoder`, `CompileOptions`, `BlitEncoder`, `ArgumentEncoder`,
  `ResidencySet`, `Event`, `Texture`, `Heap`), `MetalError`, `last_error()`, constants
  (`ERR_UNSUPPORTED = 7`, `STORAGE_SHARED/PRIVATE`, `USAGE_READ/WRITE/SAMPLE`,
  `LANGUAGE_VERSION_*`, `TEXTURE_FORMAT_*`, `FAMILY_*`, `ARG_KIND_*`/`ARG_ACCESS_*`),
  capture helpers (`capture_supported()`, `start_capture()`, `stop_capture()`), and the
  `vector_add_f32(a, b)` helper. `Buffer.storage_mode`/`contents_address`,
  `Buffer` private-storage guard, blit fill/copy/buffer<->texture, compile options,
  `Encoder.dispatch_threads`/threadgroup memory/resource usage/argument buffers, events,
  queue command-buffer variants, heap storage modes and residency sets are all wrapped.
  `Device.new_argument_encoder` accepts 3..5-int tuples
  `(kind, access, index[, array_length[, texture_type]])`.
  `Library.new_function_with_constants(name, constants)` takes typed
  `FunctionConstant.bool/uint/int/float(index, value)` objects and compiles with explicit
  `Device.new_pipeline`. Use `encoder.memory_barrier(BarrierScope.BUFFERS)` for buffers;
  `BarrierScope.TEXTURES` and `BarrierScope.BUFFERS_AND_TEXTURES` are also available.
- `test_smoke.py` — compiles MSL at runtime, runs `add_f32` on 1024 elements, checks error
  paths (range + compile failure), `set_bytes`, typed function constants + compute memory
  barrier, storage modes (private CPU write rejected, shared->private->shared blit roundtrip),
  blit fill/copy, no-copy mmap buffer, private texture blit, MSL 4.0 compile options + thread
  execution width, `dispatch_threads` with threadgroup memory, argument buffer kernel, MTLEvent
  cross-queue sync + completion counter, queue variants, heap modes, residency sets, capture
  (when supported), and the high-level helper.

Library resolution: `BLOOD_METAL_LIB` if set (relative paths are resolved against the current
directory), otherwise `../../capi/libbloodmetal.dylib` relative to `blood_metal.py`.

```sh
BLOOD_METAL_LIB=capi/libbloodmetal.dylib python3 bindings/python/test_smoke.py
# or, relying on the default path:
python3 bindings/python/test_smoke.py
```

Minimal use:

```python
import blood_metal as bm

with bm.Device.system_default() as dev:
    print(dev.name(), dev.has_unified_memory, dev.recommended_working_set)
    print(bm.vector_add_f32([1.0, 2.0, 3.0], [10.0, 20.0, 30.0]))
```

`Encoder.end()` ends encoding; `close()` / the context manager releases the handle.

## Rust (`bindings/rust`)

Crate `blood-metal`, lib `blood_metal`, no external crates. `src/lib.rs` declares the C ABI with
`#[link(name = "bloodmetal")]` and exposes RAII wrappers (`Device`, `Buffer`, `Queue`, `Library`,
`Function`, `Pipeline`, `CommandBuffer`, `Encoder`, `BlitEncoder`, `CompileOptions`,
`ArgumentEncoder`, `ResidencySet`, `Event`, `Texture`, `Heap`), `ArgumentDescriptor` (20-byte
entry encoding), `Error`, `CmdStatus`, status/storage/usage/language/format/family/argument
constants (`ERR_UNSUPPORTED = 7`), capture helpers (`capture_supported()`, `start_capture()`,
`stop_capture()`), and `last_error()`. `Device::new_argument_encoder` takes
`&[ArgumentDescriptor]` (`pointer`/`texture`/`sampler` constructors) or raw `&[u8]` entries via
`new_argument_encoder_raw`. `Library::new_function_with_constants(name, &[FunctionConstant])`
uses typed `FunctionConstant::boolean/uint/int/float(index, value)` helpers and explicit
`Device::new_pipeline` (not `PipelineCache`); `Encoder::memory_barrier(BarrierScope::...)`
supports `Buffers`, `Textures`, and `BuffersAndTextures`.

`build.rs` resolves the library directory in this order:

1. `BLOOD_METAL_LIB_DIR` (directory containing `libbloodmetal.dylib`)
2. `BLOOD_METAL_LIB` (path to the dylib; its parent directory is used)
3. `../../capi` relative to `bindings/rust`

and emits `cargo:rustc-link-search=native=...` plus
`cargo:rustc-link-arg=-Wl,-rpath,<absolute dir>` so the smoke example runs directly.

```sh
# from bindings/rust (default ../../capi lookup)
cargo run --example smoke

# or from the repository root, with an explicit library directory
BLOOD_METAL_LIB_DIR="$PWD/capi" cargo run --manifest-path bindings/rust/Cargo.toml --example smoke
```

Without `build.rs`, equivalent link flags are:

```sh
RUSTFLAGS="-L $PWD/capi -C link-arg=-Wl,-rpath,$PWD/capi" \
  cargo run --manifest-path bindings/rust/Cargo.toml --example smoke
```

(If you only set the search path and skip the rpath, run with
`DYLD_FALLBACK_LIBRARY_PATH=$PWD/capi`.) `examples/smoke.rs` compiles MSL at runtime, runs
`add_f32` on 1024 floats, verifies results and error paths, exercises `set_bytes`, typed
function constants + compute memory barrier, storage modes (private write rejected +
shared->private->shared blit roundtrip), blit fill/copy, private texture blit, MSL 4.0 compile
options with fast math off, thread execution width, `dispatch_threads` + threadgroup memory, an
argument buffer kernel, MTLEvent cross-queue signal/wait + completion counter, queue command-buffer
variants, heap modes, residency sets, and capture (when supported), then prints
`PASS: all Rust smoke tests passed`.

### Notes

- These wrappers are safe-ish, not hardened: handles are trusted tokens from the library, and
  release-once/ownership must be respected. Double-release or forged handles are undefined
  behaviour.
- Rust `&[u8]` / `&mut [u8]` / `&[f32]` pointers are always non-null; empty slices pass a valid
  dangling pointer with length 0 (the shim returns immediately). Null with nonzero length would be
  rejected by Blood's export wrapper as a trap (see `capi/README.md`).
- For multi-threaded hosts, call `blood_thread_enter()` once per non-main thread and
  `blood_thread_leave()` before it exits (declared in `capi/include/blood_metal.h`).
