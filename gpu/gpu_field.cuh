#pragma once
// Device-side Fp / Fp2 arithmetic for the SQIsign GPU verifier.
//
// Port of mod.h / fp.h / fp2.h.  The field is F_p with
//   p = 5 * 2^248 - 1 = 2^250 + 2^248 - 1,
// represented in "p255-style" 5 x 51-bit unsaturated Montgomery form.
// The representation is byte-identical to the host one, so values decoded on
// the host can be used on the device as-is and vice versa.
#include "gpu_types.cuh"

// ---------------------------------------------------------------------------
// helpers (host: mod.h)
// ---------------------------------------------------------------------------

__device__ __forceinline__ uint64_t gpu_prop(uint64_t *n) {
  const uint64_t mask = ((uint64_t)1 << 51) - 1;
  int64_t carry;
  carry = (int64_t)n[0] >> 51;
  n[0] &= mask;
  n[1] += carry;
  carry = (int64_t)n[1] >> 51;
  n[1] &= mask;
  n[2] += carry;
  carry = (int64_t)n[2] >> 51;
  n[2] &= mask;
  n[3] += carry;
  carry = (int64_t)n[3] >> 51;
  n[3] &= mask;
  n[4] += carry;
  return (uint64_t)-((n[4] >> 1) >> 62);
}

__device__ __noinline__ int gpu_flatten(uint64_t *n) {
  uint64_t carry = gpu_prop(n);
  n[0] -= (uint64_t)1u & carry;
  n[4] += ((uint64_t)0x500000000000u) & carry;
  (void)gpu_prop(n);
  return (int)(carry & 1);
}

__device__ __noinline__ int gpu_modfsb(uint64_t *n) {
  n[0] += (uint64_t)1u;
  n[4] -= (uint64_t)0x500000000000u;
  return gpu_flatten(n);
}

__device__ __forceinline__ void gpu_modadd(const uint64_t *a, const uint64_t *b, uint64_t *n) {
  uint64_t carry;
  n[0] = a[0] + b[0];
  n[1] = a[1] + b[1];
  n[2] = a[2] + b[2];
  n[3] = a[3] + b[3];
  n[4] = a[4] + b[4];
  n[0] += (uint64_t)2u;
  n[4] -= (uint64_t)0xa00000000000u;
  carry = gpu_prop(n);
  n[0] -= (uint64_t)2u & carry;
  n[4] += ((uint64_t)0xa00000000000u) & carry;
  (void)gpu_prop(n);
}

__device__ __forceinline__ void gpu_modsub(const uint64_t *a, const uint64_t *b, uint64_t *n) {
  uint64_t carry;
  n[0] = a[0] - b[0];
  n[1] = a[1] - b[1];
  n[2] = a[2] - b[2];
  n[3] = a[3] - b[3];
  n[4] = a[4] - b[4];
  carry = gpu_prop(n);
  n[0] -= (uint64_t)2u & carry;
  n[4] += ((uint64_t)0xa00000000000u) & carry;
  (void)gpu_prop(n);
}

__device__ __forceinline__ void gpu_modneg(const uint64_t *b, uint64_t *n) {
  uint64_t carry;
  n[0] = (uint64_t)0 - b[0];
  n[1] = (uint64_t)0 - b[1];
  n[2] = (uint64_t)0 - b[2];
  n[3] = (uint64_t)0 - b[3];
  n[4] = (uint64_t)0 - b[4];
  carry = gpu_prop(n);
  n[0] -= (uint64_t)2u & carry;
  n[4] += ((uint64_t)0xa00000000000u) & carry;
  (void)gpu_prop(n);
}

__device__ __noinline__ void gpu_modmul(const uint64_t *a, const uint64_t *b, uint64_t *c) {
  const uint64_t p4 = 0x500000000000ULL;
  const uint64_t mask = 0x7ffffffffffffULL;
  uint64_t a0 = a[0], a1 = a[1], a2 = a[2], a3 = a[3], a4 = a[4];
  uint64_t b0 = b[0], b1 = b[1], b2 = b[2], b3 = b[3], b4 = b[4];
  unsigned __int128 t0, t1;
  t0 = (unsigned __int128)a0 * b0;
  uint64_t v0 = (uint64_t)t0 & mask;
  t0 >>= 51;
  t0 += (unsigned __int128)a0 * b1;
  t1 = (unsigned __int128)a1 * b0;
  t0 += t1;
  uint64_t v1 = (uint64_t)t0 & mask;
  t0 >>= 51;
  t0 += (unsigned __int128)a0 * b2;
  t1 = (unsigned __int128)a1 * b1;
  t0 += t1;
  t1 = (unsigned __int128)a2 * b0;
  t0 += t1;
  uint64_t v2 = (uint64_t)t0 & mask;
  t0 >>= 51;
  t0 += (unsigned __int128)a0 * b3;
  t1 = (unsigned __int128)a1 * b2;
  t0 += t1;
  t1 = (unsigned __int128)a2 * b1;
  t0 += t1;
  t1 = (unsigned __int128)a3 * b0;
  t0 += t1;
  uint64_t v3 = (uint64_t)t0 & mask;
  t0 >>= 51;
  t0 += (unsigned __int128)a0 * b4;
  t1 = (unsigned __int128)a1 * b3;
  t0 += t1;
  t1 = (unsigned __int128)a2 * b2;
  t0 += t1;
  t1 = (unsigned __int128)a3 * b1;
  t0 += t1;
  t1 = (unsigned __int128)a4 * b0;
  t0 += t1;
  t0 += (unsigned __int128)v0 * p4;
  uint64_t v4 = (uint64_t)t0 & mask;
  t0 >>= 51;
  t0 += (unsigned __int128)a1 * b4;
  t1 = (unsigned __int128)a2 * b3;
  t0 += t1;
  t1 = (unsigned __int128)a3 * b2;
  t0 += t1;
  t1 = (unsigned __int128)a4 * b1;
  t0 += t1;
  t0 += (unsigned __int128)v1 * p4;
  c[0] = (uint64_t)t0 & mask;
  t0 >>= 51;
  t0 += (unsigned __int128)a2 * b4;
  t1 = (unsigned __int128)a3 * b3;
  t0 += t1;
  t1 = (unsigned __int128)a4 * b2;
  t0 += t1;
  t0 += (unsigned __int128)v2 * p4;
  c[1] = (uint64_t)t0 & mask;
  t0 >>= 51;
  t0 += (unsigned __int128)a3 * b4;
  t1 = (unsigned __int128)a4 * b3;
  t0 += t1;
  t0 += (unsigned __int128)v3 * p4;
  c[2] = (uint64_t)t0 & mask;
  t0 >>= 51;
  t0 += (unsigned __int128)a4 * b4;
  t0 += (unsigned __int128)v4 * p4;
  c[3] = (uint64_t)t0 & mask;
  t0 >>= 51;
  c[4] = (uint64_t)t0;
}

__device__ __noinline__ void gpu_modsqr(const uint64_t *a, uint64_t *c) {
  const uint64_t p4 = 0x500000000000ULL;
  const uint64_t mask = 0x7ffffffffffffULL;
  uint64_t a0 = a[0], a1 = a[1], a2 = a[2], a3 = a[3], a4 = a[4];
  unsigned __int128 t;
  t = (unsigned __int128)a0 * a0;
  uint64_t v0 = (uint64_t)t & mask;
  t >>= 51;
  t += (unsigned __int128)a0 * a1 * 2;
  uint64_t v1 = (uint64_t)t & mask;
  t >>= 51;
  t += (unsigned __int128)a0 * a2 * 2 + (unsigned __int128)a1 * a1;
  uint64_t v2 = (uint64_t)t & mask;
  t >>= 51;
  t += (unsigned __int128)a0 * a3 * 2 + (unsigned __int128)a1 * a2 * 2;
  uint64_t v3 = (uint64_t)t & mask;
  t >>= 51;
  t += (unsigned __int128)a0 * a4 * 2 + (unsigned __int128)a1 * a3 * 2 + (unsigned __int128)a2 * a2;
  t += (unsigned __int128)v0 * p4;
  uint64_t v4 = (uint64_t)t & mask;
  t >>= 51;
  t += (unsigned __int128)a1 * a4 * 2 + (unsigned __int128)a2 * a3 * 2;
  t += (unsigned __int128)v1 * p4;
  c[0] = (uint64_t)t & mask;
  t >>= 51;
  t += (unsigned __int128)a2 * a4 * 2 + (unsigned __int128)a3 * a3;
  t += (unsigned __int128)v2 * p4;
  c[1] = (uint64_t)t & mask;
  t >>= 51;
  t += (unsigned __int128)a3 * a4 * 2;
  t += (unsigned __int128)v3 * p4;
  c[2] = (uint64_t)t & mask;
  t >>= 51;
  t += (unsigned __int128)a4 * a4;
  t += (unsigned __int128)v4 * p4;
  c[3] = (uint64_t)t & mask;
  t >>= 51;
  c[4] = (uint64_t)t;
}

__device__ __forceinline__ void gpu_modcpy(const uint64_t *a, uint64_t *c) {
  c[0] = a[0];
  c[1] = a[1];
  c[2] = a[2];
  c[3] = a[3];
  c[4] = a[4];
}

__device__ __noinline__ void gpu_modnsqr(uint64_t *a, int n) {
  for (int i = 0; i < n; i++) {
    gpu_modsqr(a, a);
  }
}

// x^{(p-3)/4} -- used by sqrt / inversion helper.
__device__ __noinline__ void gpu_modpro(const uint64_t *w, uint64_t *z) {
  uint64_t x[5] = { w[0], w[1], w[2], w[3], w[4] };
  uint64_t t0[5];
  uint64_t t1[5];
  uint64_t t2[5];
  uint64_t t3[5];
  gpu_modsqr(x, z);
  gpu_modmul(x, z, t0);
  gpu_modsqr(t0, z);
  gpu_modmul(x, z, z);
  gpu_modsqr(z, t1);
  gpu_modsqr(t1, t3);
  gpu_modsqr(t3, t2);
  uint64_t t4[5] = { t2[0], t2[1], t2[2], t2[3], t2[4] };
  gpu_modnsqr(t4, 3);
  gpu_modmul(t2, t4, t2);
  gpu_modcpy(t2, t4);
  gpu_modnsqr(t4, 6);
  gpu_modmul(t2, t4, t2);
  gpu_modcpy(t2, t4);
  gpu_modnsqr(t4, 2);
  gpu_modmul(t3, t4, t3);
  gpu_modnsqr(t3, 13);
  gpu_modmul(t2, t3, t2);
  gpu_modcpy(t2, t3);
  gpu_modnsqr(t3, 27);
  gpu_modmul(t2, t3, t2);
  gpu_modmul(z, t2, z);
  gpu_modcpy(z, t2);
  gpu_modnsqr(t2, 4);
  gpu_modmul(t1, t2, t1);
  gpu_modmul(t0, t1, t0);
  gpu_modmul(t1, t0, t1);
  gpu_modmul(t0, t1, t0);
  gpu_modmul(t1, t0, t2);
  gpu_modmul(t0, t2, t0);
  gpu_modmul(t1, t0, t1);
  gpu_modnsqr(t1, 63);
  gpu_modmul(t0, t1, t1);
  gpu_modnsqr(t1, 64);
  gpu_modmul(t0, t1, t0);
  gpu_modnsqr(t0, 57);
  gpu_modmul(z, t0, z);
}

__device__ __noinline__ void gpu_modinv(const uint64_t *x, const uint64_t *h, uint64_t *z) {
  uint64_t s[5];
  uint64_t t[5];
  if (h == NULL) {
    gpu_modpro(x, t);
  } else {
    gpu_modcpy(h, t);
  }
  gpu_modcpy(x, s);
  gpu_modnsqr(t, 2);
  gpu_modmul(s, t, z);
}

// Convert from Montgomery form to canonical (non-reduced) 5-limb form.
__device__ __noinline__ void gpu_redc(const uint64_t *n, uint64_t *m) {
  uint64_t c[5];
  c[0] = 1;
  c[1] = 0;
  c[2] = 0;
  c[3] = 0;
  c[4] = 0;
  gpu_modmul(n, c, m);
  (void)gpu_modfsb(m);
}

__device__ __noinline__ int gpu_modis1(const uint64_t *a) {
  int i;
  uint64_t c[5];
  uint64_t c0;
  uint64_t d = 0;
  gpu_redc(a, c);
  for (i = 1; i < 5; i++) {
    d |= c[i];
  }
  c0 = (uint64_t)c[0];
  return ((uint64_t)1 & ((d - (uint64_t)1) >> 51u) & (((c0 ^ (uint64_t)1) - (uint64_t)1) >> 51u));
}

__device__ __noinline__ int gpu_modis0(const uint64_t *a) {
  int i;
  uint64_t c[5];
  uint64_t d = 0;
  gpu_redc(a, c);
  for (i = 0; i < 5; i++) {
    d |= c[i];
  }
  return ((uint64_t)1 & ((d - (uint64_t)1) >> 51u));
}

__device__ __forceinline__ void gpu_modzer(uint64_t *a) {
  a[0] = a[1] = a[2] = a[3] = a[4] = 0;
}

__device__ __forceinline__ void gpu_modint(int x, uint64_t *a) {
  a[0] = (uint64_t)x;
  a[1] = a[2] = a[3] = a[4] = 0;
  // nres(a, a): Montgomery-ify
  const uint64_t c[5] = { 0x4cccccccccf5cu, 0x1999999999999u, 0x3333333333333u, 0x6666666666666u, 0xcccccccccccu };
  gpu_modmul(a, c, a);
}

__device__ __forceinline__ void gpu_modmli(const uint64_t *a, int b, uint64_t *c) {
  uint64_t t[5];
  gpu_modint(b, t);
  gpu_modmul(a, t, c);
}

__device__ __noinline__ int gpu_modqr(const uint64_t *h, const uint64_t *x) {
  uint64_t r[5];
  if (h == NULL) {
    gpu_modpro(x, r);
    gpu_modsqr(r, r);
  } else {
    gpu_modsqr(h, r);
  }
  gpu_modmul(r, x, r);
  return gpu_modis1(r) | gpu_modis0(x);
}

__device__ __forceinline__ void gpu_modcmv(int b, const uint64_t *g, uint64_t *f) {
  uint64_t mask = -(uint64_t)(b & 1);
  for (int i = 0; i < 5; i++) {
    f[i] ^= mask & (f[i] ^ g[i]);
  }
}

__device__ __forceinline__ void gpu_modcsw(int b, uint64_t *g, uint64_t *f) {
  uint64_t mask = -(uint64_t)(b & 1);
  for (int i = 0; i < 5; i++) {
    uint64_t t = mask & (f[i] ^ g[i]);
    f[i] ^= t;
    g[i] ^= t;
  }
}

__device__ __noinline__ void gpu_modsqrt(const uint64_t *x, const uint64_t *h, uint64_t *r) {
  uint64_t s[5];
  uint64_t y[5];
  if (h == NULL) {
    gpu_modpro(x, y);
  } else {
    gpu_modcpy(h, y);
  }
  gpu_modmul(y, x, s);
  gpu_modcpy(s, r);
}

__device__ __forceinline__ void gpu_modshl(unsigned int n, uint64_t *a) {
  int i;
  a[4] = ((a[4] << n)) | (a[3] >> (51u - n));
  for (i = 3; i > 0; i--) {
    a[i] = ((a[i] << n) & (uint64_t)0x7ffffffffffff) | (a[i - 1] >> (51u - n));
  }
  a[0] = (a[0] << n) & (uint64_t)0x7ffffffffffff;
}

__device__ __forceinline__ int gpu_modshr(unsigned int n, uint64_t *a) {
  int i;
  uint64_t r = a[0] & (((uint64_t)1 << n) - (uint64_t)1);
  for (i = 0; i < 4; i++) {
    a[i] = (a[i] >> n) | ((a[i + 1] << (51u - n)) & (uint64_t)0x7ffffffffffff);
  }
  a[4] = a[4] >> n;
  return (int)r;
}

__device__ __noinline__ int gpu_modcmp(const uint64_t *a, const uint64_t *b) {
  uint64_t c[5], d[5];
  int i, eq = 1;
  gpu_redc(a, c);
  gpu_redc(b, d);
  for (i = 0; i < 5; i++) {
    eq &= (int)(((c[i] ^ d[i]) - 1) >> 51) & 1;
  }
  return eq;
}

// ---------------------------------------------------------------------------
// Fp (host: fp.h)
// ---------------------------------------------------------------------------

__device__ __noinline__ void gpu_fp_set_small(uint64_t *x, const uint64_t val) {
  gpu_modint((int)val, x);
}

__device__ __noinline__ void gpu_fp_mul_small(uint64_t *x, const uint64_t *a, const uint32_t val) {
  gpu_modmli(a, (int)val, x);
}

__device__ __forceinline__ void gpu_fp_set_zero(uint64_t *x) {
  gpu_modzer(x);
}

__device__ __forceinline__ void gpu_fp_set_one(uint64_t *x) {
  x[0] = 0x0000000000000019ULL;
  x[1] = 0x0000000000000000ULL;
  x[2] = 0x0000000000000000ULL;
  x[3] = 0x0000000000000000ULL;
  x[4] = 0x0000300000000000ULL;
}

__device__ __noinline__ uint32_t gpu_fp_is_equal(const uint64_t *a, const uint64_t *b) {
  return (uint32_t)-gpu_modcmp(a, b);
}

__device__ __noinline__ uint32_t gpu_fp_is_zero(const uint64_t *a) {
  return (uint32_t)-gpu_modis0(a);
}

__device__ __forceinline__ void gpu_fp_copy(uint64_t *out, const uint64_t *a) {
  gpu_modcpy(a, out);
}

__device__ __forceinline__ void gpu_fp_cswap(uint64_t *a, uint64_t *b, uint32_t ctl) {
  gpu_modcsw((int)(ctl & 0x1), a, b);
}

__device__ __forceinline__ void gpu_fp_add(uint64_t *out, const uint64_t *a, const uint64_t *b) {
  gpu_modadd(a, b, out);
}

__device__ __forceinline__ void gpu_fp_sub(uint64_t *out, const uint64_t *a, const uint64_t *b) {
  gpu_modsub(a, b, out);
}

__device__ __forceinline__ void gpu_fp_neg(uint64_t *out, const uint64_t *a) {
  gpu_modneg(a, out);
}

__device__ __noinline__ void gpu_fp_sqr(uint64_t *out, const uint64_t *a) {
  gpu_modsqr(a, out);
}

__device__ __noinline__ void gpu_fp_mul(uint64_t *out, const uint64_t *a, const uint64_t *b) {
  gpu_modmul(a, b, out);
}

__device__ __noinline__ void gpu_fp_inv(uint64_t *x) {
  gpu_modinv(x, NULL, x);
}

__device__ __noinline__ uint32_t gpu_fp_is_square(const uint64_t *a) {
  return (uint32_t)-gpu_modqr(NULL, a);
}

__device__ __noinline__ void gpu_fp_sqrt(uint64_t *a) {
  gpu_modsqrt(a, NULL, a);
}

__device__ __forceinline__ void gpu_fp_half(uint64_t *out, const uint64_t *a) {
  const uint64_t two_inv[5] = { 0x000000000000000cULL, 0, 0, 0, 0x0000400000000000ULL };
  gpu_modmul(two_inv, a, out);
}

__device__ __noinline__ void gpu_fp_exp3div4(uint64_t *out, const uint64_t *a) {
  gpu_modpro(a, out);
}

__device__ __forceinline__ void gpu_fp_div3(uint64_t *out, const uint64_t *a) {
  const uint64_t three_inv[5] = { 0x000555555555555dULL, 0x0002aaaaaaaaaaaaULL, 0x0005555555555555ULL, 0x0002aaaaaaaaaaaaULL, 0x0000455555555555ULL };
  gpu_modmul(three_inv, a, out);
}

__device__ __forceinline__ void gpu_fp_select(uint64_t *d, const uint64_t *a0, const uint64_t *a1, uint32_t ctl) {
  uint64_t cw = (int32_t)ctl;
  for (unsigned int i = 0; i < GPU_NWORDS_FIELD; i++) {
    d[i] = a0[i] ^ (cw & (a0[i] ^ a1[i]));
  }
}

// Little-endian encoding of a canonical element (host: fp_encode).
__device__ __noinline__ void gpu_fp_encode(unsigned char *dst, const uint64_t *a) {
  uint64_t c[5];
  gpu_redc(a, c);
  for (int i = 0; i < 32; i++) {
    dst[i] = (unsigned char)(c[0] & 0xff);
    (void)gpu_modshr(8, c);
  }
}

// ---------------------------------------------------------------------------
// Fp2 = Fp[i] / (i^2 + 1)  (host: fp2.h)
// ---------------------------------------------------------------------------

__device__ __forceinline__ void gpu_fp2_set_small(gfp2_t *x, const uint64_t val) {
  gpu_fp_set_small(x->re, val);
  gpu_fp_set_zero(x->im);
}

__device__ __forceinline__ void gpu_fp2_mul_small(gfp2_t *x, const gfp2_t *y, uint32_t n) {
  gpu_fp_mul_small(x->re, y->re, n);
  gpu_fp_mul_small(x->im, y->im, n);
}

__device__ __forceinline__ void gpu_fp2_set_one(gfp2_t *x) {
  gpu_fp_set_one(x->re);
  gpu_fp_set_zero(x->im);
}

__device__ __forceinline__ void gpu_fp2_set_zero(gfp2_t *x) {
  gpu_fp_set_zero(x->re);
  gpu_fp_set_zero(x->im);
}

__device__ __noinline__ uint32_t gpu_fp2_is_zero(const gfp2_t *a) {
  return gpu_fp_is_zero(a->re) & gpu_fp_is_zero(a->im);
}

__device__ __noinline__ uint32_t gpu_fp2_is_equal(const gfp2_t *a, const gfp2_t *b) {
  return gpu_fp_is_equal(a->re, b->re) & gpu_fp_is_equal(a->im, b->im);
}

__device__ __noinline__ uint32_t gpu_fp2_is_one(const gfp2_t *a) {
  uint64_t one[5];
  gpu_fp_set_one(one);
  return gpu_fp_is_equal(a->re, one) & gpu_fp_is_zero(a->im);
}

__device__ __forceinline__ void gpu_fp2_copy(gfp2_t *x, const gfp2_t *y) {
  gpu_fp_copy(x->re, y->re);
  gpu_fp_copy(x->im, y->im);
}

__device__ __forceinline__ void gpu_fp2_add(gfp2_t *x, const gfp2_t *y, const gfp2_t *z) {
  gpu_fp_add(x->re, y->re, z->re);
  gpu_fp_add(x->im, y->im, z->im);
}

__device__ __forceinline__ void gpu_fp2_add_one(gfp2_t *x, const gfp2_t *y) {
  uint64_t one[5];
  gpu_fp_set_one(one);
  gpu_fp_add(x->re, y->re, one);
  gpu_fp_copy(x->im, y->im);
}

__device__ __forceinline__ void gpu_fp2_sub(gfp2_t *x, const gfp2_t *y, const gfp2_t *z) {
  gpu_fp_sub(x->re, y->re, z->re);
  gpu_fp_sub(x->im, y->im, z->im);
}

__device__ __forceinline__ void gpu_fp2_neg(gfp2_t *x, const gfp2_t *y) {
  gpu_fp_neg(x->re, y->re);
  gpu_fp_neg(x->im, y->im);
}

__device__ __noinline__ void gpu_fp2_mul(gfp2_t *x, const gfp2_t *y, const gfp2_t *z) {
  uint64_t t0[5], t1[5];
  gpu_fp_add(t0, y->re, y->im);
  gpu_fp_add(t1, z->re, z->im);
  gpu_fp_mul(t0, t0, t1);
  gpu_fp_mul(t1, y->im, z->im);
  gpu_fp_mul(x->re, y->re, z->re);
  gpu_fp_sub(x->im, t0, t1);
  gpu_fp_sub(x->im, x->im, x->re);
  gpu_fp_sub(x->re, x->re, t1);
}

__device__ __noinline__ void gpu_fp2_sqr(gfp2_t *x, const gfp2_t *y) {
  uint64_t sum[5], diff[5];
  gpu_fp_add(sum, y->re, y->im);
  gpu_fp_sub(diff, y->re, y->im);
  gpu_fp_mul(x->im, y->re, y->im);
  gpu_fp_add(x->im, x->im, x->im);
  gpu_fp_mul(x->re, sum, diff);
}

__device__ __noinline__ void gpu_fp2_inv(gfp2_t *x) {
  uint64_t t0[5], t1[5];
  gpu_fp_sqr(t0, x->re);
  gpu_fp_sqr(t1, x->im);
  gpu_fp_add(t0, t0, t1);
  gpu_fp_inv(t0);
  gpu_fp_mul(x->re, x->re, t0);
  gpu_fp_mul(x->im, x->im, t0);
  gpu_fp_neg(x->im, x->im);
}

__device__ __noinline__ uint32_t gpu_fp2_is_square(const gfp2_t *x) {
  uint64_t t0[5], t1[5];
  gpu_fp_sqr(t0, x->re);
  gpu_fp_sqr(t1, x->im);
  gpu_fp_add(t0, t0, t1);
  return gpu_fp_is_square(t0);
}

__device__ __noinline__ void gpu_fp2_sqrt(gfp2_t *a) {
  uint64_t x0[5], x1[5], t0[5], t1[5];
  gpu_fp_sqr(x0, a->re);
  gpu_fp_sqr(x1, a->im);
  gpu_fp_add(x0, x0, x1);
  gpu_fp_sqrt(x0);
  gpu_fp_select(x0, x0, a->re, gpu_fp_is_zero(a->im));
  gpu_fp_add(x0, x0, a->re);
  gpu_fp_add(t0, x0, x0);
  gpu_fp_exp3div4(x1, t0);
  gpu_fp_mul(x0, x0, x1);
  gpu_fp_mul(x1, x1, a->im);
  gpu_fp_add(t1, x0, x0);
  gpu_fp_sqr(t1, t1);
  gpu_fp_sub(t0, t0, t1);
  uint32_t f = gpu_fp_is_zero(t0);
  gpu_fp_neg(t1, x0);
  gpu_fp_copy(t0, x1);
  gpu_fp_select(t0, t0, x0, f);
  gpu_fp_select(t1, t1, x1, f);
  uint32_t t0_is_zero = gpu_fp_is_zero(t0);
  unsigned char tmp_bytes[GPU_FP_ENCODED_BYTES];
  gpu_fp_encode(tmp_bytes, t0);
  uint32_t t0_is_odd = -((uint32_t)tmp_bytes[0] & 1);
  gpu_fp_encode(tmp_bytes, t1);
  uint32_t t1_is_odd = -((uint32_t)tmp_bytes[0] & 1);
  uint32_t negate_output = t0_is_odd | (t0_is_zero & t1_is_odd);
  gpu_fp_neg(x0, t0);
  gpu_fp_select(a->re, t0, x0, negate_output);
  gpu_fp_neg(x0, t1);
  gpu_fp_select(a->im, t1, x0, negate_output);
}

__device__ __noinline__ uint32_t gpu_fp2_sqrt_verify(gfp2_t *a) {
  gfp2_t t0, t1;
  gpu_fp2_copy(&t0, a);
  gpu_fp2_sqrt(a);
  gpu_fp2_sqr(&t1, a);
  return (gpu_fp2_is_equal(&t0, &t1));
}

__device__ __forceinline__ void gpu_fp2_half(gfp2_t *x, const gfp2_t *y) {
  gpu_fp_half(x->re, y->re);
  gpu_fp_half(x->im, y->im);
}

#define GPU_FP2_BATCH_MAX 16

__device__ __noinline__ void gpu_fp2_batched_inv(gfp2_t *x, int len) {
  gfp2_t t1[GPU_FP2_BATCH_MAX], t2[GPU_FP2_BATCH_MAX];
  gfp2_t inverse;
  if (len == 1) {
    gpu_fp2_inv(&x[0]);
    return;
  }
  gpu_fp2_copy(&t1[0], &x[0]);
  for (int i = 1; i < len; i++) {
    gpu_fp2_mul(&t1[i], &t1[i - 1], &x[i]);
  }
  gpu_fp2_copy(&inverse, &t1[len - 1]);
  gpu_fp2_inv(&inverse);
  gpu_fp2_copy(&t2[0], &inverse);
  for (int i = 1; i < len; i++) {
    gpu_fp2_mul(&t2[i], &t2[i - 1], &x[len - i]);
  }
  gpu_fp2_copy(&x[0], &t2[len - 1]);
  for (int i = 1; i < len; i++) {
    gpu_fp2_mul(&x[i], &t1[i - 1], &t2[len - i - 1]);
  }
}

__device__ __forceinline__ void gpu_fp2_select(gfp2_t *d, const gfp2_t *a0, const gfp2_t *a1, uint32_t ctl) {
  gpu_fp_select(d->re, a0->re, a1->re, ctl);
  gpu_fp_select(d->im, a0->im, a1->im, ctl);
}

__device__ __forceinline__ void gpu_fp2_cswap(gfp2_t *a, gfp2_t *b, uint32_t ctl) {
  gpu_fp_cswap(a->re, b->re, ctl);
  gpu_fp_cswap(a->im, b->im, ctl);
}

__device__ __noinline__ void gpu_fp2_encode(unsigned char *dst, const gfp2_t *a) {
  gpu_fp_encode(dst, a->re);
  gpu_fp_encode(dst + GPU_FP_ENCODED_BYTES, a->im);
}
