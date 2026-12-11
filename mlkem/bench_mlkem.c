/*
 * ML-KEM self-test, FIPS 203 KAT validation and benchmark.
 *
 * 1. Roundtrip test (all three parameter sets, randomized).
 * 2. KAT validation against the official FIPS 203 vectors (ACVP-converted,
 *    from https://github.com/post-quantum-cryptography/KAT).
 * 3. Implicit-rejection validation (decaps of the KAT negative ciphertext,
 *    and of a corrupted ciphertext).
 * 4. Throughput benchmark.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "../utilities.h"
#include "mlkem.h"
#include "kat512.h"
#include "kat768.h"
#include "kat1024.h"

static int hex2bin(const char *hex, unsigned char *out) {
  size_t len = strlen(hex);
  if (len % 2 != 0) {
    return -1;
  }
  for (size_t i = 0; i < len / 2; i++) {
    unsigned int v;
    if (sscanf(hex + 2 * i, "%2x", &v) != 1) {
      return -1;
    }
    out[i] = (unsigned char)v;
  }
  return (int)(len / 2);
}

typedef struct {
  int ek_bytes, dk_bytes, ct_bytes;
  int (*keypair_derand)(uint8_t *, uint8_t *, const uint8_t *, const uint8_t *);
  int (*encaps_derand)(uint8_t *, uint8_t *, const uint8_t *, const uint8_t *);
  int (*decaps)(uint8_t *, const uint8_t *, const uint8_t *);
  int (*keypair)(uint8_t *, uint8_t *);
  int (*encaps)(uint8_t *, uint8_t *, const uint8_t *);
  const char *name;
  const char **d, **z, **msg, **pk, **sk, **ct, **ss, **ct_n, **ss_n;
} kat_ctx;

static int kat_check(kat_ctx *k) {
  unsigned char ek[3168], dk[3168], ct[1568], ss[32], ss2[32], ss3[32];
  unsigned char d[32], z[32], m[32], ct_n[1568];
  int ok = 1;

  for (int v = 0; v < KAT_NVECS; v++) {
    if (hex2bin(k->d[v], d) != 32 || hex2bin(k->z[v], z) != 32 || hex2bin(k->msg[v], m) != 32) {
      printf("  vector %d: seed decode failure\n", v);
      return 0;
    }
    if (hex2bin(k->pk[v], ek) != k->ek_bytes || hex2bin(k->sk[v], dk) != k->dk_bytes) {
      printf("  vector %d: key decode failure\n", v);
      return 0;
    }
    if (hex2bin(k->ct[v], ct) != k->ct_bytes || hex2bin(k->ss[v], ss) != 32) {
      printf("  vector %d: ct/ss decode failure\n", v);
      return 0;
    }

    unsigned char ek2[3168], dk2[3168];
    k->keypair_derand(ek2, dk2, d, z);
    if (memcmp(ek2, ek, (size_t)k->ek_bytes) != 0) {
      printf("  vector %d: KEYGEN ek MISMATCH\n", v);
      ok = 0;
    }
    if (memcmp(dk2, dk, (size_t)k->dk_bytes) != 0) {
      printf("  vector %d: KEYGEN dk MISMATCH\n", v);
      ok = 0;
    }

    unsigned char ct2[1568], ss_enc[32];
    k->encaps_derand(ct2, ss_enc, ek, m);
    if (memcmp(ct2, ct, (size_t)k->ct_bytes) != 0) {
      printf("  vector %d: ENCAPS ct MISMATCH\n", v);
      ok = 0;
    }
    if (memcmp(ss_enc, ss, 32) != 0) {
      printf("  vector %d: ENCAPS ss MISMATCH\n", v);
      ok = 0;
    }

    k->decaps(ss2, ct, dk);
    if (memcmp(ss2, ss, 32) != 0) {
      printf("  vector %d: DECAPS ss MISMATCH\n", v);
      ok = 0;
    }

    /* implicit rejection on the negative ciphertext */
    if (hex2bin(k->ct_n[v], ct_n) != k->ct_bytes || hex2bin(k->ss_n[v], ss3) != 32) {
      printf("  vector %d: negative ct decode failure\n", v);
      return 0;
    }
    unsigned char ss_n[32];
    k->decaps(ss_n, ct_n, dk);
    if (memcmp(ss_n, ss3, 32) != 0) {
      printf("  vector %d: DECAPS(ct_n) ss_n MISMATCH\n", v);
      ok = 0;
    }
    /* decaps of the negative ciphertext must not reveal the real secret */
    if (memcmp(ss_n, ss, 32) == 0) {
      printf("  vector %d: implicit rejection leaked ss\n", v);
      ok = 0;
    }
  }
  return ok;
}

static int roundtrip(kat_ctx *k, int iters) {
  unsigned char ek[3168], dk[3168], ct[1568], ss1[32], ss2[32];
  int ok = 1;
  for (int i = 0; i < iters; i++) {
    k->keypair(ek, dk);
    k->encaps(ct, ss1, ek);
    k->decaps(ss2, ct, dk);
    if (memcmp(ss1, ss2, 32) != 0) {
      printf("  iter %d: roundtrip MISMATCH\n", i);
      ok = 0;
      break;
    }
    /* corrupt one ciphertext byte: decaps must (a) succeed, (b) differ */
    ct[i % k->ct_bytes] ^= 0x01;
    k->decaps(ss2, ct, dk);
    if (memcmp(ss1, ss2, 32) == 0) {
      printf("  iter %d: corrupted ct accepted\n", i);
      ok = 0;
      break;
    }
  }
  return ok;
}

/* Ciphertext malleability sweep: flipping ANY single bit of the ciphertext
 * must never reproduce the original shared secret (implicit rejection).
 * The ciphertext itself is expected to be accepted by decaps — that is the
 * intended KEM behavior — but the resulting secret must always differ. */
static int ct_malleability_sweep(kat_ctx *k) {
  unsigned char ek[3168], dk[3168], ct[1568], ss1[32], ss2[32];
  k->keypair(ek, dk);
  k->encaps(ct, ss1, ek);

  int bad = 0, total = 0;
  for (int i = 0; i < k->ct_bytes; i++) {
    for (int bit = 0; bit < 8; bit++) {
      unsigned char mutated[1568];
      memcpy(mutated, ct, (size_t)k->ct_bytes);
      mutated[i] ^= (unsigned char)(1u << bit);
      k->decaps(ss2, mutated, dk);
      total++;
      if (memcmp(ss1, ss2, 32) == 0) {
        printf("  MUTATION LEAK: ct byte %d bit %d produced the original ss\n", i, bit);
        bad++;
      }
    }
  }
  printf("  ct bit-flip sweep: %d mutations, %d leaked the shared secret\n", total, bad);
  return bad == 0;
}

static void bench(kat_ctx *k) {
  unsigned char ek[3168], dk[3168], ct[1568], ss[32];
  const int N = 200;

  uint64_t t0 = get_time_monotonic_ns();
  for (int i = 0; i < N; i++) k->keypair(ek, dk);
  uint64_t t1 = get_time_monotonic_ns();
  printf("  keypair : %8.1f us/op\n", (double)(t1 - t0) / N / 1e3);

  t0 = get_time_monotonic_ns();
  for (int i = 0; i < N; i++) k->encaps(ct, ss, ek);
  t1 = get_time_monotonic_ns();
  printf("  encaps  : %8.1f us/op\n", (double)(t1 - t0) / N / 1e3);

  t0 = get_time_monotonic_ns();
  for (int i = 0; i < N; i++) k->decaps(ss, ct, dk);
  t1 = get_time_monotonic_ns();
  printf("  decaps  : %8.1f us/op\n", (double)(t1 - t0) / N / 1e3);
}

int main(void) {
  kat_ctx ctxs[3];

  ctxs[0] = (kat_ctx){ KAT512_EK_BYTES, KAT512_DK_BYTES, KAT512_CT_BYTES,
                       mlkem512_keypair_derand, mlkem512_encaps_derand, mlkem512_decaps,
                       mlkem512_keypair, mlkem512_encaps, "ML-KEM-512",
                       kat512_d, kat512_z, kat512_msg, kat512_pk, kat512_sk, kat512_ct, kat512_ss, kat512_ct_n, kat512_ss_n };
  ctxs[1] = (kat_ctx){ KAT768_EK_BYTES, KAT768_DK_BYTES, KAT768_CT_BYTES,
                       mlkem768_keypair_derand, mlkem768_encaps_derand, mlkem768_decaps,
                       mlkem768_keypair, mlkem768_encaps, "ML-KEM-768",
                       kat768_d, kat768_z, kat768_msg, kat768_pk, kat768_sk, kat768_ct, kat768_ss, kat768_ct_n, kat768_ss_n };
  ctxs[2] = (kat_ctx){ KAT1024_EK_BYTES, KAT1024_DK_BYTES, KAT1024_CT_BYTES,
                       mlkem1024_keypair_derand, mlkem1024_encaps_derand, mlkem1024_decaps,
                       mlkem1024_keypair, mlkem1024_encaps, "ML-KEM-1024",
                       kat1024_d, kat1024_z, kat1024_msg, kat1024_pk, kat1024_sk, kat1024_ct, kat1024_ss, kat1024_ct_n, kat1024_ss_n };

  int all_ok = 1;

  for (int i = 0; i < 3; i++) {
    printf("=== %s ===\n", ctxs[i].name);
    printf("  KAT (FIPS 203 official vectors):\n");
    int r = kat_check(&ctxs[i]);
    printf("    -> %s\n", r ? "PASS" : "FAIL");
    all_ok &= r;

    printf("  Roundtrip + implicit rejection (x100):\n");
    r = roundtrip(&ctxs[i], 100);
    printf("    -> %s\n", r ? "PASS" : "FAIL");
    all_ok &= r;

    printf("  Ciphertext malleability sweep:\n");
    r = ct_malleability_sweep(&ctxs[i]);
    printf("    -> %s\n", r ? "PASS" : "FAIL");
    all_ok &= r;

    bench(&ctxs[i]);
  }

  printf("\n=== ML-KEM RESULT: %s ===\n", all_ok ? "ALL TESTS PASSED" : "FAILURE");
  return all_ok ? 0 : 1;
}
