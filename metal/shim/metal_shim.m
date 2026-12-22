// blood-metal Objective-C shim. Compiled with -fobjc-arc by the Blood package manifest.
// Handles are __bridge_retained object pointers; bm_release transfers ownership back to ARC.

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <dispatch/dispatch.h>

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "metal_shim.h"

static _Thread_local char bm_tls_error[1024] = {0};

static void bm_set_error(const char *msg) {
    if (msg == NULL || msg[0] == '\0') {
        bm_tls_error[0] = '\0';
        return;
    }
    size_t n = strlen(msg);
    if (n >= sizeof(bm_tls_error)) n = sizeof(bm_tls_error) - 1;
    memcpy(bm_tls_error, msg, n);
    bm_tls_error[n] = '\0';
}

static void bm_set_nserror(NSError *err, const char *fallback) {
    if (err != nil) {
        const char *desc = [[err localizedDescription] UTF8String];
        bm_set_error(desc != NULL ? desc : fallback);
    } else {
        bm_set_error(fallback);
    }
}

static uint64_t bm_keep(id obj) {
    if (obj == nil) return 0;
    return (uint64_t)(uintptr_t)(__bridge_retained void *)obj;
}

static size_t bm_copy_out(const char *src, uint8_t *buf, size_t len) {
    if (src == NULL) return 0;
    size_t n = strlen(src);
    if (buf != NULL && len > 0) {
        size_t c = n < len ? n : len;
        memcpy(buf, src, c);
    }
    return n;
}

uint64_t bm_last_error(uint8_t *buf, size_t len) {
    return bm_copy_out(bm_tls_error, buf, len);
}

int32_t bm_device_system_default(uint64_t *out_device) {
    if (out_device == NULL) {
        bm_set_error("bm_device_system_default: null out_device");
        return BM_ERR_INVALID;
    }
    *out_device = 0;
    @autoreleasepool {
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        if (dev == nil) {
            bm_set_error("no Metal device available");
            return BM_ERR_NO_DEVICE;
        }
        *out_device = bm_keep(dev);
    }
    return BM_OK;
}

uint64_t bm_device_name(uint64_t device, uint8_t *buf, size_t len) {
    @autoreleasepool {
        id<MTLDevice> dev = (__bridge id<MTLDevice>)(void *)(uintptr_t)device;
        if (dev == nil) return 0;
        return bm_copy_out([[dev name] UTF8String], buf, len);
    }
}

int32_t bm_device_has_unified_memory(uint64_t device) {
    id<MTLDevice> dev = (__bridge id<MTLDevice>)(void *)(uintptr_t)device;
    if (dev == nil) return -1;
    return [dev hasUnifiedMemory] ? 1 : 0;
}

uint64_t bm_device_recommended_working_set(uint64_t device) {
    id<MTLDevice> dev = (__bridge id<MTLDevice>)(void *)(uintptr_t)device;
    if (dev == nil) return 0;
    return (uint64_t)[dev recommendedMaxWorkingSetSize];
}

int32_t bm_device_supports_family(uint64_t device, uint32_t family) {
    id<MTLDevice> dev = (__bridge id<MTLDevice>)(void *)(uintptr_t)device;
    if (dev == nil) return -1;
    MTLGPUFamily f;
    switch (family) {
        case 0: f = MTLGPUFamilyApple1; break;
        case 1: f = MTLGPUFamilyApple2; break;
        case 2: f = MTLGPUFamilyApple3; break;
        case 3: f = MTLGPUFamilyApple4; break;
        case 4: f = MTLGPUFamilyApple5; break;
        case 5: f = MTLGPUFamilyApple6; break;
        case 6: f = MTLGPUFamilyApple7; break;
        case 7: f = MTLGPUFamilyApple8; break;
        case 8: f = MTLGPUFamilyApple9; break;
        case 9: f = MTLGPUFamilyApple10; break;
        case 10: f = MTLGPUFamilyApple11; break;
        case 11: f = MTLGPUFamilyMac2; break;
        case 12: f = MTLGPUFamilyCommon1; break;
        case 13: f = MTLGPUFamilyCommon2; break;
        case 14: f = MTLGPUFamilyCommon3; break;
        case 15: f = MTLGPUFamilyMetal3; break;
        case 16: f = MTLGPUFamilyMetal4; break;
        default:
            bm_set_error("unknown GPU family code");
            return -1;
    }
    return [dev supportsFamily:f] ? 1 : 0;
}

uint32_t bm_device_argument_buffer_tier(uint64_t device) {
    id<MTLDevice> dev = (__bridge id<MTLDevice>)(void *)(uintptr_t)device;
    if (dev == nil) return 0;
    return (uint32_t)[dev argumentBuffersSupport];
}

uint64_t bm_device_max_buffer_length(uint64_t device) {
    id<MTLDevice> dev = (__bridge id<MTLDevice>)(void *)(uintptr_t)device;
    if (dev == nil) return 0;
    return (uint64_t)[dev maxBufferLength];
}

uint64_t bm_device_current_allocated_size(uint64_t device) {
    id<MTLDevice> dev = (__bridge id<MTLDevice>)(void *)(uintptr_t)device;
    if (dev == nil) return 0;
    return (uint64_t)[dev currentAllocatedSize];
}

int32_t bm_device_supports_residency_sets(uint64_t device) {
    id<MTLDevice> dev = (__bridge id<MTLDevice>)(void *)(uintptr_t)device;
    if (dev == nil) return 0;
    return [dev respondsToSelector:@selector(newResidencySetWithDescriptor:error:)] ? 1 : 0;
}

static MTLResourceOptions bm_storage_options(uint32_t storage) {
    return storage == BM_STORAGE_PRIVATE ? MTLResourceStorageModePrivate : MTLResourceStorageModeShared;
}

int32_t bm_device_new_buffer_mode(uint64_t device, uint64_t length, uint32_t storage, uint64_t *out_buffer) {
    if (out_buffer == NULL) {
        bm_set_error("bm_device_new_buffer: null out_buffer");
        return BM_ERR_INVALID;
    }
    *out_buffer = 0;
    if (storage != BM_STORAGE_SHARED && storage != BM_STORAGE_PRIVATE) {
        bm_set_error("unsupported buffer storage mode");
        return BM_ERR_RANGE;
    }
    if (length == 0) length = 1; // Metal rejects zero-length allocations; 1 byte keeps the handle valid.
    @autoreleasepool {
        id<MTLDevice> dev = (__bridge id<MTLDevice>)(void *)(uintptr_t)device;
        if (dev == nil) {
            bm_set_error("invalid device handle");
            return BM_ERR_INVALID;
        }
        id<MTLBuffer> buf = [dev newBufferWithLength:(NSUInteger)length
                                              options:bm_storage_options(storage)];
        if (buf == nil) {
            bm_set_error("newBufferWithLength failed");
            return BM_ERR_API;
        }
        *out_buffer = bm_keep(buf);
    }
    return BM_OK;
}

int32_t bm_device_new_buffer(uint64_t device, uint64_t length, uint64_t *out_buffer) {
    return bm_device_new_buffer_mode(device, length, BM_STORAGE_SHARED, out_buffer);
}

int32_t bm_device_new_buffer_no_copy(uint64_t device, uint64_t ptr, uint64_t length, uint32_t storage, uint64_t *out_buffer) {
    if (out_buffer == NULL) {
        bm_set_error("bm_device_new_buffer_no_copy: null out_buffer");
        return BM_ERR_INVALID;
    }
    *out_buffer = 0;
    if (ptr == 0 || length == 0) {
        bm_set_error("no-copy buffer requires a non-null pointer and nonzero length");
        return BM_ERR_RANGE;
    }
    if (storage != BM_STORAGE_SHARED && storage != BM_STORAGE_PRIVATE) {
        bm_set_error("unsupported buffer storage mode");
        return BM_ERR_RANGE;
    }
    @autoreleasepool {
        id<MTLDevice> dev = (__bridge id<MTLDevice>)(void *)(uintptr_t)device;
        if (dev == nil) {
            bm_set_error("invalid device handle");
            return BM_ERR_INVALID;
        }
        void *raw = (void *)(uintptr_t)ptr;
        id<MTLBuffer> buf = [dev newBufferWithBytesNoCopy:raw
                                                   length:(NSUInteger)length
                                                  options:bm_storage_options(storage)
                                              deallocator:nil];
        if (buf == nil) {
            bm_set_error("newBufferWithBytesNoCopy failed (pointer/length alignment?)");
            return BM_ERR_API;
        }
        *out_buffer = bm_keep(buf);
    }
    return BM_OK;
}

uint32_t bm_buffer_storage_mode(uint64_t buffer) {
    id<MTLBuffer> buf = (__bridge id<MTLBuffer>)(void *)(uintptr_t)buffer;
    if (buf == nil) return 0xFFFFFFFFu;
    return [buf storageMode] == MTLStorageModePrivate ? BM_STORAGE_PRIVATE : BM_STORAGE_SHARED;
}

uint64_t bm_buffer_contents_ptr(uint64_t buffer) {
    id<MTLBuffer> buf = (__bridge id<MTLBuffer>)(void *)(uintptr_t)buffer;
    if (buf == nil) return 0;
    if ([buf storageMode] != MTLStorageModeShared) return 0;
    return (uint64_t)(uintptr_t)[buf contents];
}

int32_t bm_device_new_queue(uint64_t device, uint64_t *out_queue) {
    if (out_queue == NULL) {
        bm_set_error("bm_device_new_queue: null out_queue");
        return BM_ERR_INVALID;
    }
    *out_queue = 0;
    @autoreleasepool {
        id<MTLDevice> dev = (__bridge id<MTLDevice>)(void *)(uintptr_t)device;
        if (dev == nil) {
            bm_set_error("invalid device handle");
            return BM_ERR_INVALID;
        }
        id<MTLCommandQueue> q = [dev newCommandQueue];
        if (q == nil) {
            bm_set_error("newCommandQueue failed");
            return BM_ERR_API;
        }
        *out_queue = bm_keep(q);
    }
    return BM_OK;
}

int32_t bm_device_new_library(uint64_t device, const uint8_t *source, size_t source_len, uint64_t *out_library) {
    if (out_library == NULL) {
        bm_set_error("bm_device_new_library: null out_library");
        return BM_ERR_INVALID;
    }
    *out_library = 0;
    if (source == NULL) {
        bm_set_error("bm_device_new_library: null source");
        return BM_ERR_INVALID;
    }
    @autoreleasepool {
        id<MTLDevice> dev = (__bridge id<MTLDevice>)(void *)(uintptr_t)device;
        if (dev == nil) {
            bm_set_error("invalid device handle");
            return BM_ERR_INVALID;
        }
        NSString *src = [[NSString alloc] initWithBytes:source length:source_len encoding:NSUTF8StringEncoding];
        if (src == nil) {
            bm_set_error("shader source is not valid UTF-8");
            return BM_ERR_INVALID;
        }
        MTLCompileOptions *opts = [[MTLCompileOptions alloc] init];
        NSError *err = nil;
        id<MTLLibrary> lib = [dev newLibraryWithSource:src options:opts error:&err];
        if (lib == nil) {
            bm_set_nserror(err, "Metal shader compilation failed");
            return BM_ERR_COMPILE;
        }
        *out_library = bm_keep(lib);
    }
    return BM_OK;
}

int32_t bm_device_new_library_with_options(
    uint64_t device, const uint8_t *source, size_t source_len, uint64_t options, uint64_t *out_library) {
    if (out_library == NULL) {
        bm_set_error("bm_device_new_library_with_options: null out_library");
        return BM_ERR_INVALID;
    }
    *out_library = 0;
    if (source == NULL) {
        bm_set_error("bm_device_new_library_with_options: null source");
        return BM_ERR_INVALID;
    }
    @autoreleasepool {
        id<MTLDevice> dev = (__bridge id<MTLDevice>)(void *)(uintptr_t)device;
        if (dev == nil) {
            bm_set_error("invalid device handle");
            return BM_ERR_INVALID;
        }
        MTLCompileOptions *opts = (__bridge MTLCompileOptions *)(void *)(uintptr_t)options;
        if (opts == nil) {
            bm_set_error("invalid compile options handle");
            return BM_ERR_INVALID;
        }
        NSString *src = [[NSString alloc] initWithBytes:source length:source_len encoding:NSUTF8StringEncoding];
        if (src == nil) {
            bm_set_error("shader source is not valid UTF-8");
            return BM_ERR_INVALID;
        }
        NSError *err = nil;
        id<MTLLibrary> lib = [dev newLibraryWithSource:src options:opts error:&err];
        if (lib == nil) {
            bm_set_nserror(err, "Metal shader compilation failed");
            return BM_ERR_COMPILE;
        }
        *out_library = bm_keep(lib);
    }
    return BM_OK;
}

uint64_t bm_compile_options_new(void) {
    MTLCompileOptions *opts = [[MTLCompileOptions alloc] init];
    return bm_keep(opts);
}

void bm_compile_options_set_fast_math(uint64_t options, int32_t enabled) {
    MTLCompileOptions *opts = (__bridge MTLCompileOptions *)(void *)(uintptr_t)options;
    if (opts != nil) opts.mathMode = enabled ? MTLMathModeFast : MTLMathModeSafe;
}

int32_t bm_compile_options_set_language_version(uint64_t options, uint32_t version) {
    MTLCompileOptions *opts = (__bridge MTLCompileOptions *)(void *)(uintptr_t)options;
    if (opts == nil) {
        bm_set_error("invalid compile options handle");
        return BM_ERR_INVALID;
    }
    MTLLanguageVersion v;
    switch (version) {
        case 0: v = MTLLanguageVersion3_0; break;
        case 1: v = MTLLanguageVersion3_1; break;
        case 2: v = MTLLanguageVersion3_2; break;
        case 3:
            v = (MTLLanguageVersion)((4 << 16) + 0);
            break;
        case 4:
            v = (MTLLanguageVersion)((4 << 16) + 1);
            break;
        default:
            bm_set_error("unsupported Metal language version code");
            return BM_ERR_RANGE;
    }
    if (@available(macOS 26.0, *)) {
        opts.languageVersion = v;
        return BM_OK;
    }
    if (version >= 3) {
        bm_set_error("Metal 4.x language version requires macOS 26 or newer");
        return BM_ERR_UNSUPPORTED;
    }
    opts.languageVersion = v;
    return BM_OK;
}

int32_t bm_device_new_library_from_file(uint64_t device, const uint8_t *path, size_t path_len, uint64_t *out_library) {
    if (out_library == NULL) {
        bm_set_error("bm_device_new_library_from_file: null out_library");
        return BM_ERR_INVALID;
    }
    *out_library = 0;
    if (path == NULL || path_len == 0) {
        bm_set_error("bm_device_new_library_from_file: empty path");
        return BM_ERR_INVALID;
    }
    @autoreleasepool {
        id<MTLDevice> dev = (__bridge id<MTLDevice>)(void *)(uintptr_t)device;
        if (dev == nil) {
            bm_set_error("invalid device handle");
            return BM_ERR_INVALID;
        }
        NSString *p = [[NSString alloc] initWithBytes:path length:path_len encoding:NSUTF8StringEncoding];
        if (p == nil) {
            bm_set_error("library path is not valid UTF-8");
            return BM_ERR_INVALID;
        }
        NSError *err = nil;
        id<MTLLibrary> lib = [dev newLibraryWithURL:[NSURL fileURLWithPath:p] error:&err];
        if (lib == nil) {
            bm_set_nserror(err, "newLibraryWithURL failed");
            return BM_ERR_COMPILE;
        }
        *out_library = bm_keep(lib);
    }
    return BM_OK;
}

int32_t bm_device_new_library_from_bytes(uint64_t device, const uint8_t *data, size_t data_len, uint64_t *out_library) {
    if (out_library == NULL) {
        bm_set_error("bm_device_new_library_from_bytes: null out_library");
        return BM_ERR_INVALID;
    }
    *out_library = 0;
    if (data == NULL || data_len == 0) {
        bm_set_error("bm_device_new_library_from_bytes: empty data");
        return BM_ERR_INVALID;
    }
    @autoreleasepool {
        id<MTLDevice> dev = (__bridge id<MTLDevice>)(void *)(uintptr_t)device;
        if (dev == nil) {
            bm_set_error("invalid device handle");
            return BM_ERR_INVALID;
        }
        NSData *ns = [NSData dataWithBytes:data length:data_len];
        dispatch_data_t dd = dispatch_data_create(ns.bytes, ns.length, dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
            (void)ns; // keep the NSData copy alive until the dispatch data is released
        });
        NSError *err = nil;
        id<MTLLibrary> lib = [dev newLibraryWithData:dd error:&err];
        if (lib == nil) {
            bm_set_nserror(err, "newLibraryWithData failed");
            return BM_ERR_COMPILE;
        }
        *out_library = bm_keep(lib);
    }
    return BM_OK;
}

int32_t bm_library_new_function(uint64_t library, const uint8_t *name, size_t name_len, uint64_t *out_function) {
    if (out_function == NULL) {
        bm_set_error("bm_library_new_function: null out_function");
        return BM_ERR_INVALID;
    }
    *out_function = 0;
    if (name == NULL || name_len == 0) {
        bm_set_error("bm_library_new_function: empty function name");
        return BM_ERR_INVALID;
    }
    @autoreleasepool {
        id<MTLLibrary> lib = (__bridge id<MTLLibrary>)(void *)(uintptr_t)library;
        if (lib == nil) {
            bm_set_error("invalid library handle");
            return BM_ERR_INVALID;
        }
        NSString *fn_name = [[NSString alloc] initWithBytes:name length:name_len encoding:NSUTF8StringEncoding];
        if (fn_name == nil) {
            bm_set_error("function name is not valid UTF-8");
            return BM_ERR_INVALID;
        }
        id<MTLFunction> fn = [lib newFunctionWithName:fn_name];
        if (fn == nil) {
            bm_set_error("Metal function not found in library");
            return BM_ERR_API;
        }
        *out_function = bm_keep(fn);
    }
    return BM_OK;
}

static uint32_t bm_read_u32_le(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static uint64_t bm_read_u64_le(const uint8_t *p) {
    return (uint64_t)bm_read_u32_le(p) | ((uint64_t)bm_read_u32_le(p + 4) << 32);
}

int32_t bm_library_new_function_with_constants(
    uint64_t library,
    const uint8_t *name, size_t name_len,
    const uint8_t *constants, size_t constants_len,
    uint64_t *out_function) {
    if (out_function == NULL) {
        bm_set_error("bm_library_new_function_with_constants: null out_function");
        return BM_ERR_INVALID;
    }
    *out_function = 0;
    if (name == NULL || name_len == 0) {
        bm_set_error("bm_library_new_function_with_constants: empty function name");
        return BM_ERR_INVALID;
    }
    if (constants == NULL && constants_len != 0) {
        bm_set_error("bm_library_new_function_with_constants: null constants");
        return BM_ERR_INVALID;
    }
    if (constants_len % 16 != 0) {
        bm_set_error("function constant records must be 16 bytes each");
        return BM_ERR_INVALID;
    }
    @autoreleasepool {
        id<MTLLibrary> lib = (__bridge id<MTLLibrary>)(void *)(uintptr_t)library;
        if (lib == nil) {
            bm_set_error("invalid library handle");
            return BM_ERR_INVALID;
        }
        NSString *fn_name = [[NSString alloc] initWithBytes:name length:name_len encoding:NSUTF8StringEncoding];
        if (fn_name == nil) {
            bm_set_error("function name is not valid UTF-8");
            return BM_ERR_INVALID;
        }
        if (![[lib functionNames] containsObject:fn_name]) {
            bm_set_error("Metal function not found in library");
            return BM_ERR_API;
        }
        id<MTLFunction> base = [lib newFunctionWithName:fn_name];
        if (base == nil) {
            bm_set_error("Metal function not found in library");
            return BM_ERR_API;
        }
        NSDictionary<NSString *, MTLFunctionConstant *> *declared = [base functionConstantsDictionary];
        NSMutableDictionary<NSNumber *, MTLFunctionConstant *> *byIndex =
            [NSMutableDictionary dictionaryWithCapacity:declared.count];
        for (NSString *constantName in declared) {
            MTLFunctionConstant *constant = declared[constantName];
            if (constant.index < 65536u) {
                byIndex[@(constant.index)] = constant;
            }
        }
        size_t count = constants_len / 16;
        if (count > 65536u) {
            bm_set_error("too many function constant records");
            return BM_ERR_RANGE;
        }
        // Validate every record against reflection before applying any value.
        NSMutableSet<NSNumber *> *seen = [NSMutableSet set];
        for (size_t i = 0; i < count; ++i) {
            const uint8_t *rec = constants + i * 16;
            uint32_t index = bm_read_u32_le(rec);
            uint32_t kind = bm_read_u32_le(rec + 4);
            uint64_t raw = bm_read_u64_le(rec + 8);
            if (kind > BM_FUNCTION_CONSTANT_FLOAT) {
                bm_set_error("unknown function constant type code");
                return BM_ERR_INVALID;
            }
            if (raw > UINT32_MAX) {
                bm_set_error("function constant value must fit in 32 bits");
                return BM_ERR_RANGE;
            }
            uint32_t lo = (uint32_t)raw;
            if (kind == BM_FUNCTION_CONSTANT_BOOL && lo > 1u) {
                bm_set_error("bool function constant value must be 0 or 1");
                return BM_ERR_RANGE;
            }
            if (index >= 65536u) {
                bm_set_error("function constant index must be < 65536");
                return BM_ERR_RANGE;
            }
            NSNumber *key = @((NSUInteger)index);
            if ([seen containsObject:key]) {
                bm_set_error("duplicate function constant index");
                return BM_ERR_INVALID;
            }
            [seen addObject:key];
            MTLFunctionConstant *decl = byIndex[key];
            if (decl == nil) {
                bm_set_error("unknown function constant index");
                return BM_ERR_INVALID;
            }
            MTLDataType expected = MTLDataTypeBool;
            switch (kind) {
                case BM_FUNCTION_CONSTANT_BOOL: expected = MTLDataTypeBool; break;
                case BM_FUNCTION_CONSTANT_UINT: expected = MTLDataTypeUInt; break;
                case BM_FUNCTION_CONSTANT_INT: expected = MTLDataTypeInt; break;
                case BM_FUNCTION_CONSTANT_FLOAT: expected = MTLDataTypeFloat; break;
            }
            if (decl.type != expected) {
                if (decl.type == MTLDataTypeBool || decl.type == MTLDataTypeUInt ||
                    decl.type == MTLDataTypeInt || decl.type == MTLDataTypeFloat) {
                    bm_set_error("function constant type mismatch");
                } else {
                    bm_set_error("unsupported function constant type");
                }
                return BM_ERR_INVALID;
            }
        }
        MTLFunctionConstantValues *values = [[MTLFunctionConstantValues alloc] init];
        for (size_t i = 0; i < count; ++i) {
            const uint8_t *rec = constants + i * 16;
            uint32_t index = bm_read_u32_le(rec);
            uint32_t kind = bm_read_u32_le(rec + 4);
            uint32_t lo = (uint32_t)bm_read_u64_le(rec + 8);
            switch (kind) {
                case BM_FUNCTION_CONSTANT_BOOL: {
                    bool v = lo != 0;
                    [values setConstantValue:&v type:MTLDataTypeBool atIndex:(NSUInteger)index];
                    break;
                }
                case BM_FUNCTION_CONSTANT_UINT: {
                    uint32_t v = lo;
                    [values setConstantValue:&v type:MTLDataTypeUInt atIndex:(NSUInteger)index];
                    break;
                }
                case BM_FUNCTION_CONSTANT_INT: {
                    int32_t v = (int32_t)lo;
                    [values setConstantValue:&v type:MTLDataTypeInt atIndex:(NSUInteger)index];
                    break;
                }
                case BM_FUNCTION_CONSTANT_FLOAT: {
                    float v = 0.0f;
                    memcpy(&v, &lo, sizeof v);
                    [values setConstantValue:&v type:MTLDataTypeFloat atIndex:(NSUInteger)index];
                    break;
                }
            }
        }
        NSError *err = nil;
        id<MTLFunction> fn = [lib newFunctionWithName:fn_name constantValues:values error:&err];
        if (fn == nil) {
            bm_set_nserror(err, "newFunctionWithName:constantValues:error: failed");
            return BM_ERR_COMPILE;
        }
        *out_function = bm_keep(fn);
    }
    return BM_OK;
}

int32_t bm_device_new_pipeline(uint64_t device, uint64_t function, uint64_t *out_pipeline) {
    if (out_pipeline == NULL) {
        bm_set_error("bm_device_new_pipeline: null out_pipeline");
        return BM_ERR_INVALID;
    }
    *out_pipeline = 0;
    @autoreleasepool {
        id<MTLDevice> dev = (__bridge id<MTLDevice>)(void *)(uintptr_t)device;
        id<MTLFunction> fn = (__bridge id<MTLFunction>)(void *)(uintptr_t)function;
        if (dev == nil || fn == nil) {
            bm_set_error("invalid device or function handle");
            return BM_ERR_INVALID;
        }
        NSError *err = nil;
        id<MTLComputePipelineState> pipe = [dev newComputePipelineStateWithFunction:fn error:&err];
        if (pipe == nil) {
            bm_set_nserror(err, "newComputePipelineStateWithFunction failed");
            return BM_ERR_COMPILE;
        }
        *out_pipeline = bm_keep(pipe);
    }
    return BM_OK;
}

// An explicit cache isolates libraries with identically named functions. It
// owns the library and one reference per compiled pipeline until release.
@interface BMPipelineCache : NSObject
@property(nonatomic, strong) id<MTLLibrary> library;
@property(nonatomic, strong) NSMutableDictionary<NSString *, id<MTLComputePipelineState>> *states;
@end
@implementation BMPipelineCache
@end

int32_t bm_library_new_pipeline_cache(uint64_t library, uint64_t *out_cache) {
    if (!out_cache) {
        bm_set_error("bm_library_new_pipeline_cache: null out_cache");
        return BM_ERR_INVALID;
    }
    *out_cache = 0;
    if (!library) {
        bm_set_error("invalid library handle");
        return BM_ERR_INVALID;
    }
    @autoreleasepool {
        BMPipelineCache *cache = [BMPipelineCache new];
        cache.library = (__bridge id<MTLLibrary>)(void *)(uintptr_t)library;
        cache.states = [NSMutableDictionary new];
        *out_cache = bm_keep(cache);
    }
    return BM_OK;
}

int32_t bm_pipeline_cache_get(uint64_t handle, const uint8_t *name, size_t name_len, uint64_t *out_pipeline) {
    if (!out_pipeline) {
        bm_set_error("bm_pipeline_cache_get: null out_pipeline");
        return BM_ERR_INVALID;
    }
    *out_pipeline = 0;
    if (!handle || !name || !name_len) {
        bm_set_error("invalid pipeline cache or empty function name");
        return BM_ERR_INVALID;
    }
    @autoreleasepool {
        BMPipelineCache *cache = (__bridge BMPipelineCache *)(void *)(uintptr_t)handle;
        NSString *key = [[NSString alloc] initWithBytes:name length:name_len encoding:NSUTF8StringEncoding];
        if (!key) {
            bm_set_error("function name is not valid UTF-8");
            return BM_ERR_INVALID;
        }
        @synchronized(cache) {
            id<MTLComputePipelineState> state = cache.states[key];
            if (!state) {
                id<MTLFunction> fn = [cache.library newFunctionWithName:key];
                if (!fn) {
                    bm_set_error("Metal function not found in library");
                    return BM_ERR_API;
                }
                NSError *err = nil;
                state = [cache.library.device newComputePipelineStateWithFunction:fn error:&err];
                if (!state) {
                    bm_set_nserror(err, "newComputePipelineStateWithFunction failed");
                    return BM_ERR_COMPILE;
                }
                cache.states[key] = state;
            }
            *out_pipeline = bm_keep(state);
        }
    }
    return BM_OK;
}

uint64_t bm_pipeline_cache_count(uint64_t handle) {
    BMPipelineCache *cache = (__bridge BMPipelineCache *)(void *)(uintptr_t)handle;
    @synchronized(cache) {
        return cache.states.count;
    }
}

uint64_t bm_pipeline_max_threads(uint64_t pipeline) {
    id<MTLComputePipelineState> pipe = (__bridge id<MTLComputePipelineState>)(void *)(uintptr_t)pipeline;
    if (pipe == nil) return 0;
    return (uint64_t)[pipe maxTotalThreadsPerThreadgroup];
}

uint64_t bm_pipeline_thread_execution_width(uint64_t pipeline) {
    id<MTLComputePipelineState> pipe = (__bridge id<MTLComputePipelineState>)(void *)(uintptr_t)pipeline;
    if (pipe == nil) return 0;
    return (uint64_t)[pipe threadExecutionWidth];
}

uint64_t bm_buffer_length(uint64_t buffer) {
    id<MTLBuffer> buf = (__bridge id<MTLBuffer>)(void *)(uintptr_t)buffer;
    if (buf == nil) return 0;
    return (uint64_t)[buf length];
}

static int32_t bm_buffer_check(uint64_t buffer, uint64_t offset, size_t len, id<MTLBuffer> *out_buf) {
    id<MTLBuffer> buf = (__bridge id<MTLBuffer>)(void *)(uintptr_t)buffer;
    if (buf == nil) {
        bm_set_error("invalid buffer handle");
        return BM_ERR_INVALID;
    }
    if ([buf storageMode] != MTLStorageModeShared) {
        bm_set_error("buffer storage is private; CPU access unavailable");
        return BM_ERR_API;
    }
    uint64_t total = (uint64_t)[buf length];
    if (offset > total || len > total - offset) {
        bm_set_error("buffer access out of range");
        return BM_ERR_RANGE;
    }
    if ((uint8_t *)[buf contents] == NULL) {
        bm_set_error("buffer has no CPU-visible contents");
        return BM_ERR_API;
    }
    *out_buf = buf;
    return BM_OK;
}

int32_t bm_buffer_write(uint64_t buffer, uint64_t offset, const uint8_t *src, size_t len) {
    if (len == 0) return BM_OK;
    if (src == NULL) {
        bm_set_error("bm_buffer_write: null source");
        return BM_ERR_INVALID;
    }
    @autoreleasepool {
        id<MTLBuffer> buf = nil;
        int32_t rc = bm_buffer_check(buffer, offset, len, &buf);
        if (rc != BM_OK) return rc;
        memcpy((uint8_t *)[buf contents] + offset, src, len);
    }
    return BM_OK;
}

int32_t bm_buffer_read(uint64_t buffer, uint64_t offset, uint8_t *dst, size_t len) {
    if (len == 0) return BM_OK;
    if (dst == NULL) {
        bm_set_error("bm_buffer_read: null destination");
        return BM_ERR_INVALID;
    }
    @autoreleasepool {
        id<MTLBuffer> buf = nil;
        int32_t rc = bm_buffer_check(buffer, offset, len, &buf);
        if (rc != BM_OK) return rc;
        memcpy(dst, (const uint8_t *)[buf contents] + offset, len);
    }
    return BM_OK;
}

int32_t bm_buffer_write_u16(uint64_t buffer, uint64_t elem_offset, const uint16_t *src, size_t count) {
    if (elem_offset > UINT64_MAX / sizeof(*src) || count > SIZE_MAX / sizeof(*src)) {
        bm_set_error("bm_buffer_write_u16: element offset or count overflow");
        return BM_ERR_RANGE;
    }
    return bm_buffer_write(buffer, elem_offset * sizeof(*src), (const uint8_t *)src, count * sizeof(*src));
}

int32_t bm_buffer_read_u16(uint64_t buffer, uint64_t elem_offset, uint16_t *dst, size_t count) {
    if (elem_offset > UINT64_MAX / sizeof(*dst) || count > SIZE_MAX / sizeof(*dst)) {
        bm_set_error("bm_buffer_read_u16: element offset or count overflow");
        return BM_ERR_RANGE;
    }
    return bm_buffer_read(buffer, elem_offset * sizeof(*dst), (uint8_t *)dst, count * sizeof(*dst));
}

int32_t bm_buffer_write_f32(uint64_t buffer, uint64_t elem_offset, const float *src, size_t count) {
    if (elem_offset > (UINT64_MAX / sizeof(float))) {
        bm_set_error("bm_buffer_write_f32: element offset overflow");
        return BM_ERR_RANGE;
    }
    if (count > (SIZE_MAX / sizeof(float))) {
        bm_set_error("bm_buffer_write_f32: count overflow");
        return BM_ERR_RANGE;
    }
    return bm_buffer_write(buffer, elem_offset * sizeof(float), (const uint8_t *)src, count * sizeof(float));
}

int32_t bm_buffer_read_f32(uint64_t buffer, uint64_t elem_offset, float *dst, size_t count) {
    if (elem_offset > (UINT64_MAX / sizeof(float))) {
        bm_set_error("bm_buffer_read_f32: element offset overflow");
        return BM_ERR_RANGE;
    }
    if (count > (SIZE_MAX / sizeof(float))) {
        bm_set_error("bm_buffer_read_f32: count overflow");
        return BM_ERR_RANGE;
    }
    return bm_buffer_read(buffer, elem_offset * sizeof(float), (uint8_t *)dst, count * sizeof(float));
}

int32_t bm_queue_new_command_buffer(uint64_t queue, uint64_t *out_cb) {
    if (out_cb == NULL) {
        bm_set_error("bm_queue_new_command_buffer: null out_cb");
        return BM_ERR_INVALID;
    }
    *out_cb = 0;
    @autoreleasepool {
        id<MTLCommandQueue> q = (__bridge id<MTLCommandQueue>)(void *)(uintptr_t)queue;
        if (q == nil) {
            bm_set_error("invalid queue handle");
            return BM_ERR_INVALID;
        }
        id<MTLCommandBuffer> cb = [q commandBuffer];
        if (cb == nil) {
            bm_set_error("commandBuffer failed");
            return BM_ERR_API;
        }
        *out_cb = bm_keep(cb);
    }
    return BM_OK;
}

int32_t bm_queue_new_command_buffer_unretained(uint64_t queue, uint64_t *out_cb) {
    if (out_cb == NULL) {
        bm_set_error("bm_queue_new_command_buffer_unretained: null out_cb");
        return BM_ERR_INVALID;
    }
    *out_cb = 0;
    @autoreleasepool {
        id<MTLCommandQueue> q = (__bridge id<MTLCommandQueue>)(void *)(uintptr_t)queue;
        if (q == nil) {
            bm_set_error("invalid queue handle");
            return BM_ERR_INVALID;
        }
        id<MTLCommandBuffer> cb = [q commandBufferWithUnretainedReferences];
        if (cb == nil) {
            bm_set_error("commandBufferWithUnretainedReferences failed");
            return BM_ERR_API;
        }
        *out_cb = bm_keep(cb);
    }
    return BM_OK;
}

int32_t bm_queue_new_command_buffer_with_descriptor(uint64_t queue, int32_t retained, uint64_t *out_cb) {
    if (out_cb == NULL) {
        bm_set_error("bm_queue_new_command_buffer_with_descriptor: null out_cb");
        return BM_ERR_INVALID;
    }
    *out_cb = 0;
    @autoreleasepool {
        id<MTLCommandQueue> q = (__bridge id<MTLCommandQueue>)(void *)(uintptr_t)queue;
        if (q == nil) {
            bm_set_error("invalid queue handle");
            return BM_ERR_INVALID;
        }
        MTLCommandBufferDescriptor *desc = [[MTLCommandBufferDescriptor alloc] init];
        desc.retainedReferences = retained ? YES : NO;
        id<MTLCommandBuffer> cb = [q commandBufferWithDescriptor:desc];
        if (cb == nil) {
            bm_set_error("commandBufferWithDescriptor failed");
            return BM_ERR_API;
        }
        *out_cb = bm_keep(cb);
    }
    return BM_OK;
}

int32_t bm_cb_new_blit_encoder(uint64_t cb, uint64_t *out_blit) {
    if (out_blit == NULL) {
        bm_set_error("bm_cb_new_blit_encoder: null out_blit");
        return BM_ERR_INVALID;
    }
    *out_blit = 0;
    @autoreleasepool {
        id<MTLCommandBuffer> cmd = (__bridge id<MTLCommandBuffer>)(void *)(uintptr_t)cb;
        if (cmd == nil) {
            bm_set_error("invalid command buffer handle");
            return BM_ERR_INVALID;
        }
        id<MTLBlitCommandEncoder> blit = [cmd blitCommandEncoder];
        if (blit == nil) {
            bm_set_error("blitCommandEncoder failed");
            return BM_ERR_API;
        }
        *out_blit = bm_keep(blit);
    }
    return BM_OK;
}

int32_t bm_cb_new_compute_encoder(uint64_t cb, uint64_t *out_encoder) {
    if (out_encoder == NULL) {
        bm_set_error("bm_cb_new_compute_encoder: null out_encoder");
        return BM_ERR_INVALID;
    }
    *out_encoder = 0;
    @autoreleasepool {
        id<MTLCommandBuffer> cmd = (__bridge id<MTLCommandBuffer>)(void *)(uintptr_t)cb;
        if (cmd == nil) {
            bm_set_error("invalid command buffer handle");
            return BM_ERR_INVALID;
        }
        id<MTLComputeCommandEncoder> enc = [cmd computeCommandEncoder];
        if (enc == nil) {
            bm_set_error("computeCommandEncoder failed");
            return BM_ERR_API;
        }
        *out_encoder = bm_keep(enc);
    }
    return BM_OK;
}

int32_t bm_encoder_set_pipeline(uint64_t encoder, uint64_t pipeline) {
    @autoreleasepool {
        id<MTLComputeCommandEncoder> enc = (__bridge id<MTLComputeCommandEncoder>)(void *)(uintptr_t)encoder;
        id<MTLComputePipelineState> pipe = (__bridge id<MTLComputePipelineState>)(void *)(uintptr_t)pipeline;
        if (enc == nil || pipe == nil) {
            bm_set_error("invalid encoder or pipeline handle");
            return BM_ERR_INVALID;
        }
        [enc setComputePipelineState:pipe];
    }
    return BM_OK;
}

int32_t bm_encoder_memory_barrier(uint64_t encoder, uint32_t scope) {
    if (scope == 0 || (scope & ~(uint32_t)(BM_BARRIER_BUFFERS | BM_BARRIER_TEXTURES)) != 0) {
        bm_set_error("barrier scope must be buffers (1), textures (2), or both (3)");
        return BM_ERR_RANGE;
    }
    @autoreleasepool {
        id<MTLComputeCommandEncoder> enc = (__bridge id<MTLComputeCommandEncoder>)(void *)(uintptr_t)encoder;
        if (enc == nil) {
            bm_set_error("invalid encoder handle");
            return BM_ERR_INVALID;
        }
        if (@available(macOS 10.14, *)) {
            [enc memoryBarrierWithScope:(MTLBarrierScope)scope];
        } else {
            bm_set_error("compute memory barriers require macOS 10.14 or newer");
            return BM_ERR_UNSUPPORTED;
        }
    }
    return BM_OK;
}

int32_t bm_encoder_set_buffer(uint64_t encoder, uint64_t index, uint64_t buffer, uint64_t offset) {
    @autoreleasepool {
        id<MTLComputeCommandEncoder> enc = (__bridge id<MTLComputeCommandEncoder>)(void *)(uintptr_t)encoder;
        id<MTLBuffer> buf = (__bridge id<MTLBuffer>)(void *)(uintptr_t)buffer;
        if (enc == nil || buf == nil) {
            bm_set_error("invalid encoder or buffer handle");
            return BM_ERR_INVALID;
        }
        if (index >= 31) {
            bm_set_error("buffer index must be < 31");
            return BM_ERR_RANGE;
        }
        if (offset > (uint64_t)[buf length]) {
            bm_set_error("buffer offset out of range");
            return BM_ERR_RANGE;
        }
        [enc setBuffer:buf offset:(NSUInteger)offset atIndex:(NSUInteger)index];
    }
    return BM_OK;
}

int32_t bm_encoder_set_buffers(uint64_t encoder, uint64_t first, const uint64_t *pairs, size_t count) {
    if (!count || count % 2 || first >= 31 || count / 2 > 31 - first) {
        bm_set_error("expected buffer/offset pairs within slots 0..30");
        return BM_ERR_RANGE;
    }
    if (!encoder || !pairs) {
        bm_set_error("invalid encoder or null bindings");
        return BM_ERR_INVALID;
    }
    @autoreleasepool {
        id<MTLComputeCommandEncoder> enc = (__bridge id<MTLComputeCommandEncoder>)(void *)(uintptr_t)encoder;
        // Borrow live handles for this synchronous call. Validate the entire
        // range before changing any slot, without retaining each buffer.
        __unsafe_unretained id<MTLBuffer> buffers[31];
        NSUInteger offsets[31];
        for (size_t i = 0; i < count / 2; ++i) {
            buffers[i] = (__bridge id<MTLBuffer>)(void *)(uintptr_t)pairs[2 * i];
            offsets[i] = pairs[2 * i + 1];
            if (!buffers[i]) {
                bm_set_error("invalid buffer handle");
                return BM_ERR_INVALID;
            }
            if (offsets[i] >= buffers[i].length) {
                bm_set_error("buffer offset out of range");
                return BM_ERR_RANGE;
            }
        }
        [enc setBuffers:buffers offsets:offsets withRange:NSMakeRange(first, count / 2)];
    }
    return BM_OK;
}

int32_t bm_encoder_set_bytes(uint64_t encoder, uint64_t index, const uint8_t *src, size_t len) {
    if (src == NULL && len > 0) {
        bm_set_error("bm_encoder_set_bytes: null source");
        return BM_ERR_INVALID;
    }
    if (len > 4096) {
        bm_set_error("setBytes supports at most 4096 bytes");
        return BM_ERR_RANGE;
    }
    @autoreleasepool {
        id<MTLComputeCommandEncoder> enc = (__bridge id<MTLComputeCommandEncoder>)(void *)(uintptr_t)encoder;
        if (enc == nil) {
            bm_set_error("invalid encoder handle");
            return BM_ERR_INVALID;
        }
        if (index >= 31) {
            bm_set_error("buffer index must be < 31");
            return BM_ERR_RANGE;
        }
        [enc setBytes:src length:len atIndex:(NSUInteger)index];
    }
    return BM_OK;
}

int32_t bm_encoder_set_u32s(uint64_t encoder, uint64_t index, const uint32_t *src, size_t count) {
    if (!count || count > 4096 / sizeof(*src)) {
        bm_set_error("set_u32s requires 1..1024 elements");
        return BM_ERR_RANGE;
    }
    return bm_encoder_set_bytes(encoder, index, (const uint8_t *)src, count * sizeof(*src));
}

int32_t bm_encoder_set_u64s(uint64_t encoder, uint64_t index, const uint64_t *src, size_t count) {
    if (!count || count > 4096 / sizeof(*src)) {
        bm_set_error("set_u64s requires 1..512 elements");
        return BM_ERR_RANGE;
    }
    return bm_encoder_set_bytes(encoder, index, (const uint8_t *)src, count * sizeof(*src));
}

int32_t bm_encoder_dispatch(
    uint64_t encoder,
    uint64_t gx, uint64_t gy, uint64_t gz,
    uint64_t tx, uint64_t ty, uint64_t tz) {
    if (gx == 0 || gy == 0 || gz == 0 || tx == 0 || ty == 0 || tz == 0) {
        bm_set_error("threadgroup and grid dimensions must be nonzero");
        return BM_ERR_RANGE;
    }
    @autoreleasepool {
        id<MTLComputeCommandEncoder> enc = (__bridge id<MTLComputeCommandEncoder>)(void *)(uintptr_t)encoder;
        if (enc == nil) {
            bm_set_error("invalid encoder handle");
            return BM_ERR_INVALID;
        }
        MTLSize groups = { (NSUInteger)gx, (NSUInteger)gy, (NSUInteger)gz };
        MTLSize threads = { (NSUInteger)tx, (NSUInteger)ty, (NSUInteger)tz };
        [enc dispatchThreadgroups:groups threadsPerThreadgroup:threads];
    }
    return BM_OK;
}

int32_t bm_encoder_end(uint64_t encoder) {
    @autoreleasepool {
        id<MTLComputeCommandEncoder> enc = (__bridge id<MTLComputeCommandEncoder>)(void *)(uintptr_t)encoder;
        if (enc == nil) {
            bm_set_error("invalid encoder handle");
            return BM_ERR_INVALID;
        }
        [enc endEncoding];
    }
    return BM_OK;
}

int32_t bm_cb_commit(uint64_t cb) {
    @autoreleasepool {
        id<MTLCommandBuffer> cmd = (__bridge id<MTLCommandBuffer>)(void *)(uintptr_t)cb;
        if (cmd == nil) {
            bm_set_error("invalid command buffer handle");
            return BM_ERR_INVALID;
        }
        [cmd commit];
    }
    return BM_OK;
}

int32_t bm_cb_status(uint64_t cb) {
    id<MTLCommandBuffer> cmd = (__bridge id<MTLCommandBuffer>)(void *)(uintptr_t)cb;
    if (cmd == nil) return -1;
    return (int32_t)[cmd status];
}

uint64_t bm_cb_gpu_time_ns(uint64_t cb) {
    id<MTLCommandBuffer> cmd = (__bridge id<MTLCommandBuffer>)(void *)(uintptr_t)cb;
    if (cmd == nil) return 0;
    CFTimeInterval start = [cmd GPUStartTime];
    CFTimeInterval end = [cmd GPUEndTime];
    if (start <= 0.0 || end <= start) return 0;
    return (uint64_t)((end - start) * 1.0e9);
}

uint64_t bm_cb_error(uint64_t cb, uint8_t *buf, size_t len) {
    @autoreleasepool {
        id<MTLCommandBuffer> cmd = (__bridge id<MTLCommandBuffer>)(void *)(uintptr_t)cb;
        if (cmd == nil) return 0;
        NSError *err = [cmd error];
        if (err == nil) return 0;
        return bm_copy_out([[err localizedDescription] UTF8String], buf, len);
    }
}

int32_t bm_cb_wait(uint64_t cb) {
    @autoreleasepool {
        id<MTLCommandBuffer> cmd = (__bridge id<MTLCommandBuffer>)(void *)(uintptr_t)cb;
        if (cmd == nil) {
            bm_set_error("invalid command buffer handle");
            return BM_ERR_INVALID;
        }
        [cmd waitUntilCompleted];
        MTLCommandBufferStatus st = [cmd status];
        if (st != MTLCommandBufferStatusCompleted) {
            NSError *err = [cmd error];
            bm_set_nserror(err, st == MTLCommandBufferStatusError ? "command buffer failed" : "command buffer did not complete");
            return BM_ERR_COMMAND;
        }
    }
    return BM_OK;
}

int32_t bm_device_new_heap_mode(uint64_t device, uint64_t size, uint32_t storage, uint64_t *out_heap) {
    if (out_heap == NULL) {
        bm_set_error("bm_device_new_heap: null out_heap");
        return BM_ERR_INVALID;
    }
    *out_heap = 0;
    if (size == 0) {
        bm_set_error("heap size must be nonzero");
        return BM_ERR_RANGE;
    }
    if (storage != BM_STORAGE_SHARED && storage != BM_STORAGE_PRIVATE) {
        bm_set_error("unsupported heap storage mode");
        return BM_ERR_RANGE;
    }
    @autoreleasepool {
        id<MTLDevice> dev = (__bridge id<MTLDevice>)(void *)(uintptr_t)device;
        if (dev == nil) {
            bm_set_error("invalid device handle");
            return BM_ERR_INVALID;
        }
        MTLHeapDescriptor *desc = [[MTLHeapDescriptor alloc] init];
        desc.size = (NSUInteger)size;
        desc.storageMode = storage == BM_STORAGE_PRIVATE ? MTLStorageModePrivate : MTLStorageModeShared;
        id<MTLHeap> heap = [dev newHeapWithDescriptor:desc];
        if (heap == nil) {
            bm_set_error("newHeapWithDescriptor failed");
            return BM_ERR_API;
        }
        *out_heap = bm_keep(heap);
    }
    return BM_OK;
}

int32_t bm_device_new_heap(uint64_t device, uint64_t size, uint64_t *out_heap) {
    return bm_device_new_heap_mode(device, size, BM_STORAGE_SHARED, out_heap);
}

uint64_t bm_heap_size(uint64_t heap) {
    id<MTLHeap> h = (__bridge id<MTLHeap>)(void *)(uintptr_t)heap;
    if (h == nil) return 0;
    return (uint64_t)[h size];
}

uint64_t bm_heap_used_size(uint64_t heap) {
    id<MTLHeap> h = (__bridge id<MTLHeap>)(void *)(uintptr_t)heap;
    if (h == nil) return 0;
    return (uint64_t)[h usedSize];
}

uint64_t bm_heap_max_available_size(uint64_t heap) {
    id<MTLHeap> h = (__bridge id<MTLHeap>)(void *)(uintptr_t)heap;
    if (h == nil) return 0;
    return (uint64_t)[h maxAvailableSizeWithAlignment:16];
}

int32_t bm_heap_new_buffer(uint64_t heap, uint64_t length, uint64_t *out_buffer) {
    if (out_buffer == NULL) {
        bm_set_error("bm_heap_new_buffer: null out_buffer");
        return BM_ERR_INVALID;
    }
    *out_buffer = 0;
    if (length == 0) length = 1;
    @autoreleasepool {
        id<MTLHeap> h = (__bridge id<MTLHeap>)(void *)(uintptr_t)heap;
        if (h == nil) {
            bm_set_error("invalid heap handle");
            return BM_ERR_INVALID;
        }
        MTLResourceOptions opts = [h storageMode] == MTLStorageModePrivate ? MTLResourceStorageModePrivate
                                                                               : MTLResourceStorageModeShared;
        id<MTLBuffer> buf = [h newBufferWithLength:(NSUInteger)length options:opts];
        if (buf == nil) {
            bm_set_error("heap buffer allocation failed (heap full?)");
            return BM_ERR_API;
        }
        *out_buffer = bm_keep(buf);
    }
    return BM_OK;
}

static BOOL bm_pixel_format_from_code(uint32_t format, MTLPixelFormat *out) {
    switch (format) {
        case 0: *out = MTLPixelFormatRGBA8Unorm; return YES;
        case 1: *out = MTLPixelFormatR32Float; return YES;
        case 2: *out = MTLPixelFormatRGBA16Float; return YES;
        case 3: *out = MTLPixelFormatRGBA32Float; return YES;
        case 4: *out = MTLPixelFormatBGRA8Unorm; return YES;
        case 5: *out = MTLPixelFormatR16Float; return YES;
        case 6: *out = MTLPixelFormatRG16Float; return YES;
        default: return NO;
    }
}

static NSUInteger bm_bpp_for_pixel_format(MTLPixelFormat pf) {
    switch (pf) {
        case MTLPixelFormatRGBA8Unorm: return 4;
        case MTLPixelFormatBGRA8Unorm: return 4;
        case MTLPixelFormatR32Float: return 4;
        case MTLPixelFormatR16Float: return 2;
        case MTLPixelFormatRG16Float: return 4;
        case MTLPixelFormatRGBA16Float: return 8;
        case MTLPixelFormatRGBA32Float: return 16;
        default: return 0;
    }
}

static uint64_t bm_texture_bytes_n(uint64_t tex) {
    id<MTLTexture> t = (__bridge id<MTLTexture>)(void *)(uintptr_t)tex;
    if (t == nil) return 0;
    NSUInteger bpp = bm_bpp_for_pixel_format([t pixelFormat]);
    return (uint64_t)[t width] * (uint64_t)[t height] * (uint64_t)bpp;
}

int32_t bm_device_new_texture_2d_mode(
    uint64_t device, uint64_t width, uint64_t height, uint32_t format, uint32_t storage, uint64_t *out_texture) {
    if (out_texture == NULL) {
        bm_set_error("bm_device_new_texture_2d: null out_texture");
        return BM_ERR_INVALID;
    }
    *out_texture = 0;
    if (width == 0 || height == 0) {
        bm_set_error("texture dimensions must be nonzero");
        return BM_ERR_RANGE;
    }
    if (width > 16384 || height > 16384) {
        bm_set_error("texture dimensions exceed 16384");
        return BM_ERR_RANGE;
    }
    if (storage != BM_STORAGE_SHARED && storage != BM_STORAGE_PRIVATE) {
        bm_set_error("unsupported texture storage mode");
        return BM_ERR_RANGE;
    }
    MTLPixelFormat pf;
    if (!bm_pixel_format_from_code(format, &pf)) {
        bm_set_error("unsupported texture format");
        return BM_ERR_RANGE;
    }
    @autoreleasepool {
        id<MTLDevice> dev = (__bridge id<MTLDevice>)(void *)(uintptr_t)device;
        if (dev == nil) {
            bm_set_error("invalid device handle");
            return BM_ERR_INVALID;
        }
        MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:pf
                                                                                       width:(NSUInteger)width
                                                                                      height:(NSUInteger)height
                                                                                   mipmapped:NO];
        desc.storageMode = storage == BM_STORAGE_PRIVATE ? MTLStorageModePrivate : MTLStorageModeShared;
        desc.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
        id<MTLTexture> tex = [dev newTextureWithDescriptor:desc];
        if (tex == nil) {
            bm_set_error("newTextureWithDescriptor failed");
            return BM_ERR_API;
        }
        *out_texture = bm_keep(tex);
    }
    return BM_OK;
}

int32_t bm_device_new_texture_2d(uint64_t device, uint64_t width, uint64_t height, uint32_t format, uint64_t *out_texture) {
    return bm_device_new_texture_2d_mode(device, width, height, format, BM_STORAGE_SHARED, out_texture);
}

uint64_t bm_texture_width(uint64_t texture) {
    id<MTLTexture> t = (__bridge id<MTLTexture>)(void *)(uintptr_t)texture;
    return t == nil ? 0 : (uint64_t)[t width];
}

uint64_t bm_texture_height(uint64_t texture) {
    id<MTLTexture> t = (__bridge id<MTLTexture>)(void *)(uintptr_t)texture;
    return t == nil ? 0 : (uint64_t)[t height];
}

uint64_t bm_texture_byte_size(uint64_t texture) {
    return bm_texture_bytes_n(texture);
}

uint32_t bm_texture_storage_mode(uint64_t texture) {
    id<MTLTexture> t = (__bridge id<MTLTexture>)(void *)(uintptr_t)texture;
    if (t == nil) return 0xFFFFFFFFu;
    return [t storageMode] == MTLStorageModePrivate ? BM_STORAGE_PRIVATE : BM_STORAGE_SHARED;
}

int32_t bm_texture_replace_bytes(uint64_t texture, const uint8_t *src, size_t len) {
    @autoreleasepool {
        id<MTLTexture> t = (__bridge id<MTLTexture>)(void *)(uintptr_t)texture;
        if (t == nil) {
            bm_set_error("invalid texture handle");
            return BM_ERR_INVALID;
        }
        if ([t storageMode] != MTLStorageModeShared) {
            bm_set_error("texture storage is private; use a blit encoder for upload");
            return BM_ERR_API;
        }
        if (src == NULL && len > 0) {
            bm_set_error("bm_texture_replace_bytes: null source");
            return BM_ERR_INVALID;
        }
        uint64_t need = bm_texture_bytes_n(texture);
        if ((uint64_t)len != need) {
            bm_set_error("texture byte length does not match width*height*format");
            return BM_ERR_RANGE;
        }
        NSUInteger w = [t width];
        NSUInteger h = [t height];
        NSUInteger bpp = bm_bpp_for_pixel_format([t pixelFormat]);
        if (bpp == 0) {
            bm_set_error("texture has unsupported pixel format");
            return BM_ERR_RANGE;
        }
        [t replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:src bytesPerRow:w * bpp];
    }
    return BM_OK;
}

int32_t bm_texture_read_bytes(uint64_t texture, uint8_t *dst, size_t len) {
    @autoreleasepool {
        id<MTLTexture> t = (__bridge id<MTLTexture>)(void *)(uintptr_t)texture;
        if (t == nil) {
            bm_set_error("invalid texture handle");
            return BM_ERR_INVALID;
        }
        if ([t storageMode] != MTLStorageModeShared) {
            bm_set_error("texture storage is private; use a blit encoder for readback");
            return BM_ERR_API;
        }
        if (dst == NULL && len > 0) {
            bm_set_error("bm_texture_read_bytes: null destination");
            return BM_ERR_INVALID;
        }
        uint64_t need = bm_texture_bytes_n(texture);
        if ((uint64_t)len != need) {
            bm_set_error("texture byte length does not match width*height*format");
            return BM_ERR_RANGE;
        }
        NSUInteger w = [t width];
        NSUInteger h = [t height];
        NSUInteger bpp = bm_bpp_for_pixel_format([t pixelFormat]);
        if (bpp == 0) {
            bm_set_error("texture has unsupported pixel format");
            return BM_ERR_RANGE;
        }
        [t getBytes:dst bytesPerRow:w * bpp fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
    }
    return BM_OK;
}
int32_t bm_encoder_set_texture(uint64_t encoder, uint64_t index, uint64_t texture) {
    @autoreleasepool {
        id<MTLComputeCommandEncoder> enc = (__bridge id<MTLComputeCommandEncoder>)(void *)(uintptr_t)encoder;
        id<MTLTexture> tex = (__bridge id<MTLTexture>)(void *)(uintptr_t)texture;
        if (enc == nil || tex == nil) {
            bm_set_error("invalid encoder or texture handle");
            return BM_ERR_INVALID;
        }
        if (index >= 32) {
            bm_set_error("texture index must be < 32");
            return BM_ERR_RANGE;
        }
        [enc setTexture:tex atIndex:(NSUInteger)index];
    }
    return BM_OK;
}

int32_t bm_device_new_sampler(uint64_t device, uint32_t filter, uint32_t address_mode, uint64_t *out_sampler) {
    if (out_sampler == NULL) {
        bm_set_error("bm_device_new_sampler: null out_sampler");
        return BM_ERR_INVALID;
    }
    *out_sampler = 0;
    MTLSamplerMinMagFilter f;
    switch (filter) {
        case 0: f = MTLSamplerMinMagFilterNearest; break;
        case 1: f = MTLSamplerMinMagFilterLinear; break;
        default:
            bm_set_error("unsupported sampler filter");
            return BM_ERR_RANGE;
    }
    MTLSamplerAddressMode a;
    switch (address_mode) {
        case 0: a = MTLSamplerAddressModeClampToEdge; break;
        case 1: a = MTLSamplerAddressModeRepeat; break;
        case 2: a = MTLSamplerAddressModeMirrorRepeat; break;
        default:
            bm_set_error("unsupported sampler address mode");
            return BM_ERR_RANGE;
    }
    @autoreleasepool {
        id<MTLDevice> dev = (__bridge id<MTLDevice>)(void *)(uintptr_t)device;
        if (dev == nil) {
            bm_set_error("invalid device handle");
            return BM_ERR_INVALID;
        }
        MTLSamplerDescriptor *desc = [[MTLSamplerDescriptor alloc] init];
        desc.minFilter = f;
        desc.magFilter = f;
        desc.sAddressMode = a;
        desc.tAddressMode = a;
        desc.rAddressMode = a;
        id<MTLSamplerState> s = [dev newSamplerStateWithDescriptor:desc];
        if (s == nil) {
            bm_set_error("newSamplerStateWithDescriptor failed");
            return BM_ERR_API;
        }
        *out_sampler = bm_keep(s);
    }
    return BM_OK;
}

int32_t bm_encoder_set_sampler(uint64_t encoder, uint64_t index, uint64_t sampler) {
    @autoreleasepool {
        id<MTLComputeCommandEncoder> enc = (__bridge id<MTLComputeCommandEncoder>)(void *)(uintptr_t)encoder;
        id<MTLSamplerState> s = (__bridge id<MTLSamplerState>)(void *)(uintptr_t)sampler;
        if (enc == nil || s == nil) {
            bm_set_error("invalid encoder or sampler handle");
            return BM_ERR_INVALID;
        }
        if (index >= 16) {
            bm_set_error("sampler index must be < 16");
            return BM_ERR_RANGE;
        }
        [enc setSamplerState:s atIndex:(NSUInteger)index];
    }
    return BM_OK;
}

int32_t bm_device_new_event(uint64_t device, uint64_t *out_event) {
    if (out_event == NULL) {
        bm_set_error("bm_device_new_event: null out_event");
        return BM_ERR_INVALID;
    }
    *out_event = 0;
    @autoreleasepool {
        id<MTLDevice> dev = (__bridge id<MTLDevice>)(void *)(uintptr_t)device;
        if (dev == nil) {
            bm_set_error("invalid device handle");
            return BM_ERR_INVALID;
        }
        id<MTLEvent> ev = [dev newEvent];
        if (ev == nil) {
            bm_set_error("newEvent failed");
            return BM_ERR_API;
        }
        *out_event = bm_keep(ev);
    }
    return BM_OK;
}

int32_t bm_device_new_shared_event(uint64_t device, uint64_t *out_event) {
    if (out_event == NULL) {
        bm_set_error("bm_device_new_shared_event: null out_event");
        return BM_ERR_INVALID;
    }
    *out_event = 0;
    @autoreleasepool {
        id<MTLDevice> dev = (__bridge id<MTLDevice>)(void *)(uintptr_t)device;
        if (dev == nil) {
            bm_set_error("invalid device handle");
            return BM_ERR_INVALID;
        }
        id<MTLSharedEvent> ev = [dev newSharedEvent];
        if (ev == nil) {
            bm_set_error("newSharedEvent failed");
            return BM_ERR_API;
        }
        *out_event = bm_keep(ev);
    }
    return BM_OK;
}

uint64_t bm_shared_event_signaled_value(uint64_t event) {
    id<MTLSharedEvent> ev = (__bridge id<MTLSharedEvent>)(void *)(uintptr_t)event;
    return ev == nil ? 0 : (uint64_t)[ev signaledValue];
}

void bm_shared_event_set_signaled_value(uint64_t event, uint64_t value) {
    id<MTLSharedEvent> ev = (__bridge id<MTLSharedEvent>)(void *)(uintptr_t)event;
    if (ev != nil) [ev setSignaledValue:value];
}

int32_t bm_shared_event_wait_until(uint64_t event, uint64_t value, uint64_t timeout_ms) {
    id<MTLSharedEvent> ev = (__bridge id<MTLSharedEvent>)(void *)(uintptr_t)event;
    if (ev == nil) {
        bm_set_error("invalid event handle");
        return BM_ERR_INVALID;
    }
    BOOL ok = [ev waitUntilSignaledValue:value timeoutMS:timeout_ms];
    if (!ok) {
        bm_set_error("timed out waiting for shared event");
        return BM_ERR_COMMAND;
    }
    return BM_OK;
}

int32_t bm_cb_encode_signal_event(uint64_t cb, uint64_t event, uint64_t value) {
    @autoreleasepool {
        id<MTLCommandBuffer> cmd = (__bridge id<MTLCommandBuffer>)(void *)(uintptr_t)cb;
        id<MTLEvent> ev = (__bridge id<MTLEvent>)(void *)(uintptr_t)event;
        if (cmd == nil || ev == nil) {
            bm_set_error("invalid command buffer or event handle");
            return BM_ERR_INVALID;
        }
        [cmd encodeSignalEvent:ev value:value];
    }
    return BM_OK;
}

int32_t bm_cb_encode_wait_event(uint64_t cb, uint64_t event, uint64_t value) {
    @autoreleasepool {
        id<MTLCommandBuffer> cmd = (__bridge id<MTLCommandBuffer>)(void *)(uintptr_t)cb;
        id<MTLEvent> ev = (__bridge id<MTLEvent>)(void *)(uintptr_t)event;
        if (cmd == nil || ev == nil) {
            bm_set_error("invalid command buffer or event handle");
            return BM_ERR_INVALID;
        }
        [cmd encodeWaitForEvent:ev value:value];
    }
    return BM_OK;
}

static MTLResourceUsage bm_resource_usage(uint32_t usage) {
    MTLResourceUsage result = 0;
    if (usage & BM_USAGE_READ) result |= MTLResourceUsageRead;
    if (usage & BM_USAGE_WRITE) result |= MTLResourceUsageWrite;
    if (usage & BM_USAGE_SAMPLE) result |= MTLResourceUsageSample;
    return result;
}

int32_t bm_encoder_dispatch_threads(
    uint64_t encoder,
    uint64_t gx, uint64_t gy, uint64_t gz,
    uint64_t tx, uint64_t ty, uint64_t tz) {
    if (gx == 0 || gy == 0 || gz == 0 || tx == 0 || ty == 0 || tz == 0) {
        bm_set_error("threadgroup and grid dimensions must be nonzero");
        return BM_ERR_RANGE;
    }
    @autoreleasepool {
        id<MTLComputeCommandEncoder> enc = (__bridge id<MTLComputeCommandEncoder>)(void *)(uintptr_t)encoder;
        if (enc == nil) {
            bm_set_error("invalid encoder handle");
            return BM_ERR_INVALID;
        }
        MTLSize threads = { (NSUInteger)gx, (NSUInteger)gy, (NSUInteger)gz };
        MTLSize group = { (NSUInteger)tx, (NSUInteger)ty, (NSUInteger)tz };
        [enc dispatchThreads:threads threadsPerThreadgroup:group];
    }
    return BM_OK;
}

int32_t bm_encoder_set_threadgroup_memory_length(uint64_t encoder, uint64_t index, uint64_t length) {
    if (length == 0) {
        bm_set_error("threadgroup memory length must be nonzero");
        return BM_ERR_RANGE;
    }
    if (index >= 32) {
        bm_set_error("threadgroup memory index must be < 32");
        return BM_ERR_RANGE;
    }
    @autoreleasepool {
        id<MTLComputeCommandEncoder> enc = (__bridge id<MTLComputeCommandEncoder>)(void *)(uintptr_t)encoder;
        if (enc == nil) {
            bm_set_error("invalid encoder handle");
            return BM_ERR_INVALID;
        }
        [enc setThreadgroupMemoryLength:(NSUInteger)length atIndex:(NSUInteger)index];
    }
    return BM_OK;
}

int32_t bm_encoder_use_buffer(uint64_t encoder, uint64_t buffer, uint32_t usage) {
    if (usage == 0 || (usage & ~(uint32_t)(BM_USAGE_READ | BM_USAGE_WRITE | BM_USAGE_SAMPLE)) != 0) {
        bm_set_error("invalid resource usage flags");
        return BM_ERR_RANGE;
    }
    @autoreleasepool {
        id<MTLComputeCommandEncoder> enc = (__bridge id<MTLComputeCommandEncoder>)(void *)(uintptr_t)encoder;
        id<MTLBuffer> buf = (__bridge id<MTLBuffer>)(void *)(uintptr_t)buffer;
        if (enc == nil || buf == nil) {
            bm_set_error("invalid encoder or buffer handle");
            return BM_ERR_INVALID;
        }
        [enc useResource:buf usage:bm_resource_usage(usage)];
    }
    return BM_OK;
}

int32_t bm_encoder_use_texture(uint64_t encoder, uint64_t texture, uint32_t usage) {
    if (usage == 0 || (usage & ~(uint32_t)(BM_USAGE_READ | BM_USAGE_WRITE | BM_USAGE_SAMPLE)) != 0) {
        bm_set_error("invalid resource usage flags");
        return BM_ERR_RANGE;
    }
    @autoreleasepool {
        id<MTLComputeCommandEncoder> enc = (__bridge id<MTLComputeCommandEncoder>)(void *)(uintptr_t)encoder;
        id<MTLTexture> tex = (__bridge id<MTLTexture>)(void *)(uintptr_t)texture;
        if (enc == nil || tex == nil) {
            bm_set_error("invalid encoder or texture handle");
            return BM_ERR_INVALID;
        }
        [enc useResource:tex usage:bm_resource_usage(usage)];
    }
    return BM_OK;
}

int32_t bm_encoder_use_heap(uint64_t encoder, uint64_t heap) {
    @autoreleasepool {
        id<MTLComputeCommandEncoder> enc = (__bridge id<MTLComputeCommandEncoder>)(void *)(uintptr_t)encoder;
        id<MTLHeap> h = (__bridge id<MTLHeap>)(void *)(uintptr_t)heap;
        if (enc == nil || h == nil) {
            bm_set_error("invalid encoder or heap handle");
            return BM_ERR_INVALID;
        }
        [enc useHeap:h];
    }
    return BM_OK;
}

// --- Blit encoder ---------------------------------------------------------------------------

int32_t bm_blit_fill_buffer(uint64_t blit, uint64_t buffer, uint64_t offset, uint64_t length, uint8_t value) {
    @autoreleasepool {
        id<MTLBlitCommandEncoder> enc = (__bridge id<MTLBlitCommandEncoder>)(void *)(uintptr_t)blit;
        id<MTLBuffer> buf = (__bridge id<MTLBuffer>)(void *)(uintptr_t)buffer;
        if (enc == nil || buf == nil) {
            bm_set_error("invalid blit encoder or buffer handle");
            return BM_ERR_INVALID;
        }
        uint64_t total = (uint64_t)[buf length];
        if (offset > total || length > total - offset) {
            bm_set_error("blit fill range out of bounds");
            return BM_ERR_RANGE;
        }
        if (length > 0) [enc fillBuffer:buf range:NSMakeRange((NSUInteger)offset, (NSUInteger)length) value:value];
    }
    return BM_OK;
}

int32_t bm_blit_copy_buffer(
    uint64_t blit, uint64_t src, uint64_t src_offset, uint64_t dst, uint64_t dst_offset, uint64_t length) {
    @autoreleasepool {
        id<MTLBlitCommandEncoder> enc = (__bridge id<MTLBlitCommandEncoder>)(void *)(uintptr_t)blit;
        id<MTLBuffer> s = (__bridge id<MTLBuffer>)(void *)(uintptr_t)src;
        id<MTLBuffer> d = (__bridge id<MTLBuffer>)(void *)(uintptr_t)dst;
        if (enc == nil || s == nil || d == nil) {
            bm_set_error("invalid blit encoder or buffer handle");
            return BM_ERR_INVALID;
        }
        uint64_t slen = (uint64_t)[s length];
        uint64_t dlen = (uint64_t)[d length];
        if (src_offset > slen || length > slen - src_offset || dst_offset > dlen || length > dlen - dst_offset) {
            bm_set_error("blit copy range out of bounds");
            return BM_ERR_RANGE;
        }
        if (length > 0) {
            [enc copyFromBuffer:s
                   sourceOffset:(NSUInteger)src_offset
                       toBuffer:d
              destinationOffset:(NSUInteger)dst_offset
                           size:(NSUInteger)length];
        }
    }
    return BM_OK;
}

int32_t bm_blit_copy_buffer_to_texture(
    uint64_t blit, uint64_t buffer, uint64_t buffer_offset, uint64_t bytes_per_row, uint64_t bytes_per_image,
    uint64_t texture, uint64_t width, uint64_t height) {
    @autoreleasepool {
        id<MTLBlitCommandEncoder> enc = (__bridge id<MTLBlitCommandEncoder>)(void *)(uintptr_t)blit;
        id<MTLBuffer> buf = (__bridge id<MTLBuffer>)(void *)(uintptr_t)buffer;
        id<MTLTexture> tex = (__bridge id<MTLTexture>)(void *)(uintptr_t)texture;
        if (enc == nil || buf == nil || tex == nil) {
            bm_set_error("invalid blit encoder, buffer or texture handle");
            return BM_ERR_INVALID;
        }
        if (width == 0 || height == 0 || width > (uint64_t)[tex width] || height > (uint64_t)[tex height]) {
            bm_set_error("blit texture region out of bounds");
            return BM_ERR_RANGE;
        }
        NSUInteger bpp = bm_bpp_for_pixel_format([tex pixelFormat]);
        if (bpp == 0) {
            bm_set_error("texture has unsupported pixel format");
            return BM_ERR_RANGE;
        }
        uint64_t min_row = width * (uint64_t)bpp;
        if (bytes_per_row < min_row) {
            bm_set_error("bytes_per_row is smaller than width * bytes_per_pixel");
            return BM_ERR_RANGE;
        }
        uint64_t image_bytes = bytes_per_image == 0 ? bytes_per_row * height : bytes_per_image;
        if (image_bytes < bytes_per_row * height) {
            bm_set_error("bytes_per_image is smaller than bytes_per_row * height");
            return BM_ERR_RANGE;
        }
        uint64_t total = (uint64_t)[buf length];
        if (buffer_offset > total || image_bytes > total - buffer_offset) {
            bm_set_error("blit source buffer range out of bounds");
            return BM_ERR_RANGE;
        }
        [enc copyFromBuffer:buf
                   sourceOffset:(NSUInteger)buffer_offset
              sourceBytesPerRow:(NSUInteger)bytes_per_row
            sourceBytesPerImage:(NSUInteger)image_bytes
                     sourceSize:MTLSizeMake((NSUInteger)width, (NSUInteger)height, 1)
                      toTexture:tex
               destinationSlice:0
               destinationLevel:0
              destinationOrigin:MTLOriginMake(0, 0, 0)];
    }
    return BM_OK;
}

int32_t bm_blit_copy_texture_to_buffer(
    uint64_t blit, uint64_t texture, uint64_t buffer, uint64_t buffer_offset, uint64_t bytes_per_row,
    uint64_t bytes_per_image, uint64_t width, uint64_t height) {
    @autoreleasepool {
        id<MTLBlitCommandEncoder> enc = (__bridge id<MTLBlitCommandEncoder>)(void *)(uintptr_t)blit;
        id<MTLTexture> tex = (__bridge id<MTLTexture>)(void *)(uintptr_t)texture;
        id<MTLBuffer> buf = (__bridge id<MTLBuffer>)(void *)(uintptr_t)buffer;
        if (enc == nil || buf == nil || tex == nil) {
            bm_set_error("invalid blit encoder, buffer or texture handle");
            return BM_ERR_INVALID;
        }
        if (width == 0 || height == 0 || width > (uint64_t)[tex width] || height > (uint64_t)[tex height]) {
            bm_set_error("blit texture region out of bounds");
            return BM_ERR_RANGE;
        }
        NSUInteger bpp = bm_bpp_for_pixel_format([tex pixelFormat]);
        if (bpp == 0) {
            bm_set_error("texture has unsupported pixel format");
            return BM_ERR_RANGE;
        }
        uint64_t min_row = width * (uint64_t)bpp;
        if (bytes_per_row < min_row) {
            bm_set_error("bytes_per_row is smaller than width * bytes_per_pixel");
            return BM_ERR_RANGE;
        }
        uint64_t image_bytes = bytes_per_image == 0 ? bytes_per_row * height : bytes_per_image;
        if (image_bytes < bytes_per_row * height) {
            bm_set_error("bytes_per_image is smaller than bytes_per_row * height");
            return BM_ERR_RANGE;
        }
        uint64_t total = (uint64_t)[buf length];
        if (buffer_offset > total || image_bytes > total - buffer_offset) {
            bm_set_error("blit destination buffer range out of bounds");
            return BM_ERR_RANGE;
        }
        [enc copyFromTexture:tex
                  sourceSlice:0
                  sourceLevel:0
                 sourceOrigin:MTLOriginMake(0, 0, 0)
                   sourceSize:MTLSizeMake((NSUInteger)width, (NSUInteger)height, 1)
                     toBuffer:buf
            destinationOffset:(NSUInteger)buffer_offset
       destinationBytesPerRow:(NSUInteger)bytes_per_row
     destinationBytesPerImage:(NSUInteger)image_bytes];
    }
    return BM_OK;
}

int32_t bm_blit_end(uint64_t blit) {
    @autoreleasepool {
        id<MTLBlitCommandEncoder> enc = (__bridge id<MTLBlitCommandEncoder>)(void *)(uintptr_t)blit;
        if (enc == nil) {
            bm_set_error("invalid blit encoder handle");
            return BM_ERR_INVALID;
        }
        [enc endEncoding];
    }
    return BM_OK;
}

// --- Argument encoders ----------------------------------------------------------------------

static MTLBindingAccess bm_binding_access(uint32_t access) {
    switch (access) {
        case 0: return MTLBindingAccessReadOnly;
        case 1: return MTLBindingAccessReadWrite;
        case 2: return MTLBindingAccessWriteOnly;
        default: return (MTLBindingAccess)999;
    }
}

int32_t bm_device_new_argument_encoder(
    uint64_t device, const uint32_t *entries, size_t entries_bytes, uint64_t *out_encoder) {
    if (out_encoder == NULL) {
        bm_set_error("bm_device_new_argument_encoder: null out_encoder");
        return BM_ERR_INVALID;
    }
    *out_encoder = 0;
    if (entries == NULL || entries_bytes < 20 || entries_bytes % 20 != 0) {
        bm_set_error("argument encoder requires at least one 20-byte descriptor entry");
        return BM_ERR_RANGE;
    }
    size_t entry_count = entries_bytes / 20;
    @autoreleasepool {
        id<MTLDevice> dev = (__bridge id<MTLDevice>)(void *)(uintptr_t)device;
        if (dev == nil) {
            bm_set_error("invalid device handle");
            return BM_ERR_INVALID;
        }
        if ([dev argumentBuffersSupport] != MTLArgumentBuffersTier2) {
            bm_set_error("argument buffer tier 2 is required");
            return BM_ERR_UNSUPPORTED;
        }
        NSMutableArray<MTLArgumentDescriptor *> *array = [NSMutableArray arrayWithCapacity:entry_count];
        const uint8_t *raw = (const uint8_t *)entries;
        for (size_t i = 0; i < entry_count; i++) {
            uint32_t v[5];
            memcpy(v, raw + i * 20, sizeof(v));
            uint32_t kind = v[0], access = v[1], index = v[2], array_length = v[3], texture_type = v[4];
            MTLBindingAccess acc = bm_binding_access(access);
            if (acc == (MTLBindingAccess)999) {
                bm_set_error("invalid argument access kind");
                return BM_ERR_RANGE;
            }
            MTLArgumentDescriptor *d = [MTLArgumentDescriptor argumentDescriptor];
            switch (kind) {
                case 0: d.dataType = MTLDataTypePointer; break;
                case 1:
                    d.dataType = MTLDataTypeTexture;
                    d.textureType = texture_type == 0 ? MTLTextureType2D : (MTLTextureType)texture_type;
                    break;
                case 2: d.dataType = MTLDataTypeSampler; break;
                default:
                    bm_set_error("invalid argument kind");
                    return BM_ERR_RANGE;
            }
            d.access = acc;
            d.index = (NSUInteger)index;
            d.arrayLength = (NSUInteger)array_length;
            [array addObject:d];
        }
        id<MTLArgumentEncoder> encoder = [dev newArgumentEncoderWithArguments:array];
        if (encoder == nil) {
            bm_set_error("newArgumentEncoderWithArguments failed");
            return BM_ERR_API;
        }
        *out_encoder = bm_keep(encoder);
    }
    return BM_OK;
}

uint64_t bm_argument_encoder_encoded_length(uint64_t encoder) {
    id<MTLArgumentEncoder> enc = (__bridge id<MTLArgumentEncoder>)(void *)(uintptr_t)encoder;
    return enc == nil ? 0 : (uint64_t)[enc encodedLength];
}

uint64_t bm_argument_encoder_alignment(uint64_t encoder) {
    id<MTLArgumentEncoder> enc = (__bridge id<MTLArgumentEncoder>)(void *)(uintptr_t)encoder;
    return enc == nil ? 0 : (uint64_t)[enc alignment];
}

int32_t bm_argument_encoder_set_argument_buffer(uint64_t encoder, uint64_t buffer, uint64_t offset) {
    @autoreleasepool {
        id<MTLArgumentEncoder> enc = (__bridge id<MTLArgumentEncoder>)(void *)(uintptr_t)encoder;
        id<MTLBuffer> buf = (__bridge id<MTLBuffer>)(void *)(uintptr_t)buffer;
        if (enc == nil || buf == nil) {
            bm_set_error("invalid argument encoder or buffer handle");
            return BM_ERR_INVALID;
        }
        if (buf.storageMode == MTLStorageModePrivate) {
            bm_set_error("argument encoder cannot write private storage");
            return BM_ERR_API;
        }
        if (offset > buf.length || enc.encodedLength > buf.length - offset) {
            bm_set_error("argument buffer offset out of range");
            return BM_ERR_RANGE;
        }
        if (enc.alignment && offset % enc.alignment) {
            bm_set_error("argument buffer offset is misaligned");
            return BM_ERR_RANGE;
        }
        [enc setArgumentBuffer:buf offset:(NSUInteger)offset];
    }
    return BM_OK;
}

int32_t bm_argument_encoder_set_buffer(uint64_t encoder, uint64_t index, uint64_t buffer, uint64_t offset) {
    @autoreleasepool {
        id<MTLArgumentEncoder> enc = (__bridge id<MTLArgumentEncoder>)(void *)(uintptr_t)encoder;
        id<MTLBuffer> buf = (__bridge id<MTLBuffer>)(void *)(uintptr_t)buffer;
        if (enc == nil || buf == nil) {
            bm_set_error("invalid argument encoder or buffer handle");
            return BM_ERR_INVALID;
        }
        if (offset > (uint64_t)[buf length]) {
            bm_set_error("argument buffer offset out of range");
            return BM_ERR_RANGE;
        }
        [enc setBuffer:buf offset:(NSUInteger)offset atIndex:(NSUInteger)index];
    }
    return BM_OK;
}

int32_t bm_argument_encoder_set_texture(uint64_t encoder, uint64_t index, uint64_t texture) {
    @autoreleasepool {
        id<MTLArgumentEncoder> enc = (__bridge id<MTLArgumentEncoder>)(void *)(uintptr_t)encoder;
        id<MTLTexture> tex = (__bridge id<MTLTexture>)(void *)(uintptr_t)texture;
        if (enc == nil || tex == nil) {
            bm_set_error("invalid argument encoder or texture handle");
            return BM_ERR_INVALID;
        }
        [enc setTexture:tex atIndex:(NSUInteger)index];
    }
    return BM_OK;
}

int32_t bm_argument_encoder_set_sampler(uint64_t encoder, uint64_t index, uint64_t sampler) {
    @autoreleasepool {
        id<MTLArgumentEncoder> enc = (__bridge id<MTLArgumentEncoder>)(void *)(uintptr_t)encoder;
        id<MTLSamplerState> s = (__bridge id<MTLSamplerState>)(void *)(uintptr_t)sampler;
        if (enc == nil || s == nil) {
            bm_set_error("invalid argument encoder or sampler handle");
            return BM_ERR_INVALID;
        }
        [enc setSamplerState:s atIndex:(NSUInteger)index];
    }
    return BM_OK;
}

int32_t bm_encoder_set_argument_buffer(uint64_t encoder, uint64_t buffer, uint64_t offset, uint64_t index) {
    @autoreleasepool {
        id<MTLComputeCommandEncoder> enc = (__bridge id<MTLComputeCommandEncoder>)(void *)(uintptr_t)encoder;
        id<MTLBuffer> buf = (__bridge id<MTLBuffer>)(void *)(uintptr_t)buffer;
        if (enc == nil || buf == nil) {
            bm_set_error("invalid encoder or argument buffer handle");
            return BM_ERR_INVALID;
        }
        if (index >= 31) {
            bm_set_error("buffer index must be < 31");
            return BM_ERR_RANGE;
        }
        if (offset > (uint64_t)[buf length]) {
            bm_set_error("argument buffer offset out of range");
            return BM_ERR_RANGE;
        }
        // Compute argument buffers are bound as regular buffers at their [[buffer(n)]] index.
        [enc setBuffer:buf offset:(NSUInteger)offset atIndex:(NSUInteger)index];
    }
    return BM_OK;
}

// --- Residency sets -------------------------------------------------------------------------

int32_t bm_device_new_residency_set(uint64_t device, uint64_t *out_set) {
    if (out_set == NULL) {
        bm_set_error("bm_device_new_residency_set: null out_set");
        return BM_ERR_INVALID;
    }
    *out_set = 0;
    @autoreleasepool {
        id<MTLDevice> dev = (__bridge id<MTLDevice>)(void *)(uintptr_t)device;
        if (dev == nil) {
            bm_set_error("invalid device handle");
            return BM_ERR_INVALID;
        }
        if (![dev respondsToSelector:@selector(newResidencySetWithDescriptor:error:)]) {
            bm_set_error("residency sets are unavailable on this device");
            return BM_ERR_UNSUPPORTED;
        }
        MTLResidencySetDescriptor *desc = [[MTLResidencySetDescriptor alloc] init];
        NSError *err = nil;
        id<MTLResidencySet> set = [dev newResidencySetWithDescriptor:desc error:&err];
        if (set == nil) {
            bm_set_nserror(err, "newResidencySetWithDescriptor failed");
            return BM_ERR_API;
        }
        *out_set = bm_keep(set);
    }
    return BM_OK;
}

int32_t bm_residency_set_add_buffer(uint64_t set, uint64_t buffer) {
    @autoreleasepool {
        id<MTLResidencySet> s = (__bridge id<MTLResidencySet>)(void *)(uintptr_t)set;
        id<MTLBuffer> b = (__bridge id<MTLBuffer>)(void *)(uintptr_t)buffer;
        if (s == nil || b == nil) {
            bm_set_error("invalid residency set or buffer handle");
            return BM_ERR_INVALID;
        }
        [s addAllocation:b];
    }
    return BM_OK;
}

int32_t bm_residency_set_commit(uint64_t set) {
    id<MTLResidencySet> s = (__bridge id<MTLResidencySet>)(void *)(uintptr_t)set;
    if (s == nil) {
        bm_set_error("invalid residency set handle");
        return BM_ERR_INVALID;
    }
    [s commit];
    return BM_OK;
}

int32_t bm_residency_set_request(uint64_t set) {
    id<MTLResidencySet> s = (__bridge id<MTLResidencySet>)(void *)(uintptr_t)set;
    if (s == nil) {
        bm_set_error("invalid residency set handle");
        return BM_ERR_INVALID;
    }
    [s requestResidency];
    return BM_OK;
}

int32_t bm_residency_set_end(uint64_t set) {
    id<MTLResidencySet> s = (__bridge id<MTLResidencySet>)(void *)(uintptr_t)set;
    if (s == nil) {
        bm_set_error("invalid residency set handle");
        return BM_ERR_INVALID;
    }
    [s endResidency];
    return BM_OK;
}

uint64_t bm_residency_set_allocation_count(uint64_t set) {
    id<MTLResidencySet> s = (__bridge id<MTLResidencySet>)(void *)(uintptr_t)set;
    return s == nil ? 0 : (uint64_t)[s allocationCount];
}

int32_t bm_queue_add_residency_set(uint64_t queue, uint64_t set) {
    @autoreleasepool {
        id<MTLCommandQueue> q = (__bridge id<MTLCommandQueue>)(void *)(uintptr_t)queue;
        id<MTLResidencySet> s = (__bridge id<MTLResidencySet>)(void *)(uintptr_t)set;
        if (q == nil || s == nil) {
            bm_set_error("invalid queue or residency set handle");
            return BM_ERR_INVALID;
        }
        if (![q respondsToSelector:@selector(addResidencySet:)]) {
            bm_set_error("queue residency sets unavailable");
            return BM_ERR_UNSUPPORTED;
        }
        [q addResidencySet:s];
    }
    return BM_OK;
}

int32_t bm_queue_remove_residency_set(uint64_t queue, uint64_t set) {
    @autoreleasepool {
        id<MTLCommandQueue> q = (__bridge id<MTLCommandQueue>)(void *)(uintptr_t)queue;
        id<MTLResidencySet> s = (__bridge id<MTLResidencySet>)(void *)(uintptr_t)set;
        if (q == nil || s == nil) {
            bm_set_error("invalid queue or residency set handle");
            return BM_ERR_INVALID;
        }
        if (![q respondsToSelector:@selector(removeResidencySet:)]) {
            bm_set_error("queue residency sets unavailable");
            return BM_ERR_UNSUPPORTED;
        }
        [q removeResidencySet:s];
    }
    return BM_OK;
}

// --- Async completion / scheduling ----------------------------------------------------------

int32_t bm_cb_wait_until_scheduled(uint64_t cb) {
    @autoreleasepool {
        id<MTLCommandBuffer> cmd = (__bridge id<MTLCommandBuffer>)(void *)(uintptr_t)cb;
        if (cmd == nil) {
            bm_set_error("invalid command buffer handle");
            return BM_ERR_INVALID;
        }
        [cmd waitUntilScheduled];
    }
    return BM_OK;
}

// Legacy C ABI: the caller owns the backing memory until completion.
int32_t bm_cb_add_completed_counter(uint64_t cb, uint64_t counter_addr) {
    @autoreleasepool {
        id<MTLCommandBuffer> cmd = (__bridge id<MTLCommandBuffer>)(void *)(uintptr_t)cb;
        if (cmd == nil) {
            bm_set_error("invalid command buffer handle");
            return BM_ERR_INVALID;
        }
        if (counter_addr == 0 || counter_addr % _Alignof(uint64_t)) {
            bm_set_error("completion counter address is null or misaligned");
            return BM_ERR_INVALID;
        }
        uint64_t *counter = (uint64_t *)(uintptr_t)counter_addr;
        [cmd addCompletedHandler:^(id<MTLCommandBuffer> buffer) {
            (void)buffer;
            __atomic_fetch_add(counter, 1, __ATOMIC_SEQ_CST);
        }];
    }
    return BM_OK;
}

int32_t bm_cb_add_completed_buffer(uint64_t cb, uint64_t buffer) {
    @autoreleasepool {
        id<MTLCommandBuffer> cmd = (__bridge id<MTLCommandBuffer>)(void *)(uintptr_t)cb;
        if (!cmd) {
            bm_set_error("invalid command buffer handle");
            return BM_ERR_INVALID;
        }
        id<MTLBuffer> buf = nil;
        int32_t rc = bm_buffer_check(buffer, 0, sizeof(uint64_t), &buf);
        if (rc != BM_OK) return rc;
        // Capture the buffer strongly, including for unretained command buffers.
        [cmd addCompletedHandler:^(id<MTLCommandBuffer> unused) {
            (void)unused;
            __atomic_fetch_add((uint64_t *)buf.contents, 1, __ATOMIC_SEQ_CST);
        }];
    }
    return BM_OK;
}

int32_t bm_buffer_counter_value(uint64_t buffer, uint64_t *out_value) {
    if (!out_value) {
        bm_set_error("bm_buffer_counter_value: null out_value");
        return BM_ERR_INVALID;
    }
    *out_value = 0;
    @autoreleasepool {
        id<MTLBuffer> buf = nil;
        int32_t rc = bm_buffer_check(buffer, 0, sizeof(uint64_t), &buf);
        if (rc != BM_OK) return rc;
        *out_value = __atomic_load_n((uint64_t *)buf.contents, __ATOMIC_SEQ_CST);
    }
    return BM_OK;
}

static NSString *bm_nsstring(const uint8_t *bytes, size_t len) {
    if (bytes == NULL) return nil;
    return [[NSString alloc] initWithBytes:bytes length:len encoding:NSUTF8StringEncoding];
}

int32_t bm_queue_set_label(uint64_t queue, const uint8_t *label, size_t len) {
    @autoreleasepool {
        id<MTLCommandQueue> q = (__bridge id<MTLCommandQueue>)(void *)(uintptr_t)queue;
        if (q == nil) {
            bm_set_error("invalid queue handle");
            return BM_ERR_INVALID;
        }
        NSString *s = bm_nsstring(label, len);
        if (s == nil) {
            bm_set_error("label is not valid UTF-8");
            return BM_ERR_INVALID;
        }
        q.label = s;
    }
    return BM_OK;
}

int32_t bm_cb_set_label(uint64_t cb, const uint8_t *label, size_t len) {
    @autoreleasepool {
        id<MTLCommandBuffer> cmd = (__bridge id<MTLCommandBuffer>)(void *)(uintptr_t)cb;
        if (cmd == nil) {
            bm_set_error("invalid command buffer handle");
            return BM_ERR_INVALID;
        }
        NSString *s = bm_nsstring(label, len);
        if (s == nil) {
            bm_set_error("label is not valid UTF-8");
            return BM_ERR_INVALID;
        }
        cmd.label = s;
    }
    return BM_OK;
}

int32_t bm_encoder_set_label(uint64_t encoder, const uint8_t *label, size_t len) {
    @autoreleasepool {
        id<MTLCommandEncoder> enc = (__bridge id<MTLCommandEncoder>)(void *)(uintptr_t)encoder;
        if (enc == nil) {
            bm_set_error("invalid encoder handle");
            return BM_ERR_INVALID;
        }
        NSString *s = bm_nsstring(label, len);
        if (s == nil) {
            bm_set_error("label is not valid UTF-8");
            return BM_ERR_INVALID;
        }
        enc.label = s;
    }
    return BM_OK;
}

int32_t bm_encoder_insert_debug_signpost(uint64_t encoder, const uint8_t *label, size_t len) {
    @autoreleasepool {
        id<MTLCommandEncoder> enc = (__bridge id<MTLCommandEncoder>)(void *)(uintptr_t)encoder;
        if (enc == nil) {
            bm_set_error("invalid encoder handle");
            return BM_ERR_INVALID;
        }
        NSString *s = bm_nsstring(label, len);
        if (s == nil) {
            bm_set_error("signpost label is not valid UTF-8");
            return BM_ERR_INVALID;
        }
        [enc insertDebugSignpost:s];
    }
    return BM_OK;
}

int32_t bm_encoder_push_debug_group(uint64_t encoder, const uint8_t *label, size_t len) {
    @autoreleasepool {
        id<MTLCommandEncoder> enc = (__bridge id<MTLCommandEncoder>)(void *)(uintptr_t)encoder;
        if (enc == nil) {
            bm_set_error("invalid encoder handle");
            return BM_ERR_INVALID;
        }
        NSString *s = bm_nsstring(label, len);
        if (s == nil) {
            bm_set_error("debug group label is not valid UTF-8");
            return BM_ERR_INVALID;
        }
        [enc pushDebugGroup:s];
    }
    return BM_OK;
}

int32_t bm_encoder_pop_debug_group(uint64_t encoder) {
    @autoreleasepool {
        id<MTLCommandEncoder> enc = (__bridge id<MTLCommandEncoder>)(void *)(uintptr_t)encoder;
        if (enc == nil) {
            bm_set_error("invalid encoder handle");
            return BM_ERR_INVALID;
        }
        [enc popDebugGroup];
    }
    return BM_OK;
}

int32_t bm_cb_push_debug_group(uint64_t cb, const uint8_t *label, size_t len) {
    @autoreleasepool {
        id<MTLCommandBuffer> cmd = (__bridge id<MTLCommandBuffer>)(void *)(uintptr_t)cb;
        if (cmd == nil) {
            bm_set_error("invalid command buffer handle");
            return BM_ERR_INVALID;
        }
        NSString *s = bm_nsstring(label, len);
        if (s == nil) {
            bm_set_error("debug group label is not valid UTF-8");
            return BM_ERR_INVALID;
        }
        [cmd pushDebugGroup:s];
    }
    return BM_OK;
}

int32_t bm_cb_pop_debug_group(uint64_t cb) {
    @autoreleasepool {
        id<MTLCommandBuffer> cmd = (__bridge id<MTLCommandBuffer>)(void *)(uintptr_t)cb;
        if (cmd == nil) {
            bm_set_error("invalid command buffer handle");
            return BM_ERR_INVALID;
        }
        [cmd popDebugGroup];
    }
    return BM_OK;
}

uint64_t bm_cb_kernel_time_ns(uint64_t cb) {
    id<MTLCommandBuffer> cmd = (__bridge id<MTLCommandBuffer>)(void *)(uintptr_t)cb;
    if (cmd == nil) return 0;
    CFTimeInterval start = [cmd kernelStartTime];
    CFTimeInterval end = [cmd kernelEndTime];
    if (start <= 0.0 || end <= start) return 0;
    return (uint64_t)((end - start) * 1.0e9);
}

// --- Capture --------------------------------------------------------------------------------

int32_t bm_capture_supported(void) {
    @autoreleasepool {
        MTLCaptureManager *mgr = [MTLCaptureManager sharedCaptureManager];
        return [mgr supportsDestination:MTLCaptureDestinationGPUTraceDocument] ? 1 : 0;
    }
}

int32_t bm_device_start_capture(uint64_t device, const uint8_t *path, size_t path_len) {
    if (path == NULL || path_len == 0) {
        bm_set_error("bm_device_start_capture: empty path");
        return BM_ERR_INVALID;
    }
    @autoreleasepool {
        id<MTLDevice> dev = (__bridge id<MTLDevice>)(void *)(uintptr_t)device;
        if (dev == nil) {
            bm_set_error("invalid device handle");
            return BM_ERR_INVALID;
        }
        NSString *p = [[NSString alloc] initWithBytes:path length:path_len encoding:NSUTF8StringEncoding];
        if (p == nil) {
            bm_set_error("capture path is not valid UTF-8");
            return BM_ERR_INVALID;
        }
        MTLCaptureManager *mgr = [MTLCaptureManager sharedCaptureManager];
        if (![mgr supportsDestination:MTLCaptureDestinationGPUTraceDocument]) {
            bm_set_error("GPU trace capture is not supported in this process");
            return BM_ERR_UNSUPPORTED;
        }
        MTLCaptureDescriptor *desc = [[MTLCaptureDescriptor alloc] init];
        desc.captureObject = dev;
        desc.destination = MTLCaptureDestinationGPUTraceDocument;
        desc.outputURL = [NSURL fileURLWithPath:p];
        NSError *err = nil;
        if (![mgr startCaptureWithDescriptor:desc error:&err]) {
            bm_set_nserror(err, "startCaptureWithDescriptor failed");
            return BM_ERR_API;
        }
    }
    return BM_OK;
}

int32_t bm_stop_capture(void) {
    @autoreleasepool {
        MTLCaptureManager *mgr = [MTLCaptureManager sharedCaptureManager];
        [mgr stopCapture];
    }
    return BM_OK;
}

void bm_release(uint64_t handle) {
    if (handle == 0) return;
    @autoreleasepool {
        id obj = (__bridge_transfer id)(void *)(uintptr_t)handle;
        (void)obj;
    }
}
