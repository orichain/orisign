# Contributing

Thanks for your interest in contributing! This repository contains a
post-quantum cryptography toolkit:

- **SQIsign (level 1)** — isogeny-based signatures (core, CPU-only).
- **GPU verification backend** — bit-exact CUDA port of the SQIsign
  verifier for high-throughput batch verification.
- **ML-KEM (FIPS 203)** — KEM (ML-KEM-512/768/1024), validated against
  the official FIPS 203 test vectors.

## Supported platforms

- Rocky Linux 10.3 (with CUDA 13.x — GPU backend enabled when nvcc exists)
- OpenBSD 7.9 (CPU-only; the GPU backend is skipped automatically)

Code that only works on one of these must be clearly guarded and degrade
gracefully elsewhere (see `Makefile` CUDA detection).

## Getting started

```sh
make            # libraries
make bench      # ML-KEM KAT tests + GPU verify cross-check/benchmark
```

## Ground rules

1. **Correctness is non-negotiable.**
   - The GPU verifier is a bit-exact port of `protocols_verify()`
     (`orisign.h`). `bench_gpu_verify` cross-checks CPU vs GPU results on
     every run, including tampered signatures — keep it green.
   - ML-KEM changes must keep `bench_mlkem` green (official FIPS 203 KATs,
     including the implicit-rejection vectors).
2. **Keep constants in sync.** `gpu/gpu_constants.cuh` mirrors the
   precomputed data in `globals.c`. A change to one requires the other in
   the same commit.
3. **Device-code rules** (see `AGENTS.md` for the full list): no VLAs, no
   recursion, fixed-size arrays, no GMP on device, layout parity between
   `gsig_t`/`gpk_t` and the host structs.
4. **Portability.** Use `randombytes()` (not raw `getrandom`), plain C11,
   and keep OpenBSD 7.9 building (`pkg_add gmp` + `make`).
5. **Licenses.** Preserve license headers of third-party files
   (`fips202.*`, `randombytes.*`); KAT headers in `mlkem/` are
   NIST/ACVP-derived test data.
6. **Commits.** Make focused, self-contained commits. Build and test
   before committing (see checklist below). The repository owner performs
   pushes.

## Checklist before committing

```sh
make clean && make
./bench_mlkem        # expect: ALL TESTS PASSED
./bench_gpu_verify   # expect: ALL CHECKS PASSED (GPU machines)
```

Then review `git diff --stat` and remove any stray binaries.

## Code style

- C11 for host code, C++17 for the `.cu` (nvcc default) — keep device code
  C-like.
- Follow the existing naming (`fp_*`, `ec_*`, `theta_*` for CPU;
  `gpu_*` for device ports; `mlkem*` for the KEM).
- 2-space indentation, as in the existing code.
- Prefer `static inline` / `__device__ __forceinline__` for the
  performance-critical arithmetic, as done throughout the codebase.

## Reporting issues

Include: platform (`uname -a`), compiler version, CUDA version (if
applicable), the failing command, and the full output. For GPU issues,
also include `nvidia-smi` output.
