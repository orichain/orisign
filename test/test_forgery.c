/*
 * Forgery / transplant test (EUF-CMA style): the attacker knows the
 * victim public key and the messages, plus signatures for OTHER
 * messages from a signing oracle, but NOT the secret key.  Can they
 * produce a signature that verifies for a changed target message?
 *
 * Covered: replay/transplant onto bit-flipped, truncated and extended
 * messages (raw and with a recomputed binding), from-scratch garbage
 * (raw and rebound), rogue-key substitution, challenge-recomputation
 * attempts, exhaustive small-field sweeps under the target message,
 * and cross-message component mixing.  Every attempt must be REJECTED
 * by sqisign_verify(); a GPU cross-check covers the strongest cases.
 * Exit 0 iff zero accepted forgeries.  Run via `make test-forgery`.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>

#include "../api.h"

static long g_attempts = 0;
static long g_accepted = 0;
static const char *g_section = "?";

static uint64_t rng_state = 0x243f6a8885a308d3ULL;
static uint64_t rng_next(void) {
  uint64_t z = (rng_state += 0x9e3779b97f4a7c15ULL);
  z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9ULL;
  z = (z ^ (z >> 27)) * 0x94d049bb133111ebULL;
  return z ^ (z >> 31);
}

static void section(const char *name) {
  g_section = name;
  printf("[%s]\n", name);
  fflush(stdout);
}

static void expect_reject(const char *what, const unsigned char *msg, size_t msglen,
                          const unsigned char *sig, unsigned long long siglen,
                          const unsigned char *pk) {
  g_attempts++;
  int r = sqisign_verify(msg, msglen, sig, siglen, pk);
  if (r == 0) {
    g_accepted++;
    printf("  !!! ACCEPTED forgery: %s (section %s)\n", what, g_section);
    fflush(stdout);
  }
}

static void bytes_of(const signature_t *sig, unsigned char *out) {
  signature_to_bytes((char *)out, sig);
}

static void decode(const unsigned char *bytes, signature_t *sig) {
  signature_from_bytes(sig, (const char *)bytes);
}

/* Serialize `sig` after recomputing its bind for (pk,msg) — the active
 * attacker move — then try to verify it for that message under pk. */
static void expect_reject_rebind(const char *what, signature_t *sig, const public_key_t *pkt,
                                 const unsigned char *pkbytes,
                                 const unsigned char *msg, size_t msglen) {
  unsigned char buf[CRYPTO_BYTES];
  compute_bind(sig->bind, sig, pkt, msg, msglen);
  bytes_of(sig, buf);
  expect_reject(what, msg, msglen, buf, CRYPTO_BYTES, pkbytes);
}

int main(void) {
  unsigned char pk[CRYPTO_PUBLICKEYBYTES], sk[CRYPTO_SECRETKEYBYTES];
  unsigned char pkA[CRYPTO_PUBLICKEYBYTES], skA[CRYPTO_SECRETKEYBYTES];
  const char *msg1 = "transfer 100 coins to alice";
  const char *msg2 = "transfer 100 coins to mallory";
  const char *msgA = "alpha oracle message";
  const char *msgB = "beta oracle message";
  size_t len1 = strlen(msg1), len2 = strlen(msg2);
  unsigned char sig1b[CRYPTO_BYTES + 64], sigAb[CRYPTO_BYTES + 64], sigBb[CRYPTO_BYTES + 64];
  unsigned long long sl = 0;

  sqisign_keypair(pk, sk);
  sqisign_keypair(pkA, skA); /* attacker's own key */
  sqisign_sign(sig1b, &sl, (const unsigned char *)msg1, len1, sk);
  sqisign_sign(sigAb, &sl, (const unsigned char *)msgA, strlen(msgA), sk);
  sqisign_sign(sigBb, &sl, (const unsigned char *)msgB, strlen(msgB), sk);

  public_key_t pkt = {0}, pktA = {0};
  public_key_from_bytes(&pkt, (const char *)pk);
  public_key_from_bytes(&pktA, (const char *)pkA);
  signature_t sig1, sigA, sigB;
  decode(sig1b, &sig1);
  decode(sigAb, &sigA);
  decode(sigBb, &sigB);

  printf("baseline: sig1 valid for msg1? sqisign_verify=%d (want 0)\n",
         sqisign_verify((const unsigned char *)msg1, len1, sig1b, CRYPTO_BYTES, pk));

  /* ---- A. transplant: signature for msg1 presented for changed msgs ---- */
  section("A1 sig1 vs every single-bit-flipped msg1");
  for (size_t i = 0; i < len1 * 8; i++) {
    unsigned char m2[128];
    memcpy(m2, msg1, len1);
    m2[i / 8] ^= (unsigned char)(1u << (i % 8));
    expect_reject("bitflipped message", m2, len1, sig1b, CRYPTO_BYTES, pk);
  }
  section("A2 sig1 vs truncated/extended/empty messages");
  for (size_t l = 0; l < len1; l++) {
    expect_reject("truncated message", (const unsigned char *)msg1, l, sig1b, CRYPTO_BYTES, pk);
  }
  {
    unsigned char ext[160];
    memcpy(ext, msg1, len1);
    for (size_t e = 1; e <= 8; e++) {
      ext[len1 + e - 1] = (unsigned char)('A' + e);
      expect_reject("extended message", ext, len1 + e, sig1b, CRYPTO_BYTES, pk);
    }
    ext[len1] = 0;
    expect_reject("message+NUL", ext, len1 + 1, sig1b, CRYPTO_BYTES, pk);
  }
  expect_reject("msg2 (mallory)", (const unsigned char *)msg2, len2, sig1b, CRYPTO_BYTES, pk);

  section("A3 sig1 with bind recomputed for the changed message");
  for (size_t i = 0; i < len1 * 8; i += 7) {
    unsigned char m2[128];
    signature_t t = sig1;
    memcpy(m2, msg1, len1);
    m2[i / 8] ^= (unsigned char)(1u << (i % 8));
    expect_reject_rebind("rebind bitflipped msg", &t, &pkt, pk, m2, len1);
  }
  for (size_t l = 0; l < len1; l += 5) {
    signature_t t = sig1;
    expect_reject_rebind("rebind truncated msg", &t, &pkt, pk, (const unsigned char *)msg1, l);
  }
  {
    signature_t t = sig1;
    expect_reject_rebind("rebind msg2 mallory", &t, &pkt, pk, (const unsigned char *)msg2, len2);
    t = sig1;
    expect_reject_rebind("rebind empty msg", &t, &pkt, pk, (const unsigned char *)"", 0);
  }

  /* ---- B. from-scratch forgery: only pk + target message known ---- */
  section("B1 random garbage signatures (api level)");
  for (int i = 0; i < 1000; i++) {
    unsigned char junk[CRYPTO_BYTES];
    for (int b = 0; b < CRYPTO_BYTES; b++) junk[b] = (unsigned char)rng_next();
    expect_reject("garbage sig", (const unsigned char *)msg2, len2, junk, CRYPTO_BYTES, pk);
  }
  section("B2 structured signatures (zero/FF/patterns)");
  {
    unsigned char buf[CRYPTO_BYTES];
    memset(buf, 0, sizeof(buf));
    expect_reject("all-zero sig", (const unsigned char *)msg2, len2, buf, CRYPTO_BYTES, pk);
    memset(buf, 0xFF, sizeof(buf));
    expect_reject("all-FF sig", (const unsigned char *)msg2, len2, buf, CRYPTO_BYTES, pk);
    for (int b = 0; b < CRYPTO_BYTES; b++) buf[b] = (unsigned char)b;
    expect_reject("counting sig", (const unsigned char *)msg2, len2, buf, CRYPTO_BYTES, pk);
  }
  section("B3 random garbage with bind recomputed for msg2");
  for (int i = 0; i < 200; i++) {
    unsigned char junk[CRYPTO_BYTES];
    signature_t t;
    for (int b = 0; b < CRYPTO_BYTES; b++) junk[b] = (unsigned char)rng_next();
    decode(junk, &t);
    expect_reject_rebind("garbage+rebind", &t, &pkt, pk, (const unsigned char *)msg2, len2);
  }

  section("B4 rogue key: attacker signs msg2 with own key");
  {
    unsigned char ownb[CRYPTO_BYTES + 128];
    unsigned long long osl = 0;
    signature_t own;
    sqisign_sign(ownb, &osl, (const unsigned char *)msg2, len2, skA);
    decode(ownb, &own);
    expect_reject("rogue sig under victim pk (raw)", (const unsigned char *)msg2, len2,
                  ownb, CRYPTO_BYTES, pk);
    expect_reject_rebind("rogue sig rebind to victim pk", &own, &pkt, pk,
                         (const unsigned char *)msg2, len2);
  }

  section("B5 challenge-recomputation forgery attempts");
  {
    ec_curve_t com;
    const signature_t *bases[2] = { &sig1, &sigA };
    for (int v = 0; v < 2; v++) {
      signature_t t = sig1;
      ec_curve_init_from_A(&com, &bases[v]->E_aux_A);
      hash_to_challenge(&t.chall_coeff, &pkt, &com, (const unsigned char *)msg2, len2);
      expect_reject_rebind("chall recomputed (E_aux com)", &t, &pkt, pk,
                           (const unsigned char *)msg2, len2);
    }
    {
      signature_t t = sig1;
      hash_to_challenge(&t.chall_coeff, &pkt, &pkt.curve, (const unsigned char *)msg2, len2);
      expect_reject_rebind("chall recomputed (pk com)", &t, &pkt, pk,
                           (const unsigned char *)msg2, len2);
    }
  }

  section("B6 small-field sweeps on sig1, bind recomputed for msg2");
  for (int v = 0; v < 256; v++) {
    signature_t t = sig1;
    t.backtracking = (uint8_t)v;
    expect_reject_rebind("backtracking sweep", &t, &pkt, pk, (const unsigned char *)msg2, len2);
  }
  for (int v = 0; v < 256; v++) {
    signature_t t = sig1;
    t.two_resp_length = (uint8_t)v;
    expect_reject_rebind("two_resp sweep", &t, &pkt, pk, (const unsigned char *)msg2, len2);
  }
  for (int v = 0; v < 256; v++) {
    signature_t t = sig1;
    t.hint_aux = (uint8_t)v;
    expect_reject_rebind("hint_aux sweep", &t, &pkt, pk, (const unsigned char *)msg2, len2);
  }
  for (int v = 0; v < 256; v++) {
    signature_t t = sig1;
    t.hint_chall = (uint8_t)v;
    expect_reject_rebind("hint_chall sweep", &t, &pkt, pk, (const unsigned char *)msg2, len2);
  }

  /* ---- C. cross-message component mixing from oracle signatures ---- */
  section("C mixing oracle components to forge msg2 / msgA");
  {
    const signature_t *oracle[2] = { &sigA, &sigB };
    const char *targets[2] = { msg2, msgA };
    const size_t tlens[2] = { len2, strlen(msgA) };
    for (int tgt = 0; tgt < 2; tgt++) {
      for (int src = 0; src < 2; src++) {
        signature_t t;
        /* E_aux transplant */
        t = *oracle[src]; t.E_aux_A = oracle[1 - src]->E_aux_A;
        expect_reject_rebind("E_aux mix", &t, &pkt, pk, (const unsigned char *)targets[tgt], tlens[tgt]);
        /* matrix transplant */
        t = *oracle[src];
        memcpy(t.mat_Bchall_can_to_B_chall, oracle[1 - src]->mat_Bchall_can_to_B_chall,
               sizeof(t.mat_Bchall_can_to_B_chall));
        expect_reject_rebind("matrix mix", &t, &pkt, pk, (const unsigned char *)targets[tgt], tlens[tgt]);
        /* challenge transplant */
        t = *oracle[src];
        memcpy(t.chall_coeff, oracle[1 - src]->chall_coeff, sizeof(t.chall_coeff));
        expect_reject_rebind("challenge mix", &t, &pkt, pk, (const unsigned char *)targets[tgt], tlens[tgt]);
        /* hints+lengths transplant */
        t = *oracle[src];
        t.hint_aux = oracle[1 - src]->hint_aux;
        t.hint_chall = oracle[1 - src]->hint_chall;
        t.backtracking = oracle[1 - src]->backtracking;
        t.two_resp_length = oracle[1 - src]->two_resp_length;
        expect_reject_rebind("hints/lengths mix", &t, &pkt, pk, (const unsigned char *)targets[tgt], tlens[tgt]);
      }
    }
  }

  /* ---- D. GPU cross-check on the strongest attempts ---- */
  section("D GPU verify on key attempts (if available)");
  if (orisign_gpu_available()) {
    unsigned char buf[CRYPTO_BYTES];
    signature_t t = sig1;
    int gpu_acc = 0, gpu_n = 0;
    compute_bind(t.bind, &t, &pkt, (const unsigned char *)msg2, len2);
    bytes_of(&t, buf);
    signature_t dec;
    decode(buf, &dec);
    gpu_n++; if (orisign_gpu_verify(&dec, &pkt, (const unsigned char *)msg2, len2)) gpu_acc++;
    t = sig1;
    ec_curve_t com;
    ec_curve_init_from_A(&com, &sig1.E_aux_A);
    hash_to_challenge(&t.chall_coeff, &pkt, &com, (const unsigned char *)msg2, len2);
    compute_bind(t.bind, &t, &pkt, (const unsigned char *)msg2, len2);
    gpu_n++; if (orisign_gpu_verify(&t, &pkt, (const unsigned char *)msg2, len2)) gpu_acc++;
    printf("  GPU: %d/%d accepted (want 0)\n", gpu_acc, gpu_n);
    g_attempts += gpu_n;
    g_accepted += gpu_acc;
  } else {
    printf("  (GPU unavailable, skipped)\n");
  }

  printf("\n=== FORGERY TEST RESULT ===\n");
  printf("attempts : %ld\n", g_attempts);
  printf("accepted : %ld\n", g_accepted);
  if (g_accepted == 0) {
    printf("NO FORGERY SUCCEEDED\n");
    return 0;
  }
  printf("!!! %ld FORGERIES ACCEPTED !!!\n", g_accepted);
  return 1;
}
