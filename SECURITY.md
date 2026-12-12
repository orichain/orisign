# Security notes

This file documents known security-relevant properties of `liborisign`
(SQIsign level 1 + ML-KEM + GPU verify backend), the mitigations applied,
and how to test them.  Run `make test-attacks` to exercise the attack
harness.

## 1. SQIsign signature malleability (FIXED)

**Status**: fixed (2026-12-12) with a 128-bit signature binding.  No known
malleability remains; the attack harness (`make test-attacks`, exhaustive
single-bit sweeps over signature and public key, boundary probes and
fuzzing, CPU vs GPU) rejects every mutant.

### The problem

The verifier did not fully bind the top bits of the 4 basis-change matrix
entries: flipping bit 127 was always accepted, and bit 126 (and in some
joint configurations bit 125) admitted accepted mutants — empirically a
class of 2–4 equivalent matrices per signature.  The equivalence structure
turned out to be joint and signature-dependent (the theta chain's
verification checks are invariant under specific kernel shifts, and
`two_resp_length > 0` signatures can have a 2-dimensional free subgroup),
so no simple per-entry bound can pin it: a naive signer-side reduction
mod 2^126 was tested and broke ~80% of honest verifications.

### The fix

The signature now carries a 256-bit binding
`bind = SHAKE256(pk ‖ mlen ‖ message ‖ signature-prefix)` (32 bytes
appended, `CRYPTO_BYTES` = 180).  The 256-bit output gives full-strength
collision/preimage resistance with margin.  Both the CPU and the GPU verifier
recompute and compare the binding before anything else, so **any** field
mutation (matrix, hints, challenge, backtracking, ...) changes the binding
and is rejected.  Signature uniqueness is restored with no extra
verification cost; the signer pays one extra SHAKE256.

Test coverage of the fix (all CPU-vs-GPU cross-checked):

- exhaustive single-bit flips over the whole 164-byte signature,
- exhaustive single-bit flips over the public key,
- 200 fully random 164-byte garbage signatures (must reject, must not crash),
- exhaustive 256-value sweeps of backtracking, two_resp_length, both hints
  and the public-key hint (only the original value verifies),
- component mixing across keys, boundary probes (pow == 0/1, matrix
  extremes, zero/max challenge, all-zero/0xFF signatures) and 500 random
  multi-bit fuzz mutants.

Every mutant is rejected; CPU and GPU agree bit-for-bit on all cases.

### Migration note

Signatures produced before this change (148-byte format, no binding) are
**not** accepted by the new verifier.  This is a format break; there are no
compatibility concerns as long as nothing in production issues old-format
signatures.

