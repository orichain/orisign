# orisign

Post-quantum cryptography library built around **SQIsign (level 1)** — the
isogeny-based signature scheme — extended with:

- **GPU-accelerated batch verification** (CUDA): a bit-exact port of the
  SQIsign verifier, one signature per CUDA thread. Built for verifier
  services, block explorers and validators that check many signatures.
- **ML-KEM (FIPS 203)** key encapsulation: ML-KEM-512/768/1024, validated
  against the official FIPS 203 test vectors (ACVP-converted KATs).
- **A hardened, audited signature format**: a 256-bit binding makes
  signatures unique (no malleability), and the verification path rejects
  malformed inputs instead of crashing (see `AUDIT.md`).

Everything builds into a single `liborisign.a`; `api.h` is the one public
header for all three components.

Supported platforms: **Rocky Linux 10.3** (full, incl. CUDA 13.x) and
**OpenBSD 7.9** (CPU-only; the GPU backend is skipped automatically when
no CUDA toolchain is present).

## Security posture (short version)

| Question | Answer |
|----------|--------|
| Can a signature be forged from pk + message? | No — forgery is the isogeny problem (EUF-CMA, see below) |
| Can a valid signature be mutated and still verify? | No — the 256-bit `bind` plus a canonical bound on the matrix entries pin every field, including against an attacker who recomputes the (public) binding |
| Can a modified ML-KEM ciphertext yield the same shared secret? | No — FIPS 203 implicit rejection (tested: 27 392 mutations, 0 leaks) |
| Can malformed input crash or hang the verifier? | No — length/NULL/canonical-encoding checks at the byte API, bounded basis searches on CPU and GPU, and end-to-end attack + sanitizer harnesses |

The full picture — what was audited, what was found, what is assumed and
what is out of scope — is in **`AUDIT.md`**; known findings and their
status are in **`SECURITY.md`**.

## Repository layout

| Path          | Contents                                                        |
|---------------|-----------------------------------------------------------------|
| `*.h/.c`      | SQIsign core (field/EC/theta arithmetic, protocols, serialization) |
| `api.h`       | unified public API: SQIsign + ML-KEM + GPU verification         |
| `gpu/`        | CUDA verification backend (kernel, host API, CPU stubs, benchmark) |
| `mlkem/`      | ML-KEM (FIPS 203) implementation, KAT headers, benchmark        |
| `test/`       | signature attack harness                                        |
| `AUDIT.md`    | audit report (scope, findings, coverage, reproducibility)       |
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
make test-attacks  # signature attack harness (5832 cases, CPU vs GPU)
make test-asan     # same harness under ASan/UBSan with leak check (CPU)
make orisign       # CPU sign/verify profiling binary
make test          # bench + test-attacks
```

### OpenBSD 7.9 (CPU-only)

```sh
doas pkg_add gmp
make               # liborisign.a  (GPU backend skipped automatically)
make bench         # ML-KEM KAT + roundtrip + ciphertext malleability sweep
make test-attacks  # attack harness (CPU-only)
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

unsigned char pk[CRYPTO_PUBLICKEYBYTES], sk[CRYPTO_SECRETKEYBYTES];
unsigned char sm[CRYPTO_BYTES + msglen];   /* signature || message */
unsigned long long smlen;

sqisign_keypair(pk, sk);
sqisign_sign(sm, &smlen, msg, msglen, sk);          /* smlen = 180 + msglen */
int ok = sqisign_verify(msg, msglen, sm, smlen, pk); /* 0 = valid */
```

Sizes: `CRYPTO_PUBLICKEYBYTES` = 65, `CRYPTO_SECRETKEYBYTES` = 353,
`CRYPTO_BYTES` = 180. The signature layout is
`E_aux_A ‖ backtracking ‖ two_resp_length ‖ basis-change matrix ‖
challenge ‖ hints ‖ bind(32)`, where
`bind = SHAKE256(pk ‖ mlen ‖ message ‖ signature prefix)` — it makes
signatures unique and is checked first by both the CPU and GPU verifiers.

### GPU verification (`gpu/gpu_verify.h`)

```c
orisign_gpu_init();                       /* optional, lazy */
if (!orisign_gpu_available()) { /* fall back to CPU */ }

uint8_t results[N];
orisign_gpu_verify_batch(&pk, sigs, msgs, msg_lens, N, results);
int ok = orisign_gpu_verify(&sig, &pk, msg, len);
```

The device code is a bit-exact port of `protocols_verify()` (struct layout
parity enforced with `static_assert`); `bench_gpu_verify` cross-checks GPU
vs CPU on every case, including reject paths. On CUDA-less builds the API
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
uint8_t ek[MLKEM768_EK_BYTES], dk[MLKEM768_DK_BYTES];
uint8_t ct[MLKEM768_CT_BYTES], ss1[32], ss2[32];

mlkem768_keypair(ek, dk);
mlkem768_encaps(ct, ss1, ek);
mlkem768_decaps(ss2, ct, dk);          /* ss2 == ss1 for the honest ct */
assert(memcmp(ss1, ss2, 32) == 0);
```

Sizes: ML-KEM-512: ek 800 / dk 1632 / ct 768 · ML-KEM-768: 1184 / 2400 /
1088 · ML-KEM-1024: 1568 / 3168 / 1568. `*_keypair_derand(d, z)` and
`*_encaps_derand(ek, m)` take explicit randomness and exist **for testing
only** (FIPS 203 §6 internal functions).

The implementation follows FIPS 203 exactly, including the choices that
differ from round-3 Kyber: implicit rejection `K' = J(z ‖ c)`, the shared
secret taken directly from `G(m ‖ H(ek))`, `PRF_η`-based sampling and
plain LSB-first `ByteEncode_d` packings.

## Testing & validation

Everything below is re-runnable from a clean checkout (see `AUDIT.md` §4
for exact commands).

| Suite | Result |
|-------|--------|
| `test_sig_attacks` (5832 cases/run, CPU vs GPU bit-exact) | 0 accepted mutants — exhaustive sig/pk bit flips through `protocols_verify()` *and* the public byte API, siglen/NULL misuse, bind-recomputing attacker (top-bit patterns, transplants), non-canonical Fp encodings, message edge cases, GPU batch-API robustness, adversarial curves with recomputed bind, 200 garbage signatures, 256-value small-field sweeps, forgery/cross-key/component-mixing, boundary probes, 500 fuzz mutants |
| `test_sig_attacks_asan` (`make test-asan`) | ASan+UBSan+leak-check run of the harness (CPU): clean |
| `bench_mlkem` | official FIPS 203 KATs (all 3 parameter sets, incl. implicit rejection) + roundtrip + 27 392-mutation ciphertext sweep (0 shared-secret leaks) |
| `bench_gpu_verify` | CPU/GPU cross-check + throughput |
| `orisign` | 100/100 sign → verify |
| Field arithmetic | 200 000 random cases cross-checked against GMP |
| Build | full CUDA build + no-CUDA build (OpenBSD path) |

## Notes on the SQIsign core

The field is F_p² with p = 5·2²⁴⁸ − 1 (2-adicity 2²⁴⁸, matching the
torsion), in the upstream p255-style 5×51-bit unsaturated Montgomery
representation. The core is derived from the NIST-submission SQIsign
(level 1) codebase; see `NOTICE` and `LICENSE`.

## Contributing

See `CONTRIBUTING.md` (humans) and `AGENTS.md` (AI agents). Commits are
made locally; pushing is left to the repository owner.

## License

See `LICENSE`. Third-party components: `fips202.*`, `randombytes.*`
(PQClean / MIT, see file headers) and the ML-KEM KAT headers in `mlkem/`
(public-domain NIST ACVP-converted vectors from
<https://github.com/post-quantum-cryptography/KAT>).
