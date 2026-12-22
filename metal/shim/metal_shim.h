#pragma once
// blood-metal C ABI: a narrow, handle-based surface over Apple Metal for Blood.
// Every entry point returns BM_OK (0) on success unless noted; handles are opaque 64-bit tokens.

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

enum {
    BM_OK = 0,
    BM_ERR_NO_DEVICE = 1,
    BM_ERR_COMPILE = 2,
    BM_ERR_API = 3,
    BM_ERR_RANGE = 4,
    BM_ERR_COMMAND = 5,
    BM_ERR_INVALID = 6,
    BM_ERR_UNSUPPORTED = 7,
};

enum {
    BM_STORAGE_SHARED = 0,
    BM_STORAGE_PRIVATE = 1,
};

enum {
    BM_USAGE_READ = 1,
    BM_USAGE_WRITE = 2,
    BM_USAGE_SAMPLE = 4,
};

enum {
    BM_FUNCTION_CONSTANT_BOOL = 0,
    BM_FUNCTION_CONSTANT_UINT = 1,
    BM_FUNCTION_CONSTANT_INT = 2,
    BM_FUNCTION_CONSTANT_FLOAT = 3,
};

enum {
    BM_BARRIER_BUFFERS = 1,
    BM_BARRIER_TEXTURES = 2,
};

// Copies this thread's last error message (UTF-8) into `buf`, returns its full length.
uint64_t bm_last_error(uint8_t *buf, size_t len);

// Device
int32_t bm_device_system_default(uint64_t *out_device);
uint64_t bm_device_name(uint64_t device, uint8_t *buf, size_t len);
int32_t bm_device_has_unified_memory(uint64_t device);
uint64_t bm_device_recommended_working_set(uint64_t device);
// Family codes: 0..10 = Apple1..Apple11, 11 = Mac2, 12..14 = Common1..Common3, 15 = Metal3, 16 = Metal4
int32_t bm_device_supports_family(uint64_t device, uint32_t family);
// 0 = Tier1, 1 = Tier2
uint32_t bm_device_argument_buffer_tier(uint64_t device);
uint64_t bm_device_max_buffer_length(uint64_t device);
uint64_t bm_device_current_allocated_size(uint64_t device);
int32_t bm_device_supports_residency_sets(uint64_t device);

// Resources
int32_t bm_device_new_buffer(uint64_t device, uint64_t length, uint64_t *out_buffer);
int32_t bm_device_new_buffer_mode(uint64_t device, uint64_t length, uint32_t storage, uint64_t *out_buffer);
// Wraps caller-owned page-aligned host memory. The host must keep `ptr` alive while the buffer exists.
int32_t bm_device_new_buffer_no_copy(uint64_t device, uint64_t ptr, uint64_t length, uint32_t storage, uint64_t *out_buffer);
uint32_t bm_buffer_storage_mode(uint64_t buffer);
uint64_t bm_buffer_contents_ptr(uint64_t buffer);
int32_t bm_device_new_queue(uint64_t device, uint64_t *out_queue);
int32_t bm_device_new_library(uint64_t device, const uint8_t *source, size_t source_len, uint64_t *out_library);
int32_t bm_device_new_library_with_options(
    uint64_t device, const uint8_t *source, size_t source_len, uint64_t options, uint64_t *out_library);
int32_t bm_device_new_library_from_file(uint64_t device, const uint8_t *path, size_t path_len, uint64_t *out_library);
int32_t bm_device_new_library_from_bytes(uint64_t device, const uint8_t *data, size_t data_len, uint64_t *out_library);
int32_t bm_library_new_function(uint64_t library, const uint8_t *name, size_t name_len, uint64_t *out_function);
// Specializes a function with indexed scalar constants. `constants` contains little-endian
// 16-byte records [index: u32, type: u32, value: u64] where type is a BM_FUNCTION_CONSTANT_*
// code and value holds 32 value bits (0/1 for bool) with the upper 32 bits zero. Indices must
// be unique, < 65536, and declared by the function's reflection; declared types must match.
// All records are validated before any value is applied. Optional constants may be omitted.
int32_t bm_library_new_function_with_constants(
    uint64_t library,
    const uint8_t *name, size_t name_len,
    const uint8_t *constants, size_t constants_len,
    uint64_t *out_function);
int32_t bm_device_new_pipeline(uint64_t device, uint64_t function, uint64_t *out_pipeline);
int32_t bm_library_new_pipeline_cache(uint64_t library, uint64_t *out_cache);
int32_t bm_pipeline_cache_get(uint64_t cache, const uint8_t *name, size_t name_len, uint64_t *out_pipeline);
uint64_t bm_pipeline_cache_count(uint64_t cache);
uint64_t bm_pipeline_max_threads(uint64_t pipeline);
uint64_t bm_pipeline_thread_execution_width(uint64_t pipeline);

// Compile options: language versions 0=3.0, 1=3.1, 2=3.2, 3=4.0, 4=4.1
uint64_t bm_compile_options_new(void);
void bm_compile_options_set_fast_math(uint64_t options, int32_t enabled);
int32_t bm_compile_options_set_language_version(uint64_t options, uint32_t version);

// Heaps
int32_t bm_device_new_heap(uint64_t device, uint64_t size, uint64_t *out_heap);
int32_t bm_device_new_heap_mode(uint64_t device, uint64_t size, uint32_t storage, uint64_t *out_heap);
uint64_t bm_heap_size(uint64_t heap);
uint64_t bm_heap_used_size(uint64_t heap);
uint64_t bm_heap_max_available_size(uint64_t heap);
int32_t bm_heap_new_buffer(uint64_t heap, uint64_t length, uint64_t *out_buffer);

// Buffers
uint64_t bm_buffer_length(uint64_t buffer);
int32_t bm_buffer_write(uint64_t buffer, uint64_t offset, const uint8_t *src, size_t len);
int32_t bm_buffer_read(uint64_t buffer, uint64_t offset, uint8_t *dst, size_t len);
int32_t bm_buffer_write_u16(uint64_t buffer, uint64_t elem_offset, const uint16_t *src, size_t count);
int32_t bm_buffer_read_u16(uint64_t buffer, uint64_t elem_offset, uint16_t *dst, size_t count);
int32_t bm_buffer_write_f32(uint64_t buffer, uint64_t elem_offset, const float *src, size_t count);
int32_t bm_buffer_read_f32(uint64_t buffer, uint64_t elem_offset, float *dst, size_t count);

// Textures (2D): format 0=RGBA8Unorm, 1=R32Float, 2=RGBA16Float, 3=RGBA32Float, 4=BGRA8Unorm, 5=R16Float, 6=RG16Float
int32_t bm_device_new_texture_2d(uint64_t device, uint64_t width, uint64_t height, uint32_t format, uint64_t *out_texture);
int32_t bm_device_new_texture_2d_mode(
    uint64_t device, uint64_t width, uint64_t height, uint32_t format, uint32_t storage, uint64_t *out_texture);
uint64_t bm_texture_width(uint64_t texture);
uint64_t bm_texture_height(uint64_t texture);
uint64_t bm_texture_byte_size(uint64_t texture);
uint32_t bm_texture_storage_mode(uint64_t texture);
int32_t bm_texture_replace_bytes(uint64_t texture, const uint8_t *src, size_t len);
int32_t bm_texture_read_bytes(uint64_t texture, uint8_t *dst, size_t len);
int32_t bm_encoder_set_texture(uint64_t encoder, uint64_t index, uint64_t texture);

// Samplers: filter 0=nearest 1=linear; address 0=clamp_to_edge 1=repeat 2=mirror
int32_t bm_device_new_sampler(uint64_t device, uint32_t filter, uint32_t address_mode, uint64_t *out_sampler);
int32_t bm_encoder_set_sampler(uint64_t encoder, uint64_t index, uint64_t sampler);

// Events
int32_t bm_device_new_event(uint64_t device, uint64_t *out_event);
int32_t bm_device_new_shared_event(uint64_t device, uint64_t *out_event);
uint64_t bm_shared_event_signaled_value(uint64_t event);
void bm_shared_event_set_signaled_value(uint64_t event, uint64_t value);
int32_t bm_shared_event_wait_until(uint64_t event, uint64_t value, uint64_t timeout_ms);
int32_t bm_cb_encode_signal_event(uint64_t cb, uint64_t event, uint64_t value);
int32_t bm_cb_encode_wait_event(uint64_t cb, uint64_t event, uint64_t value);

// Argument buffers: entries are 5 little-endian u32 values each:
//   kind (0=pointer, 1=texture, 2=sampler), access (0=read, 1=read_write, 2=write),
//   index, array_length (0 or 1 = non-array), texture_type (0=2D)
int32_t bm_device_new_argument_encoder(
    uint64_t device, const uint32_t *entries, size_t entries_bytes, uint64_t *out_encoder);
// `entries_bytes` is the byte length of the packed descriptor array (20 bytes per descriptor).
uint64_t bm_argument_encoder_encoded_length(uint64_t encoder);
uint64_t bm_argument_encoder_alignment(uint64_t encoder);
int32_t bm_argument_encoder_set_argument_buffer(uint64_t encoder, uint64_t buffer, uint64_t offset);
int32_t bm_argument_encoder_set_buffer(uint64_t encoder, uint64_t index, uint64_t buffer, uint64_t offset);
int32_t bm_argument_encoder_set_texture(uint64_t encoder, uint64_t index, uint64_t texture);
int32_t bm_argument_encoder_set_sampler(uint64_t encoder, uint64_t index, uint64_t sampler);
int32_t bm_encoder_set_argument_buffer(uint64_t encoder, uint64_t buffer, uint64_t offset, uint64_t index);

// Residency sets
int32_t bm_device_new_residency_set(uint64_t device, uint64_t *out_set);
int32_t bm_residency_set_add_buffer(uint64_t set, uint64_t buffer);
int32_t bm_residency_set_commit(uint64_t set);
int32_t bm_residency_set_request(uint64_t set);
int32_t bm_residency_set_end(uint64_t set);
uint64_t bm_residency_set_allocation_count(uint64_t set);
int32_t bm_queue_add_residency_set(uint64_t queue, uint64_t set);
int32_t bm_queue_remove_residency_set(uint64_t queue, uint64_t set);

// Command encoding
int32_t bm_queue_new_command_buffer(uint64_t queue, uint64_t *out_cb);
int32_t bm_queue_new_command_buffer_unretained(uint64_t queue, uint64_t *out_cb);
int32_t bm_queue_new_command_buffer_with_descriptor(uint64_t queue, int32_t retained, uint64_t *out_cb);
int32_t bm_cb_new_compute_encoder(uint64_t cb, uint64_t *out_encoder);
int32_t bm_cb_new_blit_encoder(uint64_t cb, uint64_t *out_blit);
int32_t bm_encoder_set_pipeline(uint64_t encoder, uint64_t pipeline);
// scope is one of BM_BARRIER_BUFFERS | BM_BARRIER_TEXTURES (nonzero, no other bits).
int32_t bm_encoder_memory_barrier(uint64_t encoder, uint32_t scope);
int32_t bm_encoder_set_buffer(uint64_t encoder, uint64_t index, uint64_t buffer, uint64_t offset);
// Consecutive slots; pairs is [buffer0, byte_offset0, ...], count in uint64_t words.
int32_t bm_encoder_set_buffers(uint64_t encoder, uint64_t first, const uint64_t *pairs, size_t count);
int32_t bm_encoder_set_bytes(uint64_t encoder, uint64_t index, const uint8_t *src, size_t len);
int32_t bm_encoder_set_u32s(uint64_t encoder, uint64_t index, const uint32_t *src, size_t count);
int32_t bm_encoder_set_u64s(uint64_t encoder, uint64_t index, const uint64_t *src, size_t count);
int32_t bm_encoder_dispatch(
    uint64_t encoder,
    uint64_t gx, uint64_t gy, uint64_t gz,
    uint64_t tx, uint64_t ty, uint64_t tz);
int32_t bm_encoder_dispatch_threads(
    uint64_t encoder,
    uint64_t gx, uint64_t gy, uint64_t gz,
    uint64_t tx, uint64_t ty, uint64_t tz);
int32_t bm_encoder_set_threadgroup_memory_length(uint64_t encoder, uint64_t index, uint64_t length);
int32_t bm_encoder_use_buffer(uint64_t encoder, uint64_t buffer, uint32_t usage);
int32_t bm_encoder_use_texture(uint64_t encoder, uint64_t texture, uint32_t usage);
int32_t bm_encoder_use_heap(uint64_t encoder, uint64_t heap);
int32_t bm_encoder_end(uint64_t encoder);

// Blit encoder
int32_t bm_blit_fill_buffer(uint64_t blit, uint64_t buffer, uint64_t offset, uint64_t length, uint8_t value);
int32_t bm_blit_copy_buffer(
    uint64_t blit, uint64_t src, uint64_t src_offset, uint64_t dst, uint64_t dst_offset, uint64_t length);
int32_t bm_blit_copy_buffer_to_texture(
    uint64_t blit, uint64_t buffer, uint64_t buffer_offset, uint64_t bytes_per_row, uint64_t bytes_per_image,
    uint64_t texture, uint64_t width, uint64_t height);
int32_t bm_blit_copy_texture_to_buffer(
    uint64_t blit, uint64_t texture, uint64_t buffer, uint64_t buffer_offset, uint64_t bytes_per_row,
    uint64_t bytes_per_image, uint64_t width, uint64_t height);
int32_t bm_blit_end(uint64_t blit);

// Debug labels, debug groups, signposts and kernel timing
int32_t bm_queue_set_label(uint64_t queue, const uint8_t *label, size_t len);
int32_t bm_cb_set_label(uint64_t cb, const uint8_t *label, size_t len);
int32_t bm_encoder_set_label(uint64_t encoder, const uint8_t *label, size_t len);
int32_t bm_encoder_insert_debug_signpost(uint64_t encoder, const uint8_t *label, size_t len);
int32_t bm_encoder_push_debug_group(uint64_t encoder, const uint8_t *label, size_t len);
int32_t bm_encoder_pop_debug_group(uint64_t encoder);
int32_t bm_cb_push_debug_group(uint64_t cb, const uint8_t *label, size_t len);
int32_t bm_cb_pop_debug_group(uint64_t cb);
uint64_t bm_cb_kernel_time_ns(uint64_t cb);

// Command buffer completion
int32_t bm_cb_commit(uint64_t cb);
int32_t bm_cb_wait(uint64_t cb);
int32_t bm_cb_wait_until_scheduled(uint64_t cb);
int32_t bm_cb_add_completed_counter(uint64_t cb, uint64_t counter_addr);
int32_t bm_cb_add_completed_buffer(uint64_t cb, uint64_t buffer);
int32_t bm_buffer_counter_value(uint64_t buffer, uint64_t *out_value);
int32_t bm_cb_status(uint64_t cb);
uint64_t bm_cb_gpu_time_ns(uint64_t cb);
uint64_t bm_cb_error(uint64_t cb, uint8_t *buf, size_t len);

// Capture
int32_t bm_capture_supported(void);
int32_t bm_device_start_capture(uint64_t device, const uint8_t *path, size_t path_len);
int32_t bm_stop_capture(void);

// Releases any handle returned by this library (device, queue, buffer, library, function, pipeline, cb, encoder,
// blit encoder, texture, sampler, heap, event, compile options, argument encoder, residency set).
void bm_release(uint64_t handle);

#ifdef __cplusplus
}
#endif
