#!/usr/bin/env python3
"""End-to-end smoke test for the Python binding and the Metal C ABI.

Run from the repository root (after building capi/libbloodmetal.dylib):

    BLOOD_METAL_LIB=capi/libbloodmetal.dylib python3 bindings/python/test_smoke.py
"""

import ctypes
import math
import mmap
import os
import shutil
import struct
import sys
import tempfile
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import blood_metal as bm  # noqa: E402

ADD_SCALAR_MSL = """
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
"""

PARITY_MSL = """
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
"""

SPECIALIZE_AND_BARRIER_MSL = """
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
"""

N = 1024


def expected(i: int) -> float:
    a = i * 0.5
    b = (N - i) * 0.25
    return a + b


def main() -> int:
    print(f"library: {bm.library_path()}")
    with bm.Device.system_default() as dev:
        name = dev.name()
        unified = dev.has_unified_memory
        working_set = dev.recommended_working_set
        print(
            f"device: {name}, unified memory: {unified}, "
            f"recommended working set: {working_set} bytes"
        )
        assert name, "device name was empty"
        assert unified, "expected unified memory on Apple Silicon"
        assert working_set > 0

        # --- device capabilities ---------------------------------------------
        tier = dev.argument_buffer_tier
        max_buffer = dev.max_buffer_length
        allocated = dev.current_allocated_size
        residency_supported = dev.supports_residency_sets
        metal3 = dev.supports_family(bm.FAMILY_METAL3)
        assert metal3, "expected Metal3 family support"
        assert max_buffer > 0
        assert allocated > 0
        print(
            f"PASS device capabilities: metal3={metal3}, "
            f"argument_buffer_tier={tier}, max_buffer_length={max_buffer}, "
            f"current_allocated_size={allocated}, "
            f"residency_sets={residency_supported}"
        )

        # --- checked byte access + error reporting through last_error ---------
        with dev.new_buffer(16) as raw:
            assert raw.length == 16
            raw.write(b"\x01\x02\x03\x04", 4)
            raw.write(b"hello", 8)
            assert raw.read(5, 8) == b"hello"
            assert raw.read(4, 4) == b"\x01\x02\x03\x04"
            assert raw.read(0) == b""
            try:
                raw.write(b"xxxxxxxxxxxxxxxxx", 0)
            except bm.MetalError as err:
                assert err.code == bm.ERR_RANGE, err.code
                assert "range" in err.message.lower(), err.message
                print(f"range error ok: [{err.code}] {err.message}")
            else:
                raise AssertionError("out-of-range write unexpectedly succeeded")

        # --- shader compile error is reported with Metal's message -------------
        try:
            dev.new_library("this is not metal shading language")
        except bm.MetalError as err:
            assert err.code == bm.ERR_COMPILE, err.code
            assert err.message
            print(f"compile error ok: [{err.code}] {err.message.splitlines()[0][:80]}")
        else:
            raise AssertionError("invalid MSL unexpectedly compiled")

        # --- full manual vector add over 1024 floats ---------------------------
        a = [i * 0.5 for i in range(N)]
        b = [(N - i) * 0.25 for i in range(N)]
        queue = dev.new_queue()
        library = dev.new_library(bm.VECTOR_ADD_MSL)
        function = library.function("add_f32")
        pipeline = dev.new_pipeline(function)
        with library.new_pipeline_cache() as cache:
            with cache.get("add_f32") as p, cache.get("add_f32") as hit:
                assert p.handle == hit.handle and cache.count == 1
        with dev.new_buffer(6) as words:
            words.write_u16([32768, 65535], 1)
            assert words.read_u16(2, 1) == [32768, 65535]
        max_threads = pipeline.max_threads
        print(f"pipeline max threads per threadgroup: {max_threads}")
        assert max_threads >= 64

        nbytes = N * 4
        buf_a = dev.new_buffer(nbytes)
        buf_b = dev.new_buffer(nbytes)
        buf_out = dev.new_buffer(nbytes)
        buf_a.write_f32(a)
        buf_b.write_f32(b)

        cb = queue.new_command_buffer()
        enc = cb.compute_encoder()
        enc.set_pipeline(pipeline)
        enc.set_buffers(0, [(buf_a, 0), (buf_b, 0), (buf_out, 0)])
        enc.dispatch(16, 1, 1, 64, 1, 1)
        enc.end()
        cb.commit()
        cb.wait()
        assert cb.status == bm.STATUS_COMPLETED, cb.status_name
        assert cb.status_name == "Completed"
        got = buf_out.read_f32(N)
        worst = max(abs(got[i] - expected(i)) for i in range(N))
        assert worst < 1e-5, worst
        print(
            f"PASS add_f32: {N} f32 adds match (first={got[0]}, last={got[-1]}, "
            f"max_abs_err={worst:.3g}, status={cb.status_name})"
        )

        # --- set_bytes path with a scalar kernel -------------------------------
        scalar = 2.5
        scalar_lib = dev.new_library(ADD_SCALAR_MSL)
        scalar_fn = scalar_lib.function("add_scalar")
        scalar_pipe = dev.new_pipeline(scalar_fn)
        scalar_out = dev.new_buffer(nbytes)
        cb2 = queue.new_command_buffer()
        enc2 = cb2.compute_encoder()
        enc2.set_pipeline(scalar_pipe)
        enc2.set_buffer(0, buf_a, 0)
        enc2.set_buffer(1, scalar_out, 0)
        # inline constant float passed via set_bytes (sizeof(float) == 4)
        enc2.set_bytes(2, struct.pack("<f", scalar))
        enc2.dispatch(16, 1, 1, 64, 1, 1)
        enc2.end()
        cb2.commit()
        cb2.wait()
        assert cb2.status == bm.STATUS_COMPLETED
        got2 = scalar_out.read_f32(N)
        worst2 = max(abs(got2[i] - (a[i] + scalar)) for i in range(N))
        assert worst2 < 1e-5, worst2
        print(f"PASS add_scalar/set_bytes: max_abs_err={worst2:.3g}")

        # release in reverse order
        enc2.close()
        cb2.close()
        scalar_out.close()
        scalar_pipe.close()
        scalar_fn.close()
        scalar_lib.close()
        enc.close()
        cb.close()
        buf_out.close()
        buf_b.close()
        buf_a.close()
        pipeline.close()
        function.close()
        library.close()

        # --- typed function constants + compute memory barrier -----------------
        with dev.new_library(SPECIALIZE_AND_BARRIER_MSL) as spec_lib:
            with spec_lib.new_function_with_constants(
                "specialize",
                [
                    bm.FunctionConstant.bool(0, True),
                    bm.FunctionConstant.uint(1, 2),
                    bm.FunctionConstant.int(2, -3),
                    bm.FunctionConstant.float(3, 0.5),
                ],
            ) as spec_fn, dev.new_pipeline(spec_fn) as spec_pipe:
                with dev.new_buffer(4) as spec_in, dev.new_buffer(4) as spec_out:
                    spec_in.write_f32([2.0])
                    with queue.new_command_buffer() as cb_spec:
                        enc_spec = cb_spec.compute_encoder()
                        try:
                            enc_spec.set_pipeline(spec_pipe)
                            enc_spec.set_buffer(0, spec_in, 0)
                            enc_spec.set_buffer(1, spec_out, 0)
                            enc_spec.dispatch(1, 1, 1, 1, 1, 1)
                            enc_spec.end()
                        finally:
                            enc_spec.close()
                        cb_spec.commit()
                        cb_spec.wait()
                        assert cb_spec.status == bm.STATUS_COMPLETED
                    got_spec = spec_out.read_f32(1)[0]
                    assert abs(got_spec - (-1.5)) < 1e-5, got_spec
            with spec_lib.function("seed") as seed_fn, \
                    spec_lib.function("transform") as trans_fn, \
                    dev.new_pipeline(seed_fn) as seed_pipe, \
                    dev.new_pipeline(trans_fn) as trans_pipe:
                with dev.new_buffer(16) as bar_buf:
                    with queue.new_command_buffer() as cb_bar:
                        enc_bar = cb_bar.compute_encoder()
                        try:
                            enc_bar.set_pipeline(seed_pipe)
                            enc_bar.set_buffer(0, bar_buf, 0)
                            enc_bar.dispatch(1, 1, 1, 4, 1, 1)
                            enc_bar.memory_barrier(bm.BarrierScope.BUFFERS)
                            enc_bar.set_pipeline(trans_pipe)
                            enc_bar.dispatch(1, 1, 1, 4, 1, 1)
                            enc_bar.end()
                        finally:
                            enc_bar.close()
                        cb_bar.commit()
                        cb_bar.wait()
                        assert cb_bar.status == bm.STATUS_COMPLETED
                    got_bar = bar_buf.read_f32(4)
                    want_bar = [11.0, 21.0, 31.0, 41.0]
                    assert all(
                        abs(g - w) < 1e-5 for g, w in zip(got_bar, want_bar)
                    ), got_bar
        print("PASS function constants (0=-1.5) + memory barrier [11,21,31,41]")

        # --- storage modes, private guard, blit fill/copy, private roundtrip ---
        with dev.new_buffer_with_storage(64, bm.STORAGE_SHARED) as shared_a, \
                dev.new_buffer_with_storage(64, bm.STORAGE_PRIVATE) as priv_buf, \
                dev.new_buffer(64) as priv_out, \
                dev.new_buffer(64) as fill_buf, \
                dev.new_buffer(64) as copy_dst:
            assert shared_a.storage_mode == bm.STORAGE_SHARED
            assert shared_a.contents_address != 0
            assert priv_buf.storage_mode == bm.STORAGE_PRIVATE
            assert priv_buf.contents_address == 0

            src_data = bytes(range(16))
            zeros = b"\x00" * 64
            shared_a.write(src_data)
            priv_out.write(zeros)
            fill_buf.write(zeros)
            copy_dst.write(zeros)

            try:
                priv_buf.write(src_data)
            except bm.MetalError as err:
                assert err.code == bm.ERR_API, err.code
                assert "private" in err.message.lower(), err.message
                print(
                    f"PASS private buffer CPU write rejected: "
                    f"[{err.code}] {err.message}"
                )
            else:
                raise AssertionError("private buffer CPU write unexpectedly succeeded")

            with queue.new_command_buffer() as cb_blit:
                blit = cb_blit.blit_encoder()
                try:
                    blit.fill_buffer(fill_buf, 0, 64, 0xAB)
                    blit.copy_buffer(shared_a, 0, copy_dst, 16, 16)
                    blit.copy_buffer(shared_a, 0, priv_buf, 0, 16)
                    blit.copy_buffer(priv_buf, 0, priv_out, 0, 16)
                    blit.end()
                finally:
                    blit.close()
                cb_blit.commit()
                cb_blit.wait()
                assert cb_blit.status == bm.STATUS_COMPLETED

            assert fill_buf.read(64) == b"\xAB" * 64
            cd = copy_dst.read(64)
            assert cd[:16] == zeros[:16]
            assert cd[16:32] == src_data
            assert cd[32:] == zeros[32:]
            assert priv_out.read(16) == src_data
            print(
                "PASS blit fill/copy + private buffer roundtrip "
                "(fill=0xAB, copy offset=16, shared->private->shared 16 bytes)"
            )

        # --- no-copy buffer wraps page-aligned host memory ---------------------
        page = mmap.PAGESIZE
        mm = mmap.mmap(-1, page)
        try:
            addr = ctypes.addressof(ctypes.c_char.from_buffer(mm))
            with dev.new_buffer_no_copy(addr, page, bm.STORAGE_SHARED) as alias:
                assert alias.storage_mode == bm.STORAGE_SHARED
                alias.write(b"no-copy")
                assert bytes(mm[:7]) == b"no-copy"
                mm[0:7] = b"changed"
                assert alias.read(7) == b"changed"
                print("PASS no-copy buffer: host mmap aliases Metal buffer both ways")
        finally:
            mm.close()

        # --- texture blit: private RGBA8Unorm buffer -> texture -> buffer -------
        with dev.new_texture(
            4, 4, bm.TEXTURE_FORMAT_RGBA8_UNORM, bm.STORAGE_PRIVATE
        ) as tex, dev.new_buffer(64) as tex_src, dev.new_buffer(64) as tex_dst:
            assert tex.storage_mode == bm.STORAGE_PRIVATE
            pattern = bytes((i * 3 + 5) & 0xFF for i in range(64))
            tex_src.write(pattern)
            tex_dst.write(b"\x00" * 64)
            with queue.new_command_buffer() as cb_tex:
                blit = cb_tex.blit_encoder()
                try:
                    blit.copy_buffer_to_texture(tex_src, 0, 16, 64, tex, 4, 4)
                    blit.copy_texture_to_buffer(tex, tex_dst, 0, 16, 64, 4, 4)
                    blit.end()
                finally:
                    blit.close()
                cb_tex.commit()
                cb_tex.wait()
                assert cb_tex.status == bm.STATUS_COMPLETED
            assert tex_dst.read(64) == pattern
            print(
                "PASS texture blit: private RGBA8Unorm 4x4 "
                "buffer->texture->buffer roundtrip"
            )

        # --- compile options (fast math off, MSL 4.0) + thread execution width --
        with bm.CompileOptions.new() as opts:
            opts.set_fast_math(False)
            opts.set_language_version(bm.LANGUAGE_VERSION_4_0)
            with dev.new_library_with_options(PARITY_MSL, opts) as lib40:
                probe40_fn = lib40.function("version_probe")
                with probe40_fn, dev.new_pipeline(probe40_fn) as probe40_pipe:
                    width = probe40_pipe.thread_execution_width
                    assert width > 0, width
                    with dev.new_buffer(4) as ver_out:
                        with queue.new_command_buffer() as cb_ver:
                            enc_ver = cb_ver.compute_encoder()
                            try:
                                enc_ver.set_pipeline(probe40_pipe)
                                enc_ver.set_buffer(0, ver_out, 0)
                                enc_ver.dispatch(1, 1, 1, 1, 1, 1)
                                enc_ver.end()
                            finally:
                                enc_ver.close()
                            cb_ver.commit()
                            cb_ver.wait()
                            assert cb_ver.status == bm.STATUS_COMPLETED
                        version = struct.unpack("<I", ver_out.read(4))[0]
                        assert version >= 400, version
                        print(
                            f"PASS compile options: fast_math=off, MSL 4.0 "
                            f"probe __METAL_VERSION__={version}, "
                            f"thread_execution_width={width}"
                        )

        # --- dispatch_threads + threadgroup memory -----------------------------
        with dev.new_library(PARITY_MSL) as parity_lib:
            dyn_fn = parity_lib.function("dyn_scale")
            with dyn_fn, dev.new_pipeline(dyn_fn) as dyn_pipe:
                n100 = 100
                vals = [float(i) for i in range(n100)]
                with dev.new_buffer(n100 * 4) as dyn_in, \
                        dev.new_buffer(n100 * 4) as dyn_out:
                    dyn_in.write_f32(vals)
                    with queue.new_command_buffer() as cb_dyn:
                        enc_dyn = cb_dyn.compute_encoder()
                        try:
                            enc_dyn.set_pipeline(dyn_pipe)
                            enc_dyn.set_buffer(0, dyn_in, 0)
                            enc_dyn.set_buffer(1, dyn_out, 0)
                            enc_dyn.set_threadgroup_memory_length(0, 256)
                            enc_dyn.use_buffer(dyn_in, bm.USAGE_READ)
                            enc_dyn.use_buffer(dyn_out, bm.USAGE_WRITE)
                            enc_dyn.dispatch_threads(n100, 1, 1, 64, 1, 1)
                            enc_dyn.end()
                        finally:
                            enc_dyn.close()
                        cb_dyn.commit()
                        cb_dyn.wait()
                        assert cb_dyn.status == bm.STATUS_COMPLETED
                    got_dyn = dyn_out.read_f32(n100)
                    assert len(got_dyn) == 100
                    worst_dyn = max(
                        abs(got_dyn[i] - (i + (i // 64) * 64))
                        for i in range(n100)
                    )
                    assert worst_dyn < 1e-4, worst_dyn
                    print(
                        f"PASS dispatch_threads/threadgroup memory: "
                        f"100 outputs verified (max_abs_err={worst_dyn:.3g})"
                    )

            # --- argument buffer encoder + kernel dispatch ---------------------
            if tier >= 1:
                arg_fn = parity_lib.function("arg_add")
                with arg_fn, dev.new_pipeline(arg_fn) as arg_pipe:
                    with dev.new_buffer(16) as arg_in, \
                            dev.new_buffer(16) as arg_out:
                        input4 = [1.0, 2.0, 3.0, 4.0]
                        arg_in.write_f32(input4)
                        arg_out.write_f32([0.0] * 4)
                        with dev.new_argument_encoder(
                            [
                                (
                                    bm.ARG_KIND_BUFFER,
                                    bm.ARG_ACCESS_READ_ONLY,
                                    0,
                                ),
                                (
                                    bm.ARG_KIND_BUFFER,
                                    bm.ARG_ACCESS_READ_WRITE,
                                    1,
                                ),
                            ]
                        ) as arg_enc:
                            enc_len = arg_enc.encoded_length
                            align = arg_enc.alignment
                            assert enc_len > 0, enc_len
                            assert align > 0, align
                            with dev.new_buffer(enc_len + 64) as arg_buf:
                                arg_enc.set_argument_buffer(arg_buf, 0)
                                arg_enc.set_buffer(0, arg_in, 0)
                                arg_enc.set_buffer(1, arg_out, 0)
                                with queue.new_command_buffer() as cb_arg:
                                    enc_arg = cb_arg.compute_encoder()
                                    try:
                                        enc_arg.set_pipeline(arg_pipe)
                                        enc_arg.set_argument_buffer(arg_buf, 0, 0)
                                        enc_arg.use_buffer(arg_in, bm.USAGE_READ)
                                        enc_arg.use_buffer(arg_out, bm.USAGE_WRITE)
                                        enc_arg.dispatch(1, 1, 1, 4, 1, 1)
                                        enc_arg.end()
                                    finally:
                                        enc_arg.close()
                                    cb_arg.commit()
                                    cb_arg.wait()
                                    assert cb_arg.status == bm.STATUS_COMPLETED
                                got_arg = arg_out.read_f32(4)
                                want_arg = [v + 1.0 for v in input4]
                                assert all(
                                    abs(g - w) < 1e-5
                                    for g, w in zip(got_arg, want_arg)
                                ), got_arg
                                print(
                                    f"PASS argument buffer: "
                                    f"encoded_length={enc_len}, alignment={align}, "
                                    f"4 outputs verified"
                                )
            else:
                print(
                    f"SKIP argument buffer: tier={tier} "
                    f"(requires Tier2 / code 1)"
                )

        # --- MTLEvent cross-queue sync + completion counter ---------------------
        q1 = dev.new_queue()
        q2 = dev.new_queue()
        try:
            with dev.new_library(PARITY_MSL) as ev_lib:
                add_one_fn = ev_lib.function("add_one")
                with add_one_fn, dev.new_pipeline(add_one_fn) as add_one_pipe:
                    with dev.new_buffer(4) as ev_in, \
                            dev.new_buffer(4) as ev_out, \
                            dev.new_buffer(8) as counter:
                        ev_in.write_f32([41.0])
                        ev_out.write_f32([0.0])
                        counter.write(b"\x00" * 8)
                        with dev.new_event() as event:
                            cb_sig = q1.new_command_buffer()
                            try:
                                cb_sig.encode_signal(event, 1)
                                cb_sig.commit()
                                with q2.new_command_buffer() as cb_wait:
                                    cb_wait.encode_wait(event, 1)
                                    enc_ev = cb_wait.compute_encoder()
                                    try:
                                        enc_ev.set_pipeline(add_one_pipe)
                                        enc_ev.set_buffer(0, ev_in, 0)
                                        enc_ev.set_buffer(1, ev_out, 0)
                                        enc_ev.dispatch(1, 1, 1, 1, 1, 1)
                                        enc_ev.end()
                                    finally:
                                        enc_ev.close()
                                    cb_wait.add_completed_counter(counter)
                                    cb_wait.commit()
                                    cb_wait.wait_until_scheduled()
                                    cb_wait.wait()
                                cb_sig.wait()
                            finally:
                                cb_sig.close()
                            got_ev = ev_out.read_f32(1)[0]
                            assert abs(got_ev - 42.0) < 1e-5, got_ev
                            deadline = time.time() + 2.0
                            count = 0
                            while time.time() < deadline:
                                count = counter.counter_value()
                                if count != 0:
                                    break
                                time.sleep(0.01)
                            assert count >= 1, count
                            print(
                                f"PASS MTLEvent cross-queue signal/wait + compute "
                                f"(out={got_ev}) + completion counter={count}"
                            )
        finally:
            q1.close()
            q2.close()

        # --- command buffer variants -------------------------------------------
        with queue.new_command_buffer_unretained() as cb_u:
            cb_u.commit()
            cb_u.wait()
            assert cb_u.status == bm.STATUS_COMPLETED
        with queue.new_command_buffer_with_descriptor(True) as cb_d:
            cb_d.commit()
            cb_d.wait()
            assert cb_d.status == bm.STATUS_COMPLETED
        print("PASS command buffer variants: unretained + descriptor(retained)")

        # --- heap storage modes -------------------------------------------------
        with dev.new_heap_with_storage(1024 * 1024, bm.STORAGE_SHARED) as heap_s:
            assert heap_s.handle != 0
        with dev.new_heap_with_storage(1024 * 1024, bm.STORAGE_PRIVATE) as heap_p:
            assert heap_p.handle != 0
        print("PASS heap modes: shared + private heaps created")

        # --- residency sets -----------------------------------------------------
        if residency_supported:
            try:
                with dev.new_residency_set() as rs, \
                        dev.new_buffer(64) as rb1, \
                        dev.new_buffer(64) as rb2:
                    rs.add_buffer(rb1)
                    rs.add_buffer(rb2)
                    rs.commit()
                    rs.request_residency()
                    alloc_count = rs.allocation_count
                    assert alloc_count == 2, alloc_count
                    queue.add_residency_set(rs)
                    queue.remove_residency_set(rs)
                    rs.end_residency()
                    print(
                        f"PASS residency set: {alloc_count} allocations "
                        f"committed/requested/ended"
                    )
            except bm.MetalError as err:
                if err.code != bm.ERR_UNSUPPORTED:
                    raise
                print(f"SKIP residency set: unsupported ({err.message})")
        else:
            print("SKIP residency set: device reports no support")

        # --- capture ------------------------------------------------------------
        if bm.capture_supported():
            cap_path = os.path.join(
                tempfile.gettempdir(),
                f"blood-metal-py-capture-{os.getpid()}-{time.time_ns()}.gputrace",
            )
            try:
                bm.start_capture(dev, cap_path)
                try:
                    with queue.new_command_buffer() as cb_cap:
                        cb_cap.commit()
                        cb_cap.wait()
                finally:
                    bm.stop_capture()
                print(f"PASS capture: started/stopped ({cap_path})")
            except bm.MetalError as err:
                if err.code != bm.ERR_UNSUPPORTED:
                    raise
                print(f"SKIP capture: unsupported ({err.message})")
            finally:
                p = Path(cap_path)
                if p.is_dir():
                    shutil.rmtree(p, ignore_errors=True)
                elif p.exists():
                    p.unlink()
        else:
            print("SKIP capture: not supported in this process")

        queue.close()

        # --- high-level helper --------------------------------------------------
        got3 = bm.vector_add_f32(a, b, device=dev)
        assert len(got3) == N
        assert all(math.isfinite(x) for x in got3)
        assert max(abs(got3[i] - expected(i)) for i in range(N)) < 1e-5
        print("PASS vector_add_f32 helper")

        # helper with its own temporary device/queue
        small = bm.vector_add_f32([1.0, 2.0, 3.0], [10.0, 20.0, 30.0])
        assert small == [11.0, 22.0, 33.0], small
        print(f"PASS vector_add_f32 small: {small}")

    print("PASS: all Python ctypes smoke tests passed")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except bm.MetalError as err:
        print(f"FAIL: MetalError [{err.code}] {err.message}", file=sys.stderr)
        raise SystemExit(1)
