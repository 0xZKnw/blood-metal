BLOOD ?= blood
METALLIB ?= examples/precompiled/add.metallib
PRECOMPILED ?= precompiled
CAPI_OUT ?= capi/libbloodmetal.dylib

.PHONY: all example gemv roofline metallib precompiled capi bindings-test test clean

all: example gemv precompiled

example:
	$(BLOOD) build vector_add.main -o vector_add

gemv:
	$(BLOOD) build gemv.main --release -o gemv_bench

roofline:
	$(BLOOD) build perfprobe.main --release -o roofline_bench
	./roofline_bench

metallib:
	./tools/build_metallib.sh -o $(METALLIB)

precompiled: metallib
	$(BLOOD) build precompiled.main -o $(PRECOMPILED)
	./$(PRECOMPILED)

capi:
	$(BLOOD) build metal_capi --release --emit cdylib --emit-header capi/include/blood_metal.h -o $(CAPI_OUT)

bindings-test: capi
	BLOOD_METAL_LIB=$(CAPI_OUT) python3 bindings/python/test_smoke.py
	cd bindings/rust && BLOOD_METAL_LIB_DIR="$(CURDIR)/capi" cargo run --quiet --example smoke

test:
	$(BLOOD) test metal

clean:
	rm -rf vector_add gemv_bench roofline_bench $(PRECOMPILED) target .blood $(METALLIB) examples/precompiled/add.air $(CAPI_OUT) capi/.blood bindings/rust/target bindings/python/__pycache__
