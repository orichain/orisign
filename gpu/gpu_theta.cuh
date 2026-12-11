#pragma once
// Device-side theta-structure arithmetic for the SQIsign GPU verifier.
// Port of the verify-relevant subset of theta.h.
#include "gpu_ec.cuh"
#include "gpu_constants.cuh"

__device__ __noinline__ int gpu_verify_two_torsion(const gtheta_couple_point_t *K1_2, const gtheta_couple_point_t *K2_2, const gtheta_couple_curve_t *E12) {
  if (gpu_ec_is_zero(&K1_2->P1) | gpu_ec_is_zero(&K1_2->P2) | gpu_ec_is_zero(&K2_2->P1) | gpu_ec_is_zero(&K2_2->P2)) {
    return 0;
  }
  if (gpu_ec_is_equal(&K1_2->P1, &K2_2->P1) | gpu_ec_is_equal(&K1_2->P2, &K2_2->P2)) {
    return 0;
  }
  gtheta_couple_point_t O1, O2;
  gpu_double_couple_point(&O1, K1_2, E12);
  gpu_double_couple_point(&O2, K2_2, E12);
  if (!(gpu_ec_is_zero(&O1.P1) & gpu_ec_is_zero(&O1.P2) & gpu_ec_is_zero(&O2.P1) & gpu_ec_is_zero(&O2.P2))) {
    return 0;
  }
  return 1;
}

__device__ __noinline__ void gpu_action_by_translation_z_and_det(gfp2_t *z_inv, gfp2_t *det_inv, const gec_point_t *P4, const gec_point_t *P2) {
  gpu_fp2_copy(z_inv, &P4->z);
  gfp2_t tmp;
  gpu_fp2_mul(det_inv, &P4->x, &P2->z);
  gpu_fp2_mul(&tmp, &P4->z, &P2->x);
  gpu_fp2_sub(det_inv, det_inv, &tmp);
}

__device__ __noinline__ void gpu_action_by_translation_compute_matrix(gtranslation_matrix_t *G, const gec_point_t *P4, const gec_point_t *P2, const gfp2_t *z_inv, const gfp2_t *det_inv) {
  gfp2_t tmp;
  gpu_fp2_mul(&tmp, &P4->x, z_inv);
  gpu_fp2_mul(&G->g10, &P4->x, &P2->x);
  gpu_fp2_mul(&G->g10, &G->g10, det_inv);
  gpu_fp2_sub(&G->g10, &G->g10, &tmp);
  gpu_fp2_mul(&G->g11, &P2->x, det_inv);
  gpu_fp2_mul(&G->g11, &G->g11, &P4->z);
  gpu_fp2_neg(&G->g00, &G->g11);
  gpu_fp2_mul(&G->g01, &P2->z, det_inv);
  gpu_fp2_mul(&G->g01, &G->g01, &P4->z);
  gpu_fp2_neg(&G->g01, &G->g01);
}

__device__ __noinline__ int gpu_action_by_translation(gtranslation_matrix_t *Gi, const gtheta_couple_point_t *K1_4, const gtheta_couple_point_t *K2_4, const gtheta_couple_curve_t *E12) {
  gtheta_couple_point_t K1_2, K2_2;
  gpu_double_couple_point(&K1_2, K1_4, E12);
  gpu_double_couple_point(&K2_2, K2_4, E12);
  if (!gpu_verify_two_torsion(&K1_2, &K2_2, E12)) {
    return 0;
  }
  gfp2_t inverses[8];
  gpu_action_by_translation_z_and_det(&inverses[0], &inverses[4], &K1_4->P1, &K1_2.P1);
  gpu_action_by_translation_z_and_det(&inverses[1], &inverses[5], &K1_4->P2, &K1_2.P2);
  gpu_action_by_translation_z_and_det(&inverses[2], &inverses[6], &K2_4->P1, &K2_2.P1);
  gpu_action_by_translation_z_and_det(&inverses[3], &inverses[7], &K2_4->P2, &K2_2.P2);
  gpu_fp2_batched_inv(inverses, 8);
  if (gpu_fp2_is_zero(&inverses[0])) return 0;
  gpu_action_by_translation_compute_matrix(&Gi[0], &K1_4->P1, &K1_2.P1, &inverses[0], &inverses[4]);
  gpu_action_by_translation_compute_matrix(&Gi[1], &K1_4->P2, &K1_2.P2, &inverses[1], &inverses[5]);
  gpu_action_by_translation_compute_matrix(&Gi[2], &K2_4->P1, &K2_2.P1, &inverses[2], &inverses[6]);
  gpu_action_by_translation_compute_matrix(&Gi[3], &K2_4->P2, &K2_2.P2, &inverses[3], &inverses[7]);
  return 1;
}

__device__ __noinline__ int gpu_gluing_change_of_basis(gbasis_change_matrix_t *M, const gtheta_couple_point_t *K1_4, const gtheta_couple_point_t *K2_4, const gtheta_couple_curve_t *E12) {
  gtranslation_matrix_t Gi[4];
  if (!gpu_action_by_translation(Gi, K1_4, K2_4, E12)) return 0;
  gfp2_t t001, t101, t002, t102, tmp;
  gpu_fp2_mul(&t001, &Gi[0].g00, &Gi[2].g00);
  gpu_fp2_mul(&tmp, &Gi[0].g01, &Gi[2].g10);
  gpu_fp2_add(&t001, &t001, &tmp);
  gpu_fp2_mul(&t101, &Gi[0].g10, &Gi[2].g00);
  gpu_fp2_mul(&tmp, &Gi[0].g11, &Gi[2].g10);
  gpu_fp2_add(&t101, &t101, &tmp);
  gpu_fp2_mul(&t002, &Gi[1].g00, &Gi[3].g00);
  gpu_fp2_mul(&tmp, &Gi[1].g01, &Gi[3].g10);
  gpu_fp2_add(&t002, &t002, &tmp);
  gpu_fp2_mul(&t102, &Gi[1].g10, &Gi[3].g00);
  gpu_fp2_mul(&tmp, &Gi[1].g11, &Gi[3].g10);
  gpu_fp2_add(&t102, &t102, &tmp);
  gpu_fp2_set_one(&M->m[0][0]);
  gpu_fp2_mul(&tmp, &t001, &t002);
  gpu_fp2_add(&M->m[0][0], &M->m[0][0], &tmp);
  gpu_fp2_mul(&tmp, &Gi[2].g00, &Gi[3].g00);
  gpu_fp2_add(&M->m[0][0], &M->m[0][0], &tmp);
  gpu_fp2_mul(&tmp, &Gi[0].g00, &Gi[1].g00);
  gpu_fp2_add(&M->m[0][0], &M->m[0][0], &tmp);
  gpu_fp2_mul(&M->m[0][1], &t001, &t102);
  gpu_fp2_mul(&tmp, &Gi[2].g00, &Gi[3].g10);
  gpu_fp2_add(&M->m[0][1], &M->m[0][1], &tmp);
  gpu_fp2_mul(&tmp, &Gi[0].g00, &Gi[1].g10);
  gpu_fp2_add(&M->m[0][1], &M->m[0][1], &tmp);
  gpu_fp2_mul(&M->m[0][2], &t101, &t002);
  gpu_fp2_mul(&tmp, &Gi[2].g10, &Gi[3].g00);
  gpu_fp2_add(&M->m[0][2], &M->m[0][2], &tmp);
  gpu_fp2_mul(&tmp, &Gi[0].g10, &Gi[1].g00);
  gpu_fp2_add(&M->m[0][2], &M->m[0][2], &tmp);
  gpu_fp2_mul(&M->m[0][3], &t101, &t102);
  gpu_fp2_mul(&tmp, &Gi[2].g10, &Gi[3].g10);
  gpu_fp2_add(&M->m[0][3], &M->m[0][3], &tmp);
  gpu_fp2_mul(&tmp, &Gi[0].g10, &Gi[1].g10);
  gpu_fp2_add(&M->m[0][3], &M->m[0][3], &tmp);
  gpu_fp2_mul(&tmp, &Gi[3].g01, &M->m[0][1]);
  gpu_fp2_mul(&M->m[1][0], &Gi[3].g00, &M->m[0][0]);
  gpu_fp2_add(&M->m[1][0], &M->m[1][0], &tmp);
  gpu_fp2_mul(&tmp, &Gi[3].g11, &M->m[0][1]);
  gpu_fp2_mul(&M->m[1][1], &Gi[3].g10, &M->m[0][0]);
  gpu_fp2_add(&M->m[1][1], &M->m[1][1], &tmp);
  gpu_fp2_mul(&tmp, &Gi[3].g01, &M->m[0][3]);
  gpu_fp2_mul(&M->m[1][2], &Gi[3].g00, &M->m[0][2]);
  gpu_fp2_add(&M->m[1][2], &M->m[1][2], &tmp);
  gpu_fp2_mul(&tmp, &Gi[3].g11, &M->m[0][3]);
  gpu_fp2_mul(&M->m[1][3], &Gi[3].g10, &M->m[0][2]);
  gpu_fp2_add(&M->m[1][3], &M->m[1][3], &tmp);
  gpu_fp2_mul(&tmp, &Gi[0].g01, &M->m[0][2]);
  gpu_fp2_mul(&M->m[2][0], &Gi[0].g00, &M->m[0][0]);
  gpu_fp2_add(&M->m[2][0], &M->m[2][0], &tmp);
  gpu_fp2_mul(&tmp, &Gi[0].g01, &M->m[0][3]);
  gpu_fp2_mul(&M->m[2][1], &Gi[0].g00, &M->m[0][1]);
  gpu_fp2_add(&M->m[2][1], &M->m[2][1], &tmp);
  gpu_fp2_mul(&tmp, &Gi[0].g11, &M->m[0][2]);
  gpu_fp2_mul(&M->m[2][2], &Gi[0].g10, &M->m[0][0]);
  gpu_fp2_add(&M->m[2][2], &M->m[2][2], &tmp);
  gpu_fp2_mul(&tmp, &Gi[0].g11, &M->m[0][3]);
  gpu_fp2_mul(&M->m[2][3], &Gi[0].g10, &M->m[0][1]);
  gpu_fp2_add(&M->m[2][3], &M->m[2][3], &tmp);
  gpu_fp2_mul(&tmp, &Gi[0].g01, &M->m[1][2]);
  gpu_fp2_mul(&M->m[3][0], &Gi[0].g00, &M->m[1][0]);
  gpu_fp2_add(&M->m[3][0], &M->m[3][0], &tmp);
  gpu_fp2_mul(&tmp, &Gi[0].g01, &M->m[1][3]);
  gpu_fp2_mul(&M->m[3][1], &Gi[0].g00, &M->m[1][1]);
  gpu_fp2_add(&M->m[3][1], &M->m[3][1], &tmp);
  gpu_fp2_mul(&tmp, &Gi[0].g11, &M->m[1][2]);
  gpu_fp2_mul(&M->m[3][2], &Gi[0].g10, &M->m[1][0]);
  gpu_fp2_add(&M->m[3][2], &M->m[3][2], &tmp);
  gpu_fp2_mul(&tmp, &Gi[0].g11, &M->m[1][3]);
  gpu_fp2_mul(&M->m[3][3], &Gi[0].g10, &M->m[1][1]);
  gpu_fp2_add(&M->m[3][3], &M->m[3][3], &tmp);
  return 1;
}

__device__ __noinline__ void gpu_apply_isomorphism_general(gtheta_point_t *res, const gbasis_change_matrix_t *M, const gtheta_point_t *P, const bool Pt_not_zero) {
  gfp2_t x1;
  gtheta_point_t temp;
  gpu_fp2_mul(&temp.x, &P->x, &M->m[0][0]);
  gpu_fp2_mul(&x1, &P->y, &M->m[0][1]);
  gpu_fp2_add(&temp.x, &temp.x, &x1);
  gpu_fp2_mul(&x1, &P->z, &M->m[0][2]);
  gpu_fp2_add(&temp.x, &temp.x, &x1);
  gpu_fp2_mul(&temp.y, &P->x, &M->m[1][0]);
  gpu_fp2_mul(&x1, &P->y, &M->m[1][1]);
  gpu_fp2_add(&temp.y, &temp.y, &x1);
  gpu_fp2_mul(&x1, &P->z, &M->m[1][2]);
  gpu_fp2_add(&temp.y, &temp.y, &x1);
  gpu_fp2_mul(&temp.z, &P->x, &M->m[2][0]);
  gpu_fp2_mul(&x1, &P->y, &M->m[2][1]);
  gpu_fp2_add(&temp.z, &temp.z, &x1);
  gpu_fp2_mul(&x1, &P->z, &M->m[2][2]);
  gpu_fp2_add(&temp.z, &temp.z, &x1);
  gpu_fp2_mul(&temp.t, &P->x, &M->m[3][0]);
  gpu_fp2_mul(&x1, &P->y, &M->m[3][1]);
  gpu_fp2_add(&temp.t, &temp.t, &x1);
  gpu_fp2_mul(&x1, &P->z, &M->m[3][2]);
  gpu_fp2_add(&temp.t, &temp.t, &x1);
  if (Pt_not_zero) {
    gpu_fp2_mul(&x1, &P->t, &M->m[0][3]);
    gpu_fp2_add(&temp.x, &temp.x, &x1);
    gpu_fp2_mul(&x1, &P->t, &M->m[1][3]);
    gpu_fp2_add(&temp.y, &temp.y, &x1);
    gpu_fp2_mul(&x1, &P->t, &M->m[2][3]);
    gpu_fp2_add(&temp.z, &temp.z, &x1);
    gpu_fp2_mul(&x1, &P->t, &M->m[3][3]);
    gpu_fp2_add(&temp.t, &temp.t, &x1);
  }
  gpu_fp2_copy(&res->x, &temp.x);
  gpu_fp2_copy(&res->y, &temp.y);
  gpu_fp2_copy(&res->z, &temp.z);
  gpu_fp2_copy(&res->t, &temp.t);
}

__device__ __noinline__ void gpu_apply_isomorphism(gtheta_point_t *res, const gbasis_change_matrix_t *M, const gtheta_point_t *P) {
  gpu_apply_isomorphism_general(res, M, P, true);
}

__device__ __noinline__ void gpu_base_change(gtheta_point_t *out, const gtheta_gluing_t *phi, const gtheta_couple_point_t *T) {
  gtheta_point_t null_point;
  gpu_fp2_mul(&null_point.x, &T->P1.x, &T->P2.x);
  gpu_fp2_mul(&null_point.y, &T->P1.x, &T->P2.z);
  gpu_fp2_mul(&null_point.z, &T->P2.x, &T->P1.z);
  gpu_fp2_mul(&null_point.t, &T->P1.z, &T->P2.z);
  gpu_apply_isomorphism(out, &phi->M, &null_point);
}

__device__ __noinline__ void gpu_pointwise_square(gtheta_point_t *out, const gtheta_point_t *in) {
  gpu_fp2_sqr(&out->x, &in->x);
  gpu_fp2_sqr(&out->y, &in->y);
  gpu_fp2_sqr(&out->z, &in->z);
  gpu_fp2_sqr(&out->t, &in->t);
}

__device__ __noinline__ void gpu_hadamard(gtheta_point_t *out, const gtheta_point_t *in) {
  gfp2_t t1, t2, t3, t4;
  gpu_fp2_add(&t1, &in->x, &in->y);
  gpu_fp2_sub(&t2, &in->x, &in->y);
  gpu_fp2_add(&t3, &in->z, &in->t);
  gpu_fp2_sub(&t4, &in->z, &in->t);
  gpu_fp2_add(&out->x, &t1, &t3);
  gpu_fp2_add(&out->y, &t2, &t4);
  gpu_fp2_sub(&out->z, &t1, &t3);
  gpu_fp2_sub(&out->t, &t2, &t4);
}

__device__ __noinline__ void gpu_to_squared_theta(gtheta_point_t *out, const gtheta_point_t *in) {
  gpu_pointwise_square(out, in);
  gpu_hadamard(out, out);
}

__device__ __noinline__ int gpu_gluing_compute(gtheta_gluing_t *out, const gtheta_couple_curve_t *E12, const gtheta_couple_jac_point_t *xyK1_8, const gtheta_couple_jac_point_t *xyK2_8, bool verify) {
  out->xyK1_8 = *xyK1_8;
  out->domain = *E12;
  gtheta_couple_jac_point_t xyK1_4, xyK2_4;
  gpu_double_couple_jac_point(&xyK1_4, xyK1_8, E12);
  gpu_double_couple_jac_point(&xyK2_4, xyK2_8, E12);
  gtheta_couple_point_t K1_8, K2_8;
  gtheta_couple_point_t K1_4, K2_4;
  gpu_couple_jac_to_xz(&K1_8, xyK1_8);
  gpu_couple_jac_to_xz(&K2_8, xyK2_8);
  gpu_couple_jac_to_xz(&K1_4, &xyK1_4);
  gpu_couple_jac_to_xz(&K2_4, &xyK2_4);
  if (!gpu_gluing_change_of_basis(&out->M, &K1_4, &K2_4, E12)) {
    return 0;
  }
  gtheta_point_t TT1, TT2;
  gpu_base_change(&TT1, out, &K1_8);
  gpu_base_change(&TT2, out, &K2_8);
  gpu_to_squared_theta(&TT1, &TT1);
  gpu_to_squared_theta(&TT2, &TT2);
  if (!(gpu_fp2_is_zero(&TT1.t) & gpu_fp2_is_zero(&TT2.t))) {
    return 0;
  }
  if (gpu_fp2_is_zero(&TT1.x) | gpu_fp2_is_zero(&TT2.x) | gpu_fp2_is_zero(&TT1.y) | gpu_fp2_is_zero(&TT2.z) | gpu_fp2_is_zero(&TT1.z)) return 0;
  gpu_fp2_mul(&out->codomain.x, &TT1.x, &TT2.x);
  gpu_fp2_mul(&out->codomain.y, &TT1.y, &TT2.x);
  gpu_fp2_mul(&out->codomain.z, &TT1.x, &TT2.z);
  gpu_fp2_set_zero(&out->codomain.t);
  gpu_fp2_mul(&out->precomputation.x, &TT1.y, &TT2.z);
  gpu_fp2_copy(&out->precomputation.y, &out->codomain.z);
  gpu_fp2_copy(&out->precomputation.z, &out->codomain.y);
  gpu_fp2_set_zero(&out->precomputation.t);
  gpu_fp2_mul(&out->imageK1_8.x, &TT1.x, &out->precomputation.x);
  gpu_fp2_mul(&out->imageK1_8.y, &TT1.z, &out->precomputation.z);
  if (verify) {
    gfp2_t t1, t2;
    gpu_fp2_mul(&t1, &TT1.y, &out->precomputation.y);
    if (!gpu_fp2_is_equal(&out->imageK1_8.x, &t1))
      return 0;
    gpu_fp2_mul(&t1, &TT2.x, &out->precomputation.x);
    gpu_fp2_mul(&t2, &TT2.z, &out->precomputation.z);
    if (!gpu_fp2_is_equal(&t2, &t1))
      return 0;
  }
  gpu_hadamard(&out->codomain, &out->codomain);
  return 1;
}

__device__ __noinline__ int gpu_gluing_eval_point_special_case(gtheta_point_t *image, const gtheta_couple_point_t *P, const gtheta_gluing_t *phi) {
  gtheta_point_t T;
  gpu_base_change(&T, phi, P);
  gpu_to_squared_theta(&T, &T);
  if (!gpu_fp2_is_zero(&T.t)) return 0;
  gpu_fp2_mul(&image->x, &T.x, &phi->precomputation.x);
  gpu_fp2_mul(&image->y, &T.y, &phi->precomputation.y);
  gpu_fp2_mul(&image->z, &T.z, &phi->precomputation.z);
  gpu_fp2_set_zero(&image->t);
  gpu_hadamard(image, image);
  return 1;
}

__device__ __noinline__ void gpu_gluing_eval_point(gtheta_point_t *image, const gtheta_couple_jac_point_t *P, const gtheta_gluing_t *phi) {
  gtheta_point_t T1, T2;
  gadd_components_t add_comp1, add_comp2;
  gpu_jac_to_xz_add_components(&add_comp1, &P->P1, &phi->xyK1_8.P1, &phi->domain.E1);
  gpu_jac_to_xz_add_components(&add_comp2, &P->P2, &phi->xyK1_8.P2, &phi->domain.E2);
  gpu_fp2_mul(&T1.x, &add_comp1.u, &add_comp2.u);
  gpu_fp2_mul(&T2.t, &add_comp1.v, &add_comp2.v);
  gpu_fp2_add(&T1.x, &T1.x, &T2.t);
  gpu_fp2_mul(&T1.y, &add_comp1.u, &add_comp2.w);
  gpu_fp2_mul(&T1.z, &add_comp1.w, &add_comp2.u);
  gpu_fp2_mul(&T1.t, &add_comp1.w, &add_comp2.w);
  gpu_fp2_add(&T2.x, &add_comp1.u, &add_comp1.v);
  gpu_fp2_add(&T2.y, &add_comp2.u, &add_comp2.v);
  gpu_fp2_mul(&T2.x, &T2.x, &T2.y);
  gpu_fp2_sub(&T2.x, &T2.x, &T1.x);
  gpu_fp2_mul(&T2.y, &add_comp1.v, &add_comp2.w);
  gpu_fp2_mul(&T2.z, &add_comp1.w, &add_comp2.v);
  gpu_fp2_set_zero(&T2.t);
  gpu_apply_isomorphism_general(&T1, &phi->M, &T1, true);
  gpu_apply_isomorphism_general(&T2, &phi->M, &T2, false);
  gpu_pointwise_square(&T1, &T1);
  gpu_pointwise_square(&T2, &T2);
  gpu_fp2_sub(&T1.x, &T1.x, &T2.x);
  gpu_fp2_sub(&T1.y, &T1.y, &T2.y);
  gpu_fp2_sub(&T1.z, &T1.z, &T2.z);
  gpu_fp2_sub(&T1.t, &T1.t, &T2.t);
  gpu_hadamard(&T1, &T1);
  gpu_fp2_mul(&image->x, &T1.x, &phi->imageK1_8.y);
  gpu_fp2_mul(&image->y, &T1.y, &phi->imageK1_8.y);
  gpu_fp2_mul(&image->z, &T1.z, &phi->imageK1_8.x);
  gpu_fp2_mul(&image->t, &T1.t, &phi->imageK1_8.x);
  gpu_hadamard(image, image);
}

__device__ __noinline__ void gpu_gluing_eval_basis(gtheta_point_t *image1, gtheta_point_t *image2, const gtheta_couple_jac_point_t *xyT1, const gtheta_couple_jac_point_t *xyT2, const gtheta_gluing_t *phi) {
  gpu_gluing_eval_point(image1, xyT1, phi);
  gpu_gluing_eval_point(image2, xyT2, phi);
}

__device__ __noinline__ void gpu_theta_precomputation(gtheta_structure_t *A) {
  if (A->precomputation) {
    return;
  }
  gtheta_point_t A_dual;
  gpu_to_squared_theta(&A_dual, &A->null_point);
  gfp2_t t1, t2;
  gpu_fp2_mul(&t1, &A_dual.x, &A_dual.y);
  gpu_fp2_mul(&t2, &A_dual.z, &A_dual.t);
  gpu_fp2_mul(&A->XYZ0, &t1, &A_dual.z);
  gpu_fp2_mul(&A->XYT0, &t1, &A_dual.t);
  gpu_fp2_mul(&A->YZT0, &t2, &A_dual.y);
  gpu_fp2_mul(&A->XZT0, &t2, &A_dual.x);
  gpu_fp2_mul(&t1, &A->null_point.x, &A->null_point.y);
  gpu_fp2_mul(&t2, &A->null_point.z, &A->null_point.t);
  gpu_fp2_mul(&A->xyz0, &t1, &A->null_point.z);
  gpu_fp2_mul(&A->xyt0, &t1, &A->null_point.t);
  gpu_fp2_mul(&A->yzt0, &t2, &A->null_point.y);
  gpu_fp2_mul(&A->xzt0, &t2, &A->null_point.x);
  A->precomputation = true;
}

__device__ __noinline__ void gpu_double_point(gtheta_point_t *out, gtheta_structure_t *A, const gtheta_point_t *in) {
  gpu_to_squared_theta(out, in);
  gpu_fp2_sqr(&out->x, &out->x);
  gpu_fp2_sqr(&out->y, &out->y);
  gpu_fp2_sqr(&out->z, &out->z);
  gpu_fp2_sqr(&out->t, &out->t);
  if (!A->precomputation) {
    gpu_theta_precomputation(A);
  }
  gpu_fp2_mul(&out->x, &out->x, &A->YZT0);
  gpu_fp2_mul(&out->y, &out->y, &A->XZT0);
  gpu_fp2_mul(&out->z, &out->z, &A->XYT0);
  gpu_fp2_mul(&out->t, &out->t, &A->XYZ0);
  gpu_hadamard(out, out);
  gpu_fp2_mul(&out->x, &out->x, &A->yzt0);
  gpu_fp2_mul(&out->y, &out->y, &A->xzt0);
  gpu_fp2_mul(&out->z, &out->z, &A->xyt0);
  gpu_fp2_mul(&out->t, &out->t, &A->xyz0);
}

__device__ __noinline__ void gpu_double_iter(gtheta_point_t *out, gtheta_structure_t *A, const gtheta_point_t *in, int exp) {
  if (exp == 0) {
    *out = *in;
  } else {
    gpu_double_point(out, A, in);
    for (int i = 1; i < exp; i++) {
      gpu_double_point(out, A, out);
    }
  }
}

__device__ __noinline__ int gpu_theta_isogeny_compute(gtheta_isogeny_t *out, const gtheta_structure_t *A, const gtheta_point_t *T1_8, const gtheta_point_t *T2_8, bool hadamard_bool_1, bool hadamard_bool_2, bool verify) {
  out->hadamard_bool_1 = hadamard_bool_1;
  out->hadamard_bool_2 = hadamard_bool_2;
  out->domain = *A;
  out->T1_8 = *T1_8;
  out->T2_8 = *T2_8;
  out->codomain.precomputation = false;
  gtheta_point_t TT1, TT2;
  if (hadamard_bool_1) {
    gpu_hadamard(&TT1, T1_8);
    gpu_to_squared_theta(&TT1, &TT1);
    gpu_hadamard(&TT2, T2_8);
    gpu_to_squared_theta(&TT2, &TT2);
  } else {
    gpu_to_squared_theta(&TT1, T1_8);
    gpu_to_squared_theta(&TT2, T2_8);
  }
  gfp2_t t1, t2;
  if (gpu_fp2_is_zero(&TT2.x) | gpu_fp2_is_zero(&TT2.y) | gpu_fp2_is_zero(&TT2.z) | gpu_fp2_is_zero(&TT2.t) | gpu_fp2_is_zero(&TT1.x) | gpu_fp2_is_zero(&TT1.y)) return 0;
  gpu_fp2_mul(&t1, &TT1.x, &TT2.y);
  gpu_fp2_mul(&t2, &TT1.y, &TT2.x);
  gpu_fp2_mul(&out->codomain.null_point.x, &TT2.x, &t1);
  gpu_fp2_mul(&out->codomain.null_point.y, &TT2.y, &t2);
  gpu_fp2_mul(&out->codomain.null_point.z, &TT2.z, &t1);
  gpu_fp2_mul(&out->codomain.null_point.t, &TT2.t, &t2);
  gfp2_t t3;
  gpu_fp2_mul(&t3, &TT2.z, &TT2.t);
  gpu_fp2_mul(&out->precomputation.x, &t3, &TT1.y);
  gpu_fp2_mul(&out->precomputation.y, &t3, &TT1.x);
  gpu_fp2_copy(&out->precomputation.z, &out->codomain.null_point.t);
  gpu_fp2_copy(&out->precomputation.t, &out->codomain.null_point.z);
  if (verify) {
    gpu_fp2_mul(&t1, &TT1.x, &out->precomputation.x);
    gpu_fp2_mul(&t2, &TT1.y, &out->precomputation.y);
    if (!gpu_fp2_is_equal(&t1, &t2)) return 0;
    gpu_fp2_mul(&t1, &TT1.z, &out->precomputation.z);
    gpu_fp2_mul(&t2, &TT1.t, &out->precomputation.t);
    if (!gpu_fp2_is_equal(&t1, &t2)) return 0;
    gpu_fp2_mul(&t1, &TT2.x, &out->precomputation.x);
    gpu_fp2_mul(&t2, &TT2.z, &out->precomputation.z);
    if (!gpu_fp2_is_equal(&t1, &t2)) return 0;
    gpu_fp2_mul(&t1, &TT2.y, &out->precomputation.y);
    gpu_fp2_mul(&t2, &TT2.t, &out->precomputation.t);
    if (!gpu_fp2_is_equal(&t1, &t2)) return 0;
  }
  if (hadamard_bool_2) {
    gpu_hadamard(&out->codomain.null_point, &out->codomain.null_point);
  }
  return 1;
}

__device__ __noinline__ void gpu_theta_isogeny_eval(gtheta_point_t *out, const gtheta_isogeny_t *phi, const gtheta_point_t *P) {
  if (phi->hadamard_bool_1) {
    gpu_hadamard(out, P);
    gpu_to_squared_theta(out, out);
  } else {
    gpu_to_squared_theta(out, P);
  }
  gpu_fp2_mul(&out->x, &out->x, &phi->precomputation.x);
  gpu_fp2_mul(&out->y, &out->y, &phi->precomputation.y);
  gpu_fp2_mul(&out->z, &out->z, &phi->precomputation.z);
  gpu_fp2_mul(&out->t, &out->t, &phi->precomputation.t);
  if (phi->hadamard_bool_2) {
    gpu_hadamard(out, out);
  }
}

__device__ __noinline__ void gpu_choose_index_theta_point(gfp2_t *res, int ind, const gtheta_point_t *T) {
  const gfp2_t *src = NULL;
  switch (ind % 4) {
    case 0:
      src = &T->x;
      break;
    case 1:
      src = &T->y;
      break;
    case 2:
      src = &T->z;
      break;
    default:
      src = &T->t;
      break;
  }
  gpu_fp2_copy(res, src);
}

__device__ __noinline__ void gpu_select_base_change_matrix(gbasis_change_matrix_t *M, const gbasis_change_matrix_t *M1, const uint8_t M2[4][4], const uint32_t option) {
  for (int i = 0; i < 4; i++)
    for (int j = 0; j < 4; j++)
      gpu_fp2_select(&M->m[i][j], &M1->m[i][j], &gpu_FP2_CONSTANTS[M2[i][j]], option);
}

__device__ __noinline__ bool gpu_splitting_compute(gtheta_splitting_t *out, const gtheta_structure_t *A, int zero_index) {
  uint32_t ctl;
  uint32_t count = 0;
  gfp2_t U_cst, t1, t2;
  for (int i = 0; i < 4; i++)
    for (int j = 0; j < 4; j++)
      gpu_fp2_set_zero(&out->M.m[i][j]);
  for (int i = 0; i < 10; i++) {
    gpu_fp2_set_zero(&U_cst);
    for (int t = 0; t < 4; t++) {
      gpu_choose_index_theta_point(&t2, t, &A->null_point);
      gpu_choose_index_theta_point(&t1, t ^ gpu_EVEN_INDEX[i][1], &A->null_point);
      gpu_fp2_mul(&t1, &t1, &t2);
      ctl = (uint32_t)(gpu_CHI_EVAL[gpu_EVEN_INDEX[i][0]][t] >> 1);
      gpu_fp2_neg(&t2, &t1);
      gpu_fp2_select(&t1, &t1, &t2, ctl);
      gpu_fp2_add(&U_cst, &U_cst, &t1);
    }
    ctl = gpu_fp2_is_zero(&U_cst);
    count -= ctl;
    gpu_select_base_change_matrix(&out->M, &out->M, gpu_SPLITTING_TRANSFORMS[i], ctl);
    if (zero_index != -1 && i == zero_index && !ctl) {
      return 0;
    }
  }
  gpu_apply_isomorphism(&out->B.null_point, &out->M, &A->null_point);
  return count == 1;
}

__device__ __noinline__ uint32_t gpu_is_product_theta_point(const gtheta_point_t *P) {
  gfp2_t t1, t2;
  gpu_fp2_mul(&t1, &P->x, &P->t);
  gpu_fp2_mul(&t2, &P->y, &P->z);
  return gpu_fp2_is_equal(&t1, &t2);
}

__device__ __noinline__ int gpu_theta_product_structure_to_elliptic_product(gtheta_couple_curve_t *E12, gtheta_structure_t *A) {
  gfp2_t xx, yy;
  if (!gpu_is_product_theta_point(&A->null_point)) return 0;
  gpu_ec_curve_init(&E12->E1);
  gpu_ec_curve_init(&E12->E2);
  if (gpu_fp2_is_zero(&A->null_point.x) | gpu_fp2_is_zero(&A->null_point.y) | gpu_fp2_is_zero(&A->null_point.z)) return 0;
  gpu_fp2_sqr(&xx, &A->null_point.x);
  gpu_fp2_sqr(&yy, &A->null_point.y);
  gpu_fp2_sqr(&xx, &xx);
  gpu_fp2_sqr(&yy, &yy);
  gpu_fp2_add(&E12->E2.A, &xx, &yy);
  gpu_fp2_sub(&E12->E2.C, &xx, &yy);
  gpu_fp2_add(&E12->E2.A, &E12->E2.A, &E12->E2.A);
  gpu_fp2_neg(&E12->E2.A, &E12->E2.A);
  gpu_fp2_sqr(&xx, &A->null_point.x);
  gpu_fp2_sqr(&yy, &A->null_point.z);
  gpu_fp2_sqr(&xx, &xx);
  gpu_fp2_sqr(&yy, &yy);
  gpu_fp2_add(&E12->E1.A, &xx, &yy);
  gpu_fp2_sub(&E12->E1.C, &xx, &yy);
  gpu_fp2_add(&E12->E1.A, &E12->E1.A, &E12->E1.A);
  gpu_fp2_neg(&E12->E1.A, &E12->E1.A);
  if (gpu_fp2_is_zero(&E12->E1.C) | gpu_fp2_is_zero(&E12->E2.C)) return 0;
  return 1;
}

__device__ __noinline__ int gpu_theta_point_to_montgomery_point(gtheta_couple_point_t *P12, const gtheta_point_t *P, const gtheta_structure_t *A) {
  gfp2_t temp;
  const gfp2_t *x, *z;
  if (!gpu_is_product_theta_point(P)) return 0;
  x = &P->x;
  z = &P->y;
  if (gpu_fp2_is_zero(x) & gpu_fp2_is_zero(z)) {
    x = &P->z;
    z = &P->t;
  }
  if (gpu_fp2_is_zero(x) & gpu_fp2_is_zero(z)) {
    return 0;
  }
  gpu_fp2_mul(&P12->P2.x, &A->null_point.y, x);
  gpu_fp2_mul(&temp, &A->null_point.x, z);
  gpu_fp2_sub(&P12->P2.z, &temp, &P12->P2.x);
  gpu_fp2_add(&P12->P2.x, &P12->P2.x, &temp);
  x = &P->x;
  z = &P->z;
  if (gpu_fp2_is_zero(x) & gpu_fp2_is_zero(z)) {
    x = &P->y;
    z = &P->t;
  }
  gpu_fp2_mul(&P12->P1.x, &A->null_point.z, x);
  gpu_fp2_mul(&temp, &A->null_point.x, z);
  gpu_fp2_sub(&P12->P1.z, &temp, &P12->P1.x);
  gpu_fp2_add(&P12->P1.x, &P12->P1.x, &temp);
  return 1;
}

__device__ __noinline__ int gpu_theta_chain_compute_impl(
    unsigned n, gtheta_couple_curve_t *E12, const gtheta_kernel_couple_points_t *ker, bool extra_torsion,
    gtheta_couple_curve_t *E34, bool verify) {
  gtheta_structure_t theta;
  gtheta_couple_jac_point_t xyT1, xyT2;
  gec_basis_t bas1, bas2;
  gpu_copy_point(&bas1.P, &ker->T1.P1);
  gpu_copy_point(&bas1.Q, &ker->T2.P1);
  gpu_copy_point(&bas1.PmQ, &ker->T1m2.P1);
  gpu_copy_point(&bas2.P, &ker->T1.P2);
  gpu_copy_point(&bas2.Q, &ker->T2.P2);
  gpu_copy_point(&bas2.PmQ, &ker->T1m2.P2);
  gresu32_2_t lb2;
  gpu_lift_basis_2(&lb2, &xyT1.P1, &xyT2.P1, &bas1, &E12->E1, &xyT1.P2, &xyT2.P2, &bas2, &E12->E2);
  if (!lb2.res1) return 0;
  if (!lb2.res2) return 0;
  const unsigned extra = GPU_HD_EXTRA_TORSION * extra_torsion;
  int space = 1;
  for (unsigned i = 1; i < n; i *= 2) ++space;
  if (space > GPU_MAX_THETA_SPACE) return 0;
  uint16_t todo[GPU_MAX_THETA_SPACE];
  todo[0] = n - 2 + extra;
  int current = 0;
  gtheta_couple_jac_point_t jacQ1[GPU_MAX_THETA_SPACE], jacQ2[GPU_MAX_THETA_SPACE];
  jacQ1[0] = xyT1;
  jacQ2[0] = xyT2;
  while (todo[current] != 1) {
    ++current;
    if (current >= space) return 0;
    const unsigned num_dbls = todo[current - 1] >= 16 ? todo[current - 1] / 2 : todo[current - 1] - 1;
    gpu_double_couple_jac_point_iter(&jacQ1[current], num_dbls, &jacQ1[current - 1], E12);
    gpu_double_couple_jac_point_iter(&jacQ2[current], num_dbls, &jacQ2[current - 1], E12);
    todo[current] = todo[current - 1] - num_dbls;
  }
  gtheta_point_t thetaQ1[GPU_MAX_THETA_SPACE], thetaQ2[GPU_MAX_THETA_SPACE];
  gtheta_gluing_t first_step;
  if (!gpu_gluing_compute(&first_step, E12, &jacQ1[current], &jacQ2[current], verify)) return 0;
  for (int j = 0; j < current; ++j) {
    gpu_gluing_eval_basis(&thetaQ1[j], &thetaQ2[j], &jacQ1[j], &jacQ2[j], &first_step);
    --todo[j];
  }
  --current;
  theta.null_point = first_step.codomain;
  theta.precomputation = false;
  gpu_theta_precomputation(&theta);
  gtheta_isogeny_t step;
  for (unsigned i = 1; current >= 0 && todo[current]; ++i) {
    while (todo[current] != 1) {
      ++current;
      if (current >= space) return 0;
      const unsigned num_dbls = todo[current - 1] / 2;
      gpu_double_iter(&thetaQ1[current], &theta, &thetaQ1[current - 1], num_dbls);
      gpu_double_iter(&thetaQ2[current], &theta, &thetaQ2[current - 1], num_dbls);
      todo[current] = todo[current - 1] - num_dbls;
    }
    int ret;
    if (i == n - 2) ret = gpu_theta_isogeny_compute(&step, &theta, &thetaQ1[current], &thetaQ2[current], 0, 0, verify);
    else if (i == n - 1) ret = gpu_theta_isogeny_compute(&step, &theta, &thetaQ1[current], &thetaQ2[current], 1, 0, false);
    else ret = gpu_theta_isogeny_compute(&step, &theta, &thetaQ1[current], &thetaQ2[current], 0, 1, verify);
    if (!ret) return 0;
    theta = step.codomain;
    for (int j = 0; j < current; ++j) {
      gpu_theta_isogeny_eval(&thetaQ1[j], &step, &thetaQ1[j]);
      gpu_theta_isogeny_eval(&thetaQ2[j], &step, &thetaQ2[j]);
      --todo[j];
    }
    --current;
  }
  gtheta_splitting_t last_step;
  bool is_split = gpu_splitting_compute(&last_step, &theta, extra_torsion ? 8 : -1);
  if (!is_split) {
    return 0;
  }
  if (!gpu_theta_product_structure_to_elliptic_product(E34, &last_step.B)) return 0;
  return 1;
}

__device__ __noinline__ int gpu_theta_chain_compute_and_eval_verify(
    unsigned n, gtheta_couple_curve_t *E12, const gtheta_kernel_couple_points_t *ker, bool extra_torsion,
    gtheta_couple_curve_t *E34) {
  return gpu_theta_chain_compute_impl(n, E12, ker, extra_torsion, E34, true);
}
