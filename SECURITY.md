# Security notes

This file documents known security-relevant properties of `liborisign`
(SQIsign level 1 + ML-KEM + GPU verify backend), the mitigations applied,
and how to test them.  Run `make test-attacks` to exercise the attack
harness.

## 1. SQIsign signature malleability (FIXED)

**Status**: fixed (2026-12-12) with a 256-bit signature binding **plus** a
tightened canonical bound on the basis-change matrix.  The binding alone
is not sufficient: it is a public (unkeyed) hash, so an active attacker
can recompute it after mutating a field.  The verifier therefore also
requires every matrix entry to be < 2^(f-2) (f = 128 − backtracking),
which pins the two free top bits that the theta-chain checks leave
invariant; the signer canonicalizes into that range and self-verifies
before emitting.  No known malleability remains; the attack harness
(`make test-attacks`, 5832 cases on a GPU machine) rejects every mutant,
including bind-recomputing ones, CPU vs GPU.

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

Test coverage of the fix (all CPU-vs-GPU cross-checked where applicable):

- exhaustive single-bit flips over the whole 180-byte signature and the
  65-byte public key, through both `protocols_verify()` and the public
  `sqisign_verify()` byte API,
- 200 fully random 180-byte garbage signatures (must reject, must not crash),
- exhaustive 256-value sweeps of backtracking, two_resp_length, both hints
  and the public-key hint (only the original value verifies),
- **bind-recomputing attacker**: matrix top-bit single/joint flips,
  challenge/hint/E_aux mutations and cross-signature transplants with a
  freshly computed binding (all must reject),
- component mixing across keys, boundary probes (pow == 0/1, matrix
  extremes, zero/max challenge, all-zero/0xFF signatures) and 500 random
  multi-bit fuzz mutants,
- non-canonical Fp encodings, siglen/NULL misuse, message edge cases,
  GPU batch-API robustness, and adversarial curves reaching the bounded
  basis searches (see §2–§4 below).

Every mutant is rejected; CPU and GPU agree bit-for-bit on all cases.

### Migration note

Signatures produced before this change (148-byte format, no binding) are
**not** accepted by the new verifier.  This is a format break; there are no
compatibility concerns as long as nothing in production issues old-format
signatures.  A second break: signatures issued by a signer that does not
canonicalize the matrix (any entry ≥ 2^(f−2)) are also rejected.

## 2. Public API verification (fixed)

`sqisign_verify()` in `api.h` previously returned success (0) when the
binding comparison failed, and ignored `siglen` entirely (always reading
`CRYPTO_BYTES`).  Every tampered signature, wrong message and wrong key
tested through the byte API was accepted.  The garbage-signature section
of the old harness also had its pass/fail condition inverted, which is
why this shipped unnoticed.  The API now fails closed: nonzero return on
binding mismatch, `siglen != CRYPTO_BYTES`, NULL arguments, and
non-canonical Fp encodings of the public-key or auxiliary-curve
coefficient (see §4).  `sqisign_sign()` likewise validates its arguments
and a malformed secret-key encoding instead of signing with a garbage
basis.

## 3. SHAKE context allocation (fixed)

The bundled `fips202` contexts heap-allocated their Keccak state on every
incremental init (`malloc` + `exit(111)` on failure), and no caller on the
SQIsign path ever released it — roughly 200 bytes leaked per SHAKE call
(one `hash_to_challenge` alone performs ~66 inits), an unbounded leak and
eventual OOM for any long-lived verifier, plus a process exit under
memory pressure.  Contexts are now inline arrays: initialization cannot
fail, clone/release are plain copies/wipes.  ML-KEM's matrix generation
used the same functions and no longer needs its manual `sc.ctx = state`
alias.  `make test-asan` (ASan/UBSan + leak check) is clean.

## 4. Bounded searches and canonical encodings (fixed)

With a recomputed binding an attacker reaches the basis-reconstruction
searches in `find_nA_x_coord` / `find_nqr_factor` with fully crafted
curves.  The CPU `find_nqr_factor` could restart forever at its cap; the
GPU versions had no cap at all and an 8-bit counter that wrapped.  Both
searches are now capped (4096 steps, fail-closed) on CPU and GPU, the GPU
also gained the CPU's square-A hint guard, and `mp_shiftl` guards the
shift-by-64 case the tightened canonical bound can now reach.  Byte-level
parsers reject Fp encodings ≥ p (`fp2_encoding_is_canonical`) because
`fp_decode` maps them inconsistently (zero or a partial residue) and its
status word was discarded.

## 5. Residual notes

- Signing is not constant-time and secret-key material is not wiped from
  GMP temporaries; treat the signing machine and key storage as trusted.
  A malformed (but locally supplied) secret key can still trip asserts in
  the signer; the verifier path from untrusted bytes is assert-free on
  the reachable checks exercised by the harness.
- Ignored `randombytes()` failures (ML-KEM keygen/encaps, two SQIsign
  sampling helpers) now fail closed or fall back deterministically
  instead of consuming uninitialized stack bytes.
- Two latent UBs found by UBSan were fixed: signed overflow in the
  extended-exponent helper (`dpe_div` on a zero operand, signing path)
  and a sign-extended seed shift in the theta splitting sampler.

