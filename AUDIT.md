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
| `test_sig_attacks` (3584 cases/run) | exhaustive single-bit flips over the whole 180-byte signature and the 65-byte public key; 200 fully random garbage signatures; exhaustive 256-value sweeps of backtracking / two_resp_length / hints / pk-hint; forgery attempts (wrong message, wrong key, cross-key); component mixing across keys; boundary probes (pow == 0/1, matrix extremes, zero/max challenge, all-zero / 0xFF signatures); 500 random multi-bit fuzz mutants. Result: 0 accepted mutants. |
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
```

No-CUDA / OpenBSD path:

```sh
env PATH=/usr/bin:/bin make && env PATH=/usr/bin:/bin make bench_mlkem test_sig_attacks
```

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
   are inherited from upstream. The binding mitigates the malleability,
   but the checks remain representation-sensitive — worth a close review.

## 6. Where an external auditor should focus

- `orisign.h`: `hash_to_challenge`, `protocols_verify` (binding placement,
  challenge recomputation), `compute_and_set_basis_change_matrix`.
- `theta.h` / `ec.h`: the verify-mode checks and their invariants (F1 root
  cause), the capped searches (F2).
- `mlkem/mlkem.c`: NTT/basemul/compress against FIPS 203 §4–§6.
- `gpu/gpu_*.cuh`: bit-exactness discipline and the inlining budget.
- `api.h`: serialization round-trips, the binding computation, and the
  `siglen` handling (the API reads exactly `CRYPTO_BYTES`).
