//! Smoke test for the Rust binding: compiles Metal kernels at runtime, runs compute
//! and blit work on the GPU, and checks results (plus error paths, storage modes,
//! compile options, threadgroup memory, argument buffers, events and residency).
//!
//! Run from `bindings/rust` after building `capi/libbloodmetal.dylib`:
//!
//!     cargo run --example smoke
//!
//! Or point at another build with `BLOOD_METAL_LIB_DIR=/abs/path/to/capi`.

use std::time::{Duration, Instant};

use blood_metal::{
    capture_supported, start_capture, stop_capture, ArgumentDescriptor, BarrierScope, CmdStatus,
    CompileOptions, Device, FunctionConstant, ARG_ACCESS_READ_ONLY, ARG_ACCESS_READ_WRITE, ERR_API,
    ERR_COMPILE, ERR_RANGE, ERR_UNSUPPORTED, FAMILY_METAL3, LANGUAGE_VERSION_4_0, STORAGE_PRIVATE,
    STORAGE_SHARED, TEXTURE_FORMAT_RGBA8_UNORM, USAGE_READ, USAGE_WRITE,
};

const ADD_MSL: &str = r#"
#include <metal_stdlib>
using namespace metal;

kernel void add_f32(
    device const float* a [[buffer(0)]],
    device const float* b [[buffer(1)]],
    device float* out [[buffer(2)]],
    uint i [[thread_position_in_grid]]
) {
    out[i] = a[i] + b[i];
}
"#;

const ADD_SCALAR_MSL: &str = r#"
#include <metal_stdlib>
using namespace metal;

kernel void add_scalar(
    device const float* a [[buffer(0)]],
    device float* out [[buffer(1)]],
    constant float& s [[buffer(2)]],
    uint i [[thread_position_in_grid]]
) {
    out[i] = a[i] + s;
}
"#;

const SPECIALIZE_AND_BARRIER_MSL: &str = r#"
#include <metal_stdlib>
using namespace metal;

constant bool NEGATE [[function_constant(0)]];
constant uint SCALE [[function_constant(1)]];
constant int OFFSET [[function_constant(2)]];
constant float BIAS [[function_constant(3)]];

kernel void specialize(
    device const float* in [[buffer(0)]],
    device float* out [[buffer(1)]],
    uint i [[thread_position_in_grid]]
) {
    float v = in[i] * float(SCALE) + float(OFFSET) + BIAS;
    if (NEGATE) { v = -v; }
    out[i] = v;
}

kernel void seed(device float* data [[buffer(0)]], uint i [[thread_position_in_grid]]) {
    data[i] = float(i + 1);
}

kernel void transform(device float* data [[buffer(0)]], uint i [[thread_position_in_grid]]) {
    data[i] = data[i] * 10.0f + 1.0f;
}
"#;

const PARITY_MSL: &str = r#"
#include <metal_stdlib>
using namespace metal;

kernel void version_probe(device uint* out [[buffer(0)]]) {
    out[0] = __METAL_VERSION__;
}

kernel void add_one(
    device const float* in [[buffer(0)]],
    device float* out [[buffer(1)]],
    uint i [[thread_position_in_grid]]
) {
    out[i] = in[i] + 1.0f;
}

kernel void dyn_scale(
    device const float* in [[buffer(0)]],
    device float* out [[buffer(1)]],
    threadgroup float* scratch [[threadgroup(0)]],
    uint tid [[thread_position_in_threadgroup]],
    uint gid [[thread_position_in_grid]]
) {
    scratch[tid] = in[gid];
    threadgroup_barrier(mem_flags::mem_threadgroup);
    out[gid] = scratch[tid] + scratch[0];
}

struct ArgAddArgs {
    device const float* a [[id(0)]];
    device float* out [[id(1)]];
};

kernel void arg_add(constant ArgAddArgs& args [[buffer(0)]], uint i [[thread_position_in_grid]]) {
    args.out[i] = args.a[i] + 1.0f;
}
"#;

const N: usize = 1024;

fn run() -> blood_metal::Result<()> {
    let dev = Device::system_default()?;
    let name = dev.name();
    let unified = dev.has_unified_memory();
    let working_set = dev.recommended_working_set();
    println!(
        "device: {name}, unified memory: {unified}, recommended working set: {working_set} bytes"
    );
    assert!(!name.is_empty());
    assert!(unified);
    assert!(working_set > 0);

    let tier = dev.argument_buffer_tier();
    let max_buffer = dev.max_buffer_length();
    let allocated = dev.current_allocated_size();
    let residency_sets = dev.supports_residency_sets();
    let metal3 = dev.supports_family(FAMILY_METAL3);
    assert!(metal3, "expected Metal3 family support");
    assert!(max_buffer > 0);
    assert!(allocated > 0);
    println!(
        "PASS device capabilities: metal3={metal3}, argument_buffer_tier={tier}, \
         max_buffer_length={max_buffer}, current_allocated_size={allocated}, \
         residency_sets={residency_sets}"
    );

    // Checked byte access + error reporting through the shim's thread-local message.
    let scratch = dev.new_buffer(16)?;
    assert_eq!(scratch.length(), 16);
    scratch.write(4, &[1, 2, 3, 4])?;
    scratch.write(8, b"hello")?;
    assert_eq!(scratch.read(8, 5)?, b"hello");
    assert_eq!(scratch.read(4, 4)?, [1, 2, 3, 4]);
    assert_eq!(scratch.read(0, 0)?, Vec::<u8>::new());
    match scratch.write(0, &[0u8; 17]) {
        Err(err) => {
            assert_eq!(err.code, ERR_RANGE);
            assert!(
                err.message.to_lowercase().contains("range"),
                "{}",
                err.message
            );
            println!("range error ok: [{}] {}", err.code, err.message);
        }
        Ok(()) => panic!("out-of-range write unexpectedly succeeded"),
    }

    // Compile error carries Metal's diagnostic.
    match dev.new_library("this is not metal shading language") {
        Err(err) => {
            assert_eq!(err.code, ERR_COMPILE);
            let first = err.message.lines().next().unwrap_or("").to_string();
            assert!(!first.is_empty());
            println!("compile error ok: [{}] {first}", err.code);
        }
        Ok(_) => panic!("invalid MSL unexpectedly compiled"),
    }

    // Full manual vector add over 1024 floats.
    let a: Vec<f32> = (0..N).map(|i| i as f32 * 0.5).collect();
    let b: Vec<f32> = (0..N).map(|i| (N - i) as f32 * 0.25).collect();
    let queue = dev.new_queue()?;
    let library = dev.new_library(ADD_MSL)?;
    let function = library.function("add_f32")?;
    let pipeline = dev.new_pipeline(&function)?;
    let cache = library.new_pipeline_cache()?;
    assert_eq!(
        cache.get("add_f32")?.handle(),
        cache.get("add_f32")?.handle()
    );
    assert_eq!(cache.count(), 1);
    let words = dev.new_buffer(6)?;
    words.write_u16(1, &[32768, 65535])?;
    assert_eq!(words.read_u16(1, 2)?, [32768, 65535]);
    let max_threads = pipeline.max_threads();
    println!("pipeline max threads per threadgroup: {max_threads}");
    assert!(max_threads >= 64);

    let nbytes = (N * 4) as u64;
    let buf_a = dev.new_buffer(nbytes)?;
    let buf_b = dev.new_buffer(nbytes)?;
    let buf_out = dev.new_buffer(nbytes)?;
    buf_a.write_f32(0, &a)?;
    buf_b.write_f32(0, &b)?;

    let cb = queue.new_command_buffer()?;
    let enc = cb.compute_encoder()?;
    enc.set_pipeline(&pipeline)?;
    enc.set_buffers(0, &[(&buf_a, 0), (&buf_b, 0), (&buf_out, 0)])?;
    enc.dispatch(16, 1, 1, 64, 1, 1)?;
    enc.end()?;
    cb.commit()?;
    cb.wait()?;
    let status = cb.status();
    assert_eq!(status, CmdStatus::Completed);
    let got = buf_out.read_f32(0, N)?;
    let mut worst = 0.0f32;
    for i in 0..N {
        let want = a[i] + b[i];
        let diff = (got[i] - want).abs();
        if diff > worst {
            worst = diff;
        }
    }
    assert!(worst < 1e-5, "worst diff {worst}");
    println!(
        "PASS add_f32: {N} f32 adds match (first={}, last={}, max_abs_err={worst}, status={status})",
        got[0],
        got[N - 1]
    );

    // set_bytes path with a scalar kernel.
    let scalar: f32 = 2.5;
    let scalar_lib = dev.new_library(ADD_SCALAR_MSL)?;
    let scalar_fn = scalar_lib.function("add_scalar")?;
    let scalar_pipe = dev.new_pipeline(&scalar_fn)?;
    let scalar_out = dev.new_buffer(nbytes)?;
    let cb2 = queue.new_command_buffer()?;
    let enc2 = cb2.compute_encoder()?;
    enc2.set_pipeline(&scalar_pipe)?;
    enc2.set_buffer(0, &buf_a, 0)?;
    enc2.set_buffer(1, &scalar_out, 0)?;
    enc2.set_bytes(2, &scalar.to_ne_bytes())?;
    enc2.dispatch(16, 1, 1, 64, 1, 1)?;
    enc2.end()?;
    cb2.commit()?;
    cb2.wait()?;
    assert_eq!(cb2.status(), CmdStatus::Completed);
    let got2 = scalar_out.read_f32(0, N)?;
    let mut worst2 = 0.0f32;
    for i in 0..N {
        let diff = (got2[i] - (a[i] + scalar)).abs();
        if diff > worst2 {
            worst2 = diff;
        }
    }
    assert!(worst2 < 1e-5, "worst diff {worst2}");
    println!("PASS add_scalar/set_bytes: max_abs_err={worst2}");

    // Typed function constants + compute memory barrier.
    {
        let lib = dev.new_library(SPECIALIZE_AND_BARRIER_MSL)?;
        let spec_fn = lib.new_function_with_constants(
            "specialize",
            &[
                FunctionConstant::boolean(0, true),
                FunctionConstant::uint(1, 2),
                FunctionConstant::int(2, -3),
                FunctionConstant::float(3, 0.5),
            ],
        )?;
        let spec_pipe = dev.new_pipeline(&spec_fn)?;
        let spec_in = dev.new_buffer(4)?;
        let spec_out = dev.new_buffer(4)?;
        spec_in.write_f32(0, &[2.0])?;
        let cb_spec = queue.new_command_buffer()?;
        let enc_spec = cb_spec.compute_encoder()?;
        enc_spec.set_pipeline(&spec_pipe)?;
        enc_spec.set_buffer(0, &spec_in, 0)?;
        enc_spec.set_buffer(1, &spec_out, 0)?;
        enc_spec.dispatch(1, 1, 1, 1, 1, 1)?;
        enc_spec.end()?;
        cb_spec.commit()?;
        cb_spec.wait()?;
        assert_eq!(cb_spec.status(), CmdStatus::Completed);
        let got_spec = spec_out.read_f32(0, 1)?[0];
        assert!((got_spec + 1.5).abs() < 1e-5, "got {got_spec}");

        let seed_fn = lib.function("seed")?;
        let transform_fn = lib.function("transform")?;
        let seed_pipe = dev.new_pipeline(&seed_fn)?;
        let transform_pipe = dev.new_pipeline(&transform_fn)?;
        let bar_buf = dev.new_buffer(16)?;
        let cb_bar = queue.new_command_buffer()?;
        let enc_bar = cb_bar.compute_encoder()?;
        enc_bar.set_pipeline(&seed_pipe)?;
        enc_bar.set_buffer(0, &bar_buf, 0)?;
        enc_bar.dispatch(1, 1, 1, 4, 1, 1)?;
        enc_bar.memory_barrier(BarrierScope::Buffers)?;
        enc_bar.set_pipeline(&transform_pipe)?;
        enc_bar.dispatch(1, 1, 1, 4, 1, 1)?;
        enc_bar.end()?;
        cb_bar.commit()?;
        cb_bar.wait()?;
        assert_eq!(cb_bar.status(), CmdStatus::Completed);
        let got_bar = bar_buf.read_f32(0, 4)?;
        for (index, want) in [11.0f32, 21.0, 31.0, 41.0].into_iter().enumerate() {
            assert!(
                (got_bar[index] - want).abs() < 1e-5,
                "barrier output {index}: {} != {want}",
                got_bar[index]
            );
        }
        println!("PASS function constants (out={got_spec}) + memory barrier [11,21,31,41]");
    }

    // Storage modes, private guard, blit fill/copy and private buffer roundtrip.
    {
        let shared = dev.new_buffer_with_storage(64, STORAGE_SHARED)?;
        let priv_buf = dev.new_buffer_with_storage(64, STORAGE_PRIVATE)?;
        let priv_out = dev.new_buffer(64)?;
        let fill = dev.new_buffer(64)?;
        let copy_dst = dev.new_buffer(64)?;
        assert_eq!(shared.storage_mode(), STORAGE_SHARED);
        assert_ne!(shared.contents_address(), 0);
        assert_eq!(priv_buf.storage_mode(), STORAGE_PRIVATE);
        assert_eq!(priv_buf.contents_address(), 0);

        let src_data = [0u8, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15];
        let zeros = [0u8; 64];
        shared.write(0, &src_data)?;
        priv_out.write(0, &zeros)?;
        fill.write(0, &zeros)?;
        copy_dst.write(0, &zeros)?;

        match priv_buf.write(0, &src_data) {
            Err(err) => {
                assert_eq!(err.code, ERR_API);
                assert!(
                    err.message.to_lowercase().contains("private"),
                    "{}",
                    err.message
                );
                println!(
                    "PASS private buffer CPU write rejected: [{}] {}",
                    err.code, err.message
                );
            }
            Ok(()) => panic!("private buffer CPU write unexpectedly succeeded"),
        }

        let cb_blit = queue.new_command_buffer()?;
        let blit = cb_blit.blit_encoder()?;
        blit.fill_buffer(&fill, 0, 64, 0xAB)?;
        blit.copy_buffer(&shared, 0, &copy_dst, 16, 16)?;
        blit.copy_buffer(&shared, 0, &priv_buf, 0, 16)?;
        blit.copy_buffer(&priv_buf, 0, &priv_out, 0, 16)?;
        blit.end()?;
        cb_blit.commit()?;
        cb_blit.wait()?;
        assert_eq!(cb_blit.status(), CmdStatus::Completed);

        assert_eq!(fill.read(0, 64)?, vec![0xABu8; 64]);
        let cd = copy_dst.read(0, 64)?;
        assert!(cd[..16].iter().all(|&x| x == 0));
        assert_eq!(&cd[16..32], &src_data);
        assert!(cd[32..].iter().all(|&x| x == 0));
        assert_eq!(priv_out.read(0, 16)?, src_data.to_vec());
        println!(
            "PASS blit fill/copy + private buffer roundtrip \
             (fill=0xAB, copy offset=16, shared->private->shared 16 bytes)"
        );
    }

    // Texture blit: private RGBA8Unorm buffer -> texture -> buffer.
    {
        let tex = dev.new_texture(4, 4, TEXTURE_FORMAT_RGBA8_UNORM, STORAGE_PRIVATE)?;
        assert_eq!(tex.storage_mode(), STORAGE_PRIVATE);
        let tex_src = dev.new_buffer(64)?;
        let tex_dst = dev.new_buffer(64)?;
        let pattern: Vec<u8> = (0..64u32).map(|i| ((i * 3 + 5) & 0xFF) as u8).collect();
        tex_src.write(0, &pattern)?;
        tex_dst.write(0, &[0u8; 64])?;
        let cb_tex = queue.new_command_buffer()?;
        let blit = cb_tex.blit_encoder()?;
        blit.copy_buffer_to_texture(&tex_src, 0, 16, 64, &tex, 4, 4)?;
        blit.copy_texture_to_buffer(&tex, &tex_dst, 0, 16, 64, 4, 4)?;
        blit.end()?;
        cb_tex.commit()?;
        cb_tex.wait()?;
        assert_eq!(cb_tex.status(), CmdStatus::Completed);
        assert_eq!(tex_dst.read(0, 64)?, pattern);
        println!("PASS texture blit: private RGBA8Unorm 4x4 buffer->texture->buffer roundtrip");
    }

    // Compile options (fast math off, MSL 4.0) + thread execution width.
    {
        let opts = CompileOptions::new()?;
        opts.set_fast_math(false);
        opts.set_language_version(LANGUAGE_VERSION_4_0)?;
        let lib40 = dev.new_library_with_options(PARITY_MSL, &opts)?;
        let probe_fn = lib40.function("version_probe")?;
        let probe_pipe = dev.new_pipeline(&probe_fn)?;
        let width = probe_pipe.thread_execution_width();
        assert!(width > 0, "thread execution width {width}");
        let ver_out = dev.new_buffer(4)?;
        let cb_ver = queue.new_command_buffer()?;
        let enc_ver = cb_ver.compute_encoder()?;
        enc_ver.set_pipeline(&probe_pipe)?;
        enc_ver.set_buffer(0, &ver_out, 0)?;
        enc_ver.dispatch(1, 1, 1, 1, 1, 1)?;
        enc_ver.end()?;
        cb_ver.commit()?;
        cb_ver.wait()?;
        assert_eq!(cb_ver.status(), CmdStatus::Completed);
        let raw = ver_out.read(0, 4)?;
        let version = u32::from_le_bytes([raw[0], raw[1], raw[2], raw[3]]);
        assert!(version >= 400, "version {version}");
        println!(
            "PASS compile options: fast_math=off, MSL 4.0 probe \
             __METAL_VERSION__={version}, thread_execution_width={width}"
        );
    }

    // dispatch_threads + threadgroup memory.
    {
        let lib = dev.new_library(PARITY_MSL)?;
        let dyn_fn = lib.function("dyn_scale")?;
        let dyn_pipe = dev.new_pipeline(&dyn_fn)?;
        let n100 = 100u64;
        let input: Vec<f32> = (0..n100).map(|i| i as f32).collect();
        let dyn_in = dev.new_buffer(n100 * 4)?;
        let dyn_out = dev.new_buffer(n100 * 4)?;
        dyn_in.write_f32(0, &input)?;
        let cb_dyn = queue.new_command_buffer()?;
        let enc_dyn = cb_dyn.compute_encoder()?;
        enc_dyn.set_pipeline(&dyn_pipe)?;
        enc_dyn.set_buffer(0, &dyn_in, 0)?;
        enc_dyn.set_buffer(1, &dyn_out, 0)?;
        enc_dyn.set_threadgroup_memory_length(0, 256)?;
        enc_dyn.use_buffer(&dyn_in, USAGE_READ)?;
        enc_dyn.use_buffer(&dyn_out, USAGE_WRITE)?;
        enc_dyn.dispatch_threads(n100, 1, 1, 64, 1, 1)?;
        enc_dyn.end()?;
        cb_dyn.commit()?;
        cb_dyn.wait()?;
        assert_eq!(cb_dyn.status(), CmdStatus::Completed);
        let got_dyn = dyn_out.read_f32(0, n100 as usize)?;
        assert_eq!(got_dyn.len(), 100);
        let mut worst_dyn = 0.0f32;
        for i in 0..100usize {
            let want = i as f32 + ((i / 64) * 64) as f32;
            let diff = (got_dyn[i] - want).abs();
            if diff > worst_dyn {
                worst_dyn = diff;
            }
        }
        assert!(worst_dyn < 1e-4, "worst {worst_dyn}");
        println!(
            "PASS dispatch_threads/threadgroup memory: 100 outputs verified \
             (max_abs_err={worst_dyn})"
        );
    }

    // Argument buffer encoder + kernel dispatch.
    if tier >= 1 {
        let lib = dev.new_library(PARITY_MSL)?;
        let arg_fn = lib.function("arg_add")?;
        let arg_pipe = dev.new_pipeline(&arg_fn)?;
        let input4 = [1.0f32, 2.0, 3.0, 4.0];
        let arg_in = dev.new_buffer(16)?;
        let arg_out = dev.new_buffer(16)?;
        arg_in.write_f32(0, &input4)?;
        arg_out.write_f32(0, &[0.0f32; 4])?;
        let encd = dev.new_argument_encoder(&[
            ArgumentDescriptor::pointer(0, ARG_ACCESS_READ_ONLY),
            ArgumentDescriptor::pointer(1, ARG_ACCESS_READ_WRITE),
        ])?;
        let encoded_length = encd.encoded_length();
        let alignment = encd.alignment();
        assert!(encoded_length > 0, "encoded_length {encoded_length}");
        assert!(alignment > 0, "alignment {alignment}");
        let arg_buf = dev.new_buffer(encoded_length + 64)?;
        encd.set_argument_buffer(&arg_buf, 0)?;
        encd.set_buffer(0, &arg_in, 0)?;
        encd.set_buffer(1, &arg_out, 0)?;
        let cb_arg = queue.new_command_buffer()?;
        let enc_arg = cb_arg.compute_encoder()?;
        enc_arg.set_pipeline(&arg_pipe)?;
        enc_arg.set_argument_buffer(&arg_buf, 0, 0)?;
        enc_arg.use_buffer(&arg_in, USAGE_READ)?;
        enc_arg.use_buffer(&arg_out, USAGE_WRITE)?;
        enc_arg.dispatch(1, 1, 1, 4, 1, 1)?;
        enc_arg.end()?;
        cb_arg.commit()?;
        cb_arg.wait()?;
        assert_eq!(cb_arg.status(), CmdStatus::Completed);
        let got_arg = arg_out.read_f32(0, 4)?;
        for i in 0..4 {
            let want = input4[i] + 1.0;
            assert!(
                (got_arg[i] - want).abs() < 1e-5,
                "arg output {i}: {} != {want}",
                got_arg[i]
            );
        }
        println!(
            "PASS argument buffer: encoded_length={encoded_length}, \
             alignment={alignment}, 4 outputs verified"
        );
    } else {
        println!("SKIP argument buffer: tier={tier} (requires Tier2 / code 1)");
    }

    // MTLEvent cross-queue sync + completion counter.
    {
        let q1 = dev.new_queue()?;
        let q2 = dev.new_queue()?;
        let ev_lib = dev.new_library(PARITY_MSL)?;
        let add_one_fn = ev_lib.function("add_one")?;
        let add_one_pipe = dev.new_pipeline(&add_one_fn)?;
        let ev_in = dev.new_buffer(4)?;
        let ev_out = dev.new_buffer(4)?;
        let counter = dev.new_buffer(8)?;
        ev_in.write_f32(0, &[41.0])?;
        ev_out.write_f32(0, &[0.0])?;
        counter.write(0, &[0u8; 8])?;
        let event = dev.new_event()?;
        let cb_sig = q1.new_command_buffer()?;
        cb_sig.encode_signal(&event, 1)?;
        cb_sig.commit()?;
        {
            let cb_wait = q2.new_command_buffer()?;
            cb_wait.encode_wait(&event, 1)?;
            let enc_ev = cb_wait.compute_encoder()?;
            enc_ev.set_pipeline(&add_one_pipe)?;
            enc_ev.set_buffer(0, &ev_in, 0)?;
            enc_ev.set_buffer(1, &ev_out, 0)?;
            enc_ev.dispatch(1, 1, 1, 1, 1, 1)?;
            enc_ev.end()?;
            cb_wait.add_completed_counter(&counter)?;
            cb_wait.commit()?;
            cb_wait.wait_until_scheduled()?;
            cb_wait.wait()?;
        }
        cb_sig.wait()?;
        let got_ev = ev_out.read_f32(0, 1)?[0];
        assert!((got_ev - 42.0).abs() < 1e-5, "got {got_ev}");
        let start = Instant::now();
        let mut count = 0u64;
        while start.elapsed() < Duration::from_secs(2) {
            count = counter.counter_value()?;
            if count != 0 {
                break;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        assert!(count >= 1, "completion counter {count}");
        println!(
            "PASS MTLEvent cross-queue signal/wait + compute \
             (out={got_ev}) + completion counter={count}"
        );
    }

    // Command buffer variants.
    {
        let cb_u = queue.new_command_buffer_unretained()?;
        cb_u.commit()?;
        cb_u.wait()?;
        assert_eq!(cb_u.status(), CmdStatus::Completed);
        let cb_d = queue.new_command_buffer_with_descriptor(true)?;
        cb_d.commit()?;
        cb_d.wait()?;
        assert_eq!(cb_d.status(), CmdStatus::Completed);
        println!("PASS command buffer variants: unretained + descriptor(retained)");
    }

    // Heap storage modes.
    {
        let _heap_s = dev.new_heap_with_storage(1024 * 1024, STORAGE_SHARED)?;
        let _heap_p = dev.new_heap_with_storage(1024 * 1024, STORAGE_PRIVATE)?;
        println!("PASS heap modes: shared + private heaps created");
    }

    // Residency sets (if supported by the device/OS).
    if residency_sets {
        let result = (|| -> blood_metal::Result<()> {
            let rs = dev.new_residency_set()?;
            let rb1 = dev.new_buffer(64)?;
            let rb2 = dev.new_buffer(64)?;
            rs.add_buffer(&rb1)?;
            rs.add_buffer(&rb2)?;
            rs.commit()?;
            rs.request_residency()?;
            let count = rs.allocation_count();
            assert_eq!(count, 2);
            queue.add_residency_set(&rs)?;
            queue.remove_residency_set(&rs)?;
            rs.end_residency()?;
            println!("PASS residency set: {count} allocations committed/requested/ended");
            Ok(())
        })();
        match result {
            Ok(()) => {}
            Err(err) if err.code == ERR_UNSUPPORTED => {
                println!("SKIP residency set: unsupported ({err})");
            }
            Err(err) => return Err(err),
        }
    } else {
        println!("SKIP residency set: device reports no support");
    }

    // Capture (supported depends on the process/environment).
    if capture_supported() {
        let path = std::env::temp_dir().join(format!(
            "blood-metal-rs-capture-{}.gputrace",
            std::process::id()
        ));
        let path_str = path.to_str().unwrap_or("").to_string();
        let result = (|| -> blood_metal::Result<()> {
            start_capture(&dev, &path_str)?;
            let inner = (|| -> blood_metal::Result<()> {
                let cb_cap = queue.new_command_buffer()?;
                cb_cap.commit()?;
                cb_cap.wait()?;
                Ok(())
            })();
            let stopped = stop_capture();
            inner?;
            stopped?;
            Ok(())
        })();
        let _ = std::fs::remove_dir_all(&path);
        let _ = std::fs::remove_file(&path);
        match result {
            Ok(()) => println!("PASS capture: started/stopped ({path_str})"),
            Err(err) if err.code == ERR_UNSUPPORTED => {
                println!("SKIP capture: unsupported ({err})");
            }
            Err(err) => return Err(err),
        }
    } else {
        println!("SKIP capture: not supported in this process");
    }

    println!("PASS: all Rust smoke tests passed");
    Ok(())
}

fn main() {
    if let Err(err) = run() {
        eprintln!("FAIL: {err}");
        std::process::exit(1);
    }
}
