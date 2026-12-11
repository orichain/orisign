# AGENTS.md — rules for AI agents working in this repository

This file contains instructions for AI coding agents (and any automated
tooling). Humans should read `CONTRIBUTING.md` instead.

## Mission

This repository is a post-quantum toolkit:

1. **SQIsign (level 1)** — the isogeny-based signature scheme (core, CPU).
2. **GPU verification backend** — a bit-exact CUDA port of the SQIsign
   verifier for batch verification (`gpu/`).
3. **ML-KEM (FIPS 203)** — KEM implementation, KAT-validated (`mlkem/`).

Supported platforms: **Rocky Linux 10.3** (full, incl. CUDA 13.x) and
**OpenBSD 7.9** (CPU-only; no CUDA exists there).

## Hard rules

1. **Never break the bit-exact contract.** The GPU verifier must produce
   the same accept/reject result as the CPU `protocols_verify()` for every
   input. Any change to `gpu/*.cuh` device arithmetic MUST be re-validated
   by running `./bench_gpu_verify` (it cross-checks CPU vs GPU, including
   tampered signatures).

2. **Keep host/device constants in sync.** `gpu/gpu_constants.cuh` mirrors
   `globals.c` (FP2_CONSTANTS, EVEN_INDEX, CHI_EVAL, SPLITTING_TRANSFORMS,
   BASIS_E0_PX/QX, field constants). If you change any of these in
   `globals.c`, update the GPU copy in the same change and state that you
   did so in the commit message.

3. **Device-code restrictions** (nvcc): no VLAs, no recursion, fixed-size
   arrays sized by `GPU_MAX_*` constants in `gpu/gpu_types.cuh`, no GMP
   types on device. The host/device structs `gsig_t`/`gpk_t` must stay
   layout-compatible with `signature_t`/`public_key_t` (enforced by
   static_assert in `gpu/gpu_verify.cu`).

4. **Inlining budget (PTX size).** `__forceinline__` is reserved for tiny
   leaf ops (`gpu_fp_add`, `gpu_modadd`, copies, selects, ...). Never
   force-inline `modmul`-scale or bigger functions: the verifier kernel
   becomes one gigantic PTX blob and `ptxas` will hang/OOM the build
   machine. If you add code, use plain `__device__` and let nvcc decide.
   After touching the device code, a compile must finish in reasonable
   time (the current kernel compiles in a few minutes).

5. **ML-KEM changes require KAT proof.** `mlkem/bench_mlkem.c` validates
   keygen, encaps, decaps AND implicit rejection against official FIPS 203
   vectors for all three parameter sets. Any change to `mlkem/mlkem.c`
   must keep `./bench_mlkem` green.

6. **Portability contract.** New C code must build on both Rocky Linux
   and OpenBSD 7.9:
   - Use `randombytes()` from `randombytes.h` (has the BSD `arc4random_buf`
     path) — never call `getrandom()`/`/dev/urandom` directly.
   - No `-march=native` assumptions: keep that flag in the Makefile only.
   - Prefer plain C11; if you need `clock_gettime`, it is fine (present in
     OpenBSD libc), but keep it out of the crypto code path.
   - CUDA code must remain optional: `Makefile` detects nvcc; the GPU
     object in `liborisign.a` and `bench_gpu_verify` are skipped when it
     is absent.

7. **Do not push.** Work locally, commit at the end of a coherent change.
   Pushing is done by the repository owner only. (If you must produce
   remote work, use a fork or a patch file.)

## Build & test loop

```sh
make               # liborisign.a (SQIsign core + ML-KEM [+ GPU object if nvcc present])
make bench         # bench_mlkem (FIPS 203 KATs) + bench_gpu_verify (CPU/GPU cross-check)
make test-attacks  # test_sig_attacks: bit-flip sweeps + edge cases, CPU vs GPU
make orisign       # CPU sign/verify profiling binary (optional, slow)
```

`make bench` must pass on the primary machine (Rocky Linux 10.3 with
CUDA). On machines without a GPU, `bench_mlkem` alone must pass and the
GPU targets must be skipped, not fail.

Before committing:

1. `make clean && make` succeeds (both with and without CUDA available).
2. `./bench_mlkem` prints `ALL TESTS PASSED`.
3. `./bench_gpu_verify` prints `ALL CHECKS PASSED` (on GPU machines).
4. `./test_sig_attacks` prints `ALL NON-MALLEABLE ATTACKS REJECTED`
   (malleable mutants are documented in `SECURITY.md`; any other accepted
   mutant is a hard failure).
5. `git diff --stat` reviewed; no stray binaries/object files (see
   `.gitignore`).

## Repository map

| Path          | What it is                                        |
|---------------|---------------------------------------------------|
| `mod.h fp.h fp2.h` | Fp/Fp² arithmetic, p = 5·2²⁴⁸ − 1, 5×51-bit Montgomery form |
| `ec.h`        | Montgomery x-only curves, isogeny evaluation      |
| `theta.h`     | theta-structure isogeny chains                    |
| `orisign.h`   | protocols: keygen/sign/verify (verify is the GPU port target) |
| `globals.c`   | constants + precomputed data                      |
| `gpu/`        | CUDA port: `gpu_field.cuh` → `gpu_ec.cuh` → `gpu_theta.cuh` → `gpu_verify.cuh`; host API in `gpu_verify.{h,cu}` |
| `mlkem/`      | ML-KEM core `mlkem.c`, API `mlkem.h`, KAT headers `kat{512,768,1024}.h`, bench |

## Conventions

- Commit messages: imperative, short summary; body explains why and lists
  validation performed (e.g. `KAT: ML-KEM-768 vectors 0-1 pass`).
- New GPU functions: `gpu_` prefix, `__device__ __forceinline__`,
  mirrored 1:1 from the host function it ports; note any deviation in a
  comment.
- Keep benchmarks deterministic where possible (fixed seeds in tests);
  randomized roundtrip loops are fine.
- No third-party code without preserving its license header (see
  `fips202.*`, `randombytes.*`).
