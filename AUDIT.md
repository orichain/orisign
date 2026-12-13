# Security review notes — liborisign

The initial review on 2026-12-12 covered `857ef31` through `0c357f5`.
The addendum in §4a records fixes and observations through `fc7f288`.

These are development findings and test results. Section 5 lists
open questions for independent review.

Later commits removed the public digest from the signature (back to
the 148-byte layout) and added signer-side mutant probing. Those
changes are not covered by the review below; re-run the harness on
the current tree for current results.

## 1. Scope

| Component            | What was audited                                                    |
|----------------------|---------------------------------------------------------------------|
| SQIsign core         | field arithmetic, EC/theta isogeny paths, sign/verify protocols, serialization |
| Signature malleability | exhaustive mutation sweeps, equivalence-class analysis, fix design |
| Verification robustness | malformed-input handling (DoS), boundary values                     |
| ML-KEM               | all three parameter sets against the KATs in `mlkem/` and pq-crystals kyber reference tests |
| GPU backend          | CPU/GPU agreement on sampled accept and reject paths, build behavior |
| Build/portability    | Rocky Linux 10.3 (CUDA + CPU-only builds); OpenBSD 7.9 target only (no live test) |

Out of scope (see §5): side-channel analysis, formal verification,
third-party review, live OpenBSD VM test.

## 2. Findings and fixes

### F1 — SQIsign signature malleability (open)

Multiple basis-change matrices can verify for the same message and
public key. An earlier attempt to reduce the matrix entries broke
honest verification for some signatures and was reverted.

Commits `f71eb27` and `0c357f5` appended and extended a public digest,
bringing `CRYPTO_BYTES` to 180. The digest can be recomputed from public
data. See F7 for the matrix bound and the remaining acceptance of some
alternate encodings under that bound.

**Migration.** The current byte verifier accepts only the 148-byte layout
and rejects the intervening 164- and 180-byte formats. The canonical
matrix bound still applies to signatures from the original 148-byte
implementation. See `SECURITY.md`.

### F2 — Denial of service on malformed inputs (fixed)

- `find_nA_x_coord()` asserted `!fp2_is_square(A)`: a tampered
  signature/key making `A` a square while the hint claims otherwise
  aborted the process. Now rejected (`ec_curve_to_basis_2f_from_hint`
  returns failure).
- The CPU and GPU verifiers now cap `find_nA_x_coord()` and
  `find_nqr_factor()` at 4096 and propagate search failure.
- The matrix bound check rejects excessive `backtracking` values before
  computing the shift.

### F3 — ML-KEM implementation bugs (fixed, KAT-validated)

Found by differential testing against the pq-crystals kyber reference
implementation on identical seeds:

- `basemul` zeta indexing read out of bounds (`zetas[64+j]` for j < 128;
  correct is `zetas[64 + j/2]` with sign (−1)^j per FIPS 203 MultiplyNTTs).
- CBD_η3 used wrong shift pattern (now `t, t>>1, t>>2` with mask
  0x00249249, matching FIPS 203 SamplePolyCBD).
- `poly_tomont` used 2^16 mod q (2285) instead of 2^32 mod q (1353).
- `poly_frombytes` was missing the `& 0xFFF` mask (12-bit decoding).
- NTT output was not reduced into [0, q) before `ByteEncode_12`.

After the fixes: the FIPS 203 KATs in `mlkem/` pass for
ML-KEM-512/768/1024 including the implicit-rejection negative vectors.

### F4 — orisign.c stack overflow (fixed)

The demo allocated `CRYPTO_BYTES` for a buffer that
`sqisign_sign()` fills with signature‖message. Fixed.

### F5 — GPU build-time hang (fixed)

`__forceinline__` on the whole device call tree produced a giant kernel;
`ptxas` ran for 15+ minutes at 5.4 GB RSS. Fixed with an inlining budget
(only leaf ops inlined, `__noinline__` elsewhere), native-arch-only
default and `-Xptxas -O2`; compile is now ~8 s.

## 3. Test coverage

The GPU benchmark and GPU-enabled attack suites cross-check CPU and
GPU accept/reject decisions for the inputs they exercise.

| Suite | Coverage |
|-------|----------|
| `test_sig_attacks` | Byte and struct APIs, malformed inputs, bounded searches, and altered signatures, messages and public keys. It can detect the same-message variants in F7. |
| `test_forgery` | Same-message mutations alongside cross-message and cross-key checks. See F7 for the distinction between those results. |
| `test_sig_attacks_asan` (`make test-asan`) | CPU attack suite under ASan and UBSan. The acceptance checks can fail for F7 independently of sanitizer findings. |
| `bench_mlkem` | FIPS 203 KATs in `mlkem/` (2 vectors × 3 parameter sets) incl. implicit rejection; roundtrip ×100; exhaustive single-bit ciphertext sweep (27 392 mutations — 0 reproduce the shared secret). |
| `bench_gpu_verify` | CPU vs GPU cross-check on valid and tampered signatures; batch throughput. |
| `orisign` | CPU sign-and-verify profiling demo (not an assertion suite). |
| Build | CUDA and CPU-only builds on Rocky Linux. No live OpenBSD build was verified. |

## 4. Build and benchmark

```sh
integrationtest/run.sh bench
integrationtest/run.sh --cpu-only bench
```

The harness records the revision and per-step results. CPU-only mode
simulates a host without CUDA on the current operating system.

## 4a. Addendum — review after `0c357f5`

A second pass covered the byte API, the public digest, and sanitizer
builds. The API and resource-handling fixes are described below; F7
remains open.

### F6 — Public API reported success on a digest mismatch (fixed)

`sqisign_verify()` returned 0 (success) on binding mismatch and ignored
`siglen`.  Probe evidence (pre-fix): byte flips at 11/11 sampled
positions, wrong message, wrong pk, and siglen ∈ {0…244} all returned 0.
The old garbage section's check was inverted (`!= 0` treated as failure),
masking it. The historical fix added fail-closed returns, exact-length
and NULL checks, and canonical-encoding checks. Harness §10 exercises
these checks and flips every bit of the current signature and public
key encodings through the byte API.

### F7 — Matrix malleability under the current bound (open)

Commit `eb87c0d` tightened the matrix bound on CPU and GPU. The signer
normalizes the entries, self-verifies, and retries with a fresh
commitment if the normalized signature fails. The bound rules out
alternate encodings outside its permitted range.

Local ASan/UBSan test runs of `fc7f288` reported both a pass
(`20261213T055334Z-100950`) and a failure (`20261213T060419Z-104040`).
The failed run accepted one same-message signature variant within the
matrix bound. The failure came from the harness's acceptance check.
The local forgery checks also reported intermittent same-message
acceptance; their sampled cross-message cases were rejected.

### F8 — SHAKE contexts leaked heap memory and could exit(111) (fixed)

Every `shake*_inc_init`/`*_absorb` malloc'd its state; no SQIsign caller
released it and `hash_to_challenge` re-inits the same context ~66 times.
ASan measured 1,968,096 bytes leaked in 9,462 allocations over one
harness run (~13.5 KB per full verify) — unbounded growth in a verifier
service, plus `exit(111)` on OOM inside cryptographic code.  Contexts
are now inline arrays (no allocation, no failure path); ML-KEM's manual
`sc.ctx = state` alias removed.  KATs remain green.

### F9 — Unbounded basis searches reachable with crafted curves (fixed)

`find_nqr_factor` (CPU) restarted at the same n forever once n hit its
cap; GPU `find_nA_x_coord` used a wrapping `uint8_t` counter with no cap
and GPU `find_nqr_factor` no cap — a crafted pk/signature with recomputed
bind could hang a CPU thread or a GPU warp indefinitely.  Both searches
are capped at 4096 steps and fail closed (CPU + GPU mirror), the GPU
gained the square-A hint guard, and `mp_shiftl`/`gpu_mp_shiftl` guard
shift 0 / ≥64 (reachable via the tightened bound at backtracking=126).
Harness §16 exercises these paths under a timeout.

### F10 — Non-canonical encodings, ignored RNG failure, latent UB (fixed)

`fp_decode` maps encodings ≥ p to zero or a partial residue and its
status was discarded, so byte parsers accepted alias encodings of the
same field element in principle; `sqisign_verify`/`sqisign_sign` now
require canonical encodings (< p).  Ignored `randombytes()` returns in
ML-KEM keygen/encaps (uninitialized coins/message on failure),
`ibz_rand_interval_i`, and the theta sampler are now checked.  UBSan
found and we fixed signed-overflow UB in `dpe_div`/`dpe_mul` on zero
operands (signing Tate path) and a sign-extended shift in
`sample_random_index`.  The `protocols_verify` C=1 assert (abortable by
a crafted struct in assert builds) is now a runtime rejection.

Recorded validation includes passing ML-KEM KATs and the CUDA
cross-check at `fc7f288`, and passing CPU-only builds. See F7 for the
intermittent acceptance failures.

## 5. Known limitations / open questions for the auditor

1. **EUF-CMA assumption.** Forgery resistance rests on the isogeny
   problem underlying SQIsign (upstream NIST-submission lineage). This is
   not empirically provable; only the structural soundness of the
   identification protocol was exercised.
2. **Side channels.** No timing/power analysis was performed. The
   implementation is not explicitly constant-time beyond the standard
   field arithmetic and the ML-KEM implicit-rejection comparison.
3. **RNG.** Signing and ML-KEM keygen/encaps depend on `randombytes()`
   (getrandom / arc4random_buf). A compromised RNG breaks all signature
   schemes; standard caveat.
4. **Provenance.** The SQIsign core is derived from the NIST-submission
   codebase with level-1 parameters (p = 5·2²⁴⁸ − 1, torsion 2^248,
   response length 126). Parameter consistency was checked, but the
   parameter choices themselves were not re-derived from the security
   analysis.
5. **OpenBSD 7.9.** Verified statically plus the no-CUDA build path
   (tested on Rocky Linux). A live OpenBSD VM test was attempted and
   skipped: no KVM on the build machine and QEMU/TCG boot hung.
6. **Theta-chain verification.** Review the equivalence classes of
   accepted kernel representatives and the matrix bound in F7. Coverage
   of the `pow_dim2_deg_resp == 0` path is limited.
7. **ML-KEM input validation.** The fixed-size public API omits the
   FIPS 203 §7.2 encapsulation-key modulus check and §7.3
   decapsulation-key hash check. The valid-key KATs and ciphertext
   rejection vectors do not cover those requirements.

## 6. Where an external auditor should focus

- `orisign.h`: `hash_to_challenge`, the challenge check in
  `protocols_verify`, and `compute_and_set_basis_change_matrix`.
- `theta.h` / `ec.h`: the verify-mode checks and their invariants (F1 root
  cause), the capped searches (F2).
- `mlkem/mlkem.c`: NTT/basemul/compress against FIPS 203 §4–§6.
- `gpu/gpu_*.cuh`: bit-exactness discipline and the inlining budget.
- `api.h`: serialization round-trips, input checks, and `siglen`
  handling (the API reads exactly `CRYPTO_BYTES` after validation).
