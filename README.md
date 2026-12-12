# orisign

Post-quantum cryptography toolkit built around **SQIsign (level 1)** — the
isogeny-based signature scheme — extended with:

- **GPU-accelerated batch verification** (CUDA). A bit-exact port of the
  SQIsign verifier that runs one signature per CUDA thread, giving large
  throughput gains when verifying many signatures (e.g. by a verifier
  service, block explorer, or validator).
- **ML-KEM (FIPS 203)** key encapsulation: ML-KEM-512, ML-KEM-768 and
  ML-KEM-1024, validated against the official FIPS 203 test vectors
  (ACVP-converted KATs).

Supported platforms: **Linux (Rocky Linux 10.3)** with CUDA 13.x, and
**OpenBSD 7.9** (CPU-only parts; the GPU backend is skipped automatically
when no CUDA toolchain is present).

## Repository layout

| Path     | Contents                                                        |
|----------|-----------------------------------------------------------------|
| `*.h/.c` | SQIsign core (arithmetic, EC, theta structures, protocols)      |
| `api.h`  | unified public API: SQIsign, ML-KEM and GPU verification        |
| `gpu/`   | CUDA verification backend (kernel + host API + benchmark)       |
| `mlkem/` | ML-KEM (FIPS 203) implementation, KAT headers, benchmark        |

## Building

### Rocky Linux 10.x / Linux with CUDA

Requirements:

- C compiler (gcc or clang), GNU make
- GMP development files (`gmp-devel`)
- CUDA toolkit 12.x/13.x with a compatible NVIDIA driver (optional —
  without it the GPU backend is skipped)

```sh
make               # builds liborisign.a  (SQIsign + ML-KEM [+ GPU backend])
make bench         # ML-KEM KAT tests + GPU verify benchmark
make test-attacks  # signature attack harness (bit-flip sweeps, edge cases)
make orisign       # CPU sign/verify profiling binary
```

### OpenBSD 7.9 (CPU-only)

```sh
doas pkg_add gmp
make            # liborisign.a  (GPU backend skipped: no CUDA)
make bench      # runs bench_mlkem (FIPS 203 KAT + roundtrip + benchmark)
```

### Build variables

| Variable     | Meaning                                            |
|--------------|----------------------------------------------------|
| `CC`         | C compiler (default `cc`)                          |
| `CUDA_PATH`  | CUDA install prefix (default `/usr/local/cuda`)    |
| `CUDA_ARCH`  | `-gencode` list for the GPU backend                |
| `CPPFLAGS`   | extra include dirs (`-I/usr/local/include` on BSD) |
| `LDFLAGS`    | extra lib dirs (`-L/usr/local/lib` on BSD)         |

## GPU verification backend

```c
#include "gpu/gpu_verify.h"

// one-time (optional, lazy)
orisign_gpu_init();
if (!orisign_gpu_available()) { /* fall back to CPU */ }

// verify N signatures in one kernel launch (one thread per signature)
uint8_t results[N];
orisign_gpu_verify_batch(&pk, sigs, msgs, msg_lens, N, results);

// single signature
int ok = orisign_gpu_verify(&sig, &pk, msg, len);
```

The device code is a bit-exact port of `protocols_verify()`: it consumes the
same `signature_t` / `public_key_t` POD structs as the CPU verifier (layout
parity is enforced with `static_assert`) and produces identical
accept/reject decisions. `bench_gpu_verify` cross-checks GPU results against
the CPU verifier, including tampered signatures, before benchmarking.

Performance (RTX 2060 SUPER, CUDA 13.3, Rocky Linux 10.3, i5-11400F):

```
$ ./bench_gpu_verify 4096     # batch size as argument
...
Batch size   : 4096 signatures
Verify/s     : 16126 ops/sec       (CPU: ~190 ops/sec single-core)

Batch size   : 16384 signatures
Verify/s     : 16874 ops/sec       (~89x single-core CPU)
```

Throughput scales strongly with the batch size (one thread per signature);
`bench_gpu_verify <N>` picks the batch size.

Signatures are 180 bytes (`CRYPTO_BYTES`): the 256-bit `bind` field
(SHAKE256 over pk, message and the signature) makes signatures unique —
see `SECURITY.md`.

## ML-KEM (FIPS 203)

```c
#include "mlkem/mlkem.h"

uint8_t ek[MLKEM768_EK_BYTES], dk[MLKEM768_DK_BYTES];
uint8_t ct[MLKEM768_CT_BYTES], ss1[32], ss2[32];

mlkem768_keypair(ek, dk);
mlkem768_encaps(ct, ss1, ek);
mlkem768_decaps(ss2, ct, dk);
assert(memcmp(ss1, ss2, 32) == 0);
```

`mlkem{512,768,1024}_keypair/encaps/decaps` are the randomized APIs;
`*_keypair_derand(d, z)` and `*_encaps_derand(ek, m)` take explicit
randomness and exist **for testing only** (FIPS 203 §6 internal functions).

The implementation follows FIPS 203 exactly, including the FIPS-specific
choices that differ from round-3 Kyber: implicit rejection
`K' = J(z || c)`, the shared secret taken directly from `G(m || H(ek))`
(no extra KDF), `PRF_η`-based sampling and plain LSB-first `ByteEncode_d`
packings. `bench_mlkem` validates keygen/encaps/decaps *and* the negative
(implicit rejection) vectors against the official KATs for all three
parameter sets.

## Notes on the SQIsign core

The field is F_p² with p = 5·2²⁴⁸ − 1, in the upstream p255-style
5×51-bit unsaturated Montgomery representation. The core is upstream
SQIsign; see `NOTICE` and `LICENSE`.

## Security

See `AUDIT.md` (full audit report: scope, findings, test coverage,
reproducibility, limitations) and `SECURITY.md` for known findings: SQIsign signature malleability (the
top bits of the basis-change matrix are not fully bound — no forgery, but
signatures are not canonical) and the denial-of-service fixes applied to
the verification path. `make test-attacks` runs the attack harness
(exhaustive bit-flip sweeps over signature and public key, boundary and
mixing cases, fuzzing) and cross-checks CPU vs GPU on every case.

## Contributing

See `CONTRIBUTING.md` (humans) and `AGENTS.md` (AI agents).
Commits are made locally; pushing is left to the repository owner.

## License

See `LICENSE`. Third-party components: `fips202.*`, `randombytes.*`
(PQClean / MIT, see file headers) and the ML-KEM KAT headers in `mlkem/`
(public-domain NIST ACVP-converted vectors from
<https://github.com/post-quantum-cryptography/KAT>).
