#pragma once
// Device-side Keccak-f[1600] + SHAKE256 (used by the challenge hash).
#include "gpu_types.cuh"

__device__ __noinline__ uint64_t gpu_rotl64(uint64_t x, unsigned int y) {
  return (x << y) | (x >> (64 - y));
}

__device__ __noinline__ void gpu_keccakf1600(uint64_t s[25]) {
  static const uint64_t keccakf_rndc[24] = {
    0x0000000000000001ULL, 0x0000000000008082ULL, 0x800000000000808aULL,
    0x8000000080008000ULL, 0x000000000000808bULL, 0x0000000080000001ULL,
    0x8000000080008081ULL, 0x8000000000008009ULL, 0x000000000000008aULL,
    0x0000000000000088ULL, 0x0000000080008009ULL, 0x000000008000000aULL,
    0x000000008000808bULL, 0x800000000000008bULL, 0x8000000000008089ULL,
    0x8000000000008003ULL, 0x8000000000008002ULL, 0x8000000000000080ULL,
    0x000000000000800aULL, 0x800000008000000aULL, 0x8000000080008081ULL,
    0x8000000000008080ULL, 0x0000000080000001ULL, 0x8000000080008008ULL
  };
  static const unsigned int keccakf_rotc[24] = {
    1, 3, 6, 10, 15, 21, 28, 36, 45, 55, 2, 14,
    27, 41, 56, 8, 25, 43, 62, 18, 39, 61, 20, 44
  };
  static const unsigned int keccakf_piln[24] = {
    10, 7, 11, 17, 18, 3, 5, 16, 8, 21, 24, 4,
    15, 23, 19, 13, 12, 2, 20, 14, 22, 9, 6, 1
  };

  uint64_t bc[5];
  for (unsigned int round = 0; round < 24; round++) {
    // theta
    for (unsigned int i = 0; i < 5; i++) {
      bc[i] = s[i] ^ s[i + 5] ^ s[i + 10] ^ s[i + 15] ^ s[i + 20];
    }
    for (unsigned int i = 0; i < 5; i++) {
      uint64_t t = bc[(i + 4) % 5] ^ gpu_rotl64(bc[(i + 1) % 5], 1);
      for (unsigned int j = 0; j < 25; j += 5) {
        s[j + i] ^= t;
      }
    }
    // rho + pi
    uint64_t t = s[1];
    for (unsigned int i = 0; i < 24; i++) {
      unsigned int j = keccakf_piln[i];
      bc[0] = s[j];
      s[j] = gpu_rotl64(t, keccakf_rotc[i]);
      t = bc[0];
    }
    // chi
    for (unsigned int j = 0; j < 25; j += 5) {
      for (unsigned int i = 0; i < 5; i++) {
        bc[i] = s[j + i];
      }
      for (unsigned int i = 0; i < 5; i++) {
        s[j + i] = bc[i] ^ ((~bc[(i + 1) % 5]) & bc[(i + 2) % 5]);
      }
    }
    // iota
    s[0] ^= keccakf_rndc[round];
  }
}

typedef struct {
  uint64_t s[25];
  unsigned int pos; // 0..RATE, points at the next free byte
} gpu_shake256ctx;

__device__ __noinline__ void gpu_shake256_inc_init(gpu_shake256ctx *ctx) {
  for (int i = 0; i < 25; i++) ctx->s[i] = 0;
  ctx->pos = 0;
}

__device__ __noinline__ void gpu_shake256_inc_absorb(gpu_shake256ctx *ctx, const unsigned char *in, size_t inlen) {
  while (inlen > 0) {
    size_t room = GPU_SHAKE256_RATE - ctx->pos;
    size_t take = inlen < room ? inlen : room;
    for (size_t i = 0; i < take; i++) {
      ctx->s[(ctx->pos + i) >> 3] ^= (uint64_t)in[i] << (8 * ((ctx->pos + i) & 7));
    }
    ctx->pos += (unsigned int)take;
    in += take;
    inlen -= take;
    if (ctx->pos == GPU_SHAKE256_RATE) {
      gpu_keccakf1600(ctx->s);
      ctx->pos = 0;
    }
  }
}

__device__ __noinline__ void gpu_shake256_inc_finalize(gpu_shake256ctx *ctx) {
  // SHAKE domain separation: 0x1F ... 0x80
  ctx->s[ctx->pos >> 3] ^= (uint64_t)0x1F << (8 * (ctx->pos & 7));
  ctx->s[(GPU_SHAKE256_RATE - 1) >> 3] ^= (uint64_t)0x80 << (8 * ((GPU_SHAKE256_RATE - 1) & 7));
  gpu_keccakf1600(ctx->s);
  ctx->pos = 0;
}

__device__ __noinline__ void gpu_shake256_inc_squeeze(unsigned char *out, size_t outlen, gpu_shake256ctx *ctx) {
  while (outlen > 0) {
    size_t room = GPU_SHAKE256_RATE - ctx->pos;
    size_t take = outlen < room ? outlen : room;
    for (size_t i = 0; i < take; i++) {
      out[i] = (unsigned char)(ctx->s[(ctx->pos + i) >> 3] >> (8 * ((ctx->pos + i) & 7)));
    }
    ctx->pos += (unsigned int)take;
    out += take;
    outlen -= take;
    if (ctx->pos == GPU_SHAKE256_RATE) {
      gpu_keccakf1600(ctx->s);
      ctx->pos = 0;
    }
  }
}

__device__ __noinline__ void gpu_shake256(unsigned char *output, size_t outlen, const unsigned char *input, size_t inlen) {
  gpu_shake256ctx ctx;
  gpu_shake256_inc_init(&ctx);
  gpu_shake256_inc_absorb(&ctx, input, inlen);
  gpu_shake256_inc_finalize(&ctx);
  gpu_shake256_inc_squeeze(output, outlen, &ctx);
}
