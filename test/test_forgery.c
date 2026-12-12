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

/* ---- massive-campaign helpers ---- */
static long sec_att0, sec_acc0;
static void sec_begin(const char *name) {
  section(name);
  sec_att0 = g_attempts;
  sec_acc0 = g_accepted;
}
static void sec_end(void) {
  printf("  -> section attempts %ld, accepted %ld\n", g_attempts - sec_att0, g_accepted - sec_acc0);
  fflush(stdout);
}
static void rand_below_2exp(uint64_t *x, int bits) {
  for (int i = 0; i < 4; i++) x[i] = 0;
  for (int b = 0; b < bits; b++) {
    if (rng_next() & 1) x[b >> 6] |= (1ULL << (b & 63));
  }
}
static void add_or_sub_2exp(uint64_t *x, int k, int sub) {
  uint64_t carry = (1ULL << (k & 63));
  int limb = k >> 6;
  if (!sub) {
    while (carry && limb < 4) {
      uint64_t nv = x[limb] + carry;
      carry = (nv < x[limb]) ? 1 : 0;
      x[limb] = nv;
      limb++;
    }
  } else {
    while (carry && limb < 4) {
      uint64_t nv = x[limb] - carry;
      carry = (nv > x[limb]) ? 1 : 0;
      x[limb] = nv;
      limb++;
    }
  }
}
static void set_rand_fp2(fp2_t *x) {
  fp_set_small(&x->re, rng_next());
  fp_set_small(&x->im, rng_next());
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

  /* ---- E. massive raw-API fuzzing (fast-reject paths at scale) ---- */
  sec_begin("E massive raw fuzz (sig/msg/pk mutations, garbage)");
  for (int i = 0; i < 50000; i++) {
    unsigned char buf[CRYPTO_BYTES];
    int flips = 1 + (int)(rng_next() % 8);
    memcpy(buf, sig1b, CRYPTO_BYTES);
    for (int f = 0; f < flips; f++) {
      size_t pos = (size_t)(rng_next() % CRYPTO_BYTES);
      buf[pos] ^= (unsigned char)(1u << (rng_next() % 8));
    }
    if (memcmp(buf, sig1b, CRYPTO_BYTES) == 0) continue; /* flips cancelled: genuine sig */
    expect_reject("massive sig bitflip fuzz", (const unsigned char *)msg1, len1, buf, CRYPTO_BYTES, pk);
  }
  for (int i = 0; i < 20000; i++) {
    unsigned char buf[CRYPTO_BYTES];
    size_t pos = (size_t)(rng_next() % CRYPTO_BYTES);
    unsigned char nv = (unsigned char)rng_next();
    memcpy(buf, sig1b, CRYPTO_BYTES);
    if (nv == buf[pos]) continue; /* byte-set no-op: genuine sig, not an attempt */
    buf[pos] = nv;
    expect_reject("massive sig byte-set fuzz", (const unsigned char *)msg1, len1, buf, CRYPTO_BYTES, pk);
  }
  for (int i = 0; i < 50000; i++) {
    unsigned char junk[CRYPTO_BYTES];
    for (int b = 0; b < CRYPTO_BYTES; b++) junk[b] = (unsigned char)rng_next();
    expect_reject("massive garbage sig", (const unsigned char *)msg2, len2, junk, CRYPTO_BYTES, pk);
  }
  for (int i = 0; i < 50000; i++) {
    unsigned char m2[300];
    size_t ml = (size_t)(rng_next() % 200);
    for (size_t b = 0; b < ml; b++) m2[b] = (unsigned char)rng_next();
    expect_reject("massive random message", m2, ml, sig1b, CRYPTO_BYTES, pk);
  }
  for (int i = 0; i < 20000; i++) {
    unsigned char pk2[CRYPTO_PUBLICKEYBYTES];
    int flips = 1 + (int)(rng_next() % 8);
    memcpy(pk2, pk, CRYPTO_PUBLICKEYBYTES);
    for (int f = 0; f < flips; f++) {
      size_t pos = (size_t)(rng_next() % CRYPTO_PUBLICKEYBYTES);
      pk2[pos] ^= (unsigned char)(1u << (rng_next() % 8));
    }
    if (memcmp(pk2, pk, CRYPTO_PUBLICKEYBYTES) == 0) continue; /* flips cancelled */
    expect_reject("massive pk fuzz", (const unsigned char *)msg1, len1, sig1b, CRYPTO_BYTES, pk2);
  }
  sec_end();

  /* ---- F. bind-recomputed structured random forgery ---- */
  sec_begin("F structured random forgery (rebind, full verify)");
  for (int i = 0; i < 2000; i++) {
    signature_t t = sig1;
    int bt = (int)(rng_next() % 127);
    int max_two = 126 - bt;
    int two = (int)(rng_next() % (uint64_t)(max_two + 1));
    if (bt + two == 125) two = (two < max_two) ? two + 1 : two - 1;
    set_rand_fp2(&t.E_aux_A);
    t.backtracking = (uint8_t)bt;
    t.two_resp_length = (uint8_t)two;
    int f = 128 - bt;
    for (int a = 0; a < 2; a++)
      for (int b = 0; b < 2; b++)
        rand_below_2exp(t.mat_Bchall_can_to_B_chall[a][b], f - 2 > 0 ? f - 2 : 0);
    t.chall_coeff[0] = rng_next();
    t.chall_coeff[1] = rng_next();
    t.chall_coeff[2] = 0;
    t.chall_coeff[3] = 0;
    t.hint_aux = (uint8_t)rng_next();
    t.hint_chall = (uint8_t)rng_next();
    expect_reject_rebind("structured random forgery", &t, &pkt, pk, (const unsigned char *)msg2, len2);
  }
  sec_end();

  /* ---- G. challenge/matrix arithmetic attacks (rebind) ---- */
  sec_begin("G challenge randomization + matrix arithmetic + top-bit joints");
  for (int i = 0; i < 1000; i++) {
    signature_t t = sig1;
    t.chall_coeff[0] = rng_next();
    t.chall_coeff[1] = rng_next();
    t.chall_coeff[2] = rng_next();
    t.chall_coeff[3] = rng_next();
    expect_reject_rebind("random challenge", &t, &pkt, pk, (const unsigned char *)msg2, len2);
  }
  for (int e = 0; e < 4; e++) {
    for (int k = 0; k < 128; k++) {
      for (int sub = 0; sub < 2; sub++) {
        signature_t t = sig1;
        add_or_sub_2exp(t.mat_Bchall_can_to_B_chall[e >> 1][e & 1], k, sub);
        expect_reject_rebind("matrix +/-2^k (same msg)", &t, &pkt, pk, (const unsigned char *)msg1, len1);
      }
    }
  }
  {
    int f = 128 - (int)sig1.backtracking;
    for (int m1 = 0; m1 < 16; m1++) {
      for (int m2 = 0; m2 < 16; m2++) {
        signature_t t;
        if (m1 == 0 && m2 == 0) continue; /* the genuine signature itself */
        t = sig1;
        for (int e = 0; e < 4; e++) {
          if (m1 & (1 << e)) t.mat_Bchall_can_to_B_chall[e >> 1][e & 1][(f - 1) >> 6] ^= (1ULL << ((f - 1) & 63));
          if (m2 & (1 << e)) t.mat_Bchall_can_to_B_chall[e >> 1][e & 1][(f - 2) >> 6] ^= (1ULL << ((f - 2) & 63));
        }
        expect_reject_rebind("joint f-1/f-2 patterns (same msg)", &t, &pkt, pk, (const unsigned char *)msg1, len1);
      }
    }
  }
  sec_end();

  /* ---- H. exhaustive small-field combinations under msg2 ---- */
  sec_begin("H exhaustive backtracking x two_resp + hint pairs (msg2)");
  for (int bt = 0; bt <= 126; bt++) {
    for (int two = 0; two <= 126 - bt; two++) {
      signature_t t = sig1;
      t.backtracking = (uint8_t)bt;
      t.two_resp_length = (uint8_t)two;
      expect_reject_rebind("bt x two exhaustive", &t, &pkt, pk, (const unsigned char *)msg2, len2);
    }
  }
  for (int i = 0; i < 2000; i++) {
    signature_t t = sig1;
    t.hint_aux = (uint8_t)rng_next();
    t.hint_chall = (uint8_t)rng_next();
    expect_reject_rebind("hint pair sample", &t, &pkt, pk, (const unsigned char *)msg2, len2);
  }
  sec_end();

  /* ---- I. adversarial small curves (E_aux and pk), rebound ---- */
  sec_begin("I adversarial small curves E_aux / pk");
  for (uint64_t re = 0; re <= 20; re++) {
    for (uint64_t im = 0; im <= 3; im++) {
      signature_t t = sig1;
      fp_set_small(&t.E_aux_A.re, re);
      fp_set_small(&t.E_aux_A.im, im);
      t.hint_aux = (uint8_t)((re + im) % 2 ? 1 : sig1.hint_aux);
      expect_reject_rebind("E_aux small curve", &t, &pkt, pk, (const unsigned char *)msg1, len1);
    }
  }
  for (uint64_t re = 0; re <= 20; re++) {
    for (uint64_t im = 0; im <= 3; im++) {
      public_key_t pkx = pkt;
      unsigned char pkxbytes[CRYPTO_PUBLICKEYBYTES];
      signature_t t = sig1;
      fp_set_small(&pkx.curve.A.re, re);
      fp_set_small(&pkx.curve.A.im, im);
      pkx.hint_pk = (uint8_t)((re + im) % 3); /* 0,1,2 hint patterns */
      compute_bind(t.bind, &t, &pkx, (const unsigned char *)msg1, len1);
      public_key_to_bytes((char *)pkxbytes, &pkx);
      {
        unsigned char buf[CRYPTO_BYTES];
        bytes_of(&t, buf);
        expect_reject("pk small curve substitution", (const unsigned char *)msg1, len1, buf, CRYPTO_BYTES, pkxbytes);
      }
    }
  }
  sec_end();

  /* ---- J. massive oracle component mixing ---- */
  sec_begin("J massive oracle mixing (24 oracle sigs)");
  {
    static unsigned char oracle_bytes[24][CRYPTO_BYTES + 64]; /* sign writes sig||msg */
    char omsg[64];
    for (int i = 0; i < 24; i++) {
      unsigned long long ol = 0;
      snprintf(omsg, sizeof(omsg), "oracle-massive-%d", i);
      sqisign_sign(oracle_bytes[i], &ol, (const unsigned char *)omsg, strlen(omsg), sk);
    }
    for (int i = 0; i < 2000; i++) {
      signature_t base, donor, t;
      int bi = (int)(rng_next() % 24);
      int di = (int)(rng_next() % 24);
      unsigned mask;
      if (di == bi) di = (di + 1) % 24;
      decode(oracle_bytes[bi], &base);
      decode(oracle_bytes[di], &donor);
      t = base;
      mask = (unsigned)(rng_next() % 31) + 1;
      if (mask & 1) t.E_aux_A = donor.E_aux_A;
      if (mask & 2) memcpy(t.mat_Bchall_can_to_B_chall, donor.mat_Bchall_can_to_B_chall, sizeof(t.mat_Bchall_can_to_B_chall));
      if (mask & 4) memcpy(t.chall_coeff, donor.chall_coeff, sizeof(t.chall_coeff));
      if (mask & 8) { t.hint_aux = donor.hint_aux; t.hint_chall = donor.hint_chall; }
      if (mask & 16) { t.backtracking = donor.backtracking; t.two_resp_length = donor.two_resp_length; }
      expect_reject_rebind("massive oracle mix -> msg2", &t, &pkt, pk, (const unsigned char *)msg2, len2);
    }
    for (int i = 0; i < 500; i++) {
      signature_t base, donor, t;
      int bi = (int)(rng_next() % 24);
      int di = (int)(rng_next() % 24);
      unsigned mask;
      char bmsg[64];
      if (di == bi) di = (di + 1) % 24;
      decode(oracle_bytes[bi], &base);
      decode(oracle_bytes[di], &donor);
      t = base;
      mask = (unsigned)(rng_next() % 31) + 1;
      if (mask & 1) t.E_aux_A = donor.E_aux_A;
      if (mask & 2) memcpy(t.mat_Bchall_can_to_B_chall, donor.mat_Bchall_can_to_B_chall, sizeof(t.mat_Bchall_can_to_B_chall));
      if (mask & 4) memcpy(t.chall_coeff, donor.chall_coeff, sizeof(t.chall_coeff));
      if (mask & 8) { t.hint_aux = donor.hint_aux; t.hint_chall = donor.hint_chall; }
      if (mask & 16) { t.backtracking = donor.backtracking; t.two_resp_length = donor.two_resp_length; }
      snprintf(bmsg, sizeof(bmsg), "oracle-massive-%d", bi);
      {
        unsigned char tb[CRYPTO_BYTES], bb[CRYPTO_BYTES];
        bytes_of(&t, tb);
        bytes_of(&base, bb);
        if (memcmp(tb, bb, CRYPTO_BYTES) == 0) continue; /* unchanged genuine oracle sig */
      }
      expect_reject_rebind("massive oracle mix -> own msg", &t, &pkt, pk, (const unsigned char *)bmsg, strlen(bmsg));
    }
  }
  sec_end();

  /* ---- K. related-key substitution: pk hint sweep + isomorphic A/t^2 ---- */
  sec_begin("K related-key: pk hint sweep + isomorphic pk curves");
  for (int v = 0; v < 256; v++) {
    public_key_t pkx = pkt;
    unsigned char pkxbytes[CRYPTO_PUBLICKEYBYTES];
    unsigned char buf[CRYPTO_BYTES];
    signature_t t = sig1;
    if (v == pkt.hint_pk) continue; /* the genuine pk itself */
    pkx.hint_pk = (uint8_t)v;
    compute_bind(t.bind, &t, &pkx, (const unsigned char *)msg1, len1);
    public_key_to_bytes((char *)pkxbytes, &pkx);
    bytes_of(&t, buf);
    expect_reject("pk hint substitution", (const unsigned char *)msg1, len1, buf, CRYPTO_BYTES, pkxbytes);
  }
  for (uint64_t tt = 2; tt <= 17; tt++) {
    public_key_t pkx = pkt;
    unsigned char pkxbytes[CRYPTO_PUBLICKEYBYTES];
    unsigned char buf[CRYPTO_BYTES];
    signature_t t = sig1;
    fp_t scale;
    fp_set_small(&scale, tt * tt);
    fp_inv(&scale);
    fp2_mul_small(&pkx.curve.A, &pkt.curve.A, 1); /* copy A */
    fp_mul(&pkx.curve.A.re, &pkt.curve.A.re, &scale);
    fp_mul(&pkx.curve.A.im, &pkt.curve.A.im, &scale);
    compute_bind(t.bind, &t, &pkx, (const unsigned char *)msg1, len1);
    public_key_to_bytes((char *)pkxbytes, &pkx);
    bytes_of(&t, buf);
    expect_reject("isomorphic pk A/t^2 substitution", (const unsigned char *)msg1, len1, buf, CRYPTO_BYTES, pkxbytes);
  }
  sec_end();

  /* ---- L. GPU batch of 4096 rebound forgeries ---- */
  sec_begin("L GPU batch 4096 rebound forgeries");
  if (orisign_gpu_available()) {
    const size_t BN = 4096;
    signature_t *batch = (signature_t *)malloc(BN * sizeof(signature_t));
    const unsigned char **bmsgs = (const unsigned char **)malloc(BN * sizeof(*bmsgs));
    size_t *blens = (size_t *)malloc(BN * sizeof(size_t));
    uint8_t *bres = (uint8_t *)malloc(BN * sizeof(uint8_t));
    if (batch && bmsgs && blens && bres) {
      for (size_t i = 0; i < BN; i++) {
        signature_t t = sig1;
        t.chall_coeff[0] ^= rng_next();
        t.chall_coeff[1] ^= rng_next();
        compute_bind(t.bind, &t, &pkt, (const unsigned char *)msg2, len2);
        batch[i] = t;
        bmsgs[i] = (const unsigned char *)msg2;
        blens[i] = len2;
      }
      g_attempts += (long)BN;
      if (orisign_gpu_verify_batch(&pkt, batch, bmsgs, blens, BN, bres) == 0) {
        long acc = 0;
        for (size_t i = 0; i < BN; i++) if (bres[i]) acc++;
        if (acc) printf("  !!! GPU batch accepted %ld forgeries\n", acc);
        g_accepted += acc;
        for (int i = 0; i < 32; i++) {
          if (protocols_verify(&batch[i], &pkt, (const unsigned char *)msg2, len2)) {
            printf("  !!! CPU spot-check %d accepted\n", i);
            g_accepted++;
          }
        }
      } else {
        printf("  [FAIL] GPU batch launch failed\n");
        g_accepted++;
      }
    } else {
      printf("  [FAIL] allocation for GPU batch\n");
      g_accepted++;
    }
    free(batch); free(bmsgs); free(blens); free(bres);
  } else {
    printf("  (GPU unavailable, skipped)\n");
  }
  sec_end();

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
