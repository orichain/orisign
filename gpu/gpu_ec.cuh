#pragma once
// Device-side elliptic-curve arithmetic for the SQIsign GPU verifier.
// Port of the verify-relevant subset of ec.h (Montgomery x-only curves in
// Fp2 with the p255-style 5x51-bit field representation).
#include "gpu_field.cuh"
#include "gpu_mp.cuh"

// Max biscalar bit-length ever seen in verification:
// SQIsign_response_length + HD_extra_torsion (+ margin).
#define GPU_MAX_BISCALAR_BITS 160

__device__ __noinline__ void gpu_ec_point_init(gec_point_t *P) {
  gpu_fp2_set_one(&P->x);
  gpu_fp2_set_zero(&P->z);
}

__device__ __noinline__ void gpu_ec_curve_init(gec_curve_t *E) {
  gpu_fp2_set_zero(&E->A);
  gpu_fp2_set_one(&E->C);
  gpu_ec_point_init(&E->A24);
  E->is_A24_computed_and_normalized = false;
}

__device__ __noinline__ void gpu_copy_point(gec_point_t *P, const gec_point_t *Q) {
  gpu_fp2_copy(&P->x, &Q->x);
  gpu_fp2_copy(&P->z, &Q->z);
}

__device__ __noinline__ void gpu_copy_basis(gec_basis_t *B1, const gec_basis_t *B0) {
  gpu_copy_point(&B1->P, &B0->P);
  gpu_copy_point(&B1->Q, &B0->Q);
  gpu_copy_point(&B1->PmQ, &B0->PmQ);
}

__device__ __noinline__ void gpu_copy_curve(gec_curve_t *E1, const gec_curve_t *E2) {
  gpu_fp2_copy(&E1->A, &E2->A);
  gpu_fp2_copy(&E1->C, &E2->C);
  E1->is_A24_computed_and_normalized = E2->is_A24_computed_and_normalized;
  gpu_copy_point(&E1->A24, &E2->A24);
}

__device__ __noinline__ uint32_t gpu_ec_is_zero(const gec_point_t *P) {
  return gpu_fp2_is_zero(&P->z);
}

__device__ __noinline__ uint32_t gpu_ec_has_zero_coordinate(const gec_point_t *P) {
  return gpu_fp2_is_zero(&P->x) | gpu_fp2_is_zero(&P->z);
}

__device__ __noinline__ void gpu_select_point(gec_point_t *Q, const gec_point_t *P1, const gec_point_t *P2, const uint64_t option) {
  gpu_fp2_select(&Q->x, &P1->x, &P2->x, (uint32_t)option);
  gpu_fp2_select(&Q->z, &P1->z, &P2->z, (uint32_t)option);
}

__device__ __noinline__ void gpu_cswap_points(gec_point_t *P, gec_point_t *Q, const uint64_t option) {
  gpu_fp2_cswap(&P->x, &Q->x, (uint32_t)option);
  gpu_fp2_cswap(&P->z, &Q->z, (uint32_t)option);
}

__device__ __noinline__ uint32_t gpu_ec_is_equal(const gec_point_t *P, const gec_point_t *Q) {
  gfp2_t t0, t1;
  uint32_t l_zero = gpu_ec_is_zero(P);
  uint32_t r_zero = gpu_ec_is_zero(Q);
  gpu_fp2_mul(&t0, &P->x, &Q->z);
  gpu_fp2_mul(&t1, &P->z, &Q->x);
  uint32_t lr_equal = gpu_fp2_is_equal(&t0, &t1);
  /* Must return exactly 0 / 0xFFFFFFFF: callers use ~ec_is_equal(). */
  return (l_zero & r_zero) | (~l_zero & ~r_zero & lr_equal);
}

__device__ __noinline__ void gpu_xDBL(gec_point_t *Q, const gec_point_t *P, const gec_point_t *AC) {
  gfp2_t t0, t1, t2, t3;
  gpu_fp2_add(&t0, &P->x, &P->z);
  gpu_fp2_sqr(&t0, &t0);
  gpu_fp2_sub(&t1, &P->x, &P->z);
  gpu_fp2_sqr(&t1, &t1);
  gpu_fp2_sub(&t2, &t0, &t1);
  gpu_fp2_add(&t3, &AC->z, &AC->z);
  gpu_fp2_mul(&t1, &t1, &t3);
  gpu_fp2_add(&t1, &t1, &t1);
  gpu_fp2_mul(&Q->x, &t0, &t1);
  gpu_fp2_add(&t0, &t3, &AC->x);
  gpu_fp2_mul(&t0, &t0, &t2);
  gpu_fp2_add(&t0, &t0, &t1);
  gpu_fp2_mul(&Q->z, &t0, &t2);
}

__device__ __noinline__ void gpu_xDBL_A24(gec_point_t *Q, const gec_point_t *P, const gec_point_t *A24, const bool A24_normalized) {
  gfp2_t t0, t1, t2;
  gpu_fp2_add(&t0, &P->x, &P->z);
  gpu_fp2_sqr(&t0, &t0);
  gpu_fp2_sub(&t1, &P->x, &P->z);
  gpu_fp2_sqr(&t1, &t1);
  gpu_fp2_sub(&t2, &t0, &t1);
  if (!A24_normalized) gpu_fp2_mul(&t1, &t1, &A24->z);
  gpu_fp2_mul(&Q->x, &t0, &t1);
  gpu_fp2_mul(&t0, &t2, &A24->x);
  gpu_fp2_add(&t0, &t0, &t1);
  gpu_fp2_mul(&Q->z, &t0, &t2);
}

__device__ __noinline__ void gpu_xDBL_E0(gec_point_t *Q, const gec_point_t *P) {
  gfp2_t t0, t1, t2;
  gpu_fp2_add(&t0, &P->x, &P->z);
  gpu_fp2_sqr(&t0, &t0);
  gpu_fp2_sub(&t1, &P->x, &P->z);
  gpu_fp2_sqr(&t1, &t1);
  gpu_fp2_sub(&t2, &t0, &t1);
  gpu_fp2_add(&t1, &t1, &t1);
  gpu_fp2_mul(&Q->x, &t0, &t1);
  gpu_fp2_add(&Q->z, &t1, &t2);
  gpu_fp2_mul(&Q->z, &Q->z, &t2);
}

__device__ __noinline__ void gpu_xADD(gec_point_t *R, const gec_point_t *P, const gec_point_t *Q, const gec_point_t *PQ) {
  gfp2_t t0, t1, t2, t3;
  gpu_fp2_add(&t0, &P->x, &P->z);
  gpu_fp2_sub(&t1, &P->x, &P->z);
  gpu_fp2_add(&t2, &Q->x, &Q->z);
  gpu_fp2_sub(&t3, &Q->x, &Q->z);
  gpu_fp2_mul(&t0, &t0, &t3);
  gpu_fp2_mul(&t1, &t1, &t2);
  gpu_fp2_add(&t2, &t0, &t1);
  gpu_fp2_sub(&t3, &t0, &t1);
  gpu_fp2_sqr(&t2, &t2);
  gpu_fp2_sqr(&t3, &t3);
  gpu_fp2_mul(&t2, &PQ->z, &t2);
  gpu_fp2_mul(&R->z, &PQ->x, &t3);
  gpu_fp2_copy(&R->x, &t2);
}

__device__ __noinline__ void gpu_xDBLADD(gec_point_t *R, gec_point_t *S, const gec_point_t *P, const gec_point_t *Q, const gec_point_t *PQ, const gec_point_t *A24, const bool A24_normalized) {
  gfp2_t t0, t1, t2;
  gpu_fp2_add(&t0, &P->x, &P->z);
  gpu_fp2_sub(&t1, &P->x, &P->z);
  gpu_fp2_sqr(&R->x, &t0);
  gpu_fp2_sub(&t2, &Q->x, &Q->z);
  gpu_fp2_add(&S->x, &Q->x, &Q->z);
  gpu_fp2_mul(&t0, &t0, &t2);
  gpu_fp2_sqr(&R->z, &t1);
  gpu_fp2_mul(&t1, &t1, &S->x);
  gpu_fp2_sub(&t2, &R->x, &R->z);
  if (!A24_normalized) gpu_fp2_mul(&R->z, &R->z, &A24->z);
  gpu_fp2_mul(&R->x, &R->x, &R->z);
  gpu_fp2_mul(&S->x, &A24->x, &t2);
  gpu_fp2_sub(&S->z, &t0, &t1);
  gpu_fp2_add(&R->z, &R->z, &S->x);
  gpu_fp2_add(&S->x, &t0, &t1);
  gpu_fp2_mul(&R->z, &R->z, &t2);
  gpu_fp2_sqr(&S->z, &S->z);
  gpu_fp2_sqr(&S->x, &S->x);
  gpu_fp2_mul(&S->z, &S->z, &PQ->x);
  gpu_fp2_mul(&S->x, &S->x, &PQ->z);
}

__device__ __noinline__ uint32_t gpu_ec_is_two_torsion(const gec_point_t *P, const gec_curve_t *E) {
  if (gpu_ec_is_zero(P)) return 0;
  uint32_t x_is_zero, tmp_is_zero;
  gfp2_t t0, t1, t2;
  gpu_fp2_add(&t0, &P->x, &P->z);
  gpu_fp2_sqr(&t0, &t0);
  gpu_fp2_sub(&t1, &P->x, &P->z);
  gpu_fp2_sqr(&t1, &t1);
  gpu_fp2_sub(&t2, &t0, &t1);
  gpu_fp2_add(&t1, &t0, &t1);
  gpu_fp2_mul(&t2, &t2, &E->A);
  gpu_fp2_mul(&t1, &t1, &E->C);
  gpu_fp2_add(&t1, &t1, &t1);
  gpu_fp2_add(&t0, &t1, &t2);
  x_is_zero = gpu_fp2_is_zero(&P->x);
  tmp_is_zero = gpu_fp2_is_zero(&t0);
  return x_is_zero | tmp_is_zero;
}

__device__ __noinline__ uint32_t gpu_ec_is_four_torsion(const gec_point_t *P, const gec_curve_t *E) {
  gec_point_t test;
  gpu_xDBL_A24(&test, P, &E->A24, E->is_A24_computed_and_normalized);
  return gpu_ec_is_two_torsion(&test, E);
}

__device__ __noinline__ uint32_t gpu_ec_is_basis_four_torsion(const gec_basis_t *B, const gec_curve_t *E) {
  gec_point_t P2, Q2;
  gpu_xDBL_A24(&P2, &B->P, &E->A24, E->is_A24_computed_and_normalized);
  gpu_xDBL_A24(&Q2, &B->Q, &E->A24, E->is_A24_computed_and_normalized);
  return (gpu_ec_is_two_torsion(&P2, E) & gpu_ec_is_two_torsion(&Q2, E) & ~gpu_ec_is_equal(&P2, &Q2));
}

__device__ __noinline__ void gpu_AC_to_A24(gec_point_t *A24, const gec_curve_t *E) {
  if (E->is_A24_computed_and_normalized) {
    gpu_copy_point(A24, &E->A24);
    return;
  }
  gpu_fp2_add(&A24->z, &E->C, &E->C);
  gpu_fp2_add(&A24->x, &E->A, &A24->z);
  gpu_fp2_add(&A24->z, &A24->z, &A24->z);
}

__device__ __noinline__ void gpu_A24_to_AC(gec_curve_t *E, const gec_point_t *A24) {
  gpu_fp2_add(&E->A, &A24->x, &A24->x);
  gpu_fp2_sub(&E->A, &E->A, &A24->z);
  gpu_fp2_add(&E->A, &E->A, &E->A);
  gpu_fp2_copy(&E->C, &A24->z);
}

__device__ __noinline__ void gpu_ec_normalize_curve(gec_curve_t *E) {
  gpu_fp2_inv(&E->C);
  gpu_fp2_mul(&E->A, &E->A, &E->C);
  gpu_fp2_set_one(&E->C);
}

__device__ __noinline__ void gpu_ec_normalize_curve_2(gec_curve_t *E1, gec_curve_t *E2) {
  gfp2_t inverses[2];
  gpu_fp2_copy(&inverses[0], &E1->C);
  gpu_fp2_copy(&inverses[1], &E2->C);
  gpu_fp2_batched_inv(inverses, 2);
  gpu_fp2_mul(&E1->A, &E1->A, &inverses[0]);
  gpu_fp2_mul(&E2->A, &E2->A, &inverses[1]);
  gpu_fp2_set_one(&E1->C);
  gpu_fp2_set_one(&E2->C);
}

__device__ __noinline__ void gpu_ec_normalize_curve_and_A24(gec_curve_t *E) {
  if (!gpu_fp2_is_one(&E->C)) {
    gpu_ec_normalize_curve(E);
  }
  if (!E->is_A24_computed_and_normalized) {
    gpu_fp2_add_one(&E->A24.x, &E->A);
    gpu_fp2_add_one(&E->A24.x, &E->A24.x);
    gpu_fp_copy(E->A24.x.im, E->A.im);
    gpu_fp2_half(&E->A24.x, &E->A24.x);
    gpu_fp2_half(&E->A24.x, &E->A24.x);
    gpu_fp2_set_one(&E->A24.z);
    E->is_A24_computed_and_normalized = true;
  }
}

__device__ __noinline__ void gpu_ec_normalize_curve_and_A24_2(gec_curve_t *E1, gec_curve_t *E2) {
  if (!gpu_fp2_is_one(&E1->C) && !gpu_fp2_is_one(&E2->C)) {
    gpu_ec_normalize_curve_2(E1, E2);
  } else {
    if (!gpu_fp2_is_one(&E1->C)) {
      gpu_ec_normalize_curve(E1);
    }
    if (!gpu_fp2_is_one(&E2->C)) {
      gpu_ec_normalize_curve(E2);
    }
  }
  if (!E1->is_A24_computed_and_normalized) {
    gpu_fp2_add_one(&E1->A24.x, &E1->A);
    gpu_fp2_add_one(&E1->A24.x, &E1->A24.x);
    gpu_fp_copy(E1->A24.x.im, E1->A.im);
    gpu_fp2_half(&E1->A24.x, &E1->A24.x);
    gpu_fp2_half(&E1->A24.x, &E1->A24.x);
    gpu_fp2_set_one(&E1->A24.z);
    E1->is_A24_computed_and_normalized = true;
  }
  if (!E2->is_A24_computed_and_normalized) {
    gpu_fp2_add_one(&E2->A24.x, &E2->A);
    gpu_fp2_add_one(&E2->A24.x, &E2->A24.x);
    gpu_fp_copy(E2->A24.x.im, E2->A.im);
    gpu_fp2_half(&E2->A24.x, &E2->A24.x);
    gpu_fp2_half(&E2->A24.x, &E2->A24.x);
    gpu_fp2_set_one(&E2->A24.z);
    E2->is_A24_computed_and_normalized = true;
  }
}

__device__ __noinline__ void gpu_ec_dbl(gec_point_t *res, const gec_point_t *P, const gec_curve_t *curve) {
  if (curve->is_A24_computed_and_normalized) {
    gpu_xDBL_A24(res, P, &curve->A24, true);
  } else {
    gpu_xDBL(res, P, (const gec_point_t *)curve);
  }
}

__device__ __noinline__ void gpu_ec_dbl_iter(gec_point_t *res, int n, const gec_point_t *P, gec_curve_t *curve) {
  if (n == 0) {
    gpu_copy_point(res, P);
  } else {
    if (n > 50) {
      gpu_ec_normalize_curve_and_A24(curve);
    }
    if (curve->is_A24_computed_and_normalized) {
      gpu_xDBL_A24(res, P, &curve->A24, true);
      for (int i = 0; i < n - 1; i++) {
        gpu_xDBL_A24(res, res, &curve->A24, true);
      }
    } else {
      gpu_xDBL(res, P, (const gec_point_t *)curve);
      for (int i = 0; i < n - 1; i++) {
        gpu_xDBL(res, res, (const gec_point_t *)curve);
      }
    }
  }
}

__device__ __noinline__ void gpu_ec_dbl_iter_2(gec_point_t *res1, int n1, const gec_point_t *P1, gec_curve_t *curve1, gec_point_t *res2, int n2, const gec_point_t *P2, gec_curve_t *curve2) {
  if (n1 == 0 && n2 == 0) {
    gpu_copy_point(res1, P1);
    gpu_copy_point(res2, P2);
  } else {
    gpu_ec_normalize_curve_and_A24_2(curve1, curve2);
    if (n1 != 0) {
      if (curve1->is_A24_computed_and_normalized) {
        gpu_xDBL_A24(res1, P1, &curve1->A24, true);
        for (int i = 0; i < n1 - 1; i++) {
          gpu_xDBL_A24(res1, res1, &curve1->A24, true);
        }
      } else {
        gpu_xDBL(res1, P1, (const gec_point_t *)curve1);
        for (int i = 0; i < n1 - 1; i++) {
          gpu_xDBL(res1, res1, (const gec_point_t *)curve1);
        }
      }
    } else gpu_copy_point(res1, P1);
    if (n2 != 0) {
      if (curve2->is_A24_computed_and_normalized) {
        gpu_xDBL_A24(res2, P2, &curve2->A24, true);
        for (int i = 0; i < n2 - 1; i++) {
          gpu_xDBL_A24(res2, res2, &curve2->A24, true);
        }
      } else {
        gpu_xDBL(res2, P2, (const gec_point_t *)curve2);
        for (int i = 0; i < n2 - 1; i++) {
          gpu_xDBL(res2, res2, (const gec_point_t *)curve2);
        }
      }
    } else gpu_copy_point(res2, P2);
  }
}

__device__ __noinline__ void gpu_ec_dbl_iter_basis_2(gec_basis_t *res1, int n1, const gec_basis_t *B1, gec_curve_t *curve1, gec_basis_t *res2, int n2, const gec_basis_t *B2, gec_curve_t *curve2) {
  gpu_ec_dbl_iter_2(&res1->P, n1, &B1->P, curve1, &res2->P, n2, &B2->P, curve2);
  gpu_ec_dbl_iter_2(&res1->Q, n1, &B1->Q, curve1, &res2->Q, n2, &B2->Q, curve2);
  gpu_ec_dbl_iter_2(&res1->PmQ, n1, &B1->PmQ, curve1, &res2->PmQ, n2, &B2->PmQ, curve2);
}

__device__ __noinline__ void gpu_xMUL(gec_point_t *Q, const gec_point_t *P, const uint64_t *k, const int kbits, const gec_curve_t *curve) {
  gec_point_t R0, R1, A24;
  uint64_t mask;
  unsigned int bit, prevbit = 0, swap;
  if (!curve->is_A24_computed_and_normalized) {
    gpu_fp2_add(&A24.x, &curve->C, &curve->C);
    gpu_fp2_add(&A24.z, &A24.x, &A24.x);
    gpu_fp2_add(&A24.x, &A24.x, &curve->A);
  } else {
    gpu_fp2_copy(&A24.x, &curve->A24.x);
    gpu_fp2_copy(&A24.z, &curve->A24.z);
  }
  gpu_ec_point_init(&R0);
  gpu_fp2_copy(&R1.x, &P->x);
  gpu_fp2_copy(&R1.z, &P->z);
  for (int i = kbits - 1; i >= 0; i--) {
    bit = (unsigned int)((k[i >> GPU_LOG2RADIX] >> (i & (GPU_RADIX - 1))) & 1);
    swap = bit ^ prevbit;
    prevbit = bit;
    mask = 0 - (uint64_t)swap;
    gpu_cswap_points(&R0, &R1, mask);
    gpu_xDBLADD(&R0, &R1, &R0, &R1, P, &A24, true);
  }
  swap = 0 ^ prevbit;
  mask = 0 - (uint64_t)swap;
  gpu_cswap_points(&R0, &R1, mask);
  gpu_fp2_copy(&Q->x, &R0.x);
  gpu_fp2_copy(&Q->z, &R0.z);
}

__device__ __noinline__ void gpu_ec_mul(gec_point_t *res, const uint64_t *scalar, const int kbits, const gec_point_t *P, gec_curve_t *curve) {
  if (kbits > 50) {
    gpu_ec_normalize_curve_and_A24(curve);
  }
  gpu_xMUL(res, P, scalar, kbits, curve);
}

__device__ __noinline__ int gpu_xDBLMUL(gec_point_t *S, const gec_point_t *P, const uint64_t *k, const gec_point_t *Q, const uint64_t *l, const gec_point_t *PQ, const int kbits, const gec_curve_t *curve) {
  int i, A_is_zero;
  uint64_t evens, mevens, bitk0, bitl0, maskk, maskl, temp, bs1_ip1, bs2_ip1, bs1_i, bs2_i, h;
  uint64_t sigma[2] = { 0 }, pre_sigma = 0;
  uint64_t k_t[GPU_NWORDS_ORDER], l_t[GPU_NWORDS_ORDER], one[GPU_NWORDS_ORDER] = { 0 };
  uint64_t r[2 * GPU_MAX_BISCALAR_BITS] = { 0 };
  gec_point_t DIFF1a, DIFF1b, DIFF2a, DIFF2b, R[3] = { 0 }, T[3];
  if (kbits > GPU_MAX_BISCALAR_BITS) return 0;
  if (gpu_ec_has_zero_coordinate(P) | gpu_ec_has_zero_coordinate(Q) | gpu_ec_has_zero_coordinate(PQ)) return 0;
  bitk0 = (k[0] & 1);
  bitl0 = (l[0] & 1);
  maskk = 0 - bitk0;
  maskl = 0 - bitl0;
  sigma[0] = (bitk0 ^ 1);
  sigma[1] = (bitl0 ^ 1);
  evens = sigma[0] + sigma[1];
  mevens = 0 - (evens & 1);
  sigma[0] = (sigma[0] & mevens);
  sigma[1] = (sigma[1] & mevens) | (1 & ~mevens);
  one[0] = 1;
  gpu_mp_sub(k_t, k, one, GPU_NWORDS_ORDER);
  gpu_mp_sub(l_t, l, one, GPU_NWORDS_ORDER);
  gpu_select_ct(k_t, k_t, k, maskk, GPU_NWORDS_ORDER);
  gpu_select_ct(l_t, l_t, l, maskl, GPU_NWORDS_ORDER);
  for (i = 0; i < kbits; i++) {
    maskk = 0 - (sigma[0] ^ pre_sigma);
    gpu_swap_ct(k_t, l_t, maskk, GPU_NWORDS_ORDER);
    if (i == kbits - 1) {
      bs1_ip1 = 0;
      bs2_ip1 = 0;
    } else {
      bs1_ip1 = gpu_mp_shiftr(k_t, 1, GPU_NWORDS_ORDER);
      bs2_ip1 = gpu_mp_shiftr(l_t, 1, GPU_NWORDS_ORDER);
    }
    bs1_i = k_t[0] & 1;
    bs2_i = l_t[0] & 1;
    r[2 * i] = bs1_i ^ bs1_ip1;
    r[2 * i + 1] = bs2_i ^ bs2_ip1;
    pre_sigma = sigma[0];
    maskk = 0 - r[2 * i + 1];
    gpu_select_ct(&temp, &sigma[0], &sigma[1], maskk, 1);
    gpu_select_ct(&sigma[1], &sigma[1], &sigma[0], maskk, 1);
    sigma[0] = temp;
  }
  gpu_ec_point_init(&R[0]);
  maskk = 0 - sigma[0];
  gpu_select_point(&R[1], P, Q, maskk);
  gpu_select_point(&R[2], Q, P, maskk);
  gpu_fp2_copy(&DIFF1a.x, &R[1].x);
  gpu_fp2_copy(&DIFF1a.z, &R[1].z);
  gpu_fp2_copy(&DIFF1b.x, &R[2].x);
  gpu_fp2_copy(&DIFF1b.z, &R[2].z);
  gpu_xADD(&R[2], &R[1], &R[2], PQ);
  if (gpu_ec_has_zero_coordinate(&R[2])) return 0;
  gpu_fp2_copy(&DIFF2a.x, &R[2].x);
  gpu_fp2_copy(&DIFF2a.z, &R[2].z);
  gpu_fp2_copy(&DIFF2b.x, &PQ->x);
  gpu_fp2_copy(&DIFF2b.z, &PQ->z);
  A_is_zero = gpu_fp2_is_zero(&curve->A);
  for (i = kbits - 1; i >= 0; i--) {
    h = r[2 * i] + r[2 * i + 1];
    maskk = 0 - (h & 1);
    gpu_select_point(&T[0], &R[0], &R[1], maskk);
    maskk = 0 - (h >> 1);
    gpu_select_point(&T[0], &T[0], &R[2], maskk);
    if (A_is_zero) {
      gpu_xDBL_E0(&T[0], &T[0]);
    } else {
      gpu_xDBL_A24(&T[0], &T[0], &curve->A24, true);
    }
    maskk = 0 - r[2 * i + 1];
    gpu_select_point(&T[1], &R[0], &R[1], maskk);
    gpu_select_point(&T[2], &R[1], &R[2], maskk);
    gpu_cswap_points(&DIFF1a, &DIFF1b, maskk);
    gpu_xADD(&T[1], &T[1], &T[2], &DIFF1a);
    gpu_xADD(&T[2], &R[0], &R[2], &DIFF2a);
    maskk = 0 - (h & 1);
    gpu_cswap_points(&DIFF2a, &DIFF2b, maskk);
    gpu_copy_point(&R[0], &T[0]);
    gpu_copy_point(&R[1], &T[1]);
    gpu_copy_point(&R[2], &T[2]);
  }
  gpu_select_point(S, &R[0], &R[1], mevens);
  maskk = 0 - (bitk0 & bitl0);
  gpu_select_point(S, S, &R[2], maskk);
  return 1;
}

__device__ __noinline__ int gpu_ec_biscalar_mul(gec_point_t *res, const uint64_t *scalarP, const uint64_t *scalarQ, const int kbits, const gec_basis_t *PQ, const gec_curve_t *curve) {
  if (gpu_fp2_is_zero(&PQ->PmQ.z)) return 0;
  if (kbits == 1) {
    if (!gpu_ec_is_two_torsion(&PQ->P, curve) || !gpu_ec_is_two_torsion(&PQ->Q, curve) || !gpu_ec_is_two_torsion(&PQ->PmQ, curve)) return 0;
    uint64_t bP, bQ;
    bP = (scalarP[0] & 1);
    bQ = (scalarQ[0] & 1);
    if (bP == 0 && bQ == 0) gpu_ec_point_init(res);
    else if (bP == 1 && bQ == 0) gpu_copy_point(res, &PQ->P);
    else if (bP == 0 && bQ == 1) gpu_copy_point(res, &PQ->Q);
    else if (bP == 1 && bQ == 1) gpu_copy_point(res, &PQ->PmQ);
    else return 0;
    return 1;
  } else {
    gec_curve_t E;
    gpu_copy_curve(&E, curve);
    if (!gpu_fp2_is_zero(&curve->A)) {
      gpu_ec_normalize_curve_and_A24(&E);
    }
    return gpu_xDBLMUL(res, &PQ->P, scalarP, &PQ->Q, scalarQ, &PQ->PmQ, kbits, (const gec_curve_t *)&E);
  }
}

__device__ __noinline__ int gpu_ec_ladder3pt(gec_point_t *R, const uint64_t *m, const gec_point_t *P, const gec_point_t *Q, const gec_point_t *PQ, const gec_curve_t *E) {
  if (!gpu_fp2_is_one(&E->A24.z)) {
    return 0;
  }
  if (gpu_ec_has_zero_coordinate(PQ)) {
    return 0;
  }
  gec_point_t X0, X1, X2;
  gpu_copy_point(&X0, Q);
  gpu_copy_point(&X1, P);
  gpu_copy_point(&X2, PQ);
  int i, j;
  uint64_t t;
  for (i = 0; i < GPU_NWORDS_ORDER; i++) {
    t = 1;
    for (j = 0; j < GPU_RADIX; j++) {
      gpu_cswap_points(&X1, &X2, (uint64_t)-((t & m[i]) == 0));
      gpu_xDBLADD(&X0, &X1, &X0, &X1, &X2, &E->A24, true);
      gpu_cswap_points(&X1, &X2, (uint64_t)-((t & m[i]) == 0));
      t <<= 1;
    }
  }
  gpu_copy_point(R, &X1);
  return 1;
}

__device__ __noinline__ void gpu_clear_cofactor_for_maximal_even_order(gec_point_t *P, gec_curve_t *curve, int f) {
  uint64_t p_cofactor = GPU_P_COFACTOR_2F; // = 5
  uint64_t cof[GPU_NWORDS_ORDER];
  cof[0] = p_cofactor;
  for (int i = 1; i < GPU_NWORDS_ORDER; i++) cof[i] = 0;
  gpu_ec_mul(P, cof, GPU_P_COFACTOR_FOR_2F_BITLENGTH, P, curve);
  for (int i = 0; i < GPU_TORSION_EVEN_POWER - f; i++) {
    gpu_xDBL_A24(P, P, &curve->A24, curve->is_A24_computed_and_normalized);
  }
}

__device__ __noinline__ void gpu_difference_point(gec_point_t *PQ, const gec_point_t *P, const gec_point_t *Q, const gec_curve_t *curve) {
  gfp2_t Bxx, Bxz, Bzz, t0, t1;
  gpu_fp2_mul(&t0, &P->x, &Q->x);
  gpu_fp2_mul(&t1, &P->z, &Q->z);
  gpu_fp2_sub(&Bxx, &t0, &t1);
  gpu_fp2_sqr(&Bxx, &Bxx);
  gpu_fp2_mul(&Bxx, &Bxx, &curve->C);
  gpu_fp2_add(&Bxz, &t0, &t1);
  gpu_fp2_mul(&t0, &P->x, &Q->z);
  gpu_fp2_mul(&t1, &P->z, &Q->x);
  gpu_fp2_add(&Bzz, &t0, &t1);
  gpu_fp2_mul(&Bxz, &Bxz, &Bzz);
  gpu_fp2_sub(&Bzz, &t0, &t1);
  gpu_fp2_sqr(&Bzz, &Bzz);
  gpu_fp2_mul(&Bzz, &Bzz, &curve->C);
  gpu_fp2_mul(&Bxz, &Bxz, &curve->C);
  gpu_fp2_mul(&t0, &t0, &t1);
  gpu_fp2_mul(&t0, &t0, &curve->A);
  gpu_fp2_add(&t0, &t0, &t0);
  gpu_fp2_add(&Bxz, &Bxz, &t0);
  gpu_fp_copy(t0.re, curve->C.re);
  gpu_fp_neg(t0.im, curve->C.im);
  gpu_fp2_sqr(&t0, &t0);
  gpu_fp2_mul(&t0, &t0, &curve->C);
  gpu_fp_copy(t1.re, P->z.re);
  gpu_fp_neg(t1.im, P->z.im);
  gpu_fp2_sqr(&t1, &t1);
  gpu_fp2_mul(&t0, &t0, &t1);
  gpu_fp_copy(t1.re, Q->z.re);
  gpu_fp_neg(t1.im, Q->z.im);
  gpu_fp2_sqr(&t1, &t1);
  gpu_fp2_mul(&t0, &t0, &t1);
  gpu_fp2_mul(&Bxx, &Bxx, &t0);
  gpu_fp2_mul(&Bxz, &Bxz, &t0);
  gpu_fp2_mul(&Bzz, &Bzz, &t0);
  gpu_fp2_sqr(&t0, &Bxz);
  gpu_fp2_mul(&t1, &Bxx, &Bzz);
  gpu_fp2_sub(&t0, &t0, &t1);
  gpu_fp2_sqrt(&t0);
  gpu_fp2_add(&PQ->x, &Bxz, &t0);
  gpu_fp2_copy(&PQ->z, &Bzz);
}

__device__ __noinline__ void gpu_ec_basis_E0_2f(gec_basis_t *PQ2, gec_curve_t *curve, int f) {
  gec_point_t P, Q;
  gpu_fp2_copy(&P.x, &gpu_BASIS_E0_PX);
  gpu_fp2_copy(&Q.x, &gpu_BASIS_E0_QX);
  gpu_fp2_set_one(&P.z);
  gpu_fp2_set_one(&Q.z);
  for (int i = 0; i < GPU_TORSION_EVEN_POWER - f; i++) {
    gpu_xDBL_E0(&P, &P);
    gpu_xDBL_E0(&Q, &Q);
  }
  gpu_copy_point(&PQ2->P, &P);
  gpu_copy_point(&PQ2->Q, &Q);
  gpu_difference_point(&PQ2->PmQ, &P, &Q, curve);
}

__device__ __noinline__ uint32_t gpu_is_on_curve(const gfp2_t *x, const gec_curve_t *curve) {
  gfp2_t t0;
  gpu_fp2_add(&t0, x, &curve->A);
  gpu_fp2_mul(&t0, &t0, x);
  gpu_fp2_add_one(&t0, &t0);
  gpu_fp2_mul(&t0, &t0, x);
  return gpu_fp2_is_square(&t0);
}

/* Bounded, fail-closed mirror of find_nA_x_coord (ec.h). The previous
 * version incremented a uint8_t counter without a cap: on an adversarial
 * curve it wrapped around and looped forever inside the kernel. */
__device__ int gpu_find_nA_x_coord(gfp2_t *x, gec_curve_t *curve, const uint8_t start, uint8_t *hint_out) {
  uint16_t n = start;
  if (n == 1) {
    gpu_fp2_copy(x, &curve->A);
  } else {
    gpu_fp2_mul_small(x, &curve->A, (uint32_t)n);
  }
  while (!gpu_is_on_curve(x, curve) && n < 4096) {
    gpu_fp2_add(x, x, &curve->A);
    n++;
  }
  if (!gpu_is_on_curve(x, curve)) return 0;
  *hint_out = n < 128 ? (uint8_t)n : 0;
  return 1;
}

__device__ int gpu_find_nqr_factor(gfp2_t *x, gec_curve_t *curve, const uint8_t start, uint8_t *hint_out) {
  uint32_t found = 0;
  uint16_t n = start;
  bool qr_b = 1;
  uint64_t b[5], tmp[5];
  gfp2_t z, t0, t1;
  /* Mirror of find_nqr_factor (ec.h): n grows monotonically and the search
   * fails closed at the cap instead of spinning (or wrapping) forever. */
  while (!found && n <= 4096) {
    while (qr_b && n <= 4096) {
      gpu_fp_set_small(tmp, (uint32_t)n * n + 1);
      qr_b = (bool)gpu_fp_is_square(tmp);
      n++;
    }
    if (n > 4096) break;
    gpu_fp_set_small(b, (uint32_t)n - 1);
    gpu_fp2_set_zero(&t0);
    gpu_fp2_set_one(&z);
    gpu_fp_copy(z.im, b);
    gpu_fp_copy(t0.im, b);
    gpu_fp2_sqr(&t1, &curve->A);
    gpu_fp2_mul(&t0, &t0, &t1);
    gpu_fp2_sqr(&t1, &z);
    gpu_fp2_sub(&t0, &t0, &t1);
    found = !gpu_fp2_is_square(&t0);
    qr_b = 1;
  }
  if (!found) return 0;
  gpu_fp2_copy(x, &z);
  gpu_fp2_inv(x);
  gpu_fp2_mul(x, x, &curve->A);
  gpu_fp2_neg(x, x);
  *hint_out = n <= 128 ? (uint8_t)(n - 1) : 0;
  return 1;
}

__device__ __noinline__ int gpu_ec_curve_to_basis_2f_from_hint(gec_basis_t *PQ2, gec_curve_t *curve, int f, const uint8_t hint) {
  if (gpu_fp2_is_zero(&curve->A)) {
    gpu_ec_basis_E0_2f(PQ2, curve, f);
    return 1;
  }
  bool hint_A = hint & 1;
  uint8_t hint_P = hint >> 1;
  gec_point_t P, Q;
  if (!hint_P) {
    uint8_t search_hint = 0;
    if (!hint_A) {
      /* Mirror of ec.h: a square A with a non-square hint is tampered input. */
      if (gpu_fp2_is_square(&curve->A)) return 0;
      if (!gpu_find_nA_x_coord(&P.x, curve, 128, &search_hint)) return 0;
    } else {
      if (!gpu_find_nqr_factor(&P.x, curve, 128, &search_hint)) return 0;
    }
  } else {
    if (!hint_A) {
      gpu_fp2_mul_small(&P.x, &curve->A, hint_P);
    } else {
      gpu_fp_set_one(P.x.re);
      gpu_fp_set_small(P.x.im, hint_P);
      gpu_fp2_inv(&P.x);
      gpu_fp2_mul(&P.x, &P.x, &curve->A);
      gpu_fp2_neg(&P.x, &P.x);
    }
  }
  gpu_fp2_set_one(&P.z);
  gpu_fp2_add(&Q.x, &curve->A, &P.x);
  gpu_fp2_neg(&Q.x, &Q.x);
  gpu_fp2_set_one(&Q.z);
  gpu_clear_cofactor_for_maximal_even_order(&P, curve, f);
  gpu_clear_cofactor_for_maximal_even_order(&Q, curve, f);
  gpu_difference_point(&PQ2->Q, &P, &Q, curve);
  gpu_copy_point(&PQ2->P, &P);
  gpu_copy_point(&PQ2->PmQ, &Q);
  return 1;
}

__device__ __noinline__ void gpu_xisog_2_singular(gec_kps2_t *kps, gec_point_t *B24, gec_point_t A24) {
  gfp2_t t0, four;
  gpu_fp2_set_small(&four, 4);
  gpu_fp2_add(&t0, &A24.x, &A24.x);
  gpu_fp2_sub(&t0, &t0, &A24.z);
  gpu_fp2_add(&t0, &t0, &t0);
  gpu_fp2_inv(&A24.z);
  gpu_fp2_mul(&t0, &t0, &A24.z);
  gpu_fp2_copy(&kps->K.x, &t0);
  gpu_fp2_add(&B24->x, &t0, &t0);
  gpu_fp2_sqr(&t0, &t0);
  gpu_fp2_sub(&t0, &t0, &four);
  gpu_fp2_sqrt(&t0);
  gpu_fp2_neg(&kps->K.z, &t0);
  gpu_fp2_add(&B24->z, &t0, &t0);
  gpu_fp2_add(&B24->x, &B24->x, &B24->z);
  gpu_fp2_add(&B24->z, &B24->z, &B24->z);
}

__device__ __noinline__ void gpu_xeval_2_singular(gec_point_t *R, const gec_point_t *Q, const int lenQ, const gec_kps2_t *kps) {
  gfp2_t t0, t1;
  for (int i = 0; i < lenQ; i++) {
    gpu_fp2_mul(&t0, &Q[i].x, &Q[i].z);
    gpu_fp2_mul(&t1, &kps->K.x, &Q[i].z);
    gpu_fp2_add(&t1, &t1, &Q[i].x);
    gpu_fp2_mul(&t1, &t1, &Q[i].x);
    gpu_fp2_sqr(&R[i].x, &Q[i].z);
    gpu_fp2_add(&R[i].x, &R[i].x, &t1);
    gpu_fp2_mul(&R[i].z, &t0, &kps->K.z);
  }
}

__device__ __noinline__ void gpu_xisog_2(gec_kps2_t *kps, gec_point_t *B, const gec_point_t P) {
  gpu_fp2_sqr(&B->x, &P.x);
  gpu_fp2_sqr(&B->z, &P.z);
  gpu_fp2_sub(&B->x, &B->z, &B->x);
  gpu_fp2_add(&kps->K.x, &P.x, &P.z);
  gpu_fp2_sub(&kps->K.z, &P.x, &P.z);
}

__device__ __noinline__ void gpu_xeval_2(gec_point_t *R, gec_point_t *const Q, const int lenQ, const gec_kps2_t *kps) {
  gfp2_t t0, t1, t2;
  for (int j = 0; j < lenQ; j++) {
    gpu_fp2_add(&t0, &Q[j].x, &Q[j].z);
    gpu_fp2_sub(&t1, &Q[j].x, &Q[j].z);
    gpu_fp2_mul(&t2, &kps->K.x, &t1);
    gpu_fp2_mul(&t1, &kps->K.z, &t0);
    gpu_fp2_add(&t0, &t2, &t1);
    gpu_fp2_sub(&t1, &t2, &t1);
    gpu_fp2_mul(&R[j].x, &Q[j].x, &t0);
    gpu_fp2_mul(&R[j].z, &Q[j].z, &t1);
  }
}

__device__ __noinline__ void gpu_xisog_4(gec_kps4_t *kps, gec_point_t *B, const gec_point_t P) {
  gec_point_t *K = kps->K;
  gpu_fp2_sqr(&K[0].x, &P.x);
  gpu_fp2_sqr(&K[0].z, &P.z);
  gpu_fp2_add(&K[1].x, &K[0].z, &K[0].x);
  gpu_fp2_sub(&K[1].z, &K[0].z, &K[0].x);
  gpu_fp2_mul(&B->x, &K[1].x, &K[1].z);
  gpu_fp2_sqr(&B->z, &K[0].z);
  gpu_fp2_add(&K[2].x, &P.x, &P.z);
  gpu_fp2_sub(&K[1].x, &P.x, &P.z);
  gpu_fp2_add(&K[0].x, &K[0].z, &K[0].z);
  gpu_fp2_add(&K[0].x, &K[0].x, &K[0].x);
}

__device__ __noinline__ void gpu_xeval_4(gec_point_t *R, const gec_point_t *Q, const int lenQ, const gec_kps4_t *kps) {
  const gec_point_t *K = kps->K;
  gfp2_t t0, t1;
  for (int i = 0; i < lenQ; i++) {
    gpu_fp2_add(&t0, &Q[i].x, &Q[i].z);
    gpu_fp2_sub(&t1, &Q[i].x, &Q[i].z);
    gpu_fp2_mul(&(R[i].x), &t0, &K[1].x);
    gpu_fp2_mul(&(R[i].z), &t1, &K[2].x);
    gpu_fp2_mul(&t0, &t0, &t1);
    gpu_fp2_mul(&t0, &t0, &K[0].x);
    gpu_fp2_add(&t1, &(R[i].x), &(R[i].z));
    gpu_fp2_sub(&(R[i].z), &(R[i].x), &(R[i].z));
    gpu_fp2_sqr(&t1, &t1);
    gpu_fp2_sqr(&(R[i].z), &(R[i].z));
    gpu_fp2_add(&(R[i].x), &t0, &t1);
    gpu_fp2_sub(&t0, &t0, &(R[i].z));
    gpu_fp2_mul(&(R[i].x), &(R[i].x), &t1);
    gpu_fp2_mul(&(R[i].z), &(R[i].z), &t0);
  }
}

__device__ __noinline__ uint32_t gpu_ec_eval_small_chain(gec_curve_t *curve, const gec_point_t *kernel, int len, gec_point_t *points, unsigned len_points, bool special) {
  gec_point_t A24;
  gpu_AC_to_A24(&A24, curve);
  gec_kps2_t kps;
  gec_point_t small_K, big_K;
  gpu_copy_point(&big_K, kernel);
  for (int i = 0; i < len; i++) {
    gpu_copy_point(&small_K, &big_K);
    for (int j = 0; j < len - i - 1; j++) {
      gpu_xDBL_A24(&small_K, &small_K, &A24, false);
    }
    if (i == 0 && !gpu_ec_is_two_torsion(&small_K, curve)) return (uint32_t)-1;
    if (gpu_fp2_is_zero(&small_K.x)) {
      if (special) {
        gec_point_t B24;
        gpu_xisog_2_singular(&kps, &B24, A24);
        gpu_xeval_2_singular(&big_K, &big_K, 1, &kps);
        gpu_xeval_2_singular(points, points, len_points, &kps);
        gpu_copy_point(&A24, &B24);
      } else {
        return (uint32_t)-1;
      }
    } else {
      gpu_xisog_2(&kps, &A24, small_K);
      gpu_xeval_2(&big_K, &big_K, 1, &kps);
      gpu_xeval_2(points, points, len_points, &kps);
    }
  }
  gpu_A24_to_AC(curve, &A24);
  curve->is_A24_computed_and_normalized = false;
  return 0;
}

__device__ __noinline__ uint32_t gpu_ec_eval_even_strategy(gec_curve_t *curve, gec_point_t *points, unsigned len_points, const gec_point_t *kernel, const int isog_len) {
  gpu_ec_normalize_curve_and_A24(curve);
  gec_point_t A24;
  gpu_copy_point(&A24, &curve->A24);
  int space = 1;
  for (int i = 1; i < isog_len; i *= 2) ++space;
  if (space > GPU_MAX_THETA_SPACE) return (uint32_t)-1;
  gec_point_t splits[GPU_MAX_THETA_SPACE];
  uint16_t todo[GPU_MAX_THETA_SPACE];
  splits[0] = *kernel;
  todo[0] = isog_len;
  int current = 0;
  for (int j = 0; j < isog_len / 2; ++j) {
    while (todo[current] != 2) {
      ++current;
      gpu_copy_point(&splits[current], &splits[current - 1]);
      unsigned num_dbls = todo[current - 1] / 4 * 2 + todo[current - 1] % 2;
      todo[current] = todo[current - 1] - num_dbls;
      while (num_dbls--) gpu_xDBL_A24(&splits[current], &splits[current], &A24, false);
    }
    if (j == 0) {
      if (!gpu_ec_is_four_torsion(&splits[current], curve)) return (uint32_t)-1;
      gec_point_t T;
      gpu_xDBL_A24(&T, &splits[current], &A24, false);
      if (gpu_fp2_is_zero(&T.x)) return (uint32_t)-1;
    }
    gec_kps4_t kps4;
    gpu_xisog_4(&kps4, &A24, splits[current]);
    gpu_xeval_4(splits, splits, current, &kps4);
    for (int i = 0; i < current; ++i) todo[i] -= 2;
    gpu_xeval_4(points, points, len_points, &kps4);
    --current;
  }
  if (isog_len % 2) {
    if (isog_len == 1 && !gpu_ec_is_two_torsion(&splits[0], curve)) return (uint32_t)-1;
    if (gpu_fp2_is_zero(&splits[0].x)) {
      return (uint32_t)-1;
    }
    gec_kps2_t kps2;
    gpu_xisog_2(&kps2, &A24, splits[0]);
    gpu_xeval_2(points, points, len_points, &kps2);
  }
  gpu_A24_to_AC(curve, &A24);
  curve->is_A24_computed_and_normalized = false;
  return 0;
}

__device__ __noinline__ uint32_t gpu_ec_eval_even(gec_curve_t *image, gec_isog_even_t *phi, gec_point_t *points, unsigned len_points) {
  gpu_copy_curve(image, &phi->curve);
  return gpu_ec_eval_even_strategy(image, points, len_points, &phi->kernel, phi->length);
}

__device__ __noinline__ void gpu_ec_j_inv_2(gfp2_t *j_inv1, const gec_curve_t *curve1, gfp2_t *j_inv2, const gec_curve_t *curve2) {
  gfp2_t t0, t1, tr1, tr2;
  gpu_fp2_sqr(&t1, &curve1->C);
  gpu_fp2_sqr(j_inv1, &curve1->A);
  gpu_fp2_add(&t0, &t1, &t1);
  gpu_fp2_sub(&t0, j_inv1, &t0);
  gpu_fp2_sub(&t0, &t0, &t1);
  gpu_fp2_sub(j_inv1, &t0, &t1);
  gpu_fp2_sqr(&t1, &t1);
  gpu_fp2_mul(j_inv1, j_inv1, &t1);
  gpu_fp2_add(&t0, &t0, &t0);
  gpu_fp2_add(&t0, &t0, &t0);
  gpu_fp2_sqr(&t1, &t0);
  gpu_fp2_mul(&t0, &t0, &t1);
  gpu_fp2_add(&t0, &t0, &t0);
  gpu_fp2_add(&tr1, &t0, &t0);

  gpu_fp2_sqr(&t1, &curve2->C);
  gpu_fp2_sqr(j_inv2, &curve2->A);
  gpu_fp2_add(&t0, &t1, &t1);
  gpu_fp2_sub(&t0, j_inv2, &t0);
  gpu_fp2_sub(&t0, &t0, &t1);
  gpu_fp2_sub(j_inv2, &t0, &t1);
  gpu_fp2_sqr(&t1, &t1);
  gpu_fp2_mul(j_inv2, j_inv2, &t1);
  gpu_fp2_add(&t0, &t0, &t0);
  gpu_fp2_add(&t0, &t0, &t0);
  gpu_fp2_sqr(&t1, &t0);
  gpu_fp2_mul(&t0, &t0, &t1);
  gpu_fp2_add(&t0, &t0, &t0);
  gpu_fp2_add(&tr2, &t0, &t0);

  gfp2_t inverses[2];
  gpu_fp2_copy(&inverses[0], j_inv1);
  gpu_fp2_copy(&inverses[1], j_inv2);
  gpu_fp2_batched_inv(inverses, 2);
  gpu_fp2_mul(j_inv1, &tr1, &inverses[0]);
  gpu_fp2_mul(j_inv2, &tr2, &inverses[1]);
}

__device__ __noinline__ int gpu_ec_curve_verify_A(const gfp2_t *A) {
  gfp2_t t;
  gpu_fp2_set_one(&t);
  gpu_fp_add(t.re, t.re, t.re);
  if (gpu_fp2_is_equal(A, &t)) return 0;
  gpu_fp_neg(t.re, t.re);
  if (gpu_fp2_is_equal(A, &t)) return 0;
  return 1;
}

__device__ __noinline__ int gpu_ec_curve_init_from_A(gec_curve_t *E, const gfp2_t *A) {
  gpu_ec_curve_init(E);
  gpu_fp2_copy(&E->A, A);
  return gpu_ec_curve_verify_A(A);
}

// ---------------------------------------------------------------------------
// Jacobian / lifting helpers (used by the theta chain)
// ---------------------------------------------------------------------------

__device__ __noinline__ uint32_t gpu_ec_recover_y(gfp2_t *y, const gfp2_t *Px, const gec_curve_t *curve) {
  gfp2_t t0;
  gpu_fp2_sqr(&t0, Px);
  gpu_fp2_mul(y, &t0, &curve->A);
  gpu_fp2_add(y, y, Px);
  gpu_fp2_mul(&t0, &t0, Px);
  gpu_fp2_add(y, y, &t0);
  return gpu_fp2_sqrt_verify(y);
}

__device__ __noinline__ uint32_t gpu_lift_basis_normalized(gjac_point_t *P, gjac_point_t *Q, gec_basis_t *B, gec_curve_t *E) {
  gpu_fp2_copy(&P->x, &B->P.x);
  gpu_fp2_copy(&Q->x, &B->Q.x);
  gpu_fp2_copy(&Q->z, &B->Q.z);
  gpu_fp2_set_one(&P->z);
  uint32_t ret = gpu_ec_recover_y(&P->y, &P->x, E);
  gfp2_t v1, v2, v3, v4;
  gpu_fp2_mul(&v1, &P->x, &Q->z);
  gpu_fp2_add(&v2, &Q->x, &v1);
  gpu_fp2_sub(&v3, &Q->x, &v1);
  gpu_fp2_sqr(&v3, &v3);
  gpu_fp2_mul(&v3, &v3, &B->PmQ.x);
  gpu_fp2_add(&v1, &E->A, &E->A);
  gpu_fp2_mul(&v1, &v1, &Q->z);
  gpu_fp2_add(&v2, &v2, &v1);
  gpu_fp2_mul(&v4, &P->x, &Q->x);
  gpu_fp2_add(&v4, &v4, &Q->z);
  gpu_fp2_mul(&v2, &v2, &v4);
  gpu_fp2_mul(&v1, &v1, &Q->z);
  gpu_fp2_sub(&v2, &v2, &v1);
  gpu_fp2_mul(&v2, &v2, &B->PmQ.z);
  gpu_fp2_sub(&Q->y, &v3, &v2);
  gpu_fp2_add(&v1, &P->y, &P->y);
  gpu_fp2_mul(&v1, &v1, &Q->z);
  gpu_fp2_mul(&v1, &v1, &B->PmQ.z);
  gpu_fp2_mul(&Q->x, &Q->x, &v1);
  gpu_fp2_mul(&Q->z, &Q->z, &v1);
  gpu_fp2_sqr(&v1, &Q->z);
  gpu_fp2_mul(&Q->y, &Q->y, &v1);
  gpu_fp2_mul(&Q->x, &Q->x, &Q->z);
  return ret;
}

__device__ __noinline__ void gpu_lift_basis_2(gresu32_2_t *res, gjac_point_t *P1, gjac_point_t *Q1, gec_basis_t *B1, gec_curve_t *E1, gjac_point_t *P2, gjac_point_t *Q2, gec_basis_t *B2, gec_curve_t *E2) {
  gfp2_t inverses[4];
  gpu_fp2_copy(&inverses[0], &B1->P.z);
  gpu_fp2_copy(&inverses[1], &E1->C);
  gpu_fp2_copy(&inverses[2], &B2->P.z);
  gpu_fp2_copy(&inverses[3], &E2->C);
  gpu_fp2_batched_inv(inverses, 4);
  gpu_fp2_set_one(&B1->P.z);
  gpu_fp2_set_one(&E1->C);
  gpu_fp2_mul(&B1->P.x, &B1->P.x, &inverses[0]);
  gpu_fp2_mul(&E1->A, &E1->A, &inverses[1]);
  gpu_fp2_set_one(&B2->P.z);
  gpu_fp2_set_one(&E2->C);
  gpu_fp2_mul(&B2->P.x, &B2->P.x, &inverses[2]);
  gpu_fp2_mul(&E2->A, &E2->A, &inverses[3]);
  res->res1 = gpu_lift_basis_normalized(P1, Q1, B1, E1);
  res->res2 = gpu_lift_basis_normalized(P2, Q2, B2, E2);
}

__device__ __noinline__ void gpu_DBL(gjac_point_t *Q, const gjac_point_t *P, const gec_curve_t *AC) {
  gfp2_t t0, t1, t2, t3;
  uint32_t flag = gpu_fp2_is_zero(&P->x) & gpu_fp2_is_zero(&P->z);
  gpu_fp2_sqr(&t0, &P->x);
  gpu_fp2_add(&t1, &t0, &t0);
  gpu_fp2_add(&t0, &t0, &t1);
  gpu_fp2_sqr(&t1, &P->z);
  gpu_fp2_mul(&t2, &P->x, &AC->A);
  gpu_fp2_add(&t2, &t2, &t2);
  gpu_fp2_add(&t2, &t1, &t2);
  gpu_fp2_mul(&t2, &t1, &t2);
  gpu_fp2_add(&t2, &t0, &t2);
  gpu_fp2_mul(&Q->z, &P->y, &P->z);
  gpu_fp2_add(&Q->z, &Q->z, &Q->z);
  gpu_fp2_sqr(&t0, &Q->z);
  gpu_fp2_mul(&t0, &t0, &AC->A);
  gpu_fp2_sqr(&t1, &P->y);
  gpu_fp2_add(&t1, &t1, &t1);
  gpu_fp2_add(&t3, &P->x, &P->x);
  gpu_fp2_mul(&t3, &t1, &t3);
  gpu_fp2_sqr(&Q->x, &t2);
  gpu_fp2_sub(&Q->x, &Q->x, &t0);
  gpu_fp2_sub(&Q->x, &Q->x, &t3);
  gpu_fp2_sub(&Q->x, &Q->x, &t3);
  gpu_fp2_sub(&Q->y, &t3, &Q->x);
  gpu_fp2_mul(&Q->y, &Q->y, &t2);
  gpu_fp2_sqr(&t1, &t1);
  gpu_fp2_sub(&Q->y, &Q->y, &t1);
  gpu_fp2_sub(&Q->y, &Q->y, &t1);
  gpu_fp2_select(&Q->x, &Q->x, &P->x, -flag);
  gpu_fp2_select(&Q->z, &Q->z, &P->z, -flag);
}

__device__ __noinline__ void gpu_jac_to_ws(gjac_point_t *Q, gfp2_t *t, gfp2_t *ao3, const gjac_point_t *P, const gec_curve_t *curve) {
  gfp2_t a;
  if (!gpu_fp2_is_zero(&curve->A)) {
    gpu_fp_div3(ao3->re, curve->A.re);
    gpu_fp_div3(ao3->im, curve->A.im);
    gpu_fp2_sqr(t, &P->z);
    gpu_fp2_mul(&Q->x, ao3, t);
    gpu_fp2_add(&Q->x, &Q->x, &P->x);
    gpu_fp2_sqr(t, t);
    gpu_fp2_mul(&a, ao3, &curve->A);
    uint64_t one[5];
    gpu_fp_set_one(one);
    gpu_fp_sub(a.re, one, a.re);
    gpu_fp_neg(a.im, a.im);
    gpu_fp2_mul(t, t, &a);
  } else {
    gpu_fp2_copy(&Q->x, &P->x);
    gpu_fp2_sqr(t, &P->z);
    gpu_fp2_sqr(t, t);
  }
  gpu_fp2_copy(&Q->y, &P->y);
  gpu_fp2_copy(&Q->z, &P->z);
}

__device__ __noinline__ void gpu_jac_from_ws(gjac_point_t *Q, const gjac_point_t *P, const gfp2_t *ao3, const gec_curve_t *curve) {
  gfp2_t t;
  if (!gpu_fp2_is_zero(&curve->A)) {
    gpu_fp2_sqr(&t, &P->z);
    gpu_fp2_mul(&t, &t, ao3);
    gpu_fp2_sub(&Q->x, &P->x, &t);
  }
  gpu_fp2_copy(&Q->y, &P->y);
  gpu_fp2_copy(&Q->z, &P->z);
}

__device__ __noinline__ void gpu_DBLW(gjac_point_t *Q, gfp2_t *u, const gjac_point_t *P, const gfp2_t *t) {
  uint32_t flag = gpu_fp2_is_zero(&P->x) & gpu_fp2_is_zero(&P->z);
  gfp2_t xx, c, cc, r, s, m;
  gpu_fp2_sqr(&xx, &P->x);
  gpu_fp2_sqr(&c, &P->y);
  gpu_fp2_add(&c, &c, &c);
  gpu_fp2_sqr(&cc, &c);
  gpu_fp2_add(&r, &cc, &cc);
  gpu_fp2_add(&s, &P->x, &c);
  gpu_fp2_sqr(&s, &s);
  gpu_fp2_sub(&s, &s, &xx);
  gpu_fp2_sub(&s, &s, &cc);
  gpu_fp2_add(&m, &xx, &xx);
  gpu_fp2_add(&m, &m, &xx);
  gpu_fp2_add(&m, &m, t);
  gpu_fp2_sqr(&Q->x, &m);
  gpu_fp2_sub(&Q->x, &Q->x, &s);
  gpu_fp2_sub(&Q->x, &Q->x, &s);
  gpu_fp2_mul(&Q->z, &P->y, &P->z);
  gpu_fp2_add(&Q->z, &Q->z, &Q->z);
  gpu_fp2_sub(&Q->y, &s, &Q->x);
  gpu_fp2_mul(&Q->y, &Q->y, &m);
  gpu_fp2_sub(&Q->y, &Q->y, &r);
  gpu_fp2_mul(u, t, &r);
  gpu_fp2_add(u, u, u);
  gpu_fp2_select(&Q->x, &Q->x, &P->x, -flag);
  gpu_fp2_select(&Q->z, &Q->z, &P->z, -flag);
}

__device__ __noinline__ void gpu_double_couple_jac_point(gtheta_couple_jac_point_t *out, const gtheta_couple_jac_point_t *in, const gtheta_couple_curve_t *E1E2) {
  gpu_DBL(&out->P1, &in->P1, &E1E2->E1);
  gpu_DBL(&out->P2, &in->P2, &E1E2->E2);
}

__device__ __noinline__ void gpu_double_couple_jac_point_iter(gtheta_couple_jac_point_t *out, unsigned n, const gtheta_couple_jac_point_t *in, const gtheta_couple_curve_t *E1E2) {
  if (n == 0) {
    *out = *in;
  } else if (n == 1) {
    gpu_double_couple_jac_point(out, in, E1E2);
  } else {
    gfp2_t a1, a2, t1, t2;
    gpu_jac_to_ws(&out->P1, &t1, &a1, &in->P1, &E1E2->E1);
    gpu_jac_to_ws(&out->P2, &t2, &a2, &in->P2, &E1E2->E2);
    gpu_DBLW(&out->P1, &t1, &out->P1, &t1);
    gpu_DBLW(&out->P2, &t2, &out->P2, &t2);
    for (unsigned i = 0; i < n - 1; i++) {
      gpu_DBLW(&out->P1, &t1, &out->P1, &t1);
      gpu_DBLW(&out->P2, &t2, &out->P2, &t2);
    }
    gpu_jac_from_ws(&out->P1, &out->P1, &a1, &E1E2->E1);
    gpu_jac_from_ws(&out->P2, &out->P2, &a2, &E1E2->E2);
  }
}

__device__ __noinline__ void gpu_jac_to_xz(gec_point_t *P, const gjac_point_t *xyP) {
  gpu_fp2_copy(&P->x, &xyP->x);
  gpu_fp2_copy(&P->z, &xyP->z);
  gpu_fp2_sqr(&P->z, &P->z);
  uint32_t c1, c2;
  gfp2_t one;
  gpu_fp2_set_one(&one);
  c1 = gpu_fp2_is_zero(&P->x);
  c2 = gpu_fp2_is_zero(&P->z);
  gpu_fp2_select(&P->x, &P->x, &one, c1 & c2);
}

__device__ __noinline__ void gpu_couple_jac_to_xz(gtheta_couple_point_t *P, const gtheta_couple_jac_point_t *xyP) {
  gpu_jac_to_xz(&P->P1, &xyP->P1);
  gpu_jac_to_xz(&P->P2, &xyP->P2);
}

__device__ __noinline__ void gpu_double_couple_point(gtheta_couple_point_t *out, const gtheta_couple_point_t *in, const gtheta_couple_curve_t *E1E2) {
  gpu_ec_dbl(&out->P1, &in->P1, &E1E2->E1);
  gpu_ec_dbl(&out->P2, &in->P2, &E1E2->E2);
}

__device__ __noinline__ void gpu_jac_to_xz_add_components(gadd_components_t *add_comp, const gjac_point_t *P, const gjac_point_t *Q, const gec_curve_t *AC) {
  gfp2_t t0, t1, t2, t3, t4, t5, t6;
  gpu_fp2_sqr(&t0, &P->z);
  gpu_fp2_sqr(&t1, &Q->z);
  gpu_fp2_mul(&t2, &P->x, &t1);
  gpu_fp2_mul(&t3, &t0, &Q->x);
  gpu_fp2_mul(&t4, &P->y, &Q->z);
  gpu_fp2_mul(&t4, &t4, &t1);
  gpu_fp2_mul(&t5, &P->z, &Q->y);
  gpu_fp2_mul(&t5, &t5, &t0);
  gpu_fp2_mul(&t0, &t0, &t1);
  gpu_fp2_mul(&t6, &t4, &t5);
  gpu_fp2_add(&add_comp->v, &t6, &t6);
  gpu_fp2_sqr(&t4, &t4);
  gpu_fp2_sqr(&t5, &t5);
  gpu_fp2_add(&t4, &t4, &t5);
  gpu_fp2_add(&t5, &t2, &t3);
  gpu_fp2_add(&t6, &t3, &t3);
  gpu_fp2_sub(&t6, &t5, &t6);
  gpu_fp2_sqr(&t6, &t6);
  gpu_fp2_mul(&t1, &AC->A, &t0);
  gpu_fp2_add(&t1, &t5, &t1);
  gpu_fp2_mul(&t1, &t1, &t6);
  gpu_fp2_sub(&add_comp->u, &t4, &t1);
  gpu_fp2_mul(&add_comp->w, &t6, &t0);
}

__device__ __noinline__ void gpu_copy_bases_to_kernel(gtheta_kernel_couple_points_t *ker, const gec_basis_t *B1, const gec_basis_t *B2) {
  gpu_copy_point(&ker->T1.P1, &B1->P);
  gpu_copy_point(&ker->T2.P1, &B1->Q);
  gpu_copy_point(&ker->T1m2.P1, &B1->PmQ);
  gpu_copy_point(&ker->T1.P2, &B2->P);
  gpu_copy_point(&ker->T2.P2, &B2->Q);
  gpu_copy_point(&ker->T1m2.P2, &B2->PmQ);
}
