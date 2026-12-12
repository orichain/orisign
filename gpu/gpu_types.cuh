#pragma once
// Device-side type definitions for the SQIsign GPU verification backend.
//
// These mirror the host-side POD types from types.h bit-for-bit so that
// `signature_t` / `public_key_t` values can be copied straight to device
// memory with cudaMemcpy.  Layout parity is checked with static_assert on the
// host side (see gpu_verify.cu).
//
// No GMP types appear here: everything the verifier needs is fixed-size.
#include <stdint.h>
#include <stdbool.h>

#define GPU_NWORDS_FIELD 5
#define GPU_NWORDS_ORDER 4

#define GPU_RADIX 64
#define GPU_LOG2RADIX 6
#define GPU_TORSION_EVEN_POWER 248
#define GPU_SECURITY_BITS 128
#define GPU_HASH_ITERATIONS 64
#define GPU_SQISIGN_RESPONSE_LENGTH 126
#define GPU_HD_EXTRA_TORSION 2
#define GPU_FP2_ENCODED_BYTES 64
#define GPU_FP_ENCODED_BYTES 32
#define GPU_SHAKE256_RATE 136
#define GPU_P_COFACTOR_FOR_2F_BITLENGTH 3
#define GPU_P_COFACTOR_2F 5

// Maximum (2^f)-isogeny length / biscalar bit-size ever seen by the verifier.
#define GPU_MAX_ISOG_LEN 256
/* Max depth of the isogeny-chain split stacks:
 *   theta chain: n <= SQIsign_response_length (126)  -> space <= 8
 *   eval_even:   isog_len <= TORSION_EVEN_POWER (248) -> space <= 9
 * 12 gives a safety margin. */
#define GPU_MAX_THETA_SPACE 12

typedef struct {
  uint64_t re[GPU_NWORDS_FIELD];
  uint64_t im[GPU_NWORDS_FIELD];
} gfp2_t;

typedef struct {
  gfp2_t x;
  gfp2_t z;
} gec_point_t;

typedef struct {
  gfp2_t A;
  gfp2_t C;
  gec_point_t A24;
  bool is_A24_computed_and_normalized;
} gec_curve_t;

typedef struct {
  gec_point_t P;
  gec_point_t Q;
  gec_point_t PmQ;
} gec_basis_t;

// Layout-compatible with signature_t (types.h).
typedef struct {
  gfp2_t E_aux_A;
  uint8_t backtracking;
  uint8_t two_resp_length;
  uint64_t mat_Bchall_can_to_B_chall[2][2][GPU_NWORDS_ORDER];
  uint64_t chall_coeff[GPU_NWORDS_ORDER];
  uint8_t hint_aux;
  uint8_t hint_chall;
  uint8_t bind[32];
} gsig_t;

// Layout-compatible with public_key_t (types.h).
typedef struct {
  gec_curve_t curve;
  uint8_t hint_pk;
} gpk_t;

// Layout-compatible with theta_point_t.
typedef struct {
  gfp2_t x;
  gfp2_t y;
  gfp2_t z;
  gfp2_t t;
} gtheta_point_t;

// Layout-compatible with jac_point_t.
typedef struct {
  gfp2_t x;
  gfp2_t y;
  gfp2_t z;
} gjac_point_t;

typedef struct {
  gec_curve_t E1;
  gec_curve_t E2;
} gtheta_couple_curve_t;

typedef struct {
  gec_point_t P1;
  gec_point_t P2;
} gtheta_couple_point_t;

typedef struct {
  gtheta_couple_point_t T1;
  gtheta_couple_point_t T2;
  gtheta_couple_point_t T1m2;
} gtheta_kernel_couple_points_t;

typedef struct {
  gtheta_point_t null_point;
  bool precomputation;
  gfp2_t XYZ0;
  gfp2_t YZT0;
  gfp2_t XZT0;
  gfp2_t XYT0;
  gfp2_t xyz0;
  gfp2_t yzt0;
  gfp2_t xzt0;
  gfp2_t xyt0;
} gtheta_structure_t;

typedef struct {
  gjac_point_t P1;
  gjac_point_t P2;
} gtheta_couple_jac_point_t;

typedef struct {
  gfp2_t x;
  gfp2_t y;
} gtheta_point_compact_t;

typedef struct {
  gfp2_t m[4][4];
} gbasis_change_matrix_t;

typedef struct {
  gtheta_couple_curve_t domain;
  gtheta_couple_jac_point_t xyK1_8;
  gtheta_point_compact_t imageK1_8;
  gbasis_change_matrix_t M;
  gtheta_point_t precomputation;
  gtheta_point_t codomain;
} gtheta_gluing_t;

typedef struct {
  gfp2_t g00;
  gfp2_t g01;
  gfp2_t g10;
  gfp2_t g11;
} gtranslation_matrix_t;

typedef struct {
  gfp2_t u;
  gfp2_t v;
  gfp2_t w;
} gadd_components_t;

typedef struct {
  gtheta_point_t T1_8;
  gtheta_point_t T2_8;
  bool hadamard_bool_1;
  bool hadamard_bool_2;
  gtheta_structure_t domain;
  gtheta_point_t precomputation;
  gtheta_structure_t codomain;
} gtheta_isogeny_t;

typedef struct {
  gbasis_change_matrix_t M;
  gtheta_structure_t B;
} gtheta_splitting_t;

typedef struct {
  gec_point_t K;
} gec_kps2_t;

typedef struct {
  gec_curve_t curve;
  gec_point_t kernel;
  unsigned length;
} gec_isog_even_t;

typedef struct {
  gec_point_t K[3];
} gec_kps4_t;

typedef struct {
  uint32_t res1;
  uint32_t res2;
} gresu32_2_t;
