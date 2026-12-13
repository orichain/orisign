/*
 * SQIsign signature attack / negative-test harness.
 *
 * Verifies that tampered, malformed and edge-case signatures are ALWAYS
 * rejected, on both the CPU verifier and the GPU verifier, and that the two
 * verifiers agree bit-for-bit on every case (including reject paths).
 *
 * Cases:
 *   1. baseline: valid signature accepted
 *   2. forgery: valid signature vs wrong message / wrong public key
 *   3. exhaustive single-bit flips over every byte of the signature (1184)
 *   4. single-bit flips over every byte of the public key (520)
 *   5. boundary probes: backtracking/two_resp_length extremes,
 *      pow_dim2_deg_resp == 1, all-ones matrix, zero matrix, zero challenge,
 *      E_aux_A = 0 / +/-2, hint extremes, all-zero / all-0xFF signatures
 *   6. component-mix: signature parts swapped between two signatures
 *   7. random multi-bit fuzz
 *   8. random garbage signatures through the public byte API
 *   9. exhaustive 256-value sweeps of every 1-byte field
 *  10. public byte API: exhaustive sig/pk bit flips, siglen misuse, NULLs
 *  11. active attacker recomputing the public binding after mutation
 *  12. non-canonical Fp encodings (component + p aliases, p, 2^256-1)
 *  13. message edge cases (empty, NUL, binary, 64 KiB, truncated/extended)
 *  14. third-key cross-verification through the byte API
 *  15. GPU host API robustness (NULL/empty/oversize/mixed batches)
 *  16. adversarial curves/hints with recomputed bind (deep verify path;
 *      must reject AND terminate — run under a timeout)
 *
 * Every mutated case must be rejected.  An ACCEPTED mutant is a real
 * vulnerability and fails the harness.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "../api.h"
#include "../gpu/gpu_verify.h"
#include "../utilities.h"

#define SIGMUT_MAX (CRYPTO_BYTES * 8)     /* 180 * 8 = 1440 */
#define PKMUT_MAX (CRYPTO_PUBLICKEYBYTES * 8) /* 65 * 8 = 520 */
#define FUZZ_N 500
#define GARBAGE_N 200
#define MIX_N 8

static int g_fails = 0;
static int g_cases = 0;

static void flip_bit(unsigned char *buf, size_t byte, unsigned bit) {
  buf[byte] ^= (unsigned char)(1u << bit);
}

/* Verify one case on CPU and (if available) GPU; expect 0 = reject, 1 = accept. */
static void check_case(const char *name, const public_key_t *pkt, const signature_t *sig,
                       const unsigned char *msg, size_t msglen, int expect) {
  g_cases++;
  int cpu = protocols_verify((signature_t *)sig, (public_key_t *)pkt, msg, msglen) ? 1 : 0;
  int gpu = -1;
  if (orisign_gpu_available()) {
    gpu = orisign_gpu_verify((signature_t *)sig, (public_key_t *)pkt, msg, msglen);
  }
  if (cpu != expect) {
    printf("  [FAIL] %-58s CPU got %d expected %d\n", name, cpu, expect);
    g_fails++;
  }
  if (gpu != -1 && gpu != expect) {
    printf("  [FAIL] %-58s GPU got %d expected %d (CPU=%d)\n", name, gpu, expect, cpu);
    g_fails++;
  } else if (gpu != -1 && gpu != cpu) {
    printf("  [FAIL] %-58s GPU/CPU disagree (CPU=%d GPU=%d)\n", name, cpu, gpu);
    g_fails++;
  }
}

/* Batch the same cases through the GPU in one launch and cross-check with CPU. */
static void check_batch(const char *name, const public_key_t *pkt, const signature_t *sigs,
                        const unsigned char *msg, size_t msglen, size_t n, const int *expect) {
  g_cases += (int)n;
  uint8_t *cpu = (uint8_t *)malloc(n);
  for (size_t i = 0; i < n; i++) {
    cpu[i] = protocols_verify((signature_t *)&sigs[i], (public_key_t *)pkt, msg, msglen) ? 1 : 0;
    if (cpu[i] != expect[i]) {
      printf("  [FAIL] %-58s case %zu CPU got %d expected %d\n", name, i, cpu[i], expect[i]);
      g_fails++;
    }
  }
  if (orisign_gpu_available()) {
    const unsigned char **msgs = (const unsigned char **)malloc(n * sizeof(*msgs));
    size_t *lens = (size_t *)malloc(n * sizeof(size_t));
    uint8_t *gpu = (uint8_t *)malloc(n);
    for (size_t i = 0; i < n; i++) { msgs[i] = msg; lens[i] = msglen; }
    if (orisign_gpu_verify_batch((public_key_t *)pkt, sigs, msgs, lens, n, gpu) == 0) {
      for (size_t i = 0; i < n; i++) {
        /* compare against the REAL CPU result (bit-exactness, incl. rejects) */
        if (gpu[i] != cpu[i]) {
          printf("  [FAIL] %-58s case %zu GPU/CPU disagree (CPU=%d GPU=%d)\n", name, i, cpu[i], gpu[i]);
          g_fails++;
        }
      }
    } else {
      printf("  [FAIL] %-58s GPU batch launch failed\n", name);
      g_fails++;
    }
    free(msgs); free(lens); free(gpu);
  }
  free(cpu);
}

/* Verify one byte-level case through the public sqisign_verify() API.
 * expect=1 means sqisign_verify must return 0 (valid); expect=0 means it
 * must return nonzero. This exercises the exact entry point applications
 * use — length checks, canonical-encoding checks and the binding gate. */
static void check_api(const char *name, const unsigned char *msg, size_t msglen,
                      const unsigned char *sig, unsigned long long siglen,
                      const unsigned char *pk, int expect) {
  g_cases++;
  int r = sqisign_verify(msg, (unsigned long long)msglen, sig, siglen, pk);
  if ((r == 0) != (expect != 0)) {
    printf("  [FAIL] %-58s sqisign_verify=%d expected %s\n", name, r,
           expect ? "accept" : "reject");
    g_fails++;
  }
}

/* Recompute the (public) signature binding for a mutated signature, the
 * way an active attacker who knows the format would. */
static void recompute_bind(signature_t *sig, const public_key_t *pkt,
                           const unsigned char *msg, size_t msglen) {
  compute_bind(sig->bind, sig, pkt, msg, msglen);
}

static void set_fp2_small(fp2_t *x, uint64_t re, uint64_t im) {
  fp_set_small(&x->re, re);
  fp_set_small(&x->im, im);
}

/* Add p = 5*2^248-1 (LE: bytes 0..30 = 0xFF, byte 31 = 0x04) to a canonical
 * 32-byte Fp encoding. Canoncial inputs are < p, so the sum always fits. */
static void add_p_to_fp_component(unsigned char *comp) {
  unsigned carry = 0;
  for (int i = 0; i < 32; i++) {
    unsigned add = (i < 31) ? 0xFFu : 0x04u;
    unsigned v = (unsigned)comp[i] + add + carry;
    comp[i] = (unsigned char)(v & 0xFFu);
    carry = v >> 8;
  }
}

int main(void) {
  unsigned char pk[CRYPTO_PUBLICKEYBYTES], pk2[CRYPTO_PUBLICKEYBYTES];
  unsigned char sk[CRYPTO_SECRETKEYBYTES], sk2[CRYPTO_SECRETKEYBYTES];
  unsigned char sigb[CRYPTO_BYTES + 1024], sigb2[CRYPTO_BYTES + 1024];
  unsigned long long siglen;

  const char *msg = "attack harness message";
  size_t msglen = strlen(msg);

  printf("=== SQIsign ATTACK HARNESS ===\n");
  if (orisign_gpu_available()) {
    printf("GPU available: cross-checking every case on GPU too\n");
  } else {
    printf("GPU unavailable: CPU-only\n");
  }

  sqisign_keypair(pk, sk);
  sqisign_keypair(pk2, sk2);
  sqisign_sign(sigb, &siglen, (const unsigned char *)msg, msglen, sk);
  sqisign_sign(sigb2, &siglen, (const unsigned char *)msg, msglen, sk2);

  public_key_t pkt = { 0 }, pkt2 = { 0 };
  public_key_from_bytes(&pkt, (const char *)pk);
  public_key_from_bytes(&pkt2, (const char *)pk2);
  signature_t sig, sig2;
  signature_from_bytes(&sig, (const char *)sigb);
  signature_from_bytes(&sig2, (const char *)sigb2);

  /* 1. baseline */
  printf("1. baseline\n");
  check_case("valid signature, right pk/message", &pkt, &sig, (const unsigned char *)msg, msglen, 1);

  /* 2. forgery attempts */
  printf("2. forgery attempts\n");
  check_case("valid signature, wrong message", &pkt, &sig, (const unsigned char *)"other message", 13, 0);
  check_case("valid signature, wrong public key", &pkt2, &sig, (const unsigned char *)msg, msglen, 0);
  check_case("sig2 against pk1 (cross-key)", &pkt, &sig2, (const unsigned char *)msg, msglen, 0);

  /* 3. exhaustive single-bit flips over the signature */
  printf("3. bit-flip sweep over signature (%d mutants)\n", SIGMUT_MAX);
  {
    static signature_t muts[SIGMUT_MAX];
    static int expect[SIGMUT_MAX];
    for (int i = 0; i < SIGMUT_MAX; i++) {
      unsigned char tmp[CRYPTO_BYTES];
      memcpy(tmp, sigb, CRYPTO_BYTES);
      size_t byte = (size_t)(i / 8);
      unsigned bit = (unsigned)(i % 8);
      flip_bit(tmp, byte, bit);
      signature_from_bytes(&muts[i], (const char *)tmp);
      expect[i] = 0;
    }
    check_batch("signature bit-flip mutant", &pkt, muts, (const unsigned char *)msg, msglen, SIGMUT_MAX, expect);
  }

  /* 4. single-bit flips over the public key */
  printf("4. bit-flip sweep over public key (%d mutants)\n", PKMUT_MAX);
  for (int i = 0; i < PKMUT_MAX; i++) {
    unsigned char tmp[CRYPTO_PUBLICKEYBYTES];
    public_key_t pkmut;
    memcpy(tmp, pk, CRYPTO_PUBLICKEYBYTES);
    flip_bit(tmp, (size_t)(i / 8), (unsigned)(i % 8));
    public_key_from_bytes(&pkmut, (const char *)tmp);
    char name[80];
    snprintf(name, sizeof(name), "pk bit-flip @ byte %d bit %d", i / 8, i % 8);
    check_case(name, &pkmut, &sig, (const unsigned char *)msg, msglen, 0);
  }

  /* 5. boundary / edge probes */
  printf("5. boundary probes\n");
  {
    signature_t t;

    t = sig; t.backtracking = 255;
    check_case("backtracking = 255", &pkt, &t, (const unsigned char *)msg, msglen, 0);

    t = sig; t.two_resp_length = 255;
    check_case("two_resp_length = 255", &pkt, &t, (const unsigned char *)msg, msglen, 0);

    /* pow_dim2_deg_resp == 1 exactly: two_resp_length + backtracking = 125 */
    t = sig; t.two_resp_length = 125; t.backtracking = 0;
    check_case("pow_dim2_deg_resp == 1", &pkt, &t, (const unsigned char *)msg, msglen, 0);

    /* pow_dim2_deg_resp == 0 and == 126 (bounds) */
    t = sig; t.two_resp_length = 126; t.backtracking = 0;
    check_case("pow_dim2_deg_resp == 0", &pkt, &t, (const unsigned char *)msg, msglen, 0);
    t = sig; t.two_resp_length = 0; t.backtracking = 126;
    check_case("pow_dim2_deg_resp == 0 (bt=126)", &pkt, &t, (const unsigned char *)msg, msglen, 0);

    /* matrix extremes */
    t = sig;
    for (int i = 0; i < 2; i++) for (int j = 0; j < 2; j++) for (int w = 0; w < NWORDS_ORDER; w++)
      t.mat_Bchall_can_to_B_chall[i][j][w] = ~0ULL;
    check_case("matrix = all ones", &pkt, &t, (const unsigned char *)msg, msglen, 0);

    t = sig;
    for (int i = 0; i < 2; i++) for (int j = 0; j < 2; j++) for (int w = 0; w < NWORDS_ORDER; w++)
      t.mat_Bchall_can_to_B_chall[i][j][w] = 0;
    check_case("matrix = zero", &pkt, &t, (const unsigned char *)msg, msglen, 0);

    /* matrix entry exactly at the canonical bound */
    t = sig;
    {
      uint64_t bound[NWORDS_ORDER] = { 0 };
      bound[0] = 1;
      multiple_mp_shiftl(bound, SQIsign_response_length + HD_extra_torsion - (int)t.backtracking, NWORDS_ORDER);
      for (int w = 0; w < NWORDS_ORDER; w++) t.mat_Bchall_can_to_B_chall[0][0][w] = bound[w];
      check_case("matrix[0][0] = canonical bound", &pkt, &t, (const unsigned char *)msg, msglen, 0);
    }

    /* challenge extremes */
    t = sig;
    memset(t.chall_coeff, 0, sizeof(t.chall_coeff));
    check_case("challenge = 0", &pkt, &t, (const unsigned char *)msg, msglen, 0);

    t = sig;
    for (int w = 0; w < NWORDS_ORDER; w++) t.chall_coeff[w] = ~0ULL;
    check_case("challenge = all ones", &pkt, &t, (const unsigned char *)msg, msglen, 0);

    /* E_aux_A probes */
    t = sig;
    memset(&t.E_aux_A, 0, sizeof(t.E_aux_A));
    check_case("E_aux_A = 0 (j=0 curve)", &pkt, &t, (const unsigned char *)msg, msglen, 0);

    t = sig;
    fp2_set_one(&t.E_aux_A);
    fp_add(&t.E_aux_A.re, &t.E_aux_A.re, &t.E_aux_A.re); /* A = 2 (Montgomery) */
    check_case("E_aux_A = 2 (forbidden)", &pkt, &t, (const unsigned char *)msg, msglen, 0);

    t = sig;
    fp2_set_one(&t.E_aux_A);
    fp_add(&t.E_aux_A.re, &t.E_aux_A.re, &t.E_aux_A.re);
    fp_neg(&t.E_aux_A.re, &t.E_aux_A.re); /* A = -2 */
    check_case("E_aux_A = -2 (forbidden)", &pkt, &t, (const unsigned char *)msg, msglen, 0);

    /* hint extremes */
    t = sig; t.hint_aux = 0; t.hint_chall = 0;
    check_case("hints = 0", &pkt, &t, (const unsigned char *)msg, msglen, 0);
    t = sig; t.hint_aux = 255; t.hint_chall = 255;
    check_case("hints = 255", &pkt, &t, (const unsigned char *)msg, msglen, 0);

    {
      public_key_t pkh;
      pkh = pkt; pkh.hint_pk = 0;
      check_case("pk hint = 0", &pkh, &sig, (const unsigned char *)msg, msglen, 0);
      pkh = pkt; pkh.hint_pk = 255;
      check_case("pk hint = 255", &pkh, &sig, (const unsigned char *)msg, msglen, 0);
    }

    /* all-zero / all-ones signatures */
    memset(&t, 0, sizeof(t));
    check_case("all-zero signature", &pkt, &t, (const unsigned char *)msg, msglen, 0);
    memset(&t, 0xFF, sizeof(t));
    check_case("all-0xFF signature", &pkt, &t, (const unsigned char *)msg, msglen, 0);
  }

  /* 6. component mixing between two valid signatures (different keys) */
  printf("6. component mixing\n");
  {
    /* pick a second signature whose (backtracking, two_resp_length) and
     * hints differ from the first one, so mixing is a real mutation */
    int tries;
    for (tries = 0; tries < 24; tries++) {
      sqisign_sign(sigb2, &siglen, (const unsigned char *)msg, msglen, sk2);
      signature_from_bytes(&sig2, (const char *)sigb2);
      if ((sig2.backtracking != sig.backtracking || sig2.two_resp_length != sig.two_resp_length) &&
          (sig2.hint_aux != sig.hint_aux || sig2.hint_chall != sig.hint_chall)) break;
    }
    printf("  (sig2 from pk2: bt=%u/%u two_resp=%u/%u hints=%u,%u/%u,%u after %d tries)\n",
           sig.backtracking, sig2.backtracking, sig.two_resp_length, sig2.two_resp_length,
           sig.hint_aux, sig.hint_chall, sig2.hint_aux, sig2.hint_chall, tries + 1);

    signature_t t;
    t = sig; t.E_aux_A = sig2.E_aux_A;
    check_case("E_aux_A from sig2", &pkt, &t, (const unsigned char *)msg, msglen, 0);
    t = sig; memcpy(t.mat_Bchall_can_to_B_chall, sig2.mat_Bchall_can_to_B_chall, sizeof(t.mat_Bchall_can_to_B_chall));
    check_case("matrix from sig2", &pkt, &t, (const unsigned char *)msg, msglen, 0);
    t = sig; memcpy(t.chall_coeff, sig2.chall_coeff, sizeof(t.chall_coeff));
    check_case("challenge from sig2", &pkt, &t, (const unsigned char *)msg, msglen, 0);
    t = sig; t.hint_aux = sig2.hint_aux; t.hint_chall = sig2.hint_chall;
    check_case("hints from sig2", &pkt, &t, (const unsigned char *)msg, msglen, 0);
    t = sig; t.backtracking = sig2.backtracking; t.two_resp_length = sig2.two_resp_length;
    check_case("lengths from sig2", &pkt, &t, (const unsigned char *)msg, msglen, 0);
  }

  /* 7. random fuzz */
  printf("7. random fuzz (%d mutants)\n", FUZZ_N);
  {
    static signature_t fuzz[FUZZ_N];
    static int expect[FUZZ_N];
    srand(12345);
    for (int i = 0; i < FUZZ_N; i++) {
      unsigned char tmp[CRYPTO_BYTES];
      memcpy(tmp, sigb, CRYPTO_BYTES);
      int nflips = 1 + rand() % 8;
      for (int f = 0; f < nflips; f++) {
        flip_bit(tmp, (size_t)(rand() % CRYPTO_BYTES), (unsigned)(rand() % 8));
      }
      signature_from_bytes(&fuzz[i], (const char *)tmp);
      expect[i] = 0;
    }
    check_batch("fuzz mutant", &pkt, fuzz, (const unsigned char *)msg, msglen, FUZZ_N, expect);
  }

  /* 8. random garbage signatures: must reject without crashing */
  printf("8. random garbage (%d samples)\n", GARBAGE_N);
  {
    srand(777);
    for (int i = 0; i < GARBAGE_N; i++) {
      unsigned char junk[CRYPTO_BYTES + 1024];
      for (int b = 0; b < CRYPTO_BYTES; b++) junk[b] = (unsigned char)rand();
      if (sqisign_verify((const unsigned char *)msg, msglen, junk, CRYPTO_BYTES, pk) == 0) {
        printf("  [FAIL] garbage %d accepted\n", i);
        g_fails++;
      }
      g_cases++;
    }
  }

  /* 9. exhaustive small-field sweeps: for each 1-byte field, only the
   * original value may verify; all other 255 values must reject */
  printf("9. small-field sweeps (backtracking/two_resp/hints/pk-hint)\n");
  {
    const char *names[4] = { "backtracking", "two_resp_length", "hint_aux+chall", "pk hint" };
    for (int f = 0; f < 4; f++) {
      for (int v = 0; v < 256; v++) {
        signature_t t = sig;
        public_key_t pkx = pkt;
        int is_orig = 0;
        switch (f) {
          case 0: is_orig = (v == sig.backtracking); t.backtracking = (uint8_t)v; break;
          case 1: is_orig = (v == sig.two_resp_length); t.two_resp_length = (uint8_t)v; break;
          case 2: is_orig = (v == sig.hint_aux && v == sig.hint_chall); t.hint_aux = (uint8_t)v; t.hint_chall = (uint8_t)v; break;
          case 3: is_orig = (v == pkt.hint_pk); pkx.hint_pk = (uint8_t)v; break;
        }
        g_cases++;
        int cpu = protocols_verify((signature_t *)&t, &pkx, (const unsigned char *)msg, msglen) ? 1 : 0;
        if (cpu != (is_orig ? 1 : 0)) {
          printf("  [FAIL] %s = %d: CPU got %d expected %d\n", names[f], v, cpu, is_orig);
          g_fails++;
          continue;
        }
        if (orisign_gpu_available()) {
          int gpu = orisign_gpu_verify((signature_t *)&t, &pkx, (const unsigned char *)msg, msglen);
          if (gpu != cpu) {
            printf("  [FAIL] %s = %d: GPU/CPU disagree (%d vs %d)\n", names[f], v, gpu, cpu);
            g_fails++;
          }
        }
      }
    }
  }

  /* 10. Public byte API exhaustive flips + length/NULL handling.
   * Everything here goes through sqisign_verify() exactly as an
   * application would: a binding mismatch, a truncated/extended siglen
   * or a NULL argument must be a nonzero (reject) return, never a crash
   * and never success. */
  printf("10. public byte API (sqisign_verify)\n");
  {
    char name[96];
    check_api("api baseline valid", (const unsigned char *)msg, msglen, sigb, CRYPTO_BYTES, pk, 1);
    for (int i = 0; i < CRYPTO_BYTES * 8; i++) {
      unsigned char tmp[CRYPTO_BYTES];
      memcpy(tmp, sigb, CRYPTO_BYTES);
      flip_bit(tmp, (size_t)(i / 8), (unsigned)(i % 8));
      snprintf(name, sizeof(name), "api sig flip @%d.%d", i / 8, i % 8);
      check_api(name, (const unsigned char *)msg, msglen, tmp, CRYPTO_BYTES, pk, 0);
    }
    for (int i = 0; i < CRYPTO_PUBLICKEYBYTES * 8; i++) {
      unsigned char tmp[CRYPTO_PUBLICKEYBYTES];
      memcpy(tmp, pk, CRYPTO_PUBLICKEYBYTES);
      flip_bit(tmp, (size_t)(i / 8), (unsigned)(i % 8));
      snprintf(name, sizeof(name), "api pk flip @%d.%d", i / 8, i % 8);
      check_api(name, (const unsigned char *)msg, msglen, sigb, CRYPTO_BYTES, tmp, 0);
    }
    {
      unsigned char padded[CRYPTO_BYTES + 1088];
      const unsigned long long bad_lens[] = { 0, 1, 63, 64, 147, 148, 179, 181, 244, 1268 };
      memset(padded, 0, sizeof(padded));
      memcpy(padded, sigb, CRYPTO_BYTES);
      for (size_t t = 0; t < sizeof(bad_lens) / sizeof(bad_lens[0]); t++) {
        snprintf(name, sizeof(name), "api siglen=%llu", bad_lens[t]);
        check_api(name, (const unsigned char *)msg, msglen, padded, bad_lens[t], pk, 0);
      }
    }
    check_api("api NULL message len>0", NULL, 5, sigb, CRYPTO_BYTES, pk, 0);
    check_api("api NULL signature", (const unsigned char *)msg, msglen, NULL, CRYPTO_BYTES, pk, 0);
    check_api("api NULL pk", (const unsigned char *)msg, msglen, sigb, CRYPTO_BYTES, NULL, 0);
    check_api("api wrong message", (const unsigned char *)"other", 5, sigb, CRYPTO_BYTES, pk, 0);
    check_api("api wrong pk", (const unsigned char *)msg, msglen, sigb, CRYPTO_BYTES, pk2, 0);
    {
      unsigned char dummy[CRYPTO_BYTES + 64];
      unsigned long long tmplen = 0;
      struct { const char *what; int r; } sign_nulls[4];
      sign_nulls[0].what = "sign NULL out";
      sign_nulls[0].r = sqisign_sign(NULL, &tmplen, (const unsigned char *)msg, msglen, sk);
      sign_nulls[1].what = "sign NULL smlen";
      sign_nulls[1].r = sqisign_sign(dummy, NULL, (const unsigned char *)msg, msglen, sk);
      sign_nulls[2].what = "sign NULL msg len>0";
      sign_nulls[2].r = sqisign_sign(dummy, &tmplen, NULL, 3, sk);
      sign_nulls[3].what = "sign NULL sk";
      sign_nulls[3].r = sqisign_sign(dummy, &tmplen, (const unsigned char *)msg, msglen, NULL);
      for (int t = 0; t < 4; t++) {
        g_cases++;
        if (sign_nulls[t].r == 0) {
          printf("  [FAIL] %-58s returned success\n", sign_nulls[t].what);
          g_fails++;
        }
      }
    }
  }

  /* 11. Active attacker: recompute the (public) binding after mutating a
   * field. The binding alone cannot stop this — the underlying verifier
   * plus the canonical matrix bound must reject every mutant. */
  printf("11. bind-recomputing attacker\n");
  {
    char name[96];
    signature_t t;
    int f = 128 - (int)sig.backtracking;
    for (int bit = 120; bit <= 127; bit++) {
      for (int e = 0; e < 4; e++) {
        t = sig;
        t.mat_Bchall_can_to_B_chall[e >> 1][e & 1][bit >> 6] ^= (1ULL << (bit & 63));
        recompute_bind(&t, &pkt, (const unsigned char *)msg, msglen);
        snprintf(name, sizeof(name), "recomputed-bind flip entry%d bit%d", e, bit);
        check_case(name, &pkt, &t, (const unsigned char *)msg, msglen, 0);
      }
    }
    {
      const int bits[2] = { f - 1, f - 2 };
      for (int w = 0; w < 2; w++) {
        for (int mask = 1; mask < 16; mask++) {
          t = sig;
          for (int e = 0; e < 4; e++) {
            if (mask & (1 << e)) {
              int bit = bits[w];
              t.mat_Bchall_can_to_B_chall[e >> 1][e & 1][bit >> 6] ^= (1ULL << (bit & 63));
            }
          }
          recompute_bind(&t, &pkt, (const unsigned char *)msg, msglen);
          snprintf(name, sizeof(name), "recomputed-bind joint bit%d mask%d", bits[w], mask);
          check_case(name, &pkt, &t, (const unsigned char *)msg, msglen, 0);
        }
      }
      for (int mask = 1; mask < 16; mask++) {
        t = sig;
        for (int e = 0; e < 4; e++) {
          if (mask & (1 << e)) {
            t.mat_Bchall_can_to_B_chall[e >> 1][e & 1][(f - 1) >> 6] ^= (1ULL << ((f - 1) & 63));
            t.mat_Bchall_can_to_B_chall[e >> 1][e & 1][(f - 2) >> 6] ^= (1ULL << ((f - 2) & 63));
          }
        }
        recompute_bind(&t, &pkt, (const unsigned char *)msg, msglen);
        snprintf(name, sizeof(name), "recomputed-bind joint f-1/f-2 mask%d", mask);
        check_case(name, &pkt, &t, (const unsigned char *)msg, msglen, 0);
      }
    }
    t = sig; t.chall_coeff[0] ^= 1ULL; recompute_bind(&t, &pkt, (const unsigned char *)msg, msglen);
    check_case("recomputed-bind challenge bit0", &pkt, &t, (const unsigned char *)msg, msglen, 0);
    t = sig; t.chall_coeff[3] ^= (1ULL << 63); recompute_bind(&t, &pkt, (const unsigned char *)msg, msglen);
    check_case("recomputed-bind challenge top limb", &pkt, &t, (const unsigned char *)msg, msglen, 0);
    t = sig; t.hint_aux ^= 1; recompute_bind(&t, &pkt, (const unsigned char *)msg, msglen);
    check_case("recomputed-bind hint_aux flip", &pkt, &t, (const unsigned char *)msg, msglen, 0);
    t = sig; t.hint_chall ^= 1; recompute_bind(&t, &pkt, (const unsigned char *)msg, msglen);
    check_case("recomputed-bind hint_chall flip", &pkt, &t, (const unsigned char *)msg, msglen, 0);
    if (sig.backtracking < 126) {
      t = sig; t.backtracking++; recompute_bind(&t, &pkt, (const unsigned char *)msg, msglen);
      check_case("recomputed-bind backtracking+1", &pkt, &t, (const unsigned char *)msg, msglen, 0);
    }
    if (sig.two_resp_length < 126) {
      t = sig; t.two_resp_length++; recompute_bind(&t, &pkt, (const unsigned char *)msg, msglen);
      check_case("recomputed-bind two_resp+1", &pkt, &t, (const unsigned char *)msg, msglen, 0);
    }
    t = sig; t.E_aux_A.re[0] ^= 1ULL; recompute_bind(&t, &pkt, (const unsigned char *)msg, msglen);
    check_case("recomputed-bind E_aux flip", &pkt, &t, (const unsigned char *)msg, msglen, 0);
    t = sig; memcpy(t.mat_Bchall_can_to_B_chall, sig2.mat_Bchall_can_to_B_chall, sizeof(t.mat_Bchall_can_to_B_chall));
    recompute_bind(&t, &pkt, (const unsigned char *)msg, msglen);
    check_case("recomputed-bind matrix transplant", &pkt, &t, (const unsigned char *)msg, msglen, 0);
    t = sig; memcpy(t.chall_coeff, sig2.chall_coeff, sizeof(t.chall_coeff));
    recompute_bind(&t, &pkt, (const unsigned char *)msg, msglen);
    check_case("recomputed-bind challenge transplant", &pkt, &t, (const unsigned char *)msg, msglen, 0);
    t = sig; t.E_aux_A = sig2.E_aux_A; recompute_bind(&t, &pkt, (const unsigned char *)msg, msglen);
    check_case("recomputed-bind E_aux transplant", &pkt, &t, (const unsigned char *)msg, msglen, 0);
    t = sig;
    compute_bind(t.bind, &t, &pkt, (const unsigned char *)"other message", 13);
    check_case("bind recomputed for other message", &pkt, &t, (const unsigned char *)"other message", 13, 0);
    {
      unsigned char recomputed_bytes[CRYPTO_BYTES];
      signature_to_bytes((char *)recomputed_bytes, &t);
      check_api("bind recomputed for other message (api)", (const unsigned char *)"other message", 13,
                recomputed_bytes, CRYPTO_BYTES, pk, 0);
    }
  }

  /* 12. Non-canonical Fp encodings at the byte boundary: adding p to a
   * component must not yield an alternative accepted encoding. */
  printf("12. non-canonical Fp encodings\n");
  {
    unsigned char tmp[CRYPTO_BYTES];
    unsigned char pkmp[CRYPTO_PUBLICKEYBYTES];
    memcpy(pkmp, pk, CRYPTO_PUBLICKEYBYTES);
    add_p_to_fp_component(pkmp);
    check_api("pk A.re + p alias", (const unsigned char *)msg, msglen, sigb, CRYPTO_BYTES, pkmp, 0);
    memcpy(pkmp, pk, CRYPTO_PUBLICKEYBYTES);
    add_p_to_fp_component(pkmp + 32);
    check_api("pk A.im + p alias", (const unsigned char *)msg, msglen, sigb, CRYPTO_BYTES, pkmp, 0);
    memcpy(pkmp, pk, CRYPTO_PUBLICKEYBYTES);
    add_p_to_fp_component(pkmp);
    add_p_to_fp_component(pkmp);
    check_api("pk A.re + 2p alias", (const unsigned char *)msg, msglen, sigb, CRYPTO_BYTES, pkmp, 0);
    memcpy(tmp, sigb, CRYPTO_BYTES);
    add_p_to_fp_component(tmp);
    check_api("E_aux A.re + p alias", (const unsigned char *)msg, msglen, tmp, CRYPTO_BYTES, pk, 0);
    memcpy(tmp, sigb, CRYPTO_BYTES);
    add_p_to_fp_component(tmp + 32);
    check_api("E_aux A.im + p alias", (const unsigned char *)msg, msglen, tmp, CRYPTO_BYTES, pk, 0);
    memcpy(pkmp, pk, CRYPTO_PUBLICKEYBYTES);
    memset(pkmp, 0xFF, 31); pkmp[31] = 0x04; /* == p */
    check_api("pk A.re == p", (const unsigned char *)msg, msglen, sigb, CRYPTO_BYTES, pkmp, 0);
    memcpy(pkmp, pk, CRYPTO_PUBLICKEYBYTES);
    memset(pkmp, 0xFF, 32); /* 2^256-1 */
    check_api("pk A.re == 2^256-1", (const unsigned char *)msg, msglen, sigb, CRYPTO_BYTES, pkmp, 0);
    memcpy(pkmp, pk, CRYPTO_PUBLICKEYBYTES);
    memset(pkmp, 0xFF, 31); pkmp[31] = 0x03; /* p-1: canonical but wrong curve */
    check_api("pk A.re == p-1", (const unsigned char *)msg, msglen, sigb, CRYPTO_BYTES, pkmp, 0);
    memcpy(tmp, sigb, CRYPTO_BYTES);
    memset(tmp, 0xFF, 31); tmp[31] = 0x04;
    check_api("E_aux A.re == p", (const unsigned char *)msg, msglen, tmp, CRYPTO_BYTES, pk, 0);
    memcpy(tmp, sigb, CRYPTO_BYTES);
    memset(tmp, 0xFF, 32);
    check_api("E_aux A.re == 2^256-1", (const unsigned char *)msg, msglen, tmp, CRYPTO_BYTES, pk, 0);
  }

  /* 13. Message edge cases through the byte API. */
  printf("13. message edge cases\n");
  {
    unsigned char sm[CRYPTO_BYTES + 1024];
    unsigned long long l2 = 0;
    unsigned char one_zero[1] = { 0 };
    unsigned char one_one[1] = { 1 };
    if (sqisign_sign(sm, &l2, (const unsigned char *)"", 0, sk) == 0) {
      check_api("empty message valid", (const unsigned char *)"", 0, sm, CRYPTO_BYTES, pk, 1);
      check_api("empty-message sig vs 1-byte msg", one_one, 1, sm, CRYPTO_BYTES, pk, 0);
    } else { g_cases++; g_fails++; printf("  [FAIL] sign empty message\n"); }
    if (sqisign_sign(sm, &l2, one_zero, 1, sk) == 0) {
      check_api("NUL-byte message valid", one_zero, 1, sm, CRYPTO_BYTES, pk, 1);
      check_api("NUL-byte sig vs 0x01 message", one_one, 1, sm, CRYPTO_BYTES, pk, 0);
    } else { g_cases++; g_fails++; printf("  [FAIL] sign NUL-byte message\n"); }
    {
      unsigned char binmsg[256];
      unsigned char mutmsg[256];
      for (int i = 0; i < 256; i++) binmsg[i] = (unsigned char)i;
      if (sqisign_sign(sm, &l2, binmsg, sizeof(binmsg), sk) == 0) {
        check_api("binary 0..255 message valid", binmsg, sizeof(binmsg), sm, CRYPTO_BYTES, pk, 1);
        memcpy(mutmsg, binmsg, sizeof(mutmsg));
        mutmsg[255] ^= 1;
        check_api("binary message last byte flipped", mutmsg, sizeof(mutmsg), sm, CRYPTO_BYTES, pk, 0);
      } else { g_cases++; g_fails++; printf("  [FAIL] sign binary message\n"); }
    }
    {
      const size_t biglen = 65536;
      unsigned char *bigmsg = (unsigned char *)malloc(biglen + 64);
      unsigned char *bigsm = (unsigned char *)malloc(CRYPTO_BYTES + biglen + 64);
      if (bigmsg == NULL || bigsm == NULL) {
        g_cases++; g_fails++; printf("  [FAIL] allocation for long-message case\n");
      } else {
        for (size_t i = 0; i < biglen; i++) bigmsg[i] = (unsigned char)(i * 31u + (i >> 8));
        if (sqisign_sign(bigsm, &l2, bigmsg, biglen, sk) == 0) {
          check_api("64KiB message valid", bigmsg, biglen, bigsm, CRYPTO_BYTES, pk, 1);
          check_api("64KiB message truncated", bigmsg, biglen - 1, bigsm, CRYPTO_BYTES, pk, 0);
          bigmsg[biglen] = 'X';
          check_api("64KiB message extended", bigmsg, biglen + 1, bigsm, CRYPTO_BYTES, pk, 0);
        } else { g_cases++; g_fails++; printf("  [FAIL] sign 64KiB message\n"); }
      }
      free(bigmsg);
      free(bigsm);
    }
  }

  /* 14. Third key: own signature valid, every cross-key pairing rejected. */
  printf("14. third key / cross-key (byte API)\n");
  {
    unsigned char pk3[CRYPTO_PUBLICKEYBYTES], sk3[CRYPTO_SECRETKEYBYTES];
    unsigned char sm3[CRYPTO_BYTES + 1024];
    unsigned long long l3 = 0;
    sqisign_keypair(pk3, sk3);
    if (sqisign_sign(sm3, &l3, (const unsigned char *)msg, msglen, sk3) == 0) {
      check_api("sig3 valid under pk3", (const unsigned char *)msg, msglen, sm3, CRYPTO_BYTES, pk3, 1);
      check_api("sig3 under pk1", (const unsigned char *)msg, msglen, sm3, CRYPTO_BYTES, pk, 0);
      check_api("sig1 under pk3", (const unsigned char *)msg, msglen, sigb, CRYPTO_BYTES, pk3, 0);
      check_api("sig2 under pk3", (const unsigned char *)msg, msglen, sigb2, CRYPTO_BYTES, pk3, 0);
    } else { g_cases++; g_fails++; printf("  [FAIL] sign with third key\n"); }
  }

  /* 15. GPU host API robustness: NULL/empty/oversize batches must fail
   * closed without crashing, and a mixed batch must match expectations. */
  printf("15. GPU batch API robustness\n");
  if (!orisign_gpu_available()) {
    printf("  (GPU unavailable, skipped)\n");
  } else {
    uint8_t res = 0;
    const unsigned char *one_msg[1] = { (const unsigned char *)msg };
    size_t one_len[1] = { msglen };
    size_t oversize_len[1] = { (size_t)16 * 1024 * 1024 + 1 };
    g_cases++;
    if (orisign_gpu_verify_batch(&pkt, &sig, one_msg, one_len, 0, &res) != 0) {
      printf("  [FAIL] GPU batch n=0 must succeed\n"); g_fails++;
    }
    g_cases++;
    if (orisign_gpu_verify_batch(NULL, &sig, one_msg, one_len, 1, &res) != -1) {
      printf("  [FAIL] GPU batch NULL pk must return -1\n"); g_fails++;
    }
    g_cases++;
    if (orisign_gpu_verify_batch(&pkt, NULL, one_msg, one_len, 1, &res) != -1) {
      printf("  [FAIL] GPU batch NULL sigs must return -1\n"); g_fails++;
    }
    g_cases++;
    if (orisign_gpu_verify_batch(&pkt, &sig, NULL, one_len, 1, &res) != -1) {
      printf("  [FAIL] GPU batch NULL msgs must return -1\n"); g_fails++;
    }
    g_cases++;
    if (orisign_gpu_verify_batch(&pkt, &sig, one_msg, NULL, 1, &res) != -1) {
      printf("  [FAIL] GPU batch NULL lens must return -1\n"); g_fails++;
    }
    g_cases++;
    if (orisign_gpu_verify_batch(&pkt, &sig, one_msg, one_len, 1, NULL) != -1) {
      printf("  [FAIL] GPU batch NULL results must return -1\n"); g_fails++;
    }
    g_cases++;
    if (orisign_gpu_verify_batch(&pkt, &sig, one_msg, oversize_len, 1, &res) != -1) {
      printf("  [FAIL] GPU batch oversize message must return -1\n"); g_fails++;
    }
    g_cases++;
    if (orisign_gpu_verify(NULL, &pkt, (const unsigned char *)msg, msglen) != 0) {
      printf("  [FAIL] GPU single NULL sig must reject\n"); g_fails++;
    }
    g_cases++;
    if (orisign_gpu_verify(&sig, NULL, (const unsigned char *)msg, msglen) != 0) {
      printf("  [FAIL] GPU single NULL pk must reject\n"); g_fails++;
    }
    g_cases++;
    if (orisign_gpu_verify(&sig, &pkt, NULL, 3) != 0) {
      printf("  [FAIL] GPU single NULL msg len>0 must reject\n"); g_fails++;
    }
    {
      const char *othermsg = "second GPU message";
      unsigned char sm_other[CRYPTO_BYTES + 1024];
      unsigned long long lother = 0;
      signature_t sig_other, tampered;
      signature_t batch[3];
      const unsigned char *bmsgs[3];
      size_t blens[3];
      uint8_t bres[3] = { 9, 9, 9 };
      const int bexpect[3] = { 1, 1, 0 };
      if (sqisign_sign(sm_other, &lother, (const unsigned char *)othermsg, strlen(othermsg), sk) != 0) {
        g_cases++; g_fails++; printf("  [FAIL] sign second GPU message\n");
      } else {
        signature_from_bytes(&sig_other, (const char *)sm_other);
        tampered = sig;
        tampered.chall_coeff[0] ^= 1ULL;
        batch[0] = sig; batch[1] = sig_other; batch[2] = tampered;
        bmsgs[0] = (const unsigned char *)msg;
        bmsgs[1] = (const unsigned char *)othermsg;
        bmsgs[2] = (const unsigned char *)msg;
        blens[0] = msglen; blens[1] = strlen(othermsg); blens[2] = msglen;
        g_cases += 3;
        if (orisign_gpu_verify_batch(&pkt, batch, bmsgs, blens, 3, bres) != 0) {
          printf("  [FAIL] GPU mixed batch launch failed\n"); g_fails++;
        } else {
          for (int i = 0; i < 3; i++) {
            if (bres[i] != bexpect[i]) {
              printf("  [FAIL] GPU mixed batch[%d]=%d expected %d\n", i, bres[i], bexpect[i]);
              g_fails++;
            }
          }
          /* CPU must agree with the same mixed batch bit-for-bit. */
          for (int i = 0; i < 3; i++) {
            int cpu = protocols_verify(&batch[i], &pkt, bmsgs[i], blens[i]) ? 1 : 0;
            if (cpu != bexpect[i]) {
              printf("  [FAIL] CPU mixed batch[%d]=%d expected %d\n", i, cpu, bexpect[i]);
              g_fails++;
            }
          }
        }
      }
      {
        unsigned char sm_empty[CRYPTO_BYTES + 16];
        unsigned long long lempty = 0;
        signature_t sig_empty;
        const unsigned char *emsgs[1] = { (const unsigned char *)"" };
        size_t elens[1] = { 0 };
        uint8_t eres = 9;
        if (sqisign_sign(sm_empty, &lempty, (const unsigned char *)"", 0, sk) == 0) {
          signature_from_bytes(&sig_empty, (const char *)sm_empty);
          g_cases++;
          if (orisign_gpu_verify_batch(&pkt, &sig_empty, emsgs, elens, 1, &eres) != 0 || eres != 1) {
            printf("  [FAIL] GPU empty-message batch must accept (res=%d)\n", eres);
            g_fails++;
          }
        } else { g_cases++; g_fails++; printf("  [FAIL] sign empty GPU message\n"); }
      }
    }
  }

  /* 16. Adversarial curves/hints with a recomputed bind, reaching the
   * deep verification path (basis searches). Every case must reject AND
   * terminate — run the harness under a timeout so a hang is a failure. */
  printf("16. adversarial curves with recomputed bind\n");
  {
    char name[96];
    signature_t t;
    public_key_t pkx;
    const uint64_t squares[] = { 1, 4, 9, 16, 25 };
    for (size_t s = 0; s < sizeof(squares) / sizeof(squares[0]); s++) {
      pkx = pkt;
      set_fp2_small(&pkx.curve.A, squares[s], 0);
      pkx.hint_pk = 1; /* hint_P=0, hint_A=1: nqr search path */
      t = sig;
      recompute_bind(&t, &pkx, (const unsigned char *)msg, msglen);
      snprintf(name, sizeof(name), "pk A=%llu square, hint=1 (nqr search)", (unsigned long long)squares[s]);
      check_case(name, &pkx, &t, (const unsigned char *)msg, msglen, 0);
    }
    pkx = pkt; set_fp2_small(&pkx.curve.A, 4, 0); pkx.hint_pk = 0;
    t = sig; recompute_bind(&t, &pkx, (const unsigned char *)msg, msglen);
    check_case("pk A=4 square but hint claims nonsquare", &pkx, &t, (const unsigned char *)msg, msglen, 0);
    pkx = pkt; set_fp2_small(&pkx.curve.A, 3, 0); pkx.hint_pk = 0;
    t = sig; recompute_bind(&t, &pkx, (const unsigned char *)msg, msglen);
    check_case("pk A=3 hint=0 (nA search)", &pkx, &t, (const unsigned char *)msg, msglen, 0);
    pkx = pkt; set_fp2_small(&pkx.curve.A, 0, 0); pkx.hint_pk = 0;
    t = sig; recompute_bind(&t, &pkx, (const unsigned char *)msg, msglen);
    check_case("pk A=0 (j=0 curve)", &pkx, &t, (const unsigned char *)msg, msglen, 0);
    pkx = pkt; set_fp2_small(&pkx.curve.A, 2, 0); pkx.hint_pk = 0;
    t = sig; recompute_bind(&t, &pkx, (const unsigned char *)msg, msglen);
    check_case("pk A=2 (forbidden)", &pkx, &t, (const unsigned char *)msg, msglen, 0);
    t = sig; set_fp2_small(&t.E_aux_A, 4, 0); t.hint_aux = 1;
    recompute_bind(&t, &pkt, (const unsigned char *)msg, msglen);
    check_case("E_aux A=4 square, hint_aux=1", &pkt, &t, (const unsigned char *)msg, msglen, 0);
    t = sig; set_fp2_small(&t.E_aux_A, 4, 0); t.hint_aux = 0;
    recompute_bind(&t, &pkt, (const unsigned char *)msg, msglen);
    check_case("E_aux A=4 square, hint_aux=0", &pkt, &t, (const unsigned char *)msg, msglen, 0);
    t = sig; set_fp2_small(&t.E_aux_A, 3, 0); t.hint_aux = 0;
    recompute_bind(&t, &pkt, (const unsigned char *)msg, msglen);
    check_case("E_aux A=3, hint_aux=0 (nA search)", &pkt, &t, (const unsigned char *)msg, msglen, 0);
    t = sig; set_fp2_small(&t.E_aux_A, 0, 0); t.hint_aux = 0;
    recompute_bind(&t, &pkt, (const unsigned char *)msg, msglen);
    check_case("E_aux A=0 (j=0 curve)", &pkt, &t, (const unsigned char *)msg, msglen, 0);
    t = sig; set_fp2_small(&t.E_aux_A, 2, 0); t.hint_aux = 0;
    recompute_bind(&t, &pkt, (const unsigned char *)msg, msglen);
    check_case("E_aux A=2 (forbidden)", &pkt, &t, (const unsigned char *)msg, msglen, 0);
  }

  printf("\n=== ATTACK HARNESS RESULT ===\n");
  printf("cases     : %d\n", g_cases);
  printf("failures  : %d\n", g_fails);
  if (g_fails == 0) {
    printf("ALL ATTACKS REJECTED\n");
    return 0;
  }
  printf("!!! SIGNATURE VERIFICATION CHECKS FAILED !!!\n");
  return 1;
}
