# ============================================================================
# orisign — SQIsign (level 1) + ML-KEM (FIPS 203) + GPU verification backend
#
# Everything builds into a single library: liborisign.a
#   - core SQIsign (globals.c fips202.c randombytes.c)
#   - ML-KEM        (mlkem/mlkem.c)
#   - CUDA verify backend (gpu/gpu_verify.cu) — added when nvcc is present
#
# Works on Linux (Rocky Linux 10.x tested) and OpenBSD (CPU-only parts).
# On systems without CUDA the GPU object is skipped automatically.
# ============================================================================

CC       ?= cc
AR       ?= ar

# --- OS detection ----------------------------------------------------------
UNAME_S := $(shell uname -s)
ifeq ($(UNAME_S),OpenBSD)
  # OpenBSD: no -march=native issues, GMP lives in /usr/local (packages)
  NATIVE_CFLAGS := -O2 -pipe
  CPPFLAGS      += -I/usr/local/include
  LDFLAGS       += -L/usr/local/lib
else
  NATIVE_CFLAGS := -O3 -march=native
endif

# --- CUDA detection --------------------------------------------------------
# CUDA_PATH can be overridden to point at the toolkit prefix.
# HAVE_CUDA=0 skips CUDA tool probes for an explicit CPU-only build.
ifneq ($(HAVE_CUDA),0)
  NVCC := $(or $(shell command -v nvcc 2>/dev/null),$(if $(CUDA_PATH),$(CUDA_PATH)/bin/nvcc))
  ifeq ($(shell test -x "$(NVCC)" && echo 1),1)
    HAVE_CUDA := 1
    # toolkit prefix = $(NVCC)/../.. (e.g. /usr/local/cuda-13.3/bin/nvcc)
    CUDA_PATH := $(abspath $(NVCC)/../..)
  else
    HAVE_CUDA := 0
  endif
endif

# GPUs to target with the CUDA backend (override with CUDA_ARCH=...).
# Default: ONLY the installed GPU's native arch (via nvidia-smi) — keeps
# ptxas fast on big kernels. Add portable PTX (and/or more sm_XX codes) with:
#   make CUDA_ARCH="-gencode arch=compute_75,code=sm_75 -gencode arch=compute_90,code=compute_90"
ifeq ($(HAVE_CUDA),1)
  ifeq ($(origin CUDA_ARCH),undefined)
    CUDA_ARCH_DETECT := $(shell nvidia-smi --query-gpu=compute_cap --format=csv,noheader 2>/dev/null | head -1 | tr -d ' .')
    ifneq ($(CUDA_ARCH_DETECT),)
      CUDA_ARCH := -gencode arch=compute_$(CUDA_ARCH_DETECT),code=sm_$(CUDA_ARCH_DETECT)
    else
      CUDA_ARCH := -gencode arch=compute_75,code=sm_75
    endif
  endif
endif

# ptxas optimization level for device code. -O2 compiles several times faster
# than the default -O3 with negligible impact for this integer-heavy kernel.
# Override with PTXAS_OPT=-O3 if you want maximum ptxas effort.
PTXAS_OPT ?= -O2

# Number of parallel cicc/ptxas jobs nvcc may use (0 = all cores).
NVCC_THREADS ?= 0

# --- Flags -----------------------------------------------------------------
# The core SQIsign arithmetic (mod.h) relies on unsigned wraparound and
# pointer-punning on POD structs; keep the same discipline as upstream.
CORE_CFLAGS  := $(NATIVE_CFLAGS) -DNDEBUG -fomit-frame-pointer -funroll-loops \
                -fno-tree-vectorize -fwrapv -fno-strict-aliasing -fPIC -std=gnu11
NVFLAGS      := -O3 $(CUDA_ARCH) -std=c++17 --threads $(NVCC_THREADS) -Xptxas $(PTXAS_OPT)

# --- Objects ---------------------------------------------------------------
LIBNAME  := liborisign.a
OBJS     := globals.o fips202.o randombytes.o mlkem/mlkem.o
ifeq ($(HAVE_CUDA),1)
OBJS     += gpu/gpu_verify.o
else
# CPU stubs keep the gpu_verify.h API linkable without CUDA (e.g. OpenBSD)
OBJS     += gpu/gpu_stubs.o
endif

# --- Targets ---------------------------------------------------------------
.PHONY: all libs clean test-bench help

all: $(LIBNAME)
	@echo ""
	@echo "=== orisign build summary ==="
	@echo "  library          : $(LIBNAME)  (SQIsign core + ML-KEM"
ifeq ($(HAVE_CUDA),1)
	@echo "                     + GPU verify backend, CUDA: $(NVCC))"
else
	@echo "                     ; GPU backend SKIPPED — nvcc not found)"
endif
	@echo "  benchmarks       : bench_mlkem"
ifeq ($(HAVE_CUDA),1)
	@echo "                     bench_gpu_verify"
endif
	@echo ""
	@echo "Run 'make bench' to build and run the test/benchmark binaries."

libs: $(LIBNAME)

$(LIBNAME): $(OBJS)
	$(AR) rcs $@ $^
	@echo "Library $(LIBNAME) created."

%.o: %.c
	$(CC) $(CORE_CFLAGS) $(CPPFLAGS) -c $< -o $@

mlkem/mlkem.o: mlkem/mlkem.c mlkem/mlkem.h fips202.h randombytes.h
	$(CC) $(CORE_CFLAGS) $(CPPFLAGS) -I. -c $< -o $@

ifeq ($(HAVE_CUDA),1)
gpu/gpu_verify.o: gpu/gpu_verify.cu \
    gpu/gpu_verify.h gpu/gpu_types.cuh gpu/gpu_constants.cuh gpu/gpu_field.cuh \
    gpu/gpu_mp.cuh gpu/gpu_shake.cuh gpu/gpu_ec.cuh gpu/gpu_theta.cuh \
    gpu/gpu_verify.cuh types.h constants.h
	$(NVCC) $(NVFLAGS) $(CPPFLAGS) -I. -c $< -o $@
endif

# ---------------------------------------------------------------------------
# binaries
# ---------------------------------------------------------------------------

orisign: orisign.c $(LIBNAME)
	$(CC) $(CORE_CFLAGS) $(CPPFLAGS) orisign.c -L. -lorisign $(LDFLAGS) -lm -lgmp -o orisign

bench_mlkem: mlkem/bench_mlkem.c $(LIBNAME)
	$(CC) $(NATIVE_CFLAGS) -O2 $(CPPFLAGS) -I. -Imlkem -o $@ \
	  mlkem/bench_mlkem.c -L. -lorisign $(LDFLAGS) -lm

ifeq ($(HAVE_CUDA),1)
test_sig_attacks: test/test_sig_attacks.c $(LIBNAME)
	$(CC) $(NATIVE_CFLAGS) -O2 $(CPPFLAGS) -I. -Igpu -c test/test_sig_attacks.c -o test/test_sig_attacks.o
	$(NVCC) $(NVFLAGS) -o $@ test/test_sig_attacks.o -L. -lorisign $(LDFLAGS) -lm -lgmp
else
test_sig_attacks: test/test_sig_attacks.c $(LIBNAME)
	$(CC) $(NATIVE_CFLAGS) -O2 $(CPPFLAGS) -I. -Igpu -o $@ \
	  test/test_sig_attacks.c -L. -lorisign $(LDFLAGS) -lm -lgmp
endif

ifeq ($(HAVE_CUDA),1)
bench_gpu_verify: gpu/bench_gpu_verify.c $(LIBNAME)
	$(CC) $(NATIVE_CFLAGS) -O2 $(CPPFLAGS) -I. -Igpu -c gpu/bench_gpu_verify.c -o gpu/bench_gpu_verify.o
	$(NVCC) $(NVFLAGS) -o $@ gpu/bench_gpu_verify.o \
	  -L. -lorisign -L$(CUDA_PATH)/lib64 -lcudart $(LDFLAGS) -lm -lgmp
endif

# ---------------------------------------------------------------------------
# test / benchmark
# ---------------------------------------------------------------------------

BENCH_DEPS := bench_mlkem
ifeq ($(HAVE_CUDA),1)
BENCH_DEPS += bench_gpu_verify
endif

bench: $(BENCH_DEPS)
	@echo "=== ML-KEM (FIPS 203) tests ==="
	./bench_mlkem
ifeq ($(HAVE_CUDA),1)
	@echo ""
	@echo "=== SQIsign GPU verification ==="
	./bench_gpu_verify
endif

# Wall-clock guard so a hang in any adversarial-search path fails the
# harness instead of blocking CI forever (skipped when timeout is absent).
test-attacks: test_sig_attacks
	@echo "=== SQIsign signature attack harness ==="
	@if command -v timeout >/dev/null 2>&1; then timeout 1800 ./test_sig_attacks; else ./test_sig_attacks; fi

ifeq ($(HAVE_CUDA),1)
test_forgery: test/test_forgery.c $(LIBNAME)
	$(CC) $(NATIVE_CFLAGS) -O2 $(CPPFLAGS) -I. -Igpu -c test/test_forgery.c -o test/test_forgery.o
	$(NVCC) $(NVFLAGS) -o $@ test/test_forgery.o -L. -lorisign $(LDFLAGS) -lm -lgmp -lstdc++
else
test_forgery: test/test_forgery.c $(LIBNAME)
	$(CC) $(NATIVE_CFLAGS) -O2 $(CPPFLAGS) -I. -Igpu -o $@ \
	  test/test_forgery.c -L. -lorisign $(LDFLAGS) -lm -lgmp
endif

test-forgery: test_forgery
	@echo "=== SQIsign forgery/transplant test ==="
	@if command -v timeout >/dev/null 2>&1; then timeout 1800 ./test_forgery; else ./test_forgery; fi

# Sanitizer build of the attack harness (CPU-only: links the GPU stubs).
# Compiles the sources directly so the instrumented static-inline verify
# path in the harness translation unit is covered, asserts included.
ASAN_CC := $(shell command -v clang >/dev/null 2>&1 && echo clang || echo $(CC))
test_sig_attacks_asan: test/test_sig_attacks.c globals.c fips202.c randombytes.c mlkem/mlkem.c gpu/gpu_stubs.c
	$(ASAN_CC) -O1 -g -std=gnu11 -fsanitize=address,undefined -fno-sanitize-recover=all \
	  -I. -Igpu -o $@ test/test_sig_attacks.c globals.c fips202.c randombytes.c \
	  gpu/gpu_stubs.c mlkem/mlkem.c -lm -lgmp

test-asan: test_sig_attacks_asan
	@echo "=== SQIsign signature attack harness (ASan/UBSan) ==="
	@if command -v timeout >/dev/null 2>&1; then timeout 1800 ./test_sig_attacks_asan; else ./test_sig_attacks_asan; fi

test: bench test-attacks test-forgery

# ---------------------------------------------------------------------------

clean:
	@rm -f *.o mlkem/*.o gpu/*.o $(LIBNAME) \
	  orisign bench_mlkem bench_gpu_verify test_sig_attacks test_sig_attacks_asan test_forgery
	@echo "Clean!"

help:
	@echo "Targets:"
	@echo "  make all        - build liborisign.a (SQIsign + ML-KEM [+ GPU if nvcc found])"
	@echo "  make bench      - build and run ML-KEM KAT tests and GPU verify bench"
	@echo "  make orisign    - CPU sign/verify profiling binary"
	@echo "  make clean"
	@echo ""
	@echo "Variables: CC, CUDA_PATH, CUDA_ARCH (GPU arch list), PTXAS_OPT,"
	@echo "          NVCC_THREADS, CPPFLAGS, LDFLAGS"
