# blood-metal

[![BloodPkg](https://bloodpkg.org/badge/0xzknw/blood-metal.svg)](https://bloodpkg.org/pkg/0xzknw/blood-metal/)

General-purpose [Apple Metal](https://developer.apple.com/metal/) compute bindings for [Blood](https://blood-lang.org) on Apple Silicon. Compile a shader, bind buffers or textures, and run GPU work from Blood, C, Python or Rust.

The `metal` package handles compute, transfers, synchronization and profiling. Image filters, simulations, numerical kernels and other application code can share this layer and keep their own shaders and data formats in separate packages. Rendering and presentation are outside the current API.

[API reference](docs/api.md) · [Runnable example](examples/vector_add/main.blood) · [Profiling](docs/performance.md) · [Python and Rust](bindings/README.md)

## Use it in a Blood project

With Blood 0.0.19, copy this repository’s `metal/` directory into your workspace root and add `"metal"` to the `members` in `workspace.blood`. In the consuming package's `package.blood`, include:

```blood
deps: [Dep { name: "metal", allow_ffi: true }]
```

In a function with `needs { metal.MetalSys } fails { metal.Error }`, the following adds two 1024-element vectors using the [example shader](examples/vector_add/main.blood). Supply the service with `provide { metal.MetalSys }` at the entry point. Register cleanup immediately with `defer` so errors also release resources.

```blood
let dev = metal.Device.system_default()?
defer dev.close()
let queue = dev.new_queue()?
defer queue.close()
let lib = dev.new_library(ADD_MSL)?
defer lib.close()
let cache = lib.new_pipeline_cache()?
defer cache.close()
let pipe = cache.get("add_f32")?
defer pipe.close()

let a = dev.new_buffer(1024 * 4)?
defer a.close()
let b = dev.new_buffer(1024 * 4)?
defer b.close()
let out = dev.new_buffer(1024 * 4)?
defer out.close()
a.write_f32(0, xs)?
b.write_f32(0, ys)?

let cb = queue.new_command_buffer()?
defer cb.close()
let enc = cb.compute_encoder()?
defer enc.close()
enc.set_buffers(0, [a.at(0), b.at(0), out.at(0)])?
enc.dispatch_1d(pipe, 1024)?
enc.end()?
cb.commit()?
cb.wait()?
let result: [f32; 1024] = [0.0; 1024]
out.read_f32(0, mut result)?
```

Use `dispatch_2d(pipe, width, height)` for independent pixels. For kernels that share threadgroup memory or rely on a specific group shape, choose `set_pipeline` and explicit `dispatch` or `dispatch_threads` instead.

## Features

- **Device**: system default, name, unified memory, working set; `supports_family` (Apple1–11, Mac2, Common1–3, Metal3/4), `argument_buffer_tier`, `max_buffer_length`, `current_allocated_size`, `supports_residency_sets`
- **Buffers**: shared and private storage, no-copy host-memory wrapper, `contents_address()` (0 for private), checked `[u8]`, `[u16]` and `[f32]` transfers
- **Heaps**: shared or private `MTLHeap`, sub-allocated buffers, size/used/max-available queries
- **Shaders / pipelines**: runtime MSL source with default options or **`CompileOptions`** (`set_fast_math(false)`, `LanguageVersion.V3_0..V4_1` incl. MSL 4.0/4.1); precompiled `.metallib` from file or bytes; indexed function constants (`Bool`/`Uint`/`Int`/`Float`) compiled explicitly with `Device.new_pipeline`; `thread_execution_width()` + `max_threads()`
- **Pipeline reuse**: optional per-library `PipelineCache` for ordinary functions by name. Each lookup returns an independently owned pipeline; specialized functions bypass this name-only cache. Reuse an existing pipeline handle in tight loops.
- **Command encoding**: compute encoders, automatic 1D/2D or explicit 3D dispatch, compute memory barriers for buffer/texture scope between dispatches, `set_buffers` with byte offsets, `set_bytes` / `set_u32s` / `set_u64s`, dynamic threadgroup memory, resource usage, textures, samplers and argument buffers
- **Blit encoder**: `fill_buffer`, `copy_buffer`, `copy_buffer_to_texture`, `copy_texture_to_buffer`, `end`
- **Argument buffers**: typed `ArgumentDescriptor` (`BufferPointer`/`Texture`/`Sampler`), `ArgumentEncoder` (`encoded_length`, `alignment`, `set_argument_buffer`, `set_buffer`, `set_texture`, `set_sampler`)
- **Residency sets**: create, add buffers, commit, request/end residency, allocation count, queue add/remove
- **Synchronization / async**: `MTLSharedEvent` (CPU/GPU, wait with timeout) and **`MTLEvent`** (`new_event`, `encode_signal`, `encode_wait`); command buffers retained/unretained/descriptor; `wait_until_scheduled`; completion handler via `add_completed_counter` (atomic counter in a shared buffer); GPU start/end timestamps
- **Textures / samplers**: 2D shared or private textures in `Rgba8Unorm`, `Bgra8Unorm`, `R32Float`, `R16Float`, `Rg16Float`, `Rgba16Float`, `Rgba32Float`; blit upload/readback; nearest/linear samplers, clamp/repeat/mirror
- **Capture**: `capture_supported()`, `start_capture(device, path)`, `stop_capture()` (GPU trace document)
- **Errors & ownership**: `metal.Error { message }` from Metal; `close(move x)` releases every handle
- **C ABI & bindings**: `capi/` (`blood_metal_*` exports + generated header), Python ctypes (`bindings/python`), Rust zero-dep crate (`bindings/rust`)
- **Profiling**: queue/command-buffer/encoder/blit labels, debug groups, `MTLDebugSignpost`s, `gpu_time_ns`, `kernel_time_ns`; zero-allocation hot encode path proven with `@budget(max_heap_allocs: 0)`; `xctrace` Metal System Trace headless + `.gputrace` capture
- **Examples**: `vector_add`, `gemv` (optimized f32 float4/simd vs Q4_G32 simd), `precompiled` (`.metallib` file + bytes), `roofline` (read/copy/FMA/launch ceilings)
- **Docs**: [`docs/api.md`](docs/api.md), [`docs/extending.md`](docs/extending.md), [`docs/performance.md`](docs/performance.md), [`capi/README.md`](capi/README.md), [`bindings/README.md`](bindings/README.md)

## Requirements

- macOS on Apple Silicon with Metal
- [Blood 0.0.19](https://github.com/anomalyco/blood) on `PATH`
- For `.metallib` builds: Metal toolchain (`xcodebuild -downloadComponent MetalToolchain` if `xcrun -sdk macosx metal` is missing)

```sh
curl -fsSLO https://github.com/anomalyco/blood/raw/HEAD/tools/install/install.sh
sh install.sh
export PATH="$HOME/.blood/bin:$PATH"
```

## Build, run, test

```sh
make test              # blood test metal
make example           # builds ./vector_add
./vector_add
make gemv              # builds ./gemv_bench (release)
./gemv_bench
make roofline          # pipeline cache, bandwidth, compute and launch-overhead probes
make precompiled       # builds add.metallib, loads from file and bytes
make capi              # builds capi/libbloodmetal.dylib + header
make bindings-test     # Python ctypes + Rust smoke tests against the cdylib
```

The tests cover resource lifetimes, range checks, compute and blit results, partial threadgroups, pipeline caching, asynchronous work and allocation budgets. GPU capture depends on process support (`MTL_CAPTURE_ENABLED=1`).

## Benchmarks

`make roofline` measures host setup separately from GPU execution. On an Apple M5, a warm `cache.get("tiny_op")` and release took **46–50 ns** per lookup. Recreating the function and pipeline from the same compiled library took **1.10–1.15 µs**. These are CPU medians across two runs of 11 batches × 32 lookups each. See [performance notes](docs/performance.md) for the methodology.

<details>
<summary>Historical v0.1.0 measurements: bandwidth, dispatch, matrix-vector kernels and CPU comparisons</summary>

Apple M5, 10-core GPU, 10-core CPU, 24 GB unified memory, macOS 27.2, Blood 0.0.19. The tuning race below used interleaved round-robin sampling.

### 1. Hardware roofline (`make roofline`)

Measured by `examples/roofline/main.blood` with simple Metal kernels and batched dispatches:

| Probe | Best observed | Typical clean median | Notes |
|---|---:|---:|---|
| Read-only 128 MiB `float4` (k=16–32, tg=256/512) | **~127 GB/s** | ~101–111 GB/s | ~80–83% of M5 LPDDR5X theoretical ≈153 GB/s |
| Read-only scalar `float` (k=64) | ~124 GB/s | ~97 GB/s | 4× more load instructions than `float4` |
| Copy 64 MiB → 64 MiB compute `float4` (1M threads, k=4) | **~111–128 GB/s r+w** | ~107–108 GB/s | read+write counted |
| Copy 64 MiB via blit `copy_buffer` | ~116–131 GB/s r+w | ~113–126 GB/s | blit not faster than compute copy |
| f32 FMA peak (65,536 threads, 1M FMA/thread) | **~3.62 TFLOP/s** | ~3.32–3.62 TFLOP/s | compute >50× above GEMV need |
| Empty command-buffer roundtrip (new CB + encoder + end + commit + wait) | ~12.4 µs min | ~14.3 µs | fixed submission cost |
| Tiny 32-thread kernel, 512 dispatches in one encoder: rebind pipeline+2 buffers+bytes | encode **0.18 µs**, GPU **0.71 µs**, wall **1.15 µs** per dispatch | — | Blood wrapper + shim overhead negligible |
| Same, bind once then dispatch only | encode **0.11 µs**, GPU **0.65 µs**, wall **1.02 µs** per dispatch | — | batch work in one CB |

Takeaway: local inference GEMV is deeply memory-bound (f32 GEMV 64 MiB at 127 GB/s = 0.505 ms of memory vs 9 µs of f32 math at 3.6 TFLOP/s). Optimize the GPU memory path, not the bindings.

### 2. GEMV 4096×4096 — final optimized kernels (`make gemv`)

16.7M weights, 33.5M FLOP/token; 8 GEMVs per command buffer, 3 warmup batches, 10 samples; correctness checked on rows 0,1,2,3,4095 vs CPU (max |diff| = 2.0e-5).

- **f32 `gemv_f4_u2`**: `float4` loads of W and x, dual accumulators + 2-way unrolled loop, `simd_sum` + one-barrier shared reduction; grid 4096 × 256 threads; arbitrary `cols` via alignment prefix + scalar tail.
- **Q4_G32 `gemv_q4_simd`**: 20-byte blocks (f32 scale + 16 packed nibble bytes = 32 weights ≈ 5.1 bits/weight → 10.5 MiB), 4×`uint32` vector loads + vectorized nibble unpack, `simd_sum` + one barrier; grid 4096 × 128 threads; `cols % 32 == 0`.

Representative quiet run (`gemv_bench`):

| Kernel | Wall / GEMV median (min) | GPU time median (min) | Bandwidth median (peak) | GFLOP/s | 1-layer single-stream |
|---|---:|---:|---:|---:|---:|
| **f32** (64 MiB) | 562.8 µs (520.6 µs) | 546.3 µs (494.0 µs) | 122.9 GB/s (**135.9**) | 61.4 | ~1 776 tok/s |
| **Q4_G32** (10.5 MiB) | 90.6 µs (87.6 µs) | 66.9 µs (66.3 µs) | 157.2 GB/s (**158.6**) | 501.7 | ~11 035 tok/s |
| **Q4 / f32** | **6.21×** | **8.17×** | | | |

Q4's 10.5 MiB weights fit in M5 SLC across repeated timed dispatches (peak above DRAM read roofline ~127 GB/s); f32 streams 64 MiB from DRAM.

### 3. Interleaved tuning race — 14 kernel variants (25 rounds, GPU µs per GEMV)

| Variant | GPU median | GPU min | Peak BW | Verdict |
|---|---:|---:|---:|---|
| f32 baseline (`gemv_f32`: scalar, 256t, 8-barrier tree) | 575–759 µs | 504–507 µs | 132–133 GB/s | reference |
| **f32 `gemv_f4_u2`, 256t** | **558–753 µs** | **472–484 µs** | **139–142 GB/s** | **winner** |
| f32 `gemv_f4`, 256t | 608–766 µs | 494–503 µs | 133–136 GB/s | good |
| f32 `gemv_f4`, 512t | 619–694 µs | 485–498 µs | 135–138 GB/s | good |
| f32 `gemv_f4_u2`, 128t | 681 µs (outliers under load) | 510–535 µs | 125–131 GB/s | worse |
| f32 `gemv_f4_u4`, 256t | 607–806 µs | 484–523 µs | 129–139 GB/s | noisier |
| f32 `gemv_f4_rows` 2×256, 512t (grid 2048, `row_shift=1`) | 594–704 µs | 492–523 µs | 133–136 GB/s | ties |
| Q4 baseline (`gemv_q4`: 16 scalar byte loads, 256-tree, 128t) | 98–119 µs | 74.5–83.7 µs | 125–141 GB/s | reference |
| **Q4 `gemv_q4_simd`, 128t** | **68.2–73.3 µs** | **65.8–66.2 µs** | **154–160 GB/s** | **winner (safe drop-in)** |
| Q4 `gemv_q4_rows2`, 2048×256t | 69.3–70.1 µs | 65.7–66.0 µs | 151–159 GB/s | tied, assumes even rows |
| Q4 `gemv_q4_rows4`, 1024×512t | 71.1–75.8 µs | 67.1–67.6 µs | 155–156 GB/s | good |
| Q4 `gemv_q4_warprow`, 1024×128t (1 warp/row, no barriers) | 72.6–80.4 µs | 67.1–68.6 µs | 153–156 GB/s | good, needs cols % 128 == 0 |
| Q4 `gemv_q4_stage` (cooperative threadgroup staging, 2592 B tgmem) | 84.7–87.0 µs | 80.6–81.5 µs | 129–131 GB/s | slower (L1 already caches blocks) |

### 4. Before / after (pre-performance baseline → optimized v0.1.0 kernels)

| Kernel | Before | After | Gain |
|---|---:|---:|---:|
| f32 4096×4096 | min 505–507 µs, peak 133 GB/s | **min 472–484 µs**, **peak 139–142 GB/s** | ~6–7% min/peak (near DRAM roofline) |
| Q4_G32 4096×4096 | min 74.5–79.7 µs, median 98–119 µs, peak 141 GB/s | **min 65.8–66.2 µs**, **median 68.2–73.3 µs**, **peak 158–160 GB/s** | ~11–20% min, ~30–40% median |
| Q4 / f32 ratio | ~7× GPU | **~8.2× GPU / ~6.2× wall** | |

### 5. Build flags, host path, zero-allocation

- `--release` vs `--release --opt 3 --lto thin`: **no host-timing gain** on the probe (binary 287,690 → 269,899 B; build 0.7 s → 1.1 s). Stay on `--release`.
- `--release` builds keep Blood overflow checks; `@overflow(wrap)` needed for LCG/RNG-style arithmetic (found during top-k/dequant benchmarks; Blood traps integer overflow by default).
- Typed wrapper + C shim cost: **~0.11–0.2 µs per dispatch**; fixed CB roundtrip **~14 µs**; inter-dispatch GPU gap **~0.65 µs**. Recommendation: batch dispatches in one command buffer and reuse pipelines/buffers.
- **Zero-allocation hot path**: the 15th Metal test wraps `compute_encoder → set_pipeline → set_buffer → dispatch → end → close` in `@budget(max_heap_allocs: 0)` and passes. Error strings, names and error buffers only allocate on their call/error path.
- Profiling tooling validated: `xctrace record --template 'Metal System Trace' ... --launch --` headless (needs `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`); `.gputrace` capture with `MTL_CAPTURE_ENABLED=1`; labels/debug groups/signposts + `gpu_time_ns` + `kernel_time_ns` exposed. On this M5 only the `timestamp`/`GPUTimestamp` counter set exists and dispatch/blit-boundary sampling is unsupported (Metal 4 `MTL4CounterHeap` timestamps needed for per-kernel counters). Full table: [`docs/performance.md`](docs/performance.md).

### 6. Appendix — earlier Blood 0.0.19 vs Rust 1.98.1 microbenchmarks (same M5)

Measured separately during the Blood 0.0.19 release evaluation (scripts not part of this repo). Useful context for the Blood/Metal stack.

**LLM-ish kernels** (9-run medians unless noted):

| Benchmark | Blood 0.0.19 | Rust 1.98.1 | Verdict | RSS |
|---|---:|---:|---|---|
| JSON DOM parse canada / citm / twitter | 1 000 / 1 620 / 1 140 MB/s | 760 / 1 230 / 850 MB/s | **Blood 1.3–1.4×** | — |
| JSON DOM stringify | 3 620 / 3 090 / 6 050 MB/s | 1 460 / 1 580 / 1 870 MB/s | **Blood 2.0–3.2×** | — |
| JSON struct parse | 2 390 / 3 240 / 2 220 MB/s | 950 / 1 720 / 1 460 MB/s | **Blood 1.5–2.5×** | — |
| JSON struct stringify | 1 220 / 3 450 / 7 130 MB/s | 890 / 1 850 / 1 710 MB/s | **Blood 1.4–4.2×** | — |
| Softmax 32k × 200 iters | **11.10 ms** | 15.06 ms | **Blood 1.36×** | 2.15 / 2.05 MB |
| GEMM f32 512³ | 10.23 ms | 10.37 ms | tie (Blood 169 KB bin vs 468 KB) | 6.49 / 5.06 MB |
| Top-k 32k, k=50, 1000 steps | 11.75 ms | 11.22 ms | Rust 1.05× | 2.13 / 2.03 MB |
| 3-bit dequant, 16M weights | 10.95 ms | 11.11 ms | tie | 19.12 / 15.96 MB |
| BPE pair counting, 2M tokens | 21.16 ms | 18.20 ms | Rust 1.16× | 12.57 / 14.57 MB |
| Parallel 8 × 20M LCG iters | 27.9 ms | 27.4–28.4 ms | tie (10 workers) | — |
| Collatz steps 1..1M | 158.8 ms | **98.6 ms** | Rust 1.61× | 1.82 / 1.90 MB |
| Hello world exec (median) | 2.05 ms | 1.92 ms | tie | 1.80 / 1.88 MB |

JSON benchmark: `std.json` vs `serde_json` 1.0.230 + jemalloc on `serde-rs/json-benchmark` corpora, best of 20 trials. Blood jsonbench binary 681 KB vs Rust 1.52 MB; build 7.1 s vs 21 s.

**Compile & binary size**:

| Case | Blood 0.0.19 | Rust 1.98.1 |
|---|---:|---:|
| Cold compile, single-file kernel | 0.24–0.32 s | **0.07–0.10 s** (`rustc -O`) |
| Warm compile | **0.00 s** (store cache) | n/a |
| Hello binary | **152 KB** | 467 KB (342 KB stripped) |
| Toolchain size | **212 MB** | ~1.1 GB |


</details>

## Layout

```
workspace.blood
metal/
  package.blood          Blood package manifest + macOS FFI link (Metal, Foundation, ARC)
  sys.blood              extern service MetalSys: raw C ABI surface
  metal.blood            typed wrappers (Device, Buffer, Queue, Library, Function, Pipeline,
                         CommandBuffer, Encoder, Blit, Texture, Sampler, Heap, Event, SharedEvent,
                         CompileOptions, ArgumentEncoder, ResidencySet, Status, Error, ...)
  compute.blood          pipeline cache, batch binding and automatic grid helpers
  *_tests.blood          device tests, error paths and allocation budgets
  shim/metal_shim.h      handle-based C ABI (bm_*)
  shim/metal_shim.m      Objective-C implementation (-fobjc-arc)
capi/                    @export C ABI (blood_metal_*), generated include/blood_metal.h, README
bindings/
  python/                ctypes binding + smoke test
  rust/                  zero-dependency crate + smoke example
examples/
  vector_add/            runtime-compiled add_f32 kernel end to end
  gemv/                  optimized f32 vs Q4_G32 GEMV benchmark
  precompiled/           precompiled .metallib loaded from file and from bytes
  roofline/              read/copy/FMA/launch ceilings probe
tools/build_metallib.sh  .metal -> .metallib (xcrun metal + metallib)
docs/api.md              complete API reference
docs/extending.md        how to add a new shim function + wrapper + test
docs/performance.md      roofline, GEMV tuning, host overhead, profiling tools
```

## C ABI (for Rust/Python/Swift/C consumers)

```sh
make capi
# capi/libbloodmetal.dylib + capi/include/blood_metal.h
BLOOD_METAL_LIB=capi/libbloodmetal.dylib python3 bindings/python/test_smoke.py
cd bindings/rust && BLOOD_METAL_LIB_DIR="$PWD/../../capi" cargo run --example smoke
```

Handles are opaque `u64`; functions return an `i32` status (`0` ok, `1` no device, `2` compile, `3` API, `4` range, `5` command failure, `6` invalid argument, `7` unsupported). Read `blood_metal_last_error(buf, len)` immediately after a failure. Raw C callers must pass non-null out pointers (a null pointer traps in the export guard, returns 0; check `blood_cdylib_last_trap()`).

## Design

- **C ABI boundary**: every Metal call crosses a `bm_*` C function. Handles are opaque `u64` tokens (`__bridge_retained`); `close(move x)` calls `bm_release` (`__bridge_transfer`). Blood never touches a raw pointer or Objective-C object.
- **Errors**: wrappers turn nonzero shim statuses into `metal.Error { message }`. Follow Metal's encoder lifecycle and shader layout rules; Metal validation can terminate a process that violates them.
- **Slices**: typed slices cross the ABI as `(ptr, len)`. Shader sources, names and labels borrow UTF-8 bytes directly from Blood strings.
- **Async completion**: `add_completed_counter` retains a shared buffer through completion. Poll its first `u64` with `counter_value()`.

## Roadmap

- [ ] Render pipelines/encoders, depth-stencil, Metal layers (for GPU UI)
- [ ] Indirect command buffers, binary archives and dynamic libraries
- [ ] Arbitrary completion callbacks (Blood `@c_fn` → Metal block bridge), `MTLSharedEventHandle`
- [ ] Metal 4 (`MTL4*`) command path + `MTL4CounterHeap` per-kernel timestamps (this M5 lacks dispatch-boundary counter sampling)
- [ ] Persistent shader and pipeline caches for startup latency
- [ ] Texture regions, mipmaps, arrays and 3D textures

## License

MIT
