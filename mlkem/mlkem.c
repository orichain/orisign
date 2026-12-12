/*
 * ML-KEM (FIPS 203, published 2024-08-13) — reference-style implementation.
 *
 * Supports ML-KEM-512, ML-KEM-768 and ML-KEM-1024 through a single core that
 * is parameterized by an explicit mlkem_params structure (no macro games).
 * The implementation follows the FIPS 203 algorithms exactly, including the
 * FIPS-203 specific choices:
 *   - implicit rejection K' = J(z || c)   (SHAKE256; not KDF(z || H(c)))
 *   - shared secret is K directly from G(m || H(ek)) (no extra KDF)
 *   - s/e/y/e1/e2 sampled via PRF_eta(s || N, 64*eta)   (eq. 4.3)
 *   - ByteEncode_d / ByteDecode_d are the plain LSB-first bit packings of
 *     FIPS 203 (Algorithms 4/5/6).
 */
#include "mlkem.h"

#include <string.h>

#include "../fips202.h"
#include "../randombytes.h"

#define MLKEM_N 256
#define MLKEM_Q 3329
#define MLKEM_K_MAX 4
#define MLKEM_SYMBYTES 32
#define MLKEM_POLYBYTES 384 /* ByteEncode_12: 256*12/8 */

typedef struct {
  uint8_t k;
  uint8_t eta1;
  uint8_t eta2;
  uint8_t du;
  uint8_t dv;
  uint16_t polyvecbytes;   /* k * 384          */
  uint16_t indcpa_ek_bytes; /* polyvecbytes + 32 */
  uint16_t indcpa_dk_bytes; /* polyvecbytes      */
  uint16_t indcpa_ct_bytes; /* k*32*du + 32*dv   */
  uint16_t ek_bytes;        /* 384k + 32        */
  uint16_t dk_bytes;        /* 768k + 96        */
  uint16_t ct_bytes;        /* 32*(du*k + dv)   */
} mlkem_params;

static const mlkem_params mlkem512_p = { 2, 3, 2, 10, 4, 768, 800, 768, 768, 800, 1632, 768 };
static const mlkem_params mlkem768_p = { 3, 2, 2, 10, 4, 1152, 1184, 1152, 1088, 1184, 2400, 1088 };
static const mlkem_params mlkem1024_p = { 4, 2, 2, 11, 5, 1536, 1568, 1536, 1568, 1568, 3168, 1568 };

/* ------------------------------------------------------------------ */
/* Polynomial arithmetic over Z_q[X]/(X^256 + 1)                      */
/* ------------------------------------------------------------------ */

typedef struct {
  int16_t coeffs[MLKEM_N];
} mlkem_poly;

typedef struct {
  mlkem_poly vec[MLKEM_K_MAX];
} mlkem_polyvec;

static int16_t mlkem_montgomery_reduce(int32_t a) {
  int16_t t;
  t = (int16_t)a * -3327; /* QINV = q^-1 mod 2^16 */
  t = (int16_t)((a - (int32_t)t * MLKEM_Q) >> 16);
  return t;
}

static int16_t mlkem_barrett_reduce(int16_t a) {
  int32_t t;
  const int32_t v = ((1U << 26) + MLKEM_Q / 2) / MLKEM_Q; /* 20159 */
  t = (int32_t)v * a >> 26;
  t *= MLKEM_Q;
  return (int16_t)(a - t);
}

static const int16_t mlkem_zetas[128] = {
    -1044, -758,  -359,  -1517, 1493,  1422,  287,   202,  -171,  622,   1577,  182,
    962,   -1202, -1474, 1468,  573,   -1325, 264,   383,  -829,  1458,  -1602, -130,
    -681,  1017,  732,   608,   -1542, 411,   -205,  -1571, 1223, 652,   -552,  1015,
    -1293, 1491,  -282,  -1544, 516,   -8,    -320,  -666, -1618, -1162, 126,   1469,
    -853,  -90,   -271,  830,   107,   -1421, -247,  -951, -398,  961,   -1508, -725,
    448,   -1065, 677,   -1275, -1103, 430,   555,   843,  -1251, 871,   1550,  105,
    422,   587,   177,   -235,  -291,  -460,  1574,  1653, -246,  778,   1159,  -147,
    -777,  1483,  -602,  1119,  -1590, 644,   -872,  349,  418,   329,   -156,  -75,
    817,   1097,  603,   610,   1322,  -1285, -1465, 384,  -1215, -136,  1218,  -1335,
    -874,  220,   -1187, -1659, -1185, -1530, -1278, 794,  -1510, -854,  -870,  478,
    -108,  -308,  996,   991,   958,   -1460, 1522,  1628};

static int16_t mlkem_fqmul(int16_t a, int16_t b) {
  return mlkem_montgomery_reduce((int32_t)a * b);
}

/*************************************************
 * Name:        ntt
 **************************************************/
static void mlkem_ntt(int16_t r[256]) {
  unsigned int len, start, j, k;
  int16_t t, zeta;

  k = 1;
  for (len = 128; len >= 2; len >>= 1) {
    for (start = 0; start < 256; start = (unsigned int)(j + len)) {
      zeta = mlkem_zetas[k++];
      for (j = start; j < start + len; j++) {
        t = mlkem_fqmul(zeta, r[j + len]);
        r[j + len] = r[j] - t;
        r[j] = r[j] + t;
      }
    }
  }
}

/*************************************************
 * Name:        invntt_tomont
 **************************************************/
static void mlkem_invntt(int16_t r[256]) {
  unsigned int start, len, j, k;
  int16_t t, zeta;
  const int16_t f = 1441; /* mont^2/128 */

  k = 127;
  for (len = 2; len <= 128; len <<= 1) {
    for (start = 0; start < 256; start = (unsigned int)(j + len)) {
      zeta = mlkem_zetas[k--];
      for (j = start; j < start + len; j++) {
        t = r[j];
        r[j] = mlkem_barrett_reduce(t + r[j + len]);
        r[j + len] = r[j + len] - t;
        r[j + len] = mlkem_fqmul(zeta, r[j + len]);
      }
    }
  }

  for (j = 0; j < 256; j++) {
    r[j] = mlkem_fqmul(r[j], f);
  }
}

/*************************************************
 * Name:        basemul
 **************************************************/
static void mlkem_basemul(int16_t r[2], const int16_t a[2], const int16_t b[2], int16_t zeta) {
  r[0] = mlkem_fqmul(a[1], b[1]);
  r[0] = mlkem_fqmul(r[0], zeta);
  r[0] += mlkem_fqmul(a[0], b[0]);
  r[1] = mlkem_fqmul(a[0], b[1]);
  r[1] += mlkem_fqmul(a[1], b[0]);
}

static void mlkem_poly_reduce(int16_t *r) {
  unsigned int i;
  for (i = 0; i < MLKEM_N; i++) {
    r[i] = mlkem_barrett_reduce(r[i]);
  }
}

static void mlkem_poly_tomont(int16_t *r) {
  unsigned int i;
  const int16_t f = (int16_t)((1ULL << 32) % MLKEM_Q); /* 1353 = 2^32 mod q */
  for (i = 0; i < MLKEM_N; i++) {
    r[i] = mlkem_montgomery_reduce((int32_t)r[i] * f);
  }
}

static void mlkem_poly_add(int16_t *r, const int16_t *a, const int16_t *b) {
  unsigned int i;
  for (i = 0; i < MLKEM_N; i++) {
    r[i] = a[i] + b[i];
  }
}

static void mlkem_poly_sub(int16_t *r, const int16_t *a, const int16_t *b) {
  unsigned int i;
  for (i = 0; i < MLKEM_N; i++) {
    r[i] = a[i] - b[i];
  }
}

/* ------------------------------------------------------------------ */
/* Sampling (FIPS 203 Algorithms 7 and 8)                             */
/* ------------------------------------------------------------------ */

/*************************************************
 * Name:        rej_uniform (SampleNTT)
 **************************************************/
static unsigned int mlkem_rej_uniform(int16_t *r, unsigned int len, const uint8_t *buf, unsigned int buflen) {
  unsigned int ctr, pos;
  uint16_t val0, val1;

  ctr = pos = 0;
  while (ctr < len && pos + 3 <= buflen) {
    val0 = (uint16_t)(((uint16_t)buf[pos] | ((uint16_t)buf[pos + 1] << 8)) & 0xFFF);
    val1 = (uint16_t)((((uint16_t)buf[pos + 1] >> 4) | ((uint16_t)buf[pos + 2] << 4)) & 0xFFF);
    pos += 3;

    if (val0 < MLKEM_Q) {
      r[ctr++] = (int16_t)val0;
    }
    if (ctr < len && val1 < MLKEM_Q) {
      r[ctr++] = (int16_t)val1;
    }
  }

  return ctr;
}

/*************************************************
 * Name:        poly_getnoise_eta
 *              PRF_eta(s, b) = SHAKE256(s || b, 64*eta)  (FIPS 203 eq 4.3)
 **************************************************/
static void mlkem_cbd_eta2(int16_t *r, const uint8_t buf[128]) {
  unsigned int i;
  for (i = 0; i < MLKEM_N / 8; i++) {
    uint32_t t, d;
    t = (uint32_t)buf[4 * i] | ((uint32_t)buf[4 * i + 1] << 8) | ((uint32_t)buf[4 * i + 2] << 16) | ((uint32_t)buf[4 * i + 3] << 24);
    d = t & 0x55555555;
    d += (t >> 1) & 0x55555555;
    for (unsigned int j = 0; j < 8; j++) {
      int16_t a = (int16_t)((d >> (4 * j + 0)) & 0x3);
      int16_t b = (int16_t)((d >> (4 * j + 2)) & 0x3);
      r[8 * i + j] = (int16_t)(a - b);
    }
  }
}

static void mlkem_cbd_eta3(int16_t *r, const uint8_t buf[192]) {
  unsigned int i;
  for (i = 0; i < MLKEM_N / 4; i++) {
    uint32_t t, d;
    t = (uint32_t)buf[3 * i] | ((uint32_t)buf[3 * i + 1] << 8) | ((uint32_t)buf[3 * i + 2] << 16);
    d = t & 0x00249249;
    d += (t >> 1) & 0x00249249;
    d += (t >> 2) & 0x00249249;
    for (unsigned int j = 0; j < 4; j++) {
      int16_t a = (int16_t)((d >> (6 * j + 0)) & 0x7);
      int16_t b = (int16_t)((d >> (6 * j + 3)) & 0x7);
      r[4 * i + j] = (int16_t)(a - b);
    }
  }
}

static void mlkem_poly_getnoise_eta(int16_t *r, const uint8_t seed[MLKEM_SYMBYTES], uint8_t nonce, uint8_t eta) {
  uint8_t extkey[MLKEM_SYMBYTES + 1];
  memcpy(extkey, seed, MLKEM_SYMBYTES);
  extkey[MLKEM_SYMBYTES] = nonce;
  if (eta == 2) {
    uint8_t buf[128];
    shake256(buf, sizeof(buf), extkey, sizeof(extkey));
    mlkem_cbd_eta2(r, buf);
  } else {
    uint8_t buf[192];
    shake256(buf, sizeof(buf), extkey, sizeof(extkey));
    mlkem_cbd_eta3(r, buf);
  }
}

/*************************************************
 * Name:        gen_matrix
 *              Â[i,j] = SampleNTT(rho || j || i); with transposed=1,
 *              a[i][j] = SampleNTT(rho || i || j)  (= Â^T[i][j]).
 **************************************************/
#define MLKEM_GEN_A_NBLOCKS 12

static void mlkem_gen_matrix(int16_t a[MLKEM_K_MAX][MLKEM_K_MAX][MLKEM_N], const uint8_t seed[MLKEM_SYMBYTES], uint8_t k, int transposed) {
  unsigned int i, j;

  for (i = 0; i < k; i++) {
    for (j = 0; j < k; j++) {
      unsigned int ctr, buflen;
      uint8_t buf[MLKEM_GEN_A_NBLOCKS * SHAKE128_RATE + 2];
      uint8_t extkey[MLKEM_SYMBYTES + 2];
      shake128ctx sc;

      memcpy(extkey, seed, MLKEM_SYMBYTES);
      extkey[MLKEM_SYMBYTES] = (uint8_t)(transposed ? i : j);
      extkey[MLKEM_SYMBYTES + 1] = (uint8_t)(transposed ? j : i);

      shake128_absorb(&sc, extkey, sizeof(extkey));
      shake128_squeezeblocks(buf, MLKEM_GEN_A_NBLOCKS, &sc);
      buflen = MLKEM_GEN_A_NBLOCKS * SHAKE128_RATE;
      ctr = mlkem_rej_uniform(a[i][j], MLKEM_N, buf, buflen);
      while (ctr < MLKEM_N) {
        shake128_squeezeblocks(buf, 1, &sc);
        ctr += mlkem_rej_uniform(a[i][j] + ctr, MLKEM_N - ctr, buf, SHAKE128_RATE);
      }
    }
  }
}

/* ------------------------------------------------------------------ */
/* Encoding / decoding (FIPS 203 Section 4.2.1)                       */
/* ------------------------------------------------------------------ */

/*************************************************
 * Name:        poly_tobytes / poly_frombytes  (ByteEncode/Decode_12)
 **************************************************/
static void mlkem_poly_tobytes(uint8_t *r, const int16_t *a) {
  unsigned int i;
  for (i = 0; i < MLKEM_N / 2; i++) {
    uint16_t t0 = (uint16_t)a[2 * i];
    uint16_t t1 = (uint16_t)a[2 * i + 1];
    r[3 * i + 0] = (uint8_t)(t0 >> 0);
    r[3 * i + 1] = (uint8_t)((t0 >> 8) | (t1 << 4));
    r[3 * i + 2] = (uint8_t)(t1 >> 4);
  }
}

static void mlkem_poly_frombytes(int16_t *r, const uint8_t *a) {
  unsigned int i;
  for (i = 0; i < MLKEM_N / 2; i++) {
    r[2 * i] = (int16_t)((((uint16_t)a[3 * i + 0] >> 0) | ((uint16_t)a[3 * i + 1] << 8)) & 0xFFF);
    r[2 * i + 1] = (int16_t)((((uint16_t)a[3 * i + 1] >> 4) | ((uint16_t)a[3 * i + 2] << 4)) & 0xFFF);
  }
}

/*************************************************
 * Name:        poly_frommsg  (ByteDecode_1 + Decompress_1)
 **************************************************/
static void mlkem_poly_frommsg(int16_t *r, const uint8_t msg[MLKEM_SYMBYTES]) {
  unsigned int i;
  int16_t mask;
  for (i = 0; i < MLKEM_N; i++) {
    mask = (int16_t)(-(int16_t)((msg[i >> 3] >> (i & 7)) & 1));
    r[i] = mask & (int16_t)((MLKEM_Q + 1) / 2);
  }
}

/*************************************************
 * Name:        poly_tomsg  (Compress_1 + ByteEncode_1)
 **************************************************/
static void mlkem_poly_tomsg(uint8_t msg[MLKEM_SYMBYTES], const int16_t *a) {
  unsigned int i;
  uint16_t t;
  memset(msg, 0, MLKEM_SYMBYTES);
  for (i = 0; i < MLKEM_N; i++) {
    int16_t x = a[i];
    x += (int16_t)((x >> 15) & MLKEM_Q); /* normalize to [0, q) */
    t = (uint16_t)((((uint16_t)x << 1) + MLKEM_Q / 2) / MLKEM_Q);
    t &= 1;
    msg[i >> 3] |= (uint8_t)(t << (i & 7));
  }
}

/*************************************************
 * Name:        poly_compress / poly_decompress
 *              Generic ByteEncode_d(Compress_d()) / Decompress_d(ByteDecode_d())
 *              with LSB-first bit packing as in FIPS 203.
 **************************************************/
static void mlkem_poly_compress(uint8_t *r, const int16_t *a, int d) {
  unsigned int i;
  uint32_t t[MLKEM_N];
  unsigned int nbytes = (unsigned int)(MLKEM_N * d / 8);
  uint32_t dmask = (1u << d) - 1;

  for (i = 0; i < MLKEM_N; i++) {
    int16_t x = a[i];
    x += (int16_t)((x >> 15) & MLKEM_Q); /* normalize to [0, q) */
    t[i] = ((((uint32_t)x << d) + MLKEM_Q / 2) / MLKEM_Q) & dmask;
  }

  memset(r, 0, nbytes);
  for (i = 0; i < MLKEM_N; i++) {
    unsigned int j;
    for (j = 0; j < (unsigned int)d; j++) {
      unsigned int bitpos = i * (unsigned int)d + j;
      r[bitpos >> 3] |= (uint8_t)(((t[i] >> j) & 1) << (bitpos & 7));
    }
  }
}

static void mlkem_poly_decompress(int16_t *r, const uint8_t *a, int d) {
  unsigned int i;
  for (i = 0; i < MLKEM_N; i++) {
    uint32_t v = 0;
    unsigned int j;
    for (j = 0; j < (unsigned int)d; j++) {
      unsigned int bitpos = i * (unsigned int)d + j;
      v |= ((uint32_t)(a[bitpos >> 3] >> (bitpos & 7)) & 1) << j;
    }
    r[i] = (int16_t)(((uint32_t)v * MLKEM_Q + (1u << (d - 1))) >> d);
  }
}

/* ------------------------------------------------------------------ */
/* Polyvec                                                             */
/* ------------------------------------------------------------------ */

static void mlkem_polyvec_compress(uint8_t *r, const mlkem_polyvec *a, uint8_t k, int d) {
  unsigned int i;
  unsigned int off = 0;
  unsigned int per = (unsigned int)(MLKEM_N * d / 8);
  for (i = 0; i < k; i++) {
    mlkem_poly_compress(r + off, a->vec[i].coeffs, d);
    off += per;
  }
}

static void mlkem_polyvec_decompress(mlkem_polyvec *r, const uint8_t *a, uint8_t k, int d) {
  unsigned int i;
  unsigned int off = 0;
  unsigned int per = (unsigned int)(MLKEM_N * d / 8);
  for (i = 0; i < k; i++) {
    mlkem_poly_decompress(r->vec[i].coeffs, a + off, d);
    off += per;
  }
}

static void mlkem_polyvec_tobytes(uint8_t *r, const mlkem_polyvec *a, uint8_t k) {
  unsigned int i;
  for (i = 0; i < k; i++) {
    mlkem_poly_tobytes(r + i * MLKEM_POLYBYTES, a->vec[i].coeffs);
  }
}

static void mlkem_polyvec_frombytes(mlkem_polyvec *r, const uint8_t *a, uint8_t k) {
  unsigned int i;
  for (i = 0; i < k; i++) {
    mlkem_poly_frombytes(r->vec[i].coeffs, a + i * MLKEM_POLYBYTES);
  }
}

static void mlkem_polyvec_ntt(mlkem_polyvec *r, uint8_t k) {
  unsigned int i;
  for (i = 0; i < k; i++) {
    mlkem_ntt(r->vec[i].coeffs);
    /* FIPS 203: NTT output coefficients are reduced into [0, q) before
     * they are encoded (ByteEncode_12) or consumed. */
    mlkem_poly_reduce(r->vec[i].coeffs);
  }
}

static void mlkem_polyvec_invntt_tomont(mlkem_polyvec *r, uint8_t k) {
  unsigned int i;
  for (i = 0; i < k; i++) {
    mlkem_invntt(r->vec[i].coeffs);
  }
}

static void mlkem_polyvec_basemul_acc_montgomery(mlkem_poly *r, const mlkem_polyvec *a, const mlkem_polyvec *b, uint8_t k) {
  unsigned int i, j;
  mlkem_poly t;

  /* FIPS 203 MultiplyNTTs: pair p (coeffs 2p, 2p+1) uses
   * gamma_p = zeta^{2*BitRev7(p)+1} = (-1)^p * zetas[64 + p/2]. */
  for (j = 0; j < 128; j++) {
    int16_t z = mlkem_zetas[64 + j / 2];
    if (j & 1) z = (int16_t)-z;
    mlkem_basemul(r->coeffs + 2 * j, a->vec[0].coeffs + 2 * j, b->vec[0].coeffs + 2 * j, z);
  }
  for (i = 1; i < k; i++) {
    for (j = 0; j < 128; j++) {
      int16_t z = mlkem_zetas[64 + j / 2];
      if (j & 1) z = (int16_t)-z;
      mlkem_basemul(t.coeffs + 2 * j, a->vec[i].coeffs + 2 * j, b->vec[i].coeffs + 2 * j, z);
    }
    mlkem_poly_add(r->coeffs, r->coeffs, t.coeffs);
  }
  mlkem_poly_reduce(r->coeffs);
}

static void mlkem_polyvec_reduce(mlkem_polyvec *r, uint8_t k) {
  unsigned int i;
  for (i = 0; i < k; i++) {
    mlkem_poly_reduce(r->vec[i].coeffs);
  }
}

static void mlkem_polyvec_add(mlkem_polyvec *r, const mlkem_polyvec *a, const mlkem_polyvec *b, uint8_t k) {
  unsigned int i;
  for (i = 0; i < k; i++) {
    mlkem_poly_add(r->vec[i].coeffs, a->vec[i].coeffs, b->vec[i].coeffs);
  }
}

/* ------------------------------------------------------------------ */
/* K-PKE (FIPS 203 Section 5)                                         */
/* ------------------------------------------------------------------ */

/*************************************************
 * Name:        mlkem_kpke_keygen  (K-PKE.KeyGen, Algorithm 13)
 **************************************************/
static void mlkem_kpke_keygen(const mlkem_params *p, uint8_t *pk, uint8_t *sk, const uint8_t coins[MLKEM_SYMBYTES]) {
  unsigned int i;
  uint8_t buf[2 * MLKEM_SYMBYTES];
  const uint8_t *publicseed = buf;
  const uint8_t *noiseseed = buf + MLKEM_SYMBYTES;
  uint8_t nonce = 0;
  int16_t a[MLKEM_K_MAX][MLKEM_K_MAX][MLKEM_N];
  mlkem_polyvec e, pkpv, skpv;

  /* (rho, sigma) = G(d || k), byte 33 = k (domain separation) */
  {
    uint8_t extkey[MLKEM_SYMBYTES + 1];
    memcpy(extkey, coins, MLKEM_SYMBYTES);
    extkey[MLKEM_SYMBYTES] = p->k;
    sha3_512(buf, extkey, sizeof(extkey));
  }

  mlkem_gen_matrix(a, publicseed, p->k, 0);

  for (i = 0; i < p->k; i++) {
    mlkem_poly_getnoise_eta(skpv.vec[i].coeffs, noiseseed, nonce++, p->eta1);
  }
  for (i = 0; i < p->k; i++) {
    mlkem_poly_getnoise_eta(e.vec[i].coeffs, noiseseed, nonce++, p->eta1);
  }

  mlkem_polyvec_ntt(&skpv, p->k);
  mlkem_polyvec_ntt(&e, p->k);

  for (i = 0; i < p->k; i++) {
    mlkem_polyvec_basemul_acc_montgomery(&pkpv.vec[i], (const mlkem_polyvec *)a[i], &skpv, p->k);
    mlkem_poly_tomont(pkpv.vec[i].coeffs);
  }

  mlkem_polyvec_add(&pkpv, &pkpv, &e, p->k);
  mlkem_polyvec_reduce(&pkpv, p->k);

  mlkem_polyvec_tobytes(pk, &pkpv, p->k);
  mlkem_polyvec_tobytes(sk, &skpv, p->k);
  memcpy(pk + p->polyvecbytes, publicseed, MLKEM_SYMBYTES);
}

/*************************************************
 * Name:        mlkem_kpke_enc  (K-PKE.Encrypt, Algorithm 14)
 **************************************************/
static void mlkem_kpke_enc(const mlkem_params *p, uint8_t *c,
                           const uint8_t m[MLKEM_SYMBYTES],
                           const uint8_t *pk,
                           const uint8_t coins[MLKEM_SYMBYTES]) {
  unsigned int i;
  uint8_t seed[MLKEM_SYMBYTES];
  uint8_t nonce = 0;
  int16_t at[MLKEM_K_MAX][MLKEM_K_MAX][MLKEM_N];
  mlkem_polyvec sp, pkpv, ep, b;
  mlkem_poly v, k, epp;
  unsigned int c1bytes = (unsigned int)(p->k * 32 * p->du);

  memcpy(seed, pk + p->polyvecbytes, MLKEM_SYMBYTES);
  mlkem_polyvec_frombytes(&pkpv, pk, p->k);
  mlkem_gen_matrix(at, seed, p->k, 1);

  for (i = 0; i < p->k; i++) {
    mlkem_poly_getnoise_eta(sp.vec[i].coeffs, coins, nonce++, p->eta1);
  }
  for (i = 0; i < p->k; i++) {
    mlkem_poly_getnoise_eta(ep.vec[i].coeffs, coins, nonce++, p->eta2);
  }
  mlkem_poly_getnoise_eta(epp.coeffs, coins, nonce++, p->eta2);

  mlkem_polyvec_ntt(&sp, p->k);

  /* b = NTT^-1(A^T o yhat) */
  for (i = 0; i < p->k; i++) {
    mlkem_polyvec_basemul_acc_montgomery(&b.vec[i], (const mlkem_polyvec *)at[i], &sp, p->k);
  }

  /* v = NTT^-1(that^T o yhat) */
  mlkem_polyvec_basemul_acc_montgomery(&v, &pkpv, &sp, p->k);

  mlkem_polyvec_invntt_tomont(&b, p->k);
  mlkem_invntt(v.coeffs);

  mlkem_polyvec_add(&b, &b, &ep, p->k);
  mlkem_poly_add(v.coeffs, v.coeffs, epp.coeffs);
  mlkem_poly_frommsg(k.coeffs, m);
  mlkem_poly_add(v.coeffs, v.coeffs, k.coeffs);

  mlkem_polyvec_compress(c, &b, p->k, p->du);
  mlkem_poly_compress(c + c1bytes, v.coeffs, p->dv);
}

/*************************************************
 * Name:        mlkem_kpke_dec  (K-PKE.Decrypt, Algorithm 15)
 **************************************************/
static void mlkem_kpke_dec(const mlkem_params *p, uint8_t m[MLKEM_SYMBYTES],
                           const uint8_t *c, const uint8_t *sk) {
  mlkem_polyvec b, skpv;
  mlkem_poly v, mp;
  unsigned int c1bytes = (unsigned int)(p->k * 32 * p->du);

  mlkem_polyvec_decompress(&b, c, p->k, p->du);
  mlkem_poly_decompress(v.coeffs, c + c1bytes, p->dv);

  mlkem_polyvec_frombytes(&skpv, sk, p->k);
  mlkem_polyvec_ntt(&b, p->k);

  mlkem_polyvec_basemul_acc_montgomery(&mp, &skpv, &b, p->k);
  mlkem_invntt(mp.coeffs);

  mlkem_poly_sub(mp.coeffs, v.coeffs, mp.coeffs);
  mlkem_poly_reduce(mp.coeffs);

  mlkem_poly_tomsg(m, mp.coeffs);
}

/* ------------------------------------------------------------------ */
/* ML-KEM (FIPS 203 Section 6)                                        */
/* ------------------------------------------------------------------ */

/*************************************************
 * Name:        mlkem_keypair_derand
 *              ML-KEM.KeyGen_internal(d, z)  (Algorithm 16)
 **************************************************/
static void mlkem_keypair_derand(const mlkem_params *p, uint8_t *ek, uint8_t *dk,
                                 const uint8_t d[MLKEM_SYMBYTES], const uint8_t z[MLKEM_SYMBYTES]) {
  uint8_t h[32];

  mlkem_kpke_keygen(p, ek, dk, d); /* dk[0:384k] = dk_PKE */

  sha3_256(h, ek, p->indcpa_ek_bytes);

  /* dk = dk_PKE || ek || H(ek) || z */
  memcpy(dk + p->indcpa_dk_bytes, ek, p->indcpa_ek_bytes);
  memcpy(dk + p->indcpa_dk_bytes + p->indcpa_ek_bytes, h, 32);
  memcpy(dk + p->indcpa_dk_bytes + p->indcpa_ek_bytes + 32, z, MLKEM_SYMBYTES);
}

/*************************************************
 * Name:        mlkem_encaps_derand
 *              ML-KEM.Encaps_internal(ek, m)  (Algorithm 17)
 **************************************************/
static void mlkem_encaps_derand(const mlkem_params *p, uint8_t *ct, uint8_t *ss,
                                const uint8_t *ek, const uint8_t m[MLKEM_SYMBYTES]) {
  uint8_t kr[64];
  uint8_t h[32];

  sha3_256(h, ek, p->indcpa_ek_bytes);

  /* (K, r) = G(m || H(ek)) */
  {
    uint8_t gbuf[MLKEM_SYMBYTES + 32];
    memcpy(gbuf, m, MLKEM_SYMBYTES);
    memcpy(gbuf + MLKEM_SYMBYTES, h, 32);
    sha3_512(kr, gbuf, sizeof(gbuf));
  }

  memcpy(ss, kr, MLKEM_SYMBYTES);
  mlkem_kpke_enc(p, ct, m, ek, kr + MLKEM_SYMBYTES);
}

/*************************************************
 * Name:        mlkem_decaps
 *              ML-KEM.Decaps_internal(dk, c)  (Algorithm 18)
 **************************************************/
static void mlkem_decaps(const mlkem_params *p, uint8_t *ss, const uint8_t *ct, const uint8_t *dk) {
  const uint8_t *dkpke = dk;
  const uint8_t *ekpke = dk + p->indcpa_dk_bytes;
  const uint8_t *h = dk + p->indcpa_dk_bytes + p->indcpa_ek_bytes;
  const uint8_t *z = h + 32;
  uint8_t m[MLKEM_SYMBYTES];
  uint8_t kr[64];
  uint8_t cmpbuf[MLKEM1024_CT_BYTES]; /* largest ciphertext */
  uint8_t fail, mask;
  unsigned int i;

  mlkem_kpke_dec(p, m, ct, dkpke);

  /* (K', r') = G(m' || h) */
  {
    uint8_t gbuf[MLKEM_SYMBYTES + 32];
    memcpy(gbuf, m, MLKEM_SYMBYTES);
    memcpy(gbuf + MLKEM_SYMBYTES, h, 32);
    sha3_512(kr, gbuf, sizeof(gbuf));
  }

  /* c' = K-PKE.Encrypt(ek_PKE, m', r') ; fail = (c != c') */
  mlkem_kpke_enc(p, cmpbuf, m, ekpke, kr + MLKEM_SYMBYTES);

  fail = 0;
  for (i = 0; i < p->indcpa_ct_bytes; i++) {
    fail |= (uint8_t)(ct[i] ^ cmpbuf[i]);
  }
  mask = (uint8_t)0 - (uint8_t)((fail | (uint8_t)(0 - fail)) >> 7); /* 0x00 if equal, else 0xFF */

  /* K' = (c != c') ? J(z || c) : K' */
  {
    uint8_t jbuf[MLKEM_SYMBYTES + MLKEM1024_CT_BYTES];
    uint8_t kbar[MLKEM_SYMBYTES];
    memcpy(jbuf, z, MLKEM_SYMBYTES);
    memcpy(jbuf + MLKEM_SYMBYTES, ct, p->indcpa_ct_bytes);
    shake256(kbar, MLKEM_SYMBYTES, jbuf, MLKEM_SYMBYTES + p->indcpa_ct_bytes);
    for (i = 0; i < MLKEM_SYMBYTES; i++) {
      ss[i] = kr[i] ^ (mask & (kr[i] ^ kbar[i]));
    }
  }
}

/* ------------------------------------------------------------------ */
/* Public API                                                          */
/* ------------------------------------------------------------------ */

static int mlkem_keypair(const mlkem_params *p, uint8_t *ek, uint8_t *dk) {
  uint8_t coins[2 * MLKEM_SYMBYTES];
  if (randombytes(coins, sizeof(coins)) != 0) return -1;
  mlkem_keypair_derand(p, ek, dk, coins, coins + MLKEM_SYMBYTES);
  return 0;
}

static int mlkem_encaps(const mlkem_params *p, uint8_t *ct, uint8_t *ss, const uint8_t *ek) {
  uint8_t m[MLKEM_SYMBYTES];
  if (randombytes(m, sizeof(m)) != 0) return -1;
  mlkem_encaps_derand(p, ct, ss, ek, m);
  return 0;
}

#define MLKEM_INSTANCE(name, P)                                                                        \
  int name##_keypair(uint8_t *ek, uint8_t *dk) {                                                      \
    return mlkem_keypair(&(P), ek, dk);                                                                      \
    return 0;                                                                                         \
  }                                                                                                   \
  int name##_encaps(uint8_t *ct, uint8_t *ss, const uint8_t *ek) {                                    \
    return mlkem_encaps(&(P), ct, ss, ek);                                                                   \
    return 0;                                                                                         \
  }                                                                                                   \
  int name##_decaps(uint8_t *ss, const uint8_t *ct, const uint8_t *dk) {                              \
    mlkem_decaps(&(P), ss, ct, dk);                                                                   \
    return 0;                                                                                         \
  }                                                                                                   \
  int name##_keypair_derand(uint8_t *ek, uint8_t *dk, const uint8_t *d, const uint8_t *z) {            \
    mlkem_keypair_derand(&(P), ek, dk, d, z);                                                         \
    return 0;                                                                                         \
  }                                                                                                   \
  int name##_encaps_derand(uint8_t *ct, uint8_t *ss, const uint8_t *ek, const uint8_t *m) {            \
    mlkem_encaps_derand(&(P), ct, ss, ek, m);                                                         \
    return 0;                                                                                         \
  }

MLKEM_INSTANCE(mlkem512, mlkem512_p)
MLKEM_INSTANCE(mlkem768, mlkem768_p)
MLKEM_INSTANCE(mlkem1024, mlkem1024_p)
