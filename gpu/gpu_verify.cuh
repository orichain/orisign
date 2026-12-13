#pragma once
// Device-side SQIsign verification (port of the verify path of orisign.h).
#include "gpu_theta.cuh"
#include "gpu_shake.cuh"

// ---------------------------------------------------------------------------
// hash_to_challenge (orisign.h)
// ---------------------------------------------------------------------------

__device__ __noinline__ void gpu_hash_to_challenge(uint64_t *scalar, const gpk_t *pk, const gec_curve_t *com_curve, const unsigned char *message, size_t length) {
  unsigned char buf[2 * GPU_FP2_ENCODED_BYTES];
  gfp2_t j1, j2;
  gpu_ec_j_inv_2(&j1, &pk->curve, &j2, com_curve);
  gpu_fp2_encode(buf, &j1);
  gpu_fp2_encode(buf + GPU_FP2_ENCODED_BYTES, &j2);
  gpu_shake256ctx ctx;
  size_t hash_bytes = ((2 * GPU_SECURITY_BITS) + 7) / 8;
  size_t limbs = (hash_bytes + sizeof(uint64_t) - 1) / sizeof(uint64_t);
  size_t bits = (2 * GPU_SECURITY_BITS) % GPU_RADIX;
  uint64_t mask = ((uint64_t)-1) >> ((GPU_RADIX - bits) % GPU_RADIX);
  gpu_shake256_inc_init(&ctx);
  gpu_shake256_inc_absorb(&ctx, buf, 2 * GPU_FP2_ENCODED_BYTES);
  gpu_shake256_inc_absorb(&ctx, message, length);
  gpu_shake256_inc_finalize(&ctx);
  gpu_shake256_inc_squeeze((unsigned char *)(scalar), hash_bytes, &ctx);
  scalar[limbs - 1] &= mask;
  for (int i = 2; i < GPU_HASH_ITERATIONS; i++) {
    gpu_shake256_inc_init(&ctx);
    gpu_shake256_inc_absorb(&ctx, (unsigned char *)(scalar), hash_bytes);
    gpu_shake256_inc_finalize(&ctx);
    gpu_shake256_inc_squeeze((unsigned char *)(scalar), hash_bytes, &ctx);
    scalar[limbs - 1] &= mask;
  }
  gpu_shake256_inc_init(&ctx);
  gpu_shake256_inc_absorb(&ctx, (unsigned char *)(scalar), hash_bytes);
  gpu_shake256_inc_finalize(&ctx);
  hash_bytes = ((GPU_TORSION_EVEN_POWER - GPU_SQISIGN_RESPONSE_LENGTH) + 7) / 8;
  limbs = (hash_bytes + sizeof(uint64_t) - 1) / sizeof(uint64_t);
  bits = (GPU_TORSION_EVEN_POWER - GPU_SQISIGN_RESPONSE_LENGTH) % GPU_RADIX;
  mask = ((uint64_t)-1) >> ((GPU_RADIX - bits) % GPU_RADIX);
  for (int i = 0; i < GPU_NWORDS_ORDER; i++) scalar[i] = 0;
  gpu_shake256_inc_squeeze((unsigned char *)(scalar), hash_bytes, &ctx);
  scalar[limbs - 1] &= mask;
  gpu_mp_mod_2exp(scalar, GPU_SECURITY_BITS, GPU_NWORDS_ORDER);
}

// ---------------------------------------------------------------------------
// protocols_verify (orisign.h)
// ---------------------------------------------------------------------------

__device__ __noinline__ int gpu_check_canonical_basis_change_matrix(const gsig_t *sig) {
  int ret = 1;
  /* Guard: absurd backtracking values would underflow the shift below. */
  if (sig->backtracking > GPU_SQISIGN_RESPONSE_LENGTH) return 0;
  uint64_t aux[GPU_NWORDS_ORDER];
  for (int i = 0; i < GPU_NWORDS_ORDER; i++) aux[i] = 0;
  aux[0] = 0x1;
  /* Mirror of check_canonical_basis_change_matrix (orisign.h): entries
   * must be < 2^(f-2), f = 128-backtracking (top two bits pinned to zero). */
  gpu_multiple_mp_shiftl(aux, GPU_SQISIGN_RESPONSE_LENGTH + GPU_HD_EXTRA_TORSION - 2 - (int)sig->backtracking, GPU_NWORDS_ORDER);
  for (int i = 0; i < 2; i++) {
    for (int j = 0; j < 2; j++) {
      if (gpu_mp_compare(aux, sig->mat_Bchall_can_to_B_chall[i][j], GPU_NWORDS_ORDER) <= 0) {
        ret = 0;
      }
    }
  }
  return ret;
}

__device__ __noinline__ int gpu_compute_challenge_verify(gec_curve_t *E_chall, const gsig_t *sig, const gec_curve_t *Epk, const uint8_t hint_pk) {
  gec_basis_t bas_EA;
  gec_isog_even_t phi_chall;
  gpu_copy_curve(&phi_chall.curve, Epk);
  phi_chall.length = GPU_TORSION_EVEN_POWER - sig->backtracking;
  gpu_ec_normalize_curve_and_A24(&phi_chall.curve);
  if (!gpu_ec_curve_to_basis_2f_from_hint(&bas_EA, &phi_chall.curve, GPU_TORSION_EVEN_POWER, hint_pk)) return 0;
  if (!gpu_ec_ladder3pt(&phi_chall.kernel, sig->chall_coeff, &bas_EA.P, &bas_EA.Q, &bas_EA.PmQ, &phi_chall.curve)) {
    return 0;
  }
  gpu_ec_dbl_iter(&phi_chall.kernel, sig->backtracking, &phi_chall.kernel, &phi_chall.curve);
  gpu_copy_curve(E_chall, &phi_chall.curve);
  if (gpu_ec_eval_even(E_chall, &phi_chall, NULL, 0)) return 0;
  return 1;
}

__device__ __noinline__ int gpu_matrix_scalar_application_even_basis(gec_basis_t *bas, const gec_curve_t *E, const uint64_t mat[2][2][GPU_NWORDS_ORDER], int f) {
  uint64_t scalar0[GPU_NWORDS_ORDER], scalar1[GPU_NWORDS_ORDER];
  for (int i = 0; i < GPU_NWORDS_ORDER; i++) {
    scalar0[i] = 0;
    scalar1[i] = 0;
  }
  gec_basis_t tmp_bas;
  gpu_copy_basis(&tmp_bas, bas);
  if (!gpu_ec_biscalar_mul(&bas->P, mat[0][0], mat[1][0], f, &tmp_bas, E)) return 0;
  if (!gpu_ec_biscalar_mul(&bas->Q, mat[0][1], mat[1][1], f, &tmp_bas, E)) return 0;
  gpu_mp_sub(scalar0, mat[0][0], mat[0][1], GPU_NWORDS_ORDER);
  gpu_mp_mod_2exp(scalar0, f, GPU_NWORDS_ORDER);
  gpu_mp_sub(scalar1, mat[1][0], mat[1][1], GPU_NWORDS_ORDER);
  gpu_mp_mod_2exp(scalar1, f, GPU_NWORDS_ORDER);
  return gpu_ec_biscalar_mul(&bas->PmQ, scalar0, scalar1, f, &tmp_bas, E);
}

__device__ __noinline__ int gpu_challenge_and_aux_basis_verify(gec_basis_t *B_chall_can, gec_basis_t *B_aux_can, gec_curve_t *E_chall, gec_curve_t *E_aux, const gsig_t *sig, const int pow_dim2_deg_resp) {
  gpu_ec_normalize_curve_and_A24_2(E_chall, E_aux);
  if (!gpu_ec_curve_to_basis_2f_from_hint(B_chall_can, E_chall, GPU_TORSION_EVEN_POWER, sig->hint_chall)) return 0;
  if (!gpu_ec_curve_to_basis_2f_from_hint(B_aux_can, E_aux, GPU_TORSION_EVEN_POWER, sig->hint_aux)) return 0;
  gpu_ec_dbl_iter_basis_2(
      B_chall_can, GPU_TORSION_EVEN_POWER - pow_dim2_deg_resp - GPU_HD_EXTRA_TORSION - sig->two_resp_length, B_chall_can, E_chall,
      B_aux_can, GPU_TORSION_EVEN_POWER - pow_dim2_deg_resp - GPU_HD_EXTRA_TORSION, B_aux_can, E_aux);
  return gpu_matrix_scalar_application_even_basis(B_chall_can, E_chall, sig->mat_Bchall_can_to_B_chall, pow_dim2_deg_resp + GPU_HD_EXTRA_TORSION + sig->two_resp_length);
}

__device__ __noinline__ int gpu_two_response_isogeny_verify(gec_curve_t *E_chall, gec_basis_t *B_chall_can, const gsig_t *sig, int pow_dim2_deg_resp) {
  gec_point_t ker, points[3];
  if (((sig->mat_Bchall_can_to_B_chall[0][0][0] & 1) == 0) && ((sig->mat_Bchall_can_to_B_chall[1][0][0] & 1) == 0)) {
    gpu_copy_point(&ker, &B_chall_can->Q);
  } else {
    gpu_copy_point(&ker, &B_chall_can->P);
  }
  gpu_copy_point(&points[0], &B_chall_can->P);
  gpu_copy_point(&points[1], &B_chall_can->Q);
  gpu_copy_point(&points[2], &B_chall_can->PmQ);
  gpu_ec_dbl_iter(&ker, pow_dim2_deg_resp + GPU_HD_EXTRA_TORSION, &ker, E_chall);
  if (gpu_ec_eval_small_chain(E_chall, &ker, sig->two_resp_length, points, 3, false)) {
    return 0;
  }
  gpu_copy_point(&B_chall_can->P, &points[0]);
  gpu_copy_point(&B_chall_can->Q, &points[1]);
  gpu_copy_point(&B_chall_can->PmQ, &points[2]);
  return 1;
}

__device__ __noinline__ int gpu_compute_commitment_curve_verify(gec_curve_t *E_com, const gec_basis_t *B_chall_can, const gec_basis_t *B_aux_can, const gec_curve_t *E_chall, const gec_curve_t *E_aux, int pow_dim2_deg_resp) {
  gtheta_couple_curve_t EchallxEaux;
  gpu_copy_curve(&EchallxEaux.E1, E_chall);
  gpu_copy_curve(&EchallxEaux.E2, E_aux);
  gtheta_kernel_couple_points_t dim_two_ker;
  gpu_copy_bases_to_kernel(&dim_two_ker, B_chall_can, B_aux_can);
  gtheta_couple_curve_t codomain;
  int codomain_splits;
  gpu_ec_curve_init(&codomain.E1);
  gpu_ec_curve_init(&codomain.E2);
  if (pow_dim2_deg_resp == 0) {
    codomain_splits = 1;
    gpu_copy_curve(&codomain.E1, &EchallxEaux.E1);
    gpu_copy_curve(&codomain.E2, &EchallxEaux.E2);
    if (!gpu_ec_is_basis_four_torsion(B_chall_can, E_chall)) {
      return 0;
    }
  } else {
    codomain_splits = gpu_theta_chain_compute_and_eval_verify(
        pow_dim2_deg_resp, &EchallxEaux, &dim_two_ker, true, &codomain);
  }
  gpu_copy_curve(E_com, &codomain.E1);
  return codomain_splits;
}

__device__ __noinline__ void gpu_pk_to_bytes(unsigned char *out, const gpk_t *pk) {
  gfp2_t tmp = pk->curve.C;
  gpu_fp2_inv(&tmp);
  gfp2_t a;
  gpu_fp2_mul(&a, &pk->curve.A, &tmp);
  gpu_fp2_encode(out, &a);
  out[64] = pk->hint_pk;
}

__device__ __noinline__ void gpu_sig_prefix_to_bytes(unsigned char *out, const gsig_t *sig) {
  gpu_fp2_encode(out, &sig->E_aux_A);
  out[64] = sig->backtracking;
  out[65] = sig->two_resp_length;
  size_t nbytes = (GPU_SQISIGN_RESPONSE_LENGTH + 9) / 8;
  for (int e = 0; e < 4; e++) {
    memcpy(out + 66 + e * nbytes, sig->mat_Bchall_can_to_B_chall[e >> 1][e & 1], nbytes);
  }
  nbytes = GPU_SECURITY_BITS / 8;
  memcpy(out + 66 + 4 * 16, sig->chall_coeff, nbytes);
  out[146] = sig->hint_aux;
  out[147] = sig->hint_chall;
}

/* Check the public digest of pk || mlen || message || signature prefix. */
__device__ __noinline__ int gpu_bind_check(const gsig_t *sig, const gpk_t *pk, const unsigned char *m, size_t mlen) {
  unsigned char pkbytes[65];
  unsigned char prefix[148];
  unsigned char lenbuf[8];
  gpu_pk_to_bytes(pkbytes, pk);
  gpu_sig_prefix_to_bytes(prefix, sig);
  for (int i = 0; i < 8; i++) lenbuf[i] = (uint8_t)(mlen >> (8 * i));
  gpu_shake256ctx ctx;
  gpu_shake256_inc_init(&ctx);
  gpu_shake256_inc_absorb(&ctx, pkbytes, 65);
  gpu_shake256_inc_absorb(&ctx, lenbuf, 8);
  gpu_shake256_inc_absorb(&ctx, m, mlen);
  gpu_shake256_inc_absorb(&ctx, prefix, 148);
  gpu_shake256_inc_finalize(&ctx);
  unsigned char expect[32];
  unsigned char diff = 0;
  gpu_shake256_inc_squeeze(expect, 32, &ctx);
  for (int i = 0; i < 32; i++) {
    diff |= (unsigned char)(expect[i] ^ sig->bind[i]);
  }
  return diff == 0;
}

__device__ __noinline__ int gpu_protocols_verify(const gsig_t *sig, const gpk_t *pk, const unsigned char *m, size_t l) {
  int verify;
  /* Match the normalized public-key precondition of protocols_verify(). */
  if (!gpu_fp2_is_one(&pk->curve.C)) return 0;
  if (!gpu_bind_check(sig, pk, m, l)) return 0;
  if (!gpu_check_canonical_basis_change_matrix(sig)) return 0;
  int pow_dim2_deg_resp = GPU_SQISIGN_RESPONSE_LENGTH - (int)sig->two_resp_length - (int)sig->backtracking;
  if (pow_dim2_deg_resp < 0) return 0;
  if (pow_dim2_deg_resp == 1) return 0;
  if (!gpu_ec_curve_verify_A(&(pk->curve).A)) return 0;
  gec_curve_t E_aux;
  if (!gpu_ec_curve_init_from_A(&E_aux, &sig->E_aux_A)) return 0;
  gec_curve_t E_chall;
  if (!gpu_compute_challenge_verify(&E_chall, sig, &pk->curve, pk->hint_pk)) {
    return 0;
  }
  gec_basis_t B_chall_can, B_aux_can;
  if (!gpu_challenge_and_aux_basis_verify(&B_chall_can, &B_aux_can, &E_chall, &E_aux, sig, pow_dim2_deg_resp)) {
    return 0;
  }
  if (sig->two_resp_length > 0) {
    if (!gpu_two_response_isogeny_verify(&E_chall, &B_chall_can, sig, pow_dim2_deg_resp)) {
      return 0;
    }
  }
  gec_curve_t E_com;
  if (!gpu_compute_commitment_curve_verify(&E_com, &B_chall_can, &B_aux_can, &E_chall, &E_aux, pow_dim2_deg_resp)) return 0;
  uint64_t chk_chall[GPU_NWORDS_ORDER];
  gpu_hash_to_challenge(chk_chall, pk, &E_com, m, l);
  verify = gpu_mp_compare(sig->chall_coeff, chk_chall, GPU_NWORDS_ORDER) == 0;
  return verify;
}
