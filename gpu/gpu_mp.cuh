#pragma once
// Device-side multi-precision scalar helpers (port of mp.h, verify subset).
#include "gpu_types.cuh"

__device__ __forceinline__ unsigned int gpu_is_digit_nonzero_ct(uint64_t x) {
  return (unsigned int)((x | (0 - x)) >> (GPU_RADIX - 1));
}

__device__ __forceinline__ unsigned int gpu_is_digit_zero_ct(uint64_t x) {
  return (unsigned int)(1 ^ gpu_is_digit_nonzero_ct(x));
}

__device__ __forceinline__ unsigned int gpu_is_digit_lessthan_ct(uint64_t x, uint64_t y) {
  return (unsigned int)((x ^ ((x ^ y) | ((x - y) ^ y))) >> (GPU_RADIX - 1));
}

__device__ __forceinline__ void gpu_mp_add(uint64_t *c, const uint64_t *a, const uint64_t *b, const unsigned int nwords) {
  uint64_t carry = 0;
  for (unsigned int i = 0; i < nwords; i++) {
    uint64_t tempReg = a[i] + carry;
    c[i] = b[i] + tempReg;
    carry = (gpu_is_digit_lessthan_ct(tempReg, carry) | gpu_is_digit_lessthan_ct(c[i], tempReg));
  }
}

__device__ __forceinline__ uint64_t gpu_mp_shiftr(uint64_t *x, const unsigned int shift, const unsigned int nwords) {
  uint64_t bit_out = x[0] & 1;
  for (unsigned int i = 0; i < nwords - 1; i++) {
    x[i] = (x[i] >> shift) ^ (x[i + 1] << (GPU_RADIX - shift));
  }
  x[nwords - 1] >>= shift;
  return bit_out;
}

__device__ __forceinline__ void gpu_mp_shiftl(uint64_t *x, const unsigned int shift, const unsigned int nwords) {
  /* Mirror of mp.h: shift == 0 / >= RADIX would be UB on device too. */
  if (shift == 0) return;
  if (shift >= GPU_RADIX) {
    for (unsigned int i = 0; i < nwords; i++) x[i] = 0;
    return;
  }
  for (int i = nwords - 1; i > 0; i--) {
    x[i] = (x[i] << shift) ^ (x[i - 1] >> (GPU_RADIX - shift));
  }
  x[0] <<= shift;
}

__device__ __forceinline__ void gpu_multiple_mp_shiftl(uint64_t *x, const unsigned int shift, const unsigned int nwords) {
  int t = shift;
  while (t > GPU_RADIX - 1) {
    gpu_mp_shiftl(x, GPU_RADIX - 1, nwords);
    t = t - (GPU_RADIX - 1);
  }
  gpu_mp_shiftl(x, t, nwords);
}

__device__ __forceinline__ void gpu_mp_sub(uint64_t *c, const uint64_t *a, const uint64_t *b, const unsigned int nwords) {
  unsigned int borrow = 0;
  for (unsigned int i = 0; i < nwords; i++) {
    uint64_t tempReg = a[i] - b[i];
    unsigned int borrowReg = (gpu_is_digit_lessthan_ct(a[i], b[i]) | (borrow & gpu_is_digit_zero_ct(tempReg)));
    c[i] = tempReg - (uint64_t)borrow;
    borrow = borrowReg;
  }
}

__device__ __forceinline__ void gpu_select_ct(uint64_t *c, const uint64_t *a, const uint64_t *b, const uint64_t mask, const int nwords) {
  for (int i = 0; i < nwords; i++) {
    c[i] = ((a[i] ^ b[i]) & mask) ^ a[i];
  }
}

__device__ __forceinline__ void gpu_swap_ct(uint64_t *a, uint64_t *b, const uint64_t option, const int nwords) {
  uint64_t temp;
  for (int i = 0; i < nwords; i++) {
    temp = option & (a[i] ^ b[i]);
    a[i] = temp ^ a[i];
    b[i] = temp ^ b[i];
  }
}

__device__ __forceinline__ int gpu_mp_compare(const uint64_t *a, const uint64_t *b, unsigned int nwords) {
  for (int i = (int)nwords - 1; i >= 0; i--) {
    if (a[i] > b[i])
      return 1;
    else if (a[i] < b[i])
      return -1;
  }
  return 0;
}

__device__ __forceinline__ void gpu_mp_mod_2exp(uint64_t *a, unsigned int e, unsigned int nwords) {
  unsigned int i, q = e >> GPU_LOG2RADIX, r = e & (GPU_RADIX - 1);
  if (q < nwords) {
    a[q] &= ((uint64_t)1 << r) - 1;
    for (i = q + 1; i < nwords; i++) {
      a[i] = 0;
    }
  }
}
