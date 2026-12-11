#pragma once
// Device-side constants, mirrored from globals.c (RADIX == 64, generic impl).
#include "gpu_types.cuh"

// 1 = FP2_ONE, 0 = FP2_ZERO, 2 = FP2_I, 3 = FP2_MINUS_ONE, 4 = FP2_MINUS_I
#define FP2_ZERO_ 0
#define FP2_ONE_ 1
#define FP2_I_ 2
#define FP2_MINUS_ONE_ 3
#define FP2_MINUS_I_ 4

__device__ const uint64_t gpu_ZERO[GPU_NWORDS_FIELD] = { 0x0, 0x0, 0x0, 0x0, 0x0 };
__device__ const uint64_t gpu_ONE[GPU_NWORDS_FIELD] = { 0x0000000000000019, 0x0000000000000000, 0x0000000000000000, 0x0000000000000000, 0x0000300000000000 };
__device__ const uint64_t gpu_MINUS_ONE[GPU_NWORDS_FIELD] = { 0x7ffffffffffe6, 0x7ffffffffffff, 0x7ffffffffffff, 0x7ffffffffffff, 0x1fffffffffff };

__device__ const gfp2_t gpu_FP2_CONSTANTS[5] = {
  { { 0x0, 0x0, 0x0, 0x0, 0x0 }, { 0x0, 0x0, 0x0, 0x0, 0x0 } },                                        // ZERO
  { { 0x0000000000000019, 0x0, 0x0, 0x0, 0x0000300000000000 }, { 0x0, 0x0, 0x0, 0x0, 0x0 } },          // ONE
  { { 0x0, 0x0, 0x0, 0x0, 0x0 }, { 0x0000000000000019, 0x0, 0x0, 0x0, 0x0000300000000000 } },          // I
  { { 0x7ffffffffffe6, 0x7ffffffffffff, 0x7ffffffffffff, 0x7ffffffffffff, 0x1fffffffffff }, { 0x0, 0x0, 0x0, 0x0, 0x0 } }, // MINUS_ONE
  { { 0x0, 0x0, 0x0, 0x0, 0x0 }, { 0x7ffffffffffe6, 0x7ffffffffffff, 0x7ffffffffffff, 0x7ffffffffffff, 0x1fffffffffff } }  // MINUS_I
};

__device__ const int gpu_EVEN_INDEX[10][2] = {
  { 0, 0 }, { 0, 1 }, { 0, 2 }, { 0, 3 }, { 1, 0 },
  { 1, 2 }, { 2, 0 }, { 2, 1 }, { 3, 0 }, { 3, 3 }
};

__device__ const int gpu_CHI_EVAL[4][4] = {
  { 1, 1, 1, 1 }, { 1, -1, 1, -1 }, { 1, 1, -1, -1 }, { 1, -1, -1, 1 }
};

__device__ const uint8_t gpu_SPLITTING_TRANSFORMS[10][4][4] = {
  { { FP2_ONE_, FP2_I_, FP2_ONE_, FP2_I_ },
    { FP2_ONE_, FP2_MINUS_I_, FP2_MINUS_ONE_, FP2_I_ },
    { FP2_ONE_, FP2_I_, FP2_MINUS_ONE_, FP2_MINUS_I_ },
    { FP2_MINUS_ONE_, FP2_I_, FP2_MINUS_ONE_, FP2_I_ } },
  { { FP2_ONE_, FP2_ZERO_, FP2_ZERO_, FP2_ZERO_ },
    { FP2_ZERO_, FP2_ZERO_, FP2_ZERO_, FP2_ONE_ },
    { FP2_ZERO_, FP2_ZERO_, FP2_ONE_, FP2_ZERO_ },
    { FP2_ZERO_, FP2_MINUS_ONE_, FP2_ZERO_, FP2_ZERO_ } },
  { { FP2_ONE_, FP2_ZERO_, FP2_ZERO_, FP2_ZERO_ },
    { FP2_ZERO_, FP2_ONE_, FP2_ZERO_, FP2_ZERO_ },
    { FP2_ZERO_, FP2_ZERO_, FP2_ZERO_, FP2_ONE_ },
    { FP2_ZERO_, FP2_ZERO_, FP2_MINUS_ONE_, FP2_ZERO_ } },
  { { FP2_ONE_, FP2_ZERO_, FP2_ZERO_, FP2_ZERO_ },
    { FP2_ZERO_, FP2_ONE_, FP2_ZERO_, FP2_ZERO_ },
    { FP2_ZERO_, FP2_ZERO_, FP2_ONE_, FP2_ZERO_ },
    { FP2_ZERO_, FP2_ZERO_, FP2_ZERO_, FP2_MINUS_ONE_ } },
  { { FP2_ONE_, FP2_ONE_, FP2_ONE_, FP2_ONE_ },
    { FP2_ONE_, FP2_MINUS_ONE_, FP2_MINUS_ONE_, FP2_ONE_ },
    { FP2_ONE_, FP2_ONE_, FP2_MINUS_ONE_, FP2_MINUS_ONE_ },
    { FP2_MINUS_ONE_, FP2_ONE_, FP2_MINUS_ONE_, FP2_ONE_ } },
  { { FP2_ONE_, FP2_ZERO_, FP2_ZERO_, FP2_ZERO_ },
    { FP2_ZERO_, FP2_ONE_, FP2_ZERO_, FP2_ZERO_ },
    { FP2_ZERO_, FP2_ZERO_, FP2_ZERO_, FP2_ONE_ },
    { FP2_ZERO_, FP2_ZERO_, FP2_ONE_, FP2_ZERO_ } },
  { { FP2_ONE_, FP2_ONE_, FP2_ONE_, FP2_ONE_ },
    { FP2_ONE_, FP2_MINUS_ONE_, FP2_ONE_, FP2_MINUS_ONE_ },
    { FP2_ONE_, FP2_MINUS_ONE_, FP2_MINUS_ONE_, FP2_ONE_ },
    { FP2_MINUS_ONE_, FP2_MINUS_ONE_, FP2_ONE_, FP2_ONE_ } },
  { { FP2_ONE_, FP2_ONE_, FP2_ONE_, FP2_ONE_ },
    { FP2_ONE_, FP2_MINUS_ONE_, FP2_ONE_, FP2_MINUS_ONE_ },
    { FP2_ONE_, FP2_MINUS_ONE_, FP2_MINUS_ONE_, FP2_ONE_ },
    { FP2_ONE_, FP2_ONE_, FP2_MINUS_ONE_, FP2_MINUS_ONE_ } },
  { { FP2_ONE_, FP2_ONE_, FP2_ONE_, FP2_ONE_ },
    { FP2_ONE_, FP2_MINUS_ONE_, FP2_ONE_, FP2_MINUS_ONE_ },
    { FP2_ONE_, FP2_ONE_, FP2_MINUS_ONE_, FP2_MINUS_ONE_ },
    { FP2_MINUS_ONE_, FP2_ONE_, FP2_ONE_, FP2_MINUS_ONE_ } },
  { { FP2_ONE_, FP2_ZERO_, FP2_ZERO_, FP2_ZERO_ },
    { FP2_ZERO_, FP2_ONE_, FP2_ZERO_, FP2_ZERO_ },
    { FP2_ZERO_, FP2_ZERO_, FP2_ONE_, FP2_ZERO_ },
    { FP2_ZERO_, FP2_ZERO_, FP2_ZERO_, FP2_ONE_ } }
};

__device__ const gfp2_t gpu_BASIS_E0_PX = {
  { 0x5bcab12000c08, 0x452654b56d052, 0x26f81b5190a0a, 0x36cfd66a361eb, 0x12726610d11b },
  { 0x6b96065c83efc, 0x29da1d4a82cd9, 0x190797ab98bdf, 0x6841aa6eeee05, 0x1377c5431166 }
};

__device__ const gfp2_t gpu_BASIS_E0_QX = {
  { 0x21dd55b97832f, 0x210f2d30b26ad, 0x680bcfcf6396, 0x27b318ec126a7, 0x4ffba5956012 },
  { 0x74590149117e3, 0x4982edefcc606, 0x2ae3db0cc6884, 0x7d0384872f5ec, 0x4fbb0fcb5a52 }
};
