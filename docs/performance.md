# Performance & profiling

## Pipeline setup and binding

`make roofline` starts with an interleaved CPU benchmark on the runtime-compiled
`tiny_op` shader. It times a fresh function and pipeline, a warm `PipelineCache.get`,
then a fresh function and pipeline again. Each measurement includes closing the
returned handles. The library stays compiled throughout. There are 11 rounds of 32
operations per variant. On Apple M5, Blood 0.0.19, release mode:

| Median time per operation | Fresh (before) | Cache hit | Fresh (after) |
| --- | ---: | ---: | ---: |
| Run 1 | 1,100 ns | 46 ns | 1,101 ns |
| Run 2 | 1,145 ns | 50 ns | 1,139 ns |

This measures repeated pipeline setup on the CPU. Initial shader compilation and
GPU execution are outside the measurement. If the pipeline is already known,
hold it across dispatches. For variable buffer lists use `set_buffers`; the
`bind_grid` test enforces zero Blood heap allocations on successful batch binding
and inline parameter encoding. Metal's own allocations are outside this budget.

## Earlier v0.1.0 measurements

Measured on **Apple M5** (10-core GPU, 10-core CPU 4P+6E, 24 GB unified memory, macOS 27.2, Blood 0.0.19, Metal 4 capable GPU) with `blood-metal v0.1.0`.

> This machine sometimes runs unrelated GPU workloads. The kernel tuning comparisons used interleaved round-robin sampling to reduce bias from competing work. We report both GPU medians and peaks (`min`).

## 1. Hardware roofline (`make roofline`)

`examples/roofline/main.blood` measures achievable ceilings with simple Metal kernels:

| Probe | Best observed | Typical clean median | Notes |
|---|---:|---:|---|
| Read-only 128 MiB `float4` kernel, k=16–32, tg=256/512 | **~127 GB/s** | ~101–111 GB/s | M5 LPDDR5X theoretical ≈153 GB/s → **~80–83%** achieved |
| Scalar read-only (`float`, k=64) | ~124 GB/s | ~97 GB/s | 4× more load instructions vs `float4` |
| Copy 64 MiB → 64 MiB (1M threads, k=4) | **~111–128 GB/s** read+write | ~107–108 GB/s | `float4` compute copy |
| Copy via blit `copy_buffer` | ~116 GB/s | ~113 GB/s | blit is not faster than compute copy |
| f32 FMA peak (65,536 threads, 1M FMA/thread) | **~3.51–3.62 TFLOP/s** | ~3.32–3.58 TFLOP/s | compute ceiling is >50× above GEMV needs |
| Empty command-buffer roundtrip (new CB + encoder + commit + wait) | ~12–14 µs min | ~13–23 µs | fixed submission cost |
| Tiny kernel inter-dispatch spacing (512 dispatches in one encoder) | ~0.64–0.7 µs GPU | ~1–3 µs under load | batch dispatches in one CB |

A second run of the probe on a busier machine showed read peaks ~112 GB/s and FMA ~3.51 TFLOP/s, consistent with the ~127 GB/s / 3.62 TFLOP/s best-case ceiling.

**Takeaways:** local inference GEMV is deeply memory-bound (f32 GEMV 64 MiB at 127 GB/s = 0.505 ms vs 9 µs of math at 3.6 TFLOP/s). Optimizations belong in the **GPU memory path**, not in host bindings.

## 2. GEMV kernels (4096×4096, 16.7M weights, 33.5M FLOP/token)

`examples/gemv/main.blood` benchmarks one f32 GEMV (64 MiB weights) and one **Q4_G32** GEMV (20-byte blocks = f32 scale + 16 nibble bytes, 32 weights/block ≈ 5.1 bits/weight → 10.5 MiB), batch of 8 GEMVs per command buffer, 3 warmup batches, 10 samples, correctness checked on rows 0,1,2,3,4095 against CPU references.

### Optimized kernels now shipped

- **f32** — `gemv_f4_u2`: `float4` loads for W and x, dual accumulators + 2-way unrolled main loop, `simd_sum` + one-barrier shared reduction (8 partials for 256 threads). Handles arbitrary `cols` with alignment prefix and scalar tail. Grid 4096 × 256 threads.
- **Q4_G32** — `gemv_q4_simd`: loads the 16 nibble bytes as `uint4`, unpacks 8 nibbles/word into 4×2 weights, multiplies by cached `float4` x chunks; `simd_sum` + one barrier (4 partials for 128 threads). Grid 4096 × 128 threads. Requires `cols % 32 == 0` (format block size).

### Interleaved tuning race (25 rounds, 14 variants, GPU µs per GEMV)

| Variant | GPU median | GPU min | Peak BW | Verdict |
|---|---:|---:|---:|---|
| f32 baseline (scalar, 256t, 8-barrier tree) | 575–639 µs | 504–507 µs | 132–133 GB/s | reference |
| **f32 `gemv_f4_u2`, 256t** | **558–624 µs** | **472–480 µs** | **139–142 GB/s** | **winner** |
| f32 `gemv_f4`, 256t | 608–619 µs | 499–503 µs | 134–135 GB/s | good |
| f32 `gemv_f4`, 512t | 619–698 µs | 485–498 µs | 135–138 GB/s | good |
| f32 `gemv_f4_u4`, 256t | 607–806 µs | 484–523 µs | 129–139 GB/s | noisier |
| f32 `gemv_f4_rows` 2×256, 512t | 663–704 µs | 492–498 µs | 133–136 GB/s | ties |
| Q4 baseline (16 uchar loads, 256-tree, 128t) | 98–119 µs | 74.5–79.7 µs | 132–141 GB/s | reference |
| **Q4 `gemv_q4_simd`, 128t** | **68.2–73.3 µs** | **65.8–66.2 µs** | **154–159 GB/s** | **winner (safe drop-in)** |
| Q4 `gemv_q4_rows2`, 2048×256t | 69.3–70.1 µs | 65.7–66.0 µs | 151–159 GB/s | tied, assumes even rows |
| Q4 `gemv_q4_stage` (threadgroup staging) | 84.7–87.0 µs | 80.6–81.5 µs | 124–131 GB/s | slower (L1 already suffices) |

Gains over the pre-performance baseline:
- **f32**: ~6–7% lower GPU min / higher peak bandwidth (505 µs → 472 µs min, 133 → 142 GB/s peak). Already near DRAM roofline, so gains are modest by construction.
- **Q4_G32**: ~11–20% lower GPU min and **~30–40% lower GPU median** (16 scalar byte loads + 8-barrier tree → 5 `uint`/vector loads + 1 barrier). Peak ~159 GB/s because the 10.5 MiB weight matrix fits in M5's system-level cache across the repeated timed dispatches; a cold DRAM-only pass is bounded by the ~127 GB/s read roofline.

Representative quiet-run `gemv_bench` output: f32 GPU median **546 µs** (min 494 µs, peak **135.9 GB/s**), Q4 GPU median **66.9 µs** (min 66.3 µs, peak **158.6 GB/s**, ~502 GFLOP/s equivalent), ≈**11 035 tok/s** single-layer for Q4; **Q4/f32 speedup ≈ 8.2× GPU / ≈ 6.2× wall** (wall includes one CB roundtrip per batch). Exact numbers move ±15–20% with GPU clocks/background load; the interleaved race above is the fair comparison.

## 3. Host / Blood-side overhead

Roofline launch probe (tiny 32-thread kernel, 512 dispatches in one encoder):

| Pattern | Encode µs/dispatch | GPU µs/dispatch | Wall µs/dispatch |
|---|---:|---:|---:|
| Rebind pipeline + 2 buffers + `set_bytes` + dispatch | 0.18–0.42 | ~0.7–3 | ~1.1–3.7 |
| Bind once, then `dispatch` only | 0.11–0.28 | ~0.64–3 | ~1.0–7.3 |

- Typed Blood wrapper + C shim overhead is **~0.1–0.2 µs per dispatch** — negligible next to 68 µs (Q4) or 560 µs (f32) kernels.
- Fixed empty command-buffer roundtrip is **~12–23 µs**; inter-dispatch GPU spacing is **~0.65 µs** on tiny kernels. For real work: **batch dispatches into one command buffer** and keep weights/cache warm.
- `--release` is sufficient: `--release --opt 3 --lto thin` gave no host-timing gain in the probe (binary 287,690 → 269,899 bytes, build 0.7 s → 1.1 s).
- **Zero-allocation hot path is enforced by Blood**: `metal_tests.blood` has a `@budget(max_heap_allocs: 0)` wrapper around `compute_encoder → set_pipeline → set_buffer → dispatch → end` and it passes. `Buffer.write/read` hot paths are plain copies via the shim; error strings/name/hex buffers only allocate on the relevant call or error path.

## 4. Profiling & tooling inventory

| Tool / capability | Status on this Mac |
|---|---|
| `blood` 0.0.19 (`--release`, `--opt`, `--lto`, `blood profile`, `blood bench`, `@budget`) | Works; `--release` used for benchmarks |
| `xcrun xctrace` / Instruments (v27.3) with **Metal System Trace**, Power Profiler, Time Profiler, CPU Counters | Works when exported with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`; headless `xctrace record --template 'Metal System Trace' --no-prompt --output out.trace --launch -- ./bin` verified (TOC includes `metal-application-command-buffer-submissions`, `metal-gpu-intervals`, `gpu-shader-profiler-*`, `gpu-counter-*`); 74 MB trace for the probe |
| Offline Metal compiler (`xcrun metal` / `metallib`, Apple metal 32023.928) | Works via `tools/build_metallib.sh` auto-fallback; supports `-O0..-O3/-Os/-Oz`, `-std=metal3.0..4.1`, `-fno-fast-math`, `-fmetal-math-mode=…`, `-frecord-sources`, `-ftime-report`, `-save-stats` |
| GPU trace capture (`.gputrace`, `start_capture`) | Works with `MTL_CAPTURE_ENABLED=1` in CLI; existing `metal` capture API validated that way |
| GPU counters / timestamps | `gpu_time_ns` (GPUStart/GPUEnd), **`kernel_time_ns`** (kernelStart/kernelEnd), device `currentAllocatedSize`/recommended working set, labels/debug groups/signposts exposed. M5 only supports the `timestamp` counter set (`GPUTimestamp`); StageUtilization/Statistic counter sets are absent and `DispatchBoundary`/`BlitBoundary` counter sampling are unsupported on this M5. Metal 4 `MTL4CounterHeap` timestamps work (8 B entries) |
| `powermetrics` | Present (`gpu_power` sampler, `--show-process-gpu`), not setuid; sampling requires root |
| GPU info | `system_profiler SPDisplaysDataType` → Apple M5, 10 GPU cores, Metal 4; `ioreg` → AGXAcceleratorG17G; 24 GB unified memory |

### What was added to blood-metal for performance work (v0.1.0)

- `Queue.set_label`, `CommandBuffer.set_label/push_debug_group/pop_debug_group`, `Encoder.set_label/insert_debug_signpost/push_debug_group/pop_debug_group`, same label/signpost/group methods on `Blit` — readable Metal System Trace passes.
- `CommandBuffer.kernel_time_ns()` (Metal `kernelStartTime`/`kernelEndTime`), alongside `gpu_time_ns()`.
- Zero-allocation `@budget` test of the hot encode path.
- Optimized `examples/gemv` kernels + `examples/roofline` probe + this document.

### Still missing for deeper per-kernel profiling (deliberate, low ROI here)

- **Metal 4 command path** (`MTL4CommandQueue`/allocator/argument tables + `MTL4CounterHeap` timestamp writes): would give per-dispatch GPU timestamps and possibly lower launch overhead. Large migration from the Metal 3 `MTLCommandQueue` path; Metal 3 `DispatchBoundary` sampling is unavailable on this M5.
- **Classic counter sample buffers** (`MTLCounterSampleBuffer`): only timestamp set exists and boundaries unsupported on M5 → low value.
- **Binary archives / pipeline cache** (`MTLBinaryArchive`, compute pipeline descriptors with `binaryArchives`): cuts first-run compile latency, not steady-state throughput; precompiled `.metallib` already supported.
- **Metal System Trace / xctrace integration helpers**, Metal log state, command-buffer error options/render encoders/indirect command buffers — not required for GEMV throughput.

## 5. Checklist to reach 100% of Blood + M5 capabilities

1. `blood build … --release`; keep `@budget(max_heap_allocs: 0)` tests around hot paths; prefer `Vec.with_capacity`/`Bytes` in host code.
2. Keep the GPU memory path optimal: `float4`/`uint4` loads, simdgroup reductions, minimize barriers, avoid unnecessary staging (L1 already caches 20-byte blocks), batch dispatches into one command buffer, precompile `.metallib` for startup.
3. Measure with `gpu_time_ns`/`kernel_time_ns` and `min`/peak; use `xctrace` Metal System Trace (headless) for timeline/counters; guard capture with `MTL_CAPTURE_ENABLED=1`.
4. Prefer streaming/cold tests for matrices larger than the SLC (the 10.5 MiB Q4_G32 test is cache-resident across repeats; f32 64 MiB and 128 MiB read probe are DRAM-bound). Target ~120–127 GB/s DRAM read / ~110–125 GB/s copy on this M5; f32 GEMV currently hits ~127–142 GB/s effective (cache-assisted peak) and Q4 ~154–159 GB/s hot.
