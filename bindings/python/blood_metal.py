"""Python (ctypes) binding for the ``blood-metal`` C ABI (``libbloodmetal.dylib``).

Loads the shared library from ``BLOOD_METAL_LIB`` when set, otherwise from
``../../capi/libbloodmetal.dylib`` relative to this file.  Only the Python standard
library is required.

Handles are opaque 64-bit integers owned by the Python objects below.  Call
``close()`` (or use the objects as context managers) to release them.
"""

from __future__ import annotations

import ctypes
import os
import struct
from enum import IntEnum
from pathlib import Path
from typing import Iterable, List, Optional, Sequence, Tuple, Union

# Status codes returned by the C ABI (see metal/shim/metal_shim.h).
OK = 0
ERR_NO_DEVICE = 1
ERR_COMPILE = 2
ERR_API = 3
ERR_RANGE = 4
ERR_COMMAND = 5
ERR_INVALID = 6
ERR_UNSUPPORTED = 7

# Buffer/texture/heap storage modes.
STORAGE_SHARED = 0
STORAGE_PRIVATE = 1

# Resource usage bitmask accepted by Encoder.use_buffer/use_texture.
USAGE_READ = 1
USAGE_WRITE = 2
USAGE_SAMPLE = 4

# MTLLanguageVersion codes for CompileOptions.set_language_version.
LANGUAGE_VERSION_3_0 = 0
LANGUAGE_VERSION_3_1 = 1
LANGUAGE_VERSION_3_2 = 2
LANGUAGE_VERSION_4_0 = 3
LANGUAGE_VERSION_4_1 = 4

# Texture format codes for Device.new_texture.
TEXTURE_FORMAT_RGBA8_UNORM = 0
TEXTURE_FORMAT_R32_FLOAT = 1
TEXTURE_FORMAT_RGBA16_FLOAT = 2
TEXTURE_FORMAT_RGBA32_FLOAT = 3
TEXTURE_FORMAT_BGRA8_UNORM = 4
TEXTURE_FORMAT_R16_FLOAT = 5
TEXTURE_FORMAT_RG16_FLOAT = 6

# MTLGPUFamily codes for Device.supports_family.
FAMILY_APPLE1 = 0
FAMILY_APPLE2 = 1
FAMILY_APPLE3 = 2
FAMILY_APPLE4 = 3
FAMILY_APPLE5 = 4
FAMILY_APPLE6 = 5
FAMILY_APPLE7 = 6
FAMILY_APPLE8 = 7
FAMILY_APPLE9 = 8
FAMILY_APPLE10 = 9
FAMILY_APPLE11 = 10
FAMILY_MAC2 = 11
FAMILY_COMMON1 = 12
FAMILY_COMMON2 = 13
FAMILY_COMMON3 = 14
FAMILY_METAL3 = 15
FAMILY_METAL4 = 16

# Argument descriptor kinds/access values for the 20-byte descriptor entries.
ARG_KIND_BUFFER = 0
ARG_KIND_TEXTURE = 1
ARG_KIND_SAMPLER = 2
ARG_ACCESS_READ_ONLY = 0
ARG_ACCESS_READ_WRITE = 1
ARG_ACCESS_WRITE_ONLY = 2

# MTLCommandBufferStatus values returned by blood_metal_cb_status.
STATUS_NOT_ENQUEUED = 0
STATUS_ENQUEUED = 1
STATUS_COMMITTED = 2
STATUS_SCHEDULED = 3
STATUS_COMPLETED = 4
STATUS_ERROR = 5

# MTLBarrierScope bit values for Encoder.memory_barrier.
class BarrierScope(IntEnum):
    BUFFERS = 1
    TEXTURES = 2
    BUFFERS_AND_TEXTURES = 3


# Function constant type codes packed into the C ABI 16-byte records.
FUNCTION_CONSTANT_BOOL = 0
FUNCTION_CONSTANT_UINT = 1
FUNCTION_CONSTANT_INT = 2
FUNCTION_CONSTANT_FLOAT = 3


class FunctionConstant:
    """One indexed scalar function constant (bool, uint, int or float).

    Construct with ``FunctionConstant.bool(index, value)``, ``.uint(...)``,
    ``.int(...)`` or ``.float(...)`` and pass a sequence to
    ``Library.new_function_with_constants``.
    """

    __slots__ = ("index", "kind", "value")

    def __init__(self, index: int, kind: int, value) -> None:
        self.index = int(index)
        self.kind = int(kind)
        self.value = value

    @classmethod
    def bool(cls, index: int, value: bool) -> "FunctionConstant":
        return cls(index, FUNCTION_CONSTANT_BOOL, bool(value))

    @classmethod
    def uint(cls, index: int, value: int) -> "FunctionConstant":
        return cls(index, FUNCTION_CONSTANT_UINT, int(value))

    @classmethod
    def int(cls, index: int, value: int) -> "FunctionConstant":
        return cls(index, FUNCTION_CONSTANT_INT, int(value))

    @classmethod
    def float(cls, index: int, value: float) -> "FunctionConstant":
        return cls(index, FUNCTION_CONSTANT_FLOAT, float(value))


def _pack_function_constant(constant: FunctionConstant) -> bytes:
    index = int(constant.index)
    if index < 0 or index > 0xFFFFFFFF:
        raise ValueError("function constant index must fit in u32")
    kind = int(constant.kind)
    if kind == FUNCTION_CONSTANT_BOOL:
        if not isinstance(constant.value, bool):
            raise TypeError("bool function constant value must be a bool")
        raw = 1 if constant.value else 0
    elif kind == FUNCTION_CONSTANT_UINT:
        value = int(constant.value)
        if value < 0 or value > 0xFFFFFFFF:
            raise ValueError("uint function constant value must fit in u32")
        raw = value
    elif kind == FUNCTION_CONSTANT_INT:
        value = int(constant.value)
        if value < -0x80000000 or value > 0x7FFFFFFF:
            raise ValueError("int function constant value must fit in i32")
        raw = value & 0xFFFFFFFF
    elif kind == FUNCTION_CONSTANT_FLOAT:
        raw = struct.unpack("<I", struct.pack("<f", float(constant.value)))[0]
    else:
        raise ValueError(f"unknown function constant kind {kind}")
    return struct.pack("<IIQ", index, kind, raw)

STATUS_NAMES = {
    STATUS_NOT_ENQUEUED: "NotEnqueued",
    STATUS_ENQUEUED: "Enqueued",
    STATUS_COMMITTED: "Committed",
    STATUS_SCHEDULED: "Scheduled",
    STATUS_COMPLETED: "Completed",
    STATUS_ERROR: "Error",
}

VECTOR_ADD_MSL = """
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
"""

_LIB: Optional[ctypes.CDLL] = None
_LIB_PATH: Optional[Path] = None


class MetalError(RuntimeError):
    """A Metal/shim call failed with a non-zero C ABI status code."""

    def __init__(self, code: int, message: str = "") -> None:
        self.code = int(code)
        self.message = message or "Metal call failed"
        super().__init__(f"{self.message} (status {self.code})")


def default_library_path() -> Path:
    """Default ``libbloodmetal.dylib`` location (``../../capi`` from this file)."""
    return Path(__file__).resolve().parents[2] / "capi" / "libbloodmetal.dylib"


def find_library() -> Path:
    """Resolve the shared library path, honoring ``BLOOD_METAL_LIB``."""
    env = os.environ.get("BLOOD_METAL_LIB")
    if env:
        path = Path(env).expanduser()
        if not path.is_absolute():
            path = (Path.cwd() / path).resolve()
        return path
    return default_library_path()


def _bind(lib: ctypes.CDLL) -> None:
    c = ctypes
    u64 = c.c_uint64
    u32 = c.c_uint32
    u8 = c.c_uint8
    i32 = c.c_int32
    sz = c.c_size_t
    vp = c.c_void_p
    pu64 = c.POINTER(c.c_uint64)

    def proto(name, restype, argtypes):
        fn = getattr(lib, name)
        fn.restype = restype
        fn.argtypes = argtypes
        return fn

    proto("blood_metal_last_error", u64, [vp, sz])

    proto("blood_metal_device_default", i32, [pu64])
    proto("blood_metal_device_name", u64, [u64, vp, sz])
    proto("blood_metal_device_has_unified_memory", i32, [u64])
    proto("blood_metal_device_recommended_working_set", u64, [u64])

    proto("blood_metal_device_new_buffer", i32, [u64, u64, pu64])
    proto("blood_metal_device_new_queue", i32, [u64, pu64])
    proto("blood_metal_device_new_library_source", i32, [u64, vp, sz, pu64])
    proto("blood_metal_library_new_function", i32, [u64, vp, sz, pu64])
    proto(
        "blood_metal_library_new_function_with_constants",
        i32,
        [u64, vp, sz, vp, sz, pu64],
    )
    proto("blood_metal_device_new_pipeline", i32, [u64, u64, pu64])
    proto("blood_metal_library_new_pipeline_cache", i32, [u64, pu64])
    proto("blood_metal_pipeline_cache_get", i32, [u64, vp, sz, pu64])
    proto("blood_metal_pipeline_cache_count", u64, [u64])
    proto("blood_metal_pipeline_max_threads", u64, [u64])

    proto("blood_metal_buffer_length", u64, [u64])
    proto("blood_metal_buffer_write", i32, [u64, u64, vp, sz])
    proto("blood_metal_buffer_read", i32, [u64, u64, vp, sz])
    proto("blood_metal_buffer_write_u16", i32, [u64, u64, vp, sz])
    proto("blood_metal_buffer_read_u16", i32, [u64, u64, vp, sz])
    proto("blood_metal_buffer_counter_value", i32, [u64, pu64])
    proto("blood_metal_buffer_write_f32", i32, [u64, u64, vp, sz])
    proto("blood_metal_buffer_read_f32", i32, [u64, u64, vp, sz])

    proto("blood_metal_queue_new_command_buffer", i32, [u64, pu64])
    proto("blood_metal_cb_new_compute_encoder", i32, [u64, pu64])
    proto("blood_metal_encoder_set_pipeline", i32, [u64, u64])
    proto("blood_metal_encoder_memory_barrier", i32, [u64, u32])
    proto("blood_metal_encoder_set_buffer", i32, [u64, u64, u64, u64])
    proto("blood_metal_encoder_set_buffers", i32, [u64, u64, vp, sz])
    proto("blood_metal_encoder_set_u32s", i32, [u64, u64, vp, sz])
    proto("blood_metal_encoder_set_u64s", i32, [u64, u64, vp, sz])
    proto("blood_metal_encoder_set_bytes", i32, [u64, u64, vp, sz])
    proto(
        "blood_metal_encoder_dispatch",
        i32,
        [u64, u64, u64, u64, u64, u64, u64],
    )
    proto("blood_metal_encoder_end", i32, [u64])
    proto("blood_metal_cb_commit", i32, [u64])
    proto("blood_metal_cb_wait", i32, [u64])
    proto("blood_metal_cb_status", i32, [u64])

    # Device capabilities
    proto("blood_metal_device_supports_family", i32, [u64, u32])
    proto("blood_metal_device_argument_buffer_tier", u32, [u64])
    proto("blood_metal_device_max_buffer_length", u64, [u64])
    proto("blood_metal_device_current_allocated_size", u64, [u64])
    proto("blood_metal_device_supports_residency_sets", i32, [u64])

    # Buffers
    proto("blood_metal_device_new_buffer_mode", i32, [u64, u64, u32, pu64])
    proto(
        "blood_metal_device_new_buffer_no_copy",
        i32,
        [u64, u64, u64, u32, pu64],
    )
    proto("blood_metal_buffer_storage_mode", u32, [u64])
    proto("blood_metal_buffer_contents_ptr", u64, [u64])

    # Compile options
    proto("blood_metal_compile_options_new", u64, [])
    proto("blood_metal_compile_options_set_fast_math", None, [u64, i32])
    proto("blood_metal_compile_options_set_language_version", i32, [u64, u32])
    proto(
        "blood_metal_device_new_library_with_options",
        i32,
        [u64, vp, sz, u64, pu64],
    )
    proto("blood_metal_pipeline_thread_execution_width", u64, [u64])

    # Heaps
    proto("blood_metal_device_new_heap_mode", i32, [u64, u64, u32, pu64])

    # Textures and events
    proto("blood_metal_device_new_texture_2d_mode", i32, [u64, u64, u64, u32, u32, pu64])
    proto("blood_metal_texture_storage_mode", u32, [u64])
    proto("blood_metal_device_new_event", i32, [u64, pu64])
    proto("blood_metal_cb_encode_signal", i32, [u64, u64, u64])
    proto("blood_metal_cb_encode_wait", i32, [u64, u64, u64])

    # Compute encoder resource usage and dispatch
    proto(
        "blood_metal_encoder_dispatch_threads",
        i32,
        [u64, u64, u64, u64, u64, u64, u64],
    )
    proto(
        "blood_metal_encoder_set_threadgroup_memory_length",
        i32,
        [u64, u64, u64],
    )
    proto("blood_metal_encoder_use_buffer", i32, [u64, u64, u32])
    proto("blood_metal_encoder_use_texture", i32, [u64, u64, u32])
    proto("blood_metal_encoder_use_heap", i32, [u64, u64])

    # Blit encoder
    proto("blood_metal_cb_new_blit_encoder", i32, [u64, pu64])
    proto("blood_metal_blit_fill_buffer", i32, [u64, u64, u64, u64, u8])
    proto("blood_metal_blit_copy_buffer", i32, [u64, u64, u64, u64, u64, u64])
    proto(
        "blood_metal_blit_copy_buffer_to_texture",
        i32,
        [u64, u64, u64, u64, u64, u64, u64, u64],
    )
    proto(
        "blood_metal_blit_copy_texture_to_buffer",
        i32,
        [u64, u64, u64, u64, u64, u64, u64, u64],
    )
    proto("blood_metal_blit_end", i32, [u64])

    # Argument encoders
    proto("blood_metal_device_new_argument_encoder", i32, [u64, vp, sz, pu64])
    proto("blood_metal_argument_encoder_encoded_length", u64, [u64])
    proto("blood_metal_argument_encoder_alignment", u64, [u64])
    proto("blood_metal_argument_encoder_set_argument_buffer", i32, [u64, u64, u64])
    proto(
        "blood_metal_argument_encoder_set_buffer",
        i32,
        [u64, u64, u64, u64],
    )
    proto("blood_metal_argument_encoder_set_texture", i32, [u64, u64, u64])
    proto("blood_metal_argument_encoder_set_sampler", i32, [u64, u64, u64])
    proto("blood_metal_encoder_set_argument_buffer", i32, [u64, u64, u64, u64])

    # Residency sets
    proto("blood_metal_device_new_residency_set", i32, [u64, pu64])
    proto("blood_metal_residency_set_add_buffer", i32, [u64, u64])
    proto("blood_metal_residency_set_commit", i32, [u64])
    proto("blood_metal_residency_set_request", i32, [u64])
    proto("blood_metal_residency_set_end", i32, [u64])
    proto("blood_metal_residency_set_allocation_count", u64, [u64])
    proto("blood_metal_queue_add_residency_set", i32, [u64, u64])
    proto("blood_metal_queue_remove_residency_set", i32, [u64, u64])

    # Queue, command buffer variants, completion and capture
    proto("blood_metal_queue_new_command_buffer_unretained", i32, [u64, pu64])
    proto(
        "blood_metal_queue_new_command_buffer_with_descriptor",
        i32,
        [u64, i32, pu64],
    )
    proto("blood_metal_cb_wait_until_scheduled", i32, [u64])
    proto("blood_metal_cb_add_completed_counter", i32, [u64, u64])
    proto("blood_metal_cb_add_completed_buffer", i32, [u64, u64])
    proto("blood_metal_capture_supported", i32, [])
    proto("blood_metal_device_start_capture", i32, [u64, vp, sz])
    proto("blood_metal_stop_capture", i32, [])

    proto("blood_metal_release", None, [u64])


def _raw() -> ctypes.CDLL:
    global _LIB, _LIB_PATH
    if _LIB is None:
        path = find_library()
        if not path.is_file():
            raise FileNotFoundError(
                f"blood-metal C ABI library not found at {path}; build it with "
                "`blood build metal_capi --release --emit cdylib -o capi/libbloodmetal.dylib` "
                "or set BLOOD_METAL_LIB"
            )
        lib = ctypes.CDLL(str(path))
        _bind(lib)
        _LIB = lib
        _LIB_PATH = path
    return _LIB


def library_path() -> Path:
    """Path of the loaded library (loads it on first call)."""
    _raw()
    assert _LIB_PATH is not None
    return _LIB_PATH


def last_error() -> str:
    """Return the calling thread's last shim error message ('' if none)."""
    lib = _raw()
    cap = 1024
    buf = ctypes.create_string_buffer(cap)
    n = int(lib.blood_metal_last_error(buf, cap))
    if n == 0:
        return ""
    if n >= cap:
        buf = ctypes.create_string_buffer(n + 1)
        lib.blood_metal_last_error(buf, n + 1)
    return bytes(buf.raw[:n]).decode("utf-8", "replace")


def _check(rc: int) -> None:
    if rc != 0:
        raise MetalError(rc, last_error())


def _new_handle(fn, *args) -> int:
    out = ctypes.c_uint64(0)
    _check(fn(*args, ctypes.byref(out)))
    if out.value == 0:
        raise MetalError(ERR_INVALID, "Metal returned a null handle")
    return int(out.value)


def _handle_of(obj: Union[int, "HasHandle"]) -> int:
    if isinstance(obj, int):
        return obj
    return int(obj.handle)


def _bytes_of(data: Union[str, bytes, bytearray, memoryview]) -> bytes:
    if isinstance(data, str):
        return data.encode("utf-8")
    if isinstance(data, bytes):
        return data
    return bytes(data)


class _Handle:
    """Base class for objects owning one opaque releaseable handle."""

    def __init__(self, handle: int) -> None:
        self._handle = int(handle)

    @property
    def handle(self) -> int:
        return self._handle

    def close(self) -> None:
        handle = self._handle
        if handle:
            self._handle = 0
            _raw().blood_metal_release(handle)

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc, tb) -> None:
        self.close()


class Buffer(_Handle):
    """``MTLBuffer`` with checked byte, u16 and f32 access for shared storage."""

    @property
    def length(self) -> int:
        return int(_raw().blood_metal_buffer_length(self._handle))

    def write(self, data, offset: int = 0) -> None:
        data = _bytes_of(data)
        _check(_raw().blood_metal_buffer_write(self._handle, int(offset), data, len(data)))

    def read(self, length: int, offset: int = 0) -> bytes:
        if length < 0:
            raise ValueError("length must be non-negative")
        if length == 0:
            buf = None
        else:
            buf = (ctypes.c_ubyte * length)()
        _check(_raw().blood_metal_buffer_read(self._handle, int(offset), buf, length))
        return bytes(buf) if length else b""

    def write_u16(self, values: Sequence[int], elem_offset: int = 0) -> None:
        raw = struct.pack(f"={len(values)}H", *values)
        _check(_raw().blood_metal_buffer_write_u16(self._handle, elem_offset, raw, len(values)))

    def read_u16(self, count: int, elem_offset: int = 0) -> List[int]:
        if count < 0:
            raise ValueError("count must be non-negative")
        arr = (ctypes.c_uint16 * count)()
        _check(_raw().blood_metal_buffer_read_u16(self._handle, elem_offset, arr, count))
        return list(arr)

    def counter_value(self) -> int:
        value = ctypes.c_uint64()
        _check(_raw().blood_metal_buffer_counter_value(self._handle, ctypes.byref(value)))
        return value.value

    def write_f32(self, values: Iterable[float], elem_offset: int = 0) -> None:
        vals = [float(v) for v in values]
        if vals:
            arr = (ctypes.c_float * len(vals))(*vals)
        else:
            arr = None
        _check(
            _raw().blood_metal_buffer_write_f32(
                self._handle, int(elem_offset), arr, len(vals)
            )
        )

    def read_f32(self, count: int, elem_offset: int = 0) -> List[float]:
        if count < 0:
            raise ValueError("count must be non-negative")
        if count == 0:
            arr = None
        else:
            arr = (ctypes.c_float * count)()
        _check(
            _raw().blood_metal_buffer_read_f32(
                self._handle, int(elem_offset), arr, count
            )
        )
        return list(arr) if count else []

    @property
    def storage_mode(self) -> int:
        """0 = shared, 1 = private."""
        return int(_raw().blood_metal_buffer_storage_mode(self._handle))

    @property
    def contents_address(self) -> int:
        """CPU-visible contents address of a shared buffer; 0 for private buffers."""
        return int(_raw().blood_metal_buffer_contents_ptr(self._handle))


class Function(_Handle):
    """``MTLFunction`` from a library."""


class Library(_Handle):
    """Runtime-compiled ``MTLLibrary``."""

    def new_pipeline_cache(self) -> PipelineCache:
        return PipelineCache(_new_handle(_raw().blood_metal_library_new_pipeline_cache, self._handle))

    def function(self, name: Union[str, bytes]) -> Function:
        raw = _bytes_of(name)
        handle = _new_handle(
            _raw().blood_metal_library_new_function, self._handle, raw, len(raw)
        )
        return Function(handle)

    def new_function_with_constants(
        self, name: Union[str, bytes], constants: Sequence[FunctionConstant]
    ) -> Function:
        """Compile a function specialized with indexed ``FunctionConstant`` values."""
        raw = _bytes_of(name)
        packed = b"".join(_pack_function_constant(c) for c in constants)
        handle = _new_handle(
            _raw().blood_metal_library_new_function_with_constants,
            self._handle,
            raw,
            len(raw),
            packed,
            len(packed),
        )
        return Function(handle)


class Pipeline(_Handle):
    """Compiled compute pipeline state."""

    @property
    def max_threads(self) -> int:
        return int(_raw().blood_metal_pipeline_max_threads(self._handle))

    @property
    def thread_execution_width(self) -> int:
        return int(_raw().blood_metal_pipeline_thread_execution_width(self._handle))


class PipelineCache(_Handle):
    def get(self, name: str) -> Pipeline:
        key = name.encode("utf-8")
        return Pipeline(_new_handle(_raw().blood_metal_pipeline_cache_get, self._handle, key, len(key)))

    @property
    def count(self) -> int:
        return int(_raw().blood_metal_pipeline_cache_count(self._handle))


class Encoder(_Handle):
    """``MTLComputeCommandEncoder``."""

    def set_pipeline(self, pipeline) -> None:
        _check(
            _raw().blood_metal_encoder_set_pipeline(
                self._handle, _handle_of(pipeline)
            )
        )

    def memory_barrier(self, scope: BarrierScope = BarrierScope.BUFFERS) -> None:
        """Order prior dispatches before later ones for a buffer/texture scope."""
        _check(
            _raw().blood_metal_encoder_memory_barrier(self._handle, int(scope))
        )

    def set_buffer(self, index: int, buffer, offset: int = 0) -> None:
        _check(
            _raw().blood_metal_encoder_set_buffer(
                self._handle, int(index), _handle_of(buffer), int(offset)
            )
        )

    def set_buffers(self, first: int, bindings: Sequence[Tuple[Buffer, int]]) -> None:
        pairs = [word for buf, offset in bindings for word in (buf.handle, offset)]
        raw = struct.pack(f"={len(pairs)}Q", *pairs)
        _check(_raw().blood_metal_encoder_set_buffers(self._handle, first, raw, len(pairs)))

    def set_u32s(self, index: int, values: Sequence[int]) -> None:
        raw = struct.pack(f"={len(values)}I", *values)
        _check(_raw().blood_metal_encoder_set_u32s(self._handle, index, raw, len(values)))

    def set_u64s(self, index: int, values: Sequence[int]) -> None:
        raw = struct.pack(f"={len(values)}Q", *values)
        _check(_raw().blood_metal_encoder_set_u64s(self._handle, index, raw, len(values)))

    def set_bytes(self, index: int, data) -> None:
        raw = _bytes_of(data)
        _check(
            _raw().blood_metal_encoder_set_bytes(
                self._handle, int(index), raw, len(raw)
            )
        )

    def set_argument_buffer(
        self, buffer, offset: int = 0, index: int = 0
    ) -> None:
        _check(
            _raw().blood_metal_encoder_set_argument_buffer(
                self._handle, _handle_of(buffer), int(offset), int(index)
            )
        )

    def set_threadgroup_memory_length(self, index: int, length: int) -> None:
        _check(
            _raw().blood_metal_encoder_set_threadgroup_memory_length(
                self._handle, int(index), int(length)
            )
        )

    def use_buffer(self, buffer, usage: int) -> None:
        _check(
            _raw().blood_metal_encoder_use_buffer(
                self._handle, _handle_of(buffer), int(usage)
            )
        )

    def use_texture(self, texture, usage: int) -> None:
        _check(
            _raw().blood_metal_encoder_use_texture(
                self._handle, _handle_of(texture), int(usage)
            )
        )

    def use_heap(self, heap) -> None:
        _check(
            _raw().blood_metal_encoder_use_heap(
                self._handle, _handle_of(heap)
            )
        )

    def dispatch(
        self,
        gx: int,
        gy: int,
        gz: int,
        tx: int,
        ty: int,
        tz: int,
    ) -> None:
        _check(
            _raw().blood_metal_encoder_dispatch(
                self._handle,
                int(gx),
                int(gy),
                int(gz),
                int(tx),
                int(ty),
                int(tz),
            )
        )

    def dispatch_threads(
        self,
        gx: int,
        gy: int,
        gz: int,
        tx: int,
        ty: int,
        tz: int,
    ) -> None:
        _check(
            _raw().blood_metal_encoder_dispatch_threads(
                self._handle,
                int(gx),
                int(gy),
                int(gz),
                int(tx),
                int(ty),
                int(tz),
            )
        )

    def end(self) -> None:
        _check(_raw().blood_metal_encoder_end(self._handle))


class BlitEncoder(_Handle):
    """``MTLBlitCommandEncoder`` for buffer fill/copy and buffer <-> texture copies."""

    def fill_buffer(self, buffer, offset: int, length: int, value: int) -> None:
        _check(
            _raw().blood_metal_blit_fill_buffer(
                self._handle,
                _handle_of(buffer),
                int(offset),
                int(length),
                int(value) & 0xFF,
            )
        )

    def copy_buffer(
        self,
        src,
        src_offset: int,
        dst,
        dst_offset: int,
        length: int,
    ) -> None:
        _check(
            _raw().blood_metal_blit_copy_buffer(
                self._handle,
                _handle_of(src),
                int(src_offset),
                _handle_of(dst),
                int(dst_offset),
                int(length),
            )
        )

    def copy_buffer_to_texture(
        self,
        buffer,
        buffer_offset: int,
        bytes_per_row: int,
        bytes_per_image: int,
        texture,
        width: int,
        height: int,
    ) -> None:
        _check(
            _raw().blood_metal_blit_copy_buffer_to_texture(
                self._handle,
                _handle_of(buffer),
                int(buffer_offset),
                int(bytes_per_row),
                int(bytes_per_image),
                _handle_of(texture),
                int(width),
                int(height),
            )
        )

    def copy_texture_to_buffer(
        self,
        texture,
        buffer,
        buffer_offset: int,
        bytes_per_row: int,
        bytes_per_image: int,
        width: int,
        height: int,
    ) -> None:
        _check(
            _raw().blood_metal_blit_copy_texture_to_buffer(
                self._handle,
                _handle_of(texture),
                _handle_of(buffer),
                int(buffer_offset),
                int(bytes_per_row),
                int(bytes_per_image),
                int(width),
                int(height),
            )
        )

    def end(self) -> None:
        _check(_raw().blood_metal_blit_end(self._handle))


class CommandBuffer(_Handle):
    """``MTLCommandBuffer``."""

    def compute_encoder(self) -> Encoder:
        return Encoder(
            _new_handle(_raw().blood_metal_cb_new_compute_encoder, self._handle)
        )

    def blit_encoder(self) -> BlitEncoder:
        return BlitEncoder(
            _new_handle(_raw().blood_metal_cb_new_blit_encoder, self._handle)
        )

    def encode_signal(self, event, value: int) -> None:
        _check(
            _raw().blood_metal_cb_encode_signal(
                self._handle, _handle_of(event), int(value)
            )
        )

    def encode_wait(self, event, value: int) -> None:
        _check(
            _raw().blood_metal_cb_encode_wait(
                self._handle, _handle_of(event), int(value)
            )
        )

    def commit(self) -> None:
        _check(_raw().blood_metal_cb_commit(self._handle))

    def wait(self) -> None:
        _check(_raw().blood_metal_cb_wait(self._handle))

    def wait_until_scheduled(self) -> None:
        _check(_raw().blood_metal_cb_wait_until_scheduled(self._handle))

    def add_completed_counter(self, counter) -> None:
        """Retains a shared Buffer. Legacy integer addresses remain caller-owned."""
        if isinstance(counter, int):
            _check(_raw().blood_metal_cb_add_completed_counter(self._handle, counter))
        else:
            _check(_raw().blood_metal_cb_add_completed_buffer(self._handle, counter.handle))

    @property
    def status(self) -> int:
        return int(_raw().blood_metal_cb_status(self._handle))

    @property
    def status_name(self) -> str:
        return STATUS_NAMES.get(self.status, "Unknown")


class Queue(_Handle):
    """``MTLCommandQueue``."""

    def new_command_buffer(self) -> CommandBuffer:
        return CommandBuffer(
            _new_handle(_raw().blood_metal_queue_new_command_buffer, self._handle)
        )

    def new_command_buffer_unretained(self) -> CommandBuffer:
        return CommandBuffer(
            _new_handle(
                _raw().blood_metal_queue_new_command_buffer_unretained, self._handle
            )
        )

    def new_command_buffer_with_descriptor(
        self, retained: bool = True
    ) -> CommandBuffer:
        return CommandBuffer(
            _new_handle(
                _raw().blood_metal_queue_new_command_buffer_with_descriptor,
                self._handle,
                1 if retained else 0,
            )
        )

    def add_residency_set(self, residency_set) -> None:
        _check(
            _raw().blood_metal_queue_add_residency_set(
                self._handle, _handle_of(residency_set)
            )
        )

    def remove_residency_set(self, residency_set) -> None:
        _check(
            _raw().blood_metal_queue_remove_residency_set(
                self._handle, _handle_of(residency_set)
            )
        )


class CompileOptions(_Handle):
    """``MTLCompileOptions`` for ``Device.new_library_with_options``."""

    @classmethod
    def new(cls) -> "CompileOptions":
        handle = int(_raw().blood_metal_compile_options_new())
        if handle == 0:
            raise MetalError(ERR_API, "failed to create compile options")
        return cls(handle)

    def set_fast_math(self, enabled: bool) -> None:
        _raw().blood_metal_compile_options_set_fast_math(
            self._handle, 1 if enabled else 0
        )

    def set_language_version(self, version: int) -> None:
        _check(
            _raw().blood_metal_compile_options_set_language_version(
                self._handle, int(version)
            )
        )


class ArgumentEncoder(_Handle):
    """``MTLArgumentEncoder`` built from 20-byte descriptor entries."""

    @property
    def encoded_length(self) -> int:
        return int(_raw().blood_metal_argument_encoder_encoded_length(self._handle))

    @property
    def alignment(self) -> int:
        return int(_raw().blood_metal_argument_encoder_alignment(self._handle))

    def set_argument_buffer(self, buffer, offset: int = 0) -> None:
        _check(
            _raw().blood_metal_argument_encoder_set_argument_buffer(
                self._handle, _handle_of(buffer), int(offset)
            )
        )

    def set_buffer(self, index: int, buffer, offset: int = 0) -> None:
        _check(
            _raw().blood_metal_argument_encoder_set_buffer(
                self._handle, int(index), _handle_of(buffer), int(offset)
            )
        )

    def set_texture(self, index: int, texture) -> None:
        _check(
            _raw().blood_metal_argument_encoder_set_texture(
                self._handle, int(index), _handle_of(texture)
            )
        )

    def set_sampler(self, index: int, sampler) -> None:
        _check(
            _raw().blood_metal_argument_encoder_set_sampler(
                self._handle, int(index), _handle_of(sampler)
            )
        )


class ResidencySet(_Handle):
    """``MTLResidencySet`` for keeping allocations resident (Metal 4)."""

    def add_buffer(self, buffer) -> None:
        _check(
            _raw().blood_metal_residency_set_add_buffer(
                self._handle, _handle_of(buffer)
            )
        )

    def commit(self) -> None:
        _check(_raw().blood_metal_residency_set_commit(self._handle))

    def request_residency(self) -> None:
        _check(_raw().blood_metal_residency_set_request(self._handle))

    def end_residency(self) -> None:
        _check(_raw().blood_metal_residency_set_end(self._handle))

    @property
    def allocation_count(self) -> int:
        return int(
            _raw().blood_metal_residency_set_allocation_count(self._handle)
        )


class Event(_Handle):
    """``MTLEvent`` for command-buffer signal/wait synchronization."""


class Texture(_Handle):
    """2D ``MTLTexture`` (shared or private storage)."""

    @property
    def storage_mode(self) -> int:
        return int(_raw().blood_metal_texture_storage_mode(self._handle))


class Heap(_Handle):
    """``MTLHeap`` (see ``Device.new_heap_with_storage``)."""


def _pack_argument_descriptors(descriptors: Sequence[Sequence[int]]) -> bytes:
    """Pack argument descriptors into 20-byte little-endian entries.

    Each entry is ``(kind, access, index)`` or
    ``(kind, access, index, array_length, texture_type)``:
    kind 0=pointer, 1=texture, 2=sampler; access 0=read, 1=read_write, 2=write.
    """
    out = bytearray()
    for d in descriptors:
        vals = [int(v) for v in d]
        if len(vals) < 3 or len(vals) > 5:
            raise ValueError(
                "argument descriptor needs 3..5 integers: "
                "kind, access, index[, array_length[, texture_type]]"
            )
        while len(vals) < 5:
            vals.append(0)
        out.extend(struct.pack("<IIIII", *vals))
    return bytes(out)


class Device(_Handle):
    """System default ``MTLDevice``."""

    @classmethod
    def system_default(cls) -> "Device":
        return cls(_new_handle(_raw().blood_metal_device_default))

    def name(self) -> str:
        lib = _raw()
        cap = 256
        buf = ctypes.create_string_buffer(cap)
        n = int(lib.blood_metal_device_name(self._handle, buf, cap))
        if n >= cap:
            buf = ctypes.create_string_buffer(n + 1)
            lib.blood_metal_device_name(self._handle, buf, n + 1)
        return bytes(buf.raw[:n]).decode("utf-8", "replace")

    @property
    def has_unified_memory(self) -> bool:
        return bool(_raw().blood_metal_device_has_unified_memory(self._handle) == 1)

    @property
    def recommended_working_set(self) -> int:
        return int(
            _raw().blood_metal_device_recommended_working_set(self._handle)
        )

    def new_buffer(self, length: int) -> Buffer:
        return Buffer(
            _new_handle(
                _raw().blood_metal_device_new_buffer, self._handle, int(length)
            )
        )

    def new_queue(self) -> Queue:
        return Queue(_new_handle(_raw().blood_metal_device_new_queue, self._handle))

    def new_library(self, source: Union[str, bytes]) -> Library:
        raw = _bytes_of(source)
        handle = _new_handle(
            _raw().blood_metal_device_new_library_source,
            self._handle,
            raw,
            len(raw),
        )
        return Library(handle)

    def new_pipeline(self, function) -> Pipeline:
        return Pipeline(
            _new_handle(
                _raw().blood_metal_device_new_pipeline,
                self._handle,
                _handle_of(function),
            )
        )

    def supports_family(self, family: int) -> bool:
        return (
            _raw().blood_metal_device_supports_family(self._handle, int(family))
            == 1
        )

    @property
    def argument_buffer_tier(self) -> int:
        """0 = Tier1, 1 = Tier2."""
        return int(_raw().blood_metal_device_argument_buffer_tier(self._handle))

    @property
    def max_buffer_length(self) -> int:
        return int(_raw().blood_metal_device_max_buffer_length(self._handle))

    @property
    def current_allocated_size(self) -> int:
        return int(_raw().blood_metal_device_current_allocated_size(self._handle))

    @property
    def supports_residency_sets(self) -> bool:
        return _raw().blood_metal_device_supports_residency_sets(self._handle) == 1

    def new_buffer_with_storage(self, length: int, storage: int) -> Buffer:
        return Buffer(
            _new_handle(
                _raw().blood_metal_device_new_buffer_mode,
                self._handle,
                int(length),
                int(storage),
            )
        )

    def new_buffer_no_copy(
        self, address: int, length: int, storage: int = STORAGE_SHARED
    ) -> Buffer:
        return Buffer(
            _new_handle(
                _raw().blood_metal_device_new_buffer_no_copy,
                self._handle,
                int(address),
                int(length),
                int(storage),
            )
        )

    def new_library_with_options(self, source, options) -> Library:
        raw = _bytes_of(source)
        handle = _new_handle(
            _raw().blood_metal_device_new_library_with_options,
            self._handle,
            raw,
            len(raw),
            _handle_of(options),
        )
        return Library(handle)

    def new_heap_with_storage(
        self, size: int, storage: int = STORAGE_SHARED
    ) -> Heap:
        return Heap(
            _new_handle(
                _raw().blood_metal_device_new_heap_mode,
                self._handle,
                int(size),
                int(storage),
            )
        )

    def new_texture(
        self,
        width: int,
        height: int,
        format: int = TEXTURE_FORMAT_RGBA8_UNORM,
        storage: int = STORAGE_SHARED,
    ) -> Texture:
        return Texture(
            _new_handle(
                _raw().blood_metal_device_new_texture_2d_mode,
                self._handle,
                int(width),
                int(height),
                int(format),
                int(storage),
            )
        )

    def new_event(self) -> Event:
        return Event(
            _new_handle(_raw().blood_metal_device_new_event, self._handle)
        )

    def new_argument_encoder(
        self, descriptors: Sequence[Sequence[int]]
    ) -> ArgumentEncoder:
        packed = _pack_argument_descriptors(descriptors)
        handle = _new_handle(
            _raw().blood_metal_device_new_argument_encoder,
            self._handle,
            packed,
            len(packed),
        )
        return ArgumentEncoder(handle)

    def new_residency_set(self) -> ResidencySet:
        return ResidencySet(
            _new_handle(_raw().blood_metal_device_new_residency_set, self._handle)
        )


class HasHandle:  # typing-only protocol substitute (Python 3.9 compatible)
    handle: int


def vector_add_f32(
    a: Sequence[float],
    b: Sequence[float],
    *,
    device: Optional[Device] = None,
    queue: Optional[Queue] = None,
) -> List[float]:
    """Compile ``add_f32`` at runtime and return ``a + b`` computed on Metal.

    Allocates and releases its own device/queue unless supplied by the caller.
    """
    xs = [float(v) for v in a]
    ys = [float(v) for v in b]
    if len(xs) != len(ys):
        raise ValueError("a and b must have the same length")
    n = len(xs)
    if n == 0:
        return []

    own_device = device is None
    dev = Device.system_default() if own_device else device
    own_queue = queue is None
    try:
        q = dev.new_queue() if own_queue else queue
        try:
            with dev.new_library(VECTOR_ADD_MSL) as lib:
                with lib.function("add_f32") as fn:
                    with dev.new_pipeline(fn) as pipe:
                        nbytes = n * 4
                        with dev.new_buffer(nbytes) as ba, dev.new_buffer(
                            nbytes
                        ) as bb, dev.new_buffer(nbytes) as bo:
                            ba.write_f32(xs)
                            bb.write_f32(ys)
                            threads = 64
                            max_threads = pipe.max_threads
                            if max_threads and threads > max_threads:
                                threads = int(max_threads)
                            groups = (n + threads - 1) // threads
                            with q.new_command_buffer() as cb:
                                enc = cb.compute_encoder()
                                try:
                                    enc.set_pipeline(pipe)
                                    enc.set_buffer(0, ba, 0)
                                    enc.set_buffer(1, bb, 0)
                                    enc.set_buffer(2, bo, 0)
                                    enc.dispatch(groups, 1, 1, threads, 1, 1)
                                    enc.end()
                                finally:
                                    enc.close()
                                cb.commit()
                                cb.wait()
                            return bo.read_f32(n)
        finally:
            if own_queue:
                q.close()
    finally:
        if own_device:
            dev.close()


def capture_supported() -> bool:
    """Whether GPU trace capture to a document is supported in this process."""
    return _raw().blood_metal_capture_supported() == 1


def start_capture(device, path: Union[str, bytes]) -> None:
    """Starts GPU trace capture for ``device`` to ``path`` (a .gputrace document)."""
    raw = _bytes_of(path)
    _check(
        _raw().blood_metal_device_start_capture(
            _handle_of(device), raw, len(raw)
        )
    )


def stop_capture() -> None:
    """Stops a capture started by :func:`start_capture`."""
    _check(_raw().blood_metal_stop_capture())


__all__ = [
    "MetalError",
    "Device",
    "Buffer",
    "Queue",
    "Library",
    "Function",
    "Pipeline",
    "CommandBuffer",
    "Encoder",
    "BlitEncoder",
    "CompileOptions",
    "ArgumentEncoder",
    "ResidencySet",
    "Event",
    "Texture",
    "Heap",
    "VECTOR_ADD_MSL",
    "library_path",
    "find_library",
    "default_library_path",
    "last_error",
    "vector_add_f32",
    "capture_supported",
    "start_capture",
    "stop_capture",
    "OK",
    "ERR_NO_DEVICE",
    "ERR_COMPILE",
    "ERR_API",
    "ERR_RANGE",
    "ERR_COMMAND",
    "ERR_INVALID",
    "ERR_UNSUPPORTED",
    "STORAGE_SHARED",
    "STORAGE_PRIVATE",
    "USAGE_READ",
    "USAGE_WRITE",
    "USAGE_SAMPLE",
    "LANGUAGE_VERSION_3_0",
    "LANGUAGE_VERSION_3_1",
    "LANGUAGE_VERSION_3_2",
    "LANGUAGE_VERSION_4_0",
    "LANGUAGE_VERSION_4_1",
    "TEXTURE_FORMAT_RGBA8_UNORM",
    "TEXTURE_FORMAT_R32_FLOAT",
    "TEXTURE_FORMAT_RGBA16_FLOAT",
    "TEXTURE_FORMAT_RGBA32_FLOAT",
    "TEXTURE_FORMAT_BGRA8_UNORM",
    "TEXTURE_FORMAT_R16_FLOAT",
    "TEXTURE_FORMAT_RG16_FLOAT",
    "FAMILY_APPLE1",
    "FAMILY_APPLE2",
    "FAMILY_APPLE3",
    "FAMILY_APPLE4",
    "FAMILY_APPLE5",
    "FAMILY_APPLE6",
    "FAMILY_APPLE7",
    "FAMILY_APPLE8",
    "FAMILY_APPLE9",
    "FAMILY_APPLE10",
    "FAMILY_APPLE11",
    "FAMILY_MAC2",
    "FAMILY_COMMON1",
    "FAMILY_COMMON2",
    "FAMILY_COMMON3",
    "FAMILY_METAL3",
    "FAMILY_METAL4",
    "ARG_KIND_BUFFER",
    "ARG_KIND_TEXTURE",
    "ARG_KIND_SAMPLER",
    "ARG_ACCESS_READ_ONLY",
    "ARG_ACCESS_READ_WRITE",
    "ARG_ACCESS_WRITE_ONLY",
    "STATUS_NAMES",
]
