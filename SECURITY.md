# Security notes

This file documents known security-relevant properties of `liborisign`
(SQIsign level 1 + ML-KEM + GPU verify backend), the mitigations applied,
and how to test them.  Run `make test-attacks` to exercise the attack
harness.

## 1. SQIsign signature malleability (known, inherited from upstream)

**Status**: known limitation, not a forgery. A naive canonicalization was
implemented and tested (2026-12-12) and **reverted**: reducing the matrix
entries modulo `2^(SQIsign_response_length − backtracking)` on the signer
side broke honest verification in ~80% of cases (100/100 → ~20/100).
This proves the verification genuinely depends on the top bits of the
matrix in a signature-dependent way (the accepted mutants form a
structured but joint subset of the top-bit space, not a simple ignored
region).  A correct fix therefore requires protocol-level work (canonical
kernel representatives in the theta chain), not a quick bound change —
tracked as future work for the orisium protocol design phase.

The verifier does not fully bind the top bits of the 4 entries of the
basis-change matrix `mat_Bchall_can_to_B_chall`:

- **bit 127** of each entry is never checked,
- **bit 126** is unbound in most joint configurations, and
- **bit 125** is unbound in some configurations.

The free region is a joint property of the 4 entries (the biscalar ladder
couples them), so the exact acceptance set varies per signature; the
attack harness (`make test-attacks`) measures it empirically: in practice
a signature admits on the order of 2⁴…2¹² accepted mutants, all of them
flips inside the top three bits of the matrix entries.

The canonical check bounds entries by
`2^(SQIsign_response_length + HD_extra_torsion − backtracking)` (128 bits
for `backtracking == 0`), but the effective computation (the degree-2¹²⁶
theta chain, which doubles away the `HD_extra_torsion` low-order bits of
the kernel) only depends on fewer bits.

**Impact**: signature malleability / non-uniqueness only. It does **not**
enable forgeries — the challenge still binds the message and the public
key, so a mutated signature verifies *for the same message and key*.
It does, however, break strong unforgeability and canonical-signature
assumptions (relevant for transaction IDs, signature de-duplication and
protocols that rely on unique signatures).

**Recommended fix (protocol change, needs coordinated rollout)**: have the
signer canonicalize the matrix entries modulo `2^SQIsign_response_length`
and tighten `check_canonical_basis_change_matrix()` to reject anything
above that bound.  **Note**: this exact approach was implemented and
tested on 2026-12-12 and broke honest verification (~80% of signatures
failed), so the real fix must be designed at the theta-chain level
(canonical kernel representatives), not as a simple bound change.  Until
then, consumers should treat signatures as non-canonical (re-hash the
exact bytes if uniqueness is needed).

## 2. Denial-of-service on malformed signatures (fixed)

Two robustness issues in the verification path were fixed in this tree:

- `find_nA_x_coord()` asserted `!fp2_is_square(A)`: a tampered signature /
  key that made `A` a square while the hint claimed otherwise aborted the
  process.  `ec_curve_to_basis_2f_from_hint()` now returns a rejection in
  that case.
- The point-searches in `find_nA_x_coord()` / `find_nqr_factor()` were
  unbounded; on adversarial curves they could loop forever.  They are now
  capped (384 / 512 iterations), after which verification fails closed.

The attack harness flips every bit of the signature and public key and
asserts rejection for all non-malleable mutants (and agreement between the
CPU and GPU verifiers).

## 3. ML-KEM

The implementation follows FIPS 203 and passes the official ACVP-converted
KATs (including the implicit-rejection negative vectors) for ML-KEM-512,
ML-KEM-768 and ML-KEM-1024; see `mlkem/bench_mlkem.c`.  Decapsulation is
constant-time with respect to the ciphertext comparison and the implicit
rejection path.

Ciphertext malleability: like every KEM, ML-KEM ciphertexts are not
authenticated — a modified ciphertext is accepted by `decaps` and yields a
*different, unrelated* shared secret (implicit rejection, `J(z || c)`).
This is the intended FIPS 203 behavior, not a vulnerability.  The
security-relevant property — that no mutation ever reproduces the
original shared secret — is tested empirically by `bench_mlkem`
(exhaustive single-bit-flip sweep over the whole ciphertext: 0 leaks for
all parameter sets).  Applications that need tamper detection must use
the shared secret with a MAC/AEAD (standard KEM usage).

## 4. Reporting

For new findings, please open an issue with: the platform, the failing
input (or a generator for it), CPU and GPU verifier results, and the
output of `make test-attacks`.
