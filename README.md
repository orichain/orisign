# orisign

Post-quantum cryptography library built around **SQIsign (level 1)** — the
isogeny-based signature scheme — extended with:

- **GPU-accelerated batch verification** (CUDA): a CUDA port of the
  SQIsign verifier, cross-checked against the CPU implementation,
  one signature per CUDA thread. Built for verifier services, block
  explorers and validators that check many signatures.
- **ML-KEM** key encapsulation: ML-KEM-512/768/1024 with known-answer
  tests based on FIPS 203 vectors.
- **A 148-byte SQIsign signature format** with explicit input checks in
  the byte API. Same-message signature malleability remains; see
  `SECURITY.md`.

> **Experimental code.** This repository is a rewrite of the
> upstream SQIsign level-1 code with additional GPU/ML-KEM code and
> local hardening. It has not been independently audited and is not
> intended for production use or for protecting real assets. See
> `SECURITY.md` for known limitations.

Everything builds into a single `liborisign.a`; `api.h` is the one public
header for all three components.

The build has been tested on **Rocky Linux 10.3** with CUDA 13.x and in
CPU-only mode. **OpenBSD 7.9** is a CPU-only target; the project has not
verified it on a live OpenBSD system. The build skips the CUDA backend
when `nvcc` is absent.

## Security posture (short version)

| Question | Answer |
|----------|--------|
| Can an existing signature be changed and still verify? | Alternate encodings of the same signature have passed verification. The matrix bound excludes only some alternate encodings. |
| What did the forgery tests find? | Earlier sampled tests found no cross-message forgery. See `SECURITY.md` for the remaining same-message issue. |
| Is SQIsign safe to use in a transaction system? | Conditionally — only if the application follows the replay contract in the API section (authentication of (key, payload) only; replay keyed by the message ID, never by signature bytes). |
| How does ML-KEM handle modified ciphertexts? | Implicit rejection selects a fallback secret. In the recorded bit-flip sweep, none of the 27 392 mutations reproduced the original secret. |
| What input checks are in place for SQIsign? | The byte API checks signature length, null pointers and canonical field encodings. CPU and GPU verification cap basis searches. |

**`AUDIT.md`** records the development checks and their limits.
**`SECURITY.md`** lists known findings and their status.

## Repository layout

| Path          | Contents                                                        |
|---------------|-----------------------------------------------------------------|
| `*.h/.c`      | SQIsign core (field/EC/theta arithmetic, protocols, serialization) |
| `api.h`       | unified public API: SQIsign + ML-KEM + GPU verification         |
| `gpu/`        | CUDA verification backend (kernel, host API, CPU stubs, benchmark) |
| `mlkem/`      | ML-KEM implementation, FIPS 203 KAT headers and benchmark (see limitations below) |
| `test/`       | signature attack harness                                        |
| `AUDIT.md`    | development review notes (scope, findings, coverage)            |
| `SECURITY.md` | known findings, status and mitigations                          |
| `AGENTS.md`   | rules for AI agents working on this repo                        |
| `CONTRIBUTING.md` | contribution guide                                            |

## Building

### Rocky Linux 10.x / Linux with CUDA

Requirements: C compiler (gcc or clang), GNU make, GMP development files
(`gmp-devel`); CUDA toolkit 12.x/13.x + driver for the GPU backend
(optional — without it the backend is skipped).

```sh
make               # builds liborisign.a (SQIsign + ML-KEM [+ GPU object])
make bench         # ML-KEM KAT tests + GPU verify cross-check/benchmark
make test-attacks  # signature attack harness (CPU vs GPU)
make test-asan     # same harness under ASan/UBSan with leak check (CPU)
make orisign       # CPU sign/verify profiling binary
make test          # bench + test-attacks + test-forgery
```

### OpenBSD 7.9 (CPU-only)

```sh
doas pkg_add gmake gmp
gmake              # liborisign.a (CPU-only)
gmake bench        # ML-KEM KAT + roundtrip + ciphertext bit-flip sweep
gmake test-attacks  # attack harness (CPU-only)
```

### Build variables

| Variable     | Meaning                                                        |
|--------------|----------------------------------------------------------------|
| `CC`         | C compiler (default `cc`)                                      |
| `CUDA_PATH`  | CUDA install prefix (auto-detected from `nvcc`)                |
| `CUDA_ARCH`  | `-gencode` list (default: the installed GPU's native arch)     |
| `PTXAS_OPT`  | ptxas optimization level (default `-O2`, fast; `-O3` optional)  |
| `NVCC_THREADS` | parallel nvcc jobs (default 0 = all cores)                    |
| `CPPFLAGS`   | extra include dirs (`-I/usr/local/include` on BSD)             |
| `LDFLAGS`    | extra lib dirs (`-L/usr/local/lib` on BSD)                     |

## API

### SQIsign signatures (`api.h`)

```c
#include "api.h"

int main(void) {
  const unsigned char msg[] = "example";
  const size_t msglen = sizeof(msg) - 1;
  unsigned char pk[CRYPTO_PUBLICKEYBYTES], sk[CRYPTO_SECRETKEYBYTES];
  unsigned char sm[CRYPTO_BYTES + sizeof(msg) - 1];
  unsigned long long smlen;

  if (sqisign_keypair(pk, sk) != 0 ||
      sqisign_sign(sm, &smlen, msg, msglen, sk) != 0) {
    return 1;
  }
  return sqisign_verify(msg, msglen, sm, CRYPTO_BYTES, pk) != 0;
}
```

`sqisign_sign()` writes `signature || message` and sets `smlen` to the
combined length. `sqisign_verify()` takes the message separately and
requires the exact detached signature length, `CRYPTO_BYTES`.

Sizes: `CRYPTO_PUBLICKEYBYTES` = 65, `CRYPTO_SECRETKEYBYTES` = 353,
`CRYPTO_BYTES` = 148. The signature layout is
`E_aux_A ‖ backtracking ‖ two_resp_length ‖ basis-change matrix ‖
challenge ‖ hints`. The byte API rejects the former 164- and 180-byte
formats and continues to enforce the current matrix bound. See
`SECURITY.md` for migration details.

For a stable identifier of verified data, call
`sqisign_verify_with_message_id(id, m, mlen, sig, siglen, pk)` with an
`ORISIGN_MESSAGE_ID_BYTES`-byte output buffer. After successful
verification, it writes the first 32 bytes of
`SHAKE256("Orisign/SQIsign/message-id/v1" ‖ pk ‖ m)`, using the ASCII
domain string without its trailing NUL and the serialized public key.
Signature encodings for the same key bytes and payload share this ID.
Include application context and any transaction nonce in the signed
payload. The application enforces its replay policy.

### Using SQIsign in a transaction system

SQIsign signatures are not unique: different encodings of a signature can
verify for the same key and payload (see `SECURITY.md` §1). This does not
affect message authenticity, and the recorded test campaigns found no
cross-message forgery, but applications must follow these rules:

- Treat the signature as authentication of `(public key, payload)` only.
  Never derive a transaction ID, nullifier or any other unique object
  from the signature bytes.
- Use the message ID above as the replay key and store accepted IDs in
  consensus state, not just the mempool. Insert an ID only after
  `sqisign_verify_with_message_id()` succeeds; a failed verification
  leaves the ID buffer untouched and must not insert anything.
- Bound the stored ID set: it grows with every accepted payload. Per-key
  nonce/UTXO monotonicity plus a pruning window keeps the state bounded
  where the protocol allows.
- Sign a canonical, length-prefixed payload that binds every
  consensus-relevant field: chain ID, application domain, transaction
  type, nonce, fees, recipient and amount. Do not include per-submission
  randomness or the signature itself in the payload.
- Use the exact 65-byte public key, including the hint byte, for both
  verification and ID computation; do not normalize or strip the hint.
  If account identity is derived from the curve (or j-invariant) rather
  than the raw key bytes, define one canonical key encoding first: the
  A=0 curve accepts any hint byte, so the raw 65-byte key is the safe
  default.
- After GPU batch verification, deduplicate by ID and serialize ID
  insertion; the batch API reports only accept/reject and does not
  compute IDs.

These rules close same-message replay at the application layer. They do
not make SQIsign strongly unforgeable, and a transaction ID that hashes
the signature bytes remains malleable.

### GPU verification (`gpu/gpu_verify.h`)

```c
orisign_gpu_init();                       /* optional, lazy */
if (!orisign_gpu_available()) { /* fall back to CPU */ }

uint8_t results[N];
orisign_gpu_verify_batch(&pk, sigs, msgs, msg_lens, N, results);
int ok = orisign_gpu_verify(&sig, &pk, msg, len);
```

The device code ports `protocols_verify()` (struct layout parity
enforced with `static_assert`); `bench_gpu_verify` cross-checks GPU vs
CPU on the sampled valid and tampered cases it exercises, including
reject paths. On CUDA-less builds the API
is provided by CPU stubs that fail gracefully.

Performance (RTX 2060 SUPER, CUDA 13.3, Rocky Linux 10.3, i5-11400F):

```
$ ./bench_gpu_verify 4096     # batch size as argument
Batch size   : 4096 signatures
Verify/s     : 16126 ops/sec       (CPU: ~190 ops/sec single-core)

Batch size   : 16384 signatures
Verify/s     : 16874 ops/sec       (~89x single-core CPU)
```

Throughput scales with the batch size (one thread per signature).

### ML-KEM (FIPS 203) (`mlkem/mlkem.h`)

```c
#include <string.h>
#include "mlkem/mlkem.h"

int main(void) {
  uint8_t ek[MLKEM768_EK_BYTES], dk[MLKEM768_DK_BYTES];
  uint8_t ct[MLKEM768_CT_BYTES];
  uint8_t ss1[MLKEM768_SS_BYTES], ss2[MLKEM768_SS_BYTES];

  if (mlkem768_keypair(ek, dk) != 0 ||
      mlkem768_encaps(ct, ss1, ek) != 0 ||
      mlkem768_decaps(ss2, ct, dk) != 0) {
    return 1;
  }
  return memcmp(ss1, ss2, sizeof(ss1)) != 0;
}
```

Sizes: ML-KEM-512: ek 800 / dk 1632 / ct 768 · ML-KEM-768: 1184 / 2400 /
1088 · ML-KEM-1024: 1568 / 3168 / 1568. `*_keypair_derand(d, z)` and
`*_encaps_derand(ek, m)` take explicit randomness and exist **for testing
only** (FIPS 203 §6 internal functions).

The supplied KATs cover key generation, encapsulation, decapsulation and
implicit rejection. The public API uses fixed-size buffers and does not
perform the [FIPS 203](https://doi.org/10.6028/NIST.FIPS.203) §7.2
encapsulation-key modulus check or the §7.3 decapsulation-key hash check.
Callers using imported keys must validate them before use.

## Testing & validation

These suites cover the cases below. See `AUDIT.md` for recorded results
and remaining gaps.

| Suite | Coverage and observations |
|-------|--------|
| `test_sig_attacks` / `test_forgery` | Byte and struct APIs, malformed inputs, same-message mutations, and cross-message and cross-key checks. Same-message variants have passed verification in some runs. |
| `test_sig_attacks_asan` (`make test-asan`) | CPU attack suite built with ASan and UBSan. Its acceptance checks can fail for the same known issue. |
| `bench_mlkem` | FIPS 203 KATs for all three parameter sets, round trips and a 27 392-case ciphertext bit-flip sweep. |
| `bench_gpu_verify` | CPU/GPU agreement on the sampled valid and altered signatures, plus throughput. |
| `orisign` | CPU sign-and-verify profiling. |

## Notes on the SQIsign core

The field is F_p² with p = 5·2²⁴⁸ − 1 (2-adicity 2²⁴⁸, matching the
torsion), in the upstream p255-style 5×51-bit unsaturated Montgomery
representation. The core is derived from the NIST-submission SQIsign
(level 1) codebase; see `NOTICE` and `LICENSE`. Local checks added in
this rewrite (canonical field encodings and a tightened matrix bound)
reject some encodings that upstream accepts, so signatures here are
not claimed to be interchangeable with upstream SQIsign test vectors.

## Contributing

See `CONTRIBUTING.md` (humans) and `AGENTS.md` (AI agents). Commits are
made locally; pushing is left to the repository owner.

## License

See `LICENSE`. Third-party components: `fips202.*`, `randombytes.*`
(PQClean / MIT, see file headers) and the ML-KEM KAT headers in `mlkem/`
(public-domain NIST ACVP-converted vectors from
<https://github.com/post-quantum-cryptography/KAT>).
