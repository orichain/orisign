# Security notes

This file documents known security-relevant properties of `liborisign`
(SQIsign level 1 + ML-KEM + GPU verify backend), the mitigations applied,
and how to test them.  Run `make test-attacks` to exercise the attack
harness.

## 1. SQIsign signature malleability (open)

Different encodings of a signature for the same public key and message
can pass verification. The public, unkeyed `bind` digest checks
consistency and can be computed from the public inputs. The matrix
bound introduced in `eb87c0d` excludes some of the known alternate
encodings. The signer self-verifies the bounded matrix before returning.

A recorded CPU test run of `fc7f288` accepted a same-message variant
within the current matrix bound. Other runs passed. The cross-message
checks in the recorded forgery runs rejected all sampled attempts.
See `AUDIT.md` §4a for the scope and results.

### Signature format

`CRYPTO_BYTES` is 180: the 148-byte signature prefix is followed by a
32-byte `bind = SHAKE256(pk ‖ mlen ‖ message ‖ signature-prefix)` field.
The verifier rejects the older 148- and 164-byte formats. It also rejects
180-byte signatures whose matrix entries are outside the permitted range,
including some produced before `eb87c0d`.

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
fail, and clone/release operate on the inline state. ML-KEM's matrix
generation uses the same context API. See §1 for the separate
verification failure observed in the sanitizer build.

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
- ML-KEM key generation and encapsulation and SQIsign key generation
  and signing propagate explicit `randombytes()` errors to the caller.
  Rejection sampling still relies on a working randomness source.
- Two latent UBs found by UBSan were fixed: signed overflow in the
  extended-exponent helper (`dpe_div` on a zero operand, signing path)
  and a sign-extended seed shift in the theta splitting sampler.
