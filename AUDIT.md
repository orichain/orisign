# Security audit notes — liborisign

Prepared 2026-12-12. Covers commits `857ef31` … `0c357f5` (CUDA GPU
verification backend, ML-KEM, attack harness, malleability fix, 256-bit
signature binding).

This document records the audit performed by the development process so
that an external auditor can verify each claim and focus on the remaining
open questions.  Every finding below is reproducible with the commands in
§4.

## 1. Scope

| Component            | What was audited                                                    |
|----------------------|---------------------------------------------------------------------|
| SQIsign core         | field arithmetic, EC/theta isogeny paths, sign/verify protocols, serialization |
| Signature malleability | exhaustive mutation sweeps, equivalence-class analysis, fix design |
| Verification robustness | malformed-input handling (DoS), boundary values                     |
| ML-KEM (FIPS 203)    | all three parameter sets against official KATs and the pq-crystals kyber reference |
| GPU backend          | bit-exactness vs CPU on accept AND reject paths, build behavior     |
| Build/portability    | Rocky Linux 10.3 (CUDA + no-CUDA), OpenBSD 7.9 path (static + no-CUDA build) |

Out of scope (see §5): side-channel analysis, formal verification,
third-party review, live OpenBSD VM test.

## 2. Findings and fixes

### F1 — SQIsign signature malleability (fixed)

**Finding.** The verifier did not fully bind the top bits of the 4
basis-change matrix entries. Bit 127 of each entry was never checked;
bits 126 and (in some joint configurations) 125 admitted accepted
mutants. Empirically each signature had an equivalence class of 2–4
matrices, all verifying for the same message/key. Impact: signature
malleability only (no forgery — the challenge binds the message).

**History.**
1. A naive fix (signer-side reduction of the entries mod 2^126 +
   tightened verifier bound) was tested and **reverted**: it broke ~80%
   of honest verifications, proving the verification genuinely depends on
   the top bits in a signature-dependent way.
2. A δ-probing approach (signer finds the single free direction, verifier
   checks both variants + min-rule) worked for `two_resp_length == 0`
   (classes are exactly pairs there) but **failed for
   `two_resp_length > 0`**, where the free subgroup can be 2-dimensional
   (classes of 4).
3. **Final fix**: a 256-bit binding `bind = SHAKE256(pk ‖ mlen ‖ message ‖
   signature prefix)` appended to the signature (`CRYPTO_BYTES` 148 →
   180). Both CPU and GPU verifiers recompute it first; any field
   mutation changes the binding and is rejected. This pins the signature
   up to the collision/preimage resistance of SHAKE256 (2^256).

**Migration.** 148-byte signatures (pre-binding format) are rejected by
the new verifier. Format break, documented.

### F2 — Denial of service on malformed inputs (fixed)

- `find_nA_x_coord()` asserted `!fp2_is_square(A)`: a tampered
  signature/key making `A` a square while the hint claims otherwise
  aborted the process. Now rejected (`ec_curve_to_basis_2f_from_hint`
  returns failure).
- The point searches in `find_nA_x_coord()` / `find_nqr_factor()` were
  unbounded and could loop forever on adversarial curves. Now capped
  (384 / 512 iterations) and fail closed.
- `signature_from_bytes` and the canonical check guard against
  absurd `backtracking` values (unsigned underflow → out-of-bounds read).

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

After the fixes: official ACVP-converted FIPS 203 KATs pass for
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

All tests cross-check the CPU and GPU verifiers bit-for-bit where
applicable.

| Suite | Coverage |
|-------|----------|
| `test_sig_attacks` (5832 cases/run GPU, 5818 CPU-only) | exhaustive single-bit flips over the whole 180-byte signature and the 65-byte public key via both `protocols_verify()` and the public `sqisign_verify()` byte API; siglen/NULL misuse; 200 fully random garbage signatures; exhaustive 256-value sweeps of backtracking / two_resp_length / hints / pk-hint; forgery attempts (wrong message, wrong key, cross-key, third key); **bind-recomputing attacker** (top-bit matrix flips, transplants, field mutations with a fresh binding); non-canonical Fp encodings (+p aliases, ==p, 2^256−1); message edge cases (empty/NUL/binary/64 KiB); GPU batch-API robustness (NULL/empty/oversize/mixed); adversarial curves/hints with recomputed bind reaching the bounded basis searches; component mixing across keys; boundary probes (pow == 0/1, matrix extremes, zero/max challenge, all-zero / 0xFF signatures); 500 random multi-bit fuzz mutants. Result: 0 accepted mutants. |
| `test_sig_attacks_asan` (`make test-asan`) | same harness under ASan+UBSan (CPU stubs), leak check on. Clean after the §4a fixes. |
| `compute-sanitizer` memcheck | `bench_gpu_verify 64`: 0 errors. |
| `bench_mlkem` | official FIPS 203 KATs (2 vectors × 3 parameter sets) incl. implicit rejection; roundtrip ×100; exhaustive single-bit ciphertext sweep (27 392 mutations — 0 reproduce the shared secret). |
| `bench_gpu_verify` | CPU vs GPU cross-check on valid and tampered signatures; batch throughput. |
| `orisign` | 100/100 sign → verify. |
| Field arithmetic | 200 000 random mul/sqr/add/sub cases cross-checked against GMP (Montgomery model with signed limb-4). |
| Build | full CUDA build and no-CUDA build (OpenBSD path: GPU stubs, arc4random via randombytes). |

## 4. Reproducibility

```sh
git checkout 0c357f5
make clean && make
make bench          # ML-KEM KATs + GPU verify cross-check/benchmark
make test-attacks   # attack harness (expect: failures 0, ALL ATTACKS REJECTED)
make orisign && ./orisign   # expect 100/100 sign and verify
make test-asan              # ASan/UBSan harness (CPU stubs; needs clang or gcc ASan runtime)
```

No-CUDA / OpenBSD path:

```sh
env PATH=/usr/bin:/bin make && env PATH=/usr/bin:/bin make bench_mlkem test_sig_attacks
```

## 4a. Addendum — deep audit after `0c357f5` (2026-12-12)

A second pass with byte-API-level probing, a bind-recomputing attacker
model, ASan/UBSan and compute-sanitizer found the following.  All are
fixed and covered by harness sections 10–16.

### F6 — Public API accepted every invalid signature (critical, fixed)

`sqisign_verify()` returned 0 (success) on binding mismatch and ignored
`siglen`.  Probe evidence (pre-fix): byte flips at 11/11 sampled
positions, wrong message, wrong pk, and siglen ∈ {0…244} all returned 0.
The old garbage section's check was inverted (`!= 0` treated as failure),
masking it.  Fix: fail-closed returns, exact-length and NULL checks,
canonical-encoding checks, constant-time binding compare; harness §10
exhaustively flips all 1440 signature bits and 520 pk bits through the
byte API.

### F7 — Binding is recomputable; top matrix bits remained malleable (fixed)

The 256-bit bind is an unkeyed hash of public data.  Recomputing it after
mutation (probe: flip + `compute_bind`) left a large equivalence class:
bit f−1 toggles of any subset of entries always verified, and bit f−2
toggles verified for a signature-dependent subspace (e.g. masks
{5,10,15}, {1,4,5,10,11,14,15} across sampled signatures).  Fix: canonical
bound tightened to entries < 2^(f−2) on CPU and GPU; the signer clears
both bits, self-verifies, and retries with a fresh commitment when
clearing f−2 leaves the class (expected a few attempts; capped at 64,
then signing fails closed).  Format break: pre-canonicalization
signatures are rejected.  Harness §11 covers single/joint/combined
top-bit patterns with recomputed binds on multiple signatures.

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
Harness §16 drives these paths with recomputed binds under a timeout.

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

Validation after fixes: `make bench` green (ML-KEM KATs + GPU
cross-check), `make test-attacks` 5832/5832 rejected (10 s), ASan/UBSan
harness clean with leak check, compute-sanitizer memcheck 0 errors,
no-CUDA build + harness green, `./orisign` 100/100 sign+verify
(~0.26 s/sign including canonicalization retries, ~3.2 ms/verify CPU).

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
6. **The theta-chain verification checks** (verify mode) discriminate
   between equivalent kernel representatives (the root cause of F1); they
   are inherited from upstream. The binding plus the tightened canonical
   matrix bound (F7) pin the known free directions, but the checks remain
   representation-sensitive in principle — worth a close review, in
   particular for the `pow_dim2_deg_resp == 0` path, which random signing
   essentially never reaches and fuzzing cannot cover densely.

## 6. Where an external auditor should focus

- `orisign.h`: `hash_to_challenge`, `protocols_verify` (binding placement,
  challenge recomputation), `compute_and_set_basis_change_matrix`.
- `theta.h` / `ec.h`: the verify-mode checks and their invariants (F1 root
  cause), the capped searches (F2).
- `mlkem/mlkem.c`: NTT/basemul/compress against FIPS 203 §4–§6.
- `gpu/gpu_*.cuh`: bit-exactness discipline and the inlining budget.
- `api.h`: serialization round-trips, the binding computation, and the
  `siglen` handling (the API reads exactly `CRYPTO_BYTES`).
