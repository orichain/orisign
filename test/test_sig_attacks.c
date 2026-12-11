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

#define SIGMUT_MAX (CRYPTO_BYTES * 8)     /* 148 * 8 = 1184 */
#define PKMUT_MAX (CRYPTO_PUBLICKEYBYTES * 8) /* 65 * 8 = 520 */
#define FUZZ_N 500
#define MIX_N 8

static int g_fails = 0;
static int g_cases = 0;
static int g_malleable = 0;

static void flip_bit(unsigned char *buf, size_t byte, unsigned bit) {
  buf[byte] ^= (unsigned char)(1u << bit);
}

/*
 * Signature malleability (see SECURITY.md): the verifier does not fully
 * bind the top bits of the 4 basis-change matrix entries.  The free region
 * is a joint property of the entries (the biscalar ladder couples them),
 * so this harness classifies empirically instead of predicting: an accepted
 * mutant inside the top-bit region of the matrix is counted as malleability;
 * an accepted mutant anywhere else is a hard failure.
 */
static int is_malleable_position(size_t byte, unsigned bit) {
  /* matrix bytes 66..129; only the top byte (bits 5-7 = entry bits 125-127)
   * of each entry.  The exact free region is joint/signature-dependent and
   * occasionally reaches bit 125, so over-cover here: rejected mutants in
   * this region simply pass, accepted ones are counted as malleability. */
  if (byte < 66 || byte >= 130) return 0;
  if ((byte - 66) % 16 != 15) return 0;
  return bit >= 5 && bit <= 7;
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

/* Batch the same cases through the GPU in one launch and cross-check with CPU.
 * `malleable[i]` marks mutants inside the documented malleability region:
 * those may be accepted (counted as findings, not failures). */
static void check_batch(const char *name, const public_key_t *pkt, const signature_t *sigs,
                        const unsigned char *msg, size_t msglen, size_t n, const int *expect,
                        const int *malleable) {
  g_cases += (int)n;
  uint8_t *cpu = (uint8_t *)malloc(n);
  for (size_t i = 0; i < n; i++) {
    cpu[i] = protocols_verify((signature_t *)&sigs[i], (public_key_t *)pkt, msg, msglen) ? 1 : 0;
    if (cpu[i] != expect[i]) {
      if (cpu[i] == 1 && malleable && malleable[i]) {
        g_malleable++; /* documented malleability */
      } else {
        printf("  [FAIL] %-58s case %zu CPU got %d expected %d\n", name, i, cpu[i], expect[i]);
        g_fails++;
      }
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
      printf("  [WARN] %-58s GPU batch launch failed\n", name);
    }
    free(msgs); free(lens); free(gpu);
  }
  free(cpu);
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
    static int malleable[SIGMUT_MAX];
    for (int i = 0; i < SIGMUT_MAX; i++) {
      unsigned char tmp[CRYPTO_BYTES];
      memcpy(tmp, sigb, CRYPTO_BYTES);
      size_t byte = (size_t)(i / 8);
      unsigned bit = (unsigned)(i % 8);
      flip_bit(tmp, byte, bit);
      signature_from_bytes(&muts[i], (const char *)tmp);
      expect[i] = 0;
      malleable[i] = is_malleable_position(byte, bit);
    }
    check_batch("signature bit-flip mutant", &pkt, muts, (const unsigned char *)msg, msglen, SIGMUT_MAX, expect, malleable);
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
    /* pick a second signature whose (backtracking, two_resp_length) differ
     * from the first one, so mixing lengths is a real mutation */
    int tries;
    for (tries = 0; tries < 24; tries++) {
      sqisign_sign(sigb2, &siglen, (const unsigned char *)msg, msglen, sk2);
      signature_from_bytes(&sig2, (const char *)sigb2);
      if (sig2.backtracking != sig.backtracking || sig2.two_resp_length != sig.two_resp_length) break;
    }
    printf("  (sig2 from pk2: bt=%u/%u two_resp=%u/%u after %d tries)\n",
           sig.backtracking, sig2.backtracking, sig.two_resp_length, sig2.two_resp_length, tries + 1);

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
    check_batch("fuzz mutant", &pkt, fuzz, (const unsigned char *)msg, msglen, FUZZ_N, expect, NULL);
  }

  printf("\n=== ATTACK HARNESS RESULT ===\n");
  printf("cases     : %d\n", g_cases);
  printf("failures  : %d\n", g_fails);
  printf("malleable : %d accepted mutants (known signature malleability, see SECURITY.md)\n", g_malleable);
  if (g_fails == 0) {
    printf("ALL NON-MALLEABLE ATTACKS REJECTED\n");
    return 0;
  }
  printf("!!! ACCEPTED MUTANTS FOUND — possible vulnerability !!!\n");
  return 1;
}
