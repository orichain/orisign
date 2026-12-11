#ifndef MLKEM_H
#define MLKEM_H

/*
 * ML-KEM (FIPS 203) — Module-Lattice-Based Key-Encapsulation Mechanism.
 *
 * Parameter sets ML-KEM-512, ML-KEM-768 and ML-KEM-1024.
 * Uses the SHA-3/SHAKE primitives from fips202.{h,c} and randombytes.
 *
 * The *_derand variants take explicit randomness (32 bytes each) and are
 * only meant for testing / key re-expansion:
 *   - keypair_derand:  d, z  (the KeyGen randomness, FIPS 203 Alg. 19)
 *   - encaps_derand:   m     (the Encaps randomness, FIPS 203 Alg. 20)
 * They MUST NOT be used with low-entropy values in production.
 */

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* ML-KEM-512 */
#define MLKEM512_EK_BYTES 800
#define MLKEM512_DK_BYTES 1632
#define MLKEM512_CT_BYTES 768
#define MLKEM512_SS_BYTES 32

/* ML-KEM-768 */
#define MLKEM768_EK_BYTES 1184
#define MLKEM768_DK_BYTES 2400
#define MLKEM768_CT_BYTES 1088
#define MLKEM768_SS_BYTES 32

/* ML-KEM-1024 */
#define MLKEM1024_EK_BYTES 1568
#define MLKEM1024_DK_BYTES 3168
#define MLKEM1024_CT_BYTES 1568
#define MLKEM1024_SS_BYTES 32

#define MLKEM_SS_BYTES 32

/* ---------------- ML-KEM-512 ---------------- */
int mlkem512_keypair(uint8_t *ek, uint8_t *dk);
int mlkem512_encaps(uint8_t *ct, uint8_t *ss, const uint8_t *ek);
int mlkem512_decaps(uint8_t *ss, const uint8_t *ct, const uint8_t *dk);
int mlkem512_keypair_derand(uint8_t *ek, uint8_t *dk, const uint8_t *d, const uint8_t *z);
int mlkem512_encaps_derand(uint8_t *ct, uint8_t *ss, const uint8_t *ek, const uint8_t *m);

/* ---------------- ML-KEM-768 ---------------- */
int mlkem768_keypair(uint8_t *ek, uint8_t *dk);
int mlkem768_encaps(uint8_t *ct, uint8_t *ss, const uint8_t *ek);
int mlkem768_decaps(uint8_t *ss, const uint8_t *ct, const uint8_t *dk);
int mlkem768_keypair_derand(uint8_t *ek, uint8_t *dk, const uint8_t *d, const uint8_t *z);
int mlkem768_encaps_derand(uint8_t *ct, uint8_t *ss, const uint8_t *ek, const uint8_t *m);

/* ---------------- ML-KEM-1024 ---------------- */
int mlkem1024_keypair(uint8_t *ek, uint8_t *dk);
int mlkem1024_encaps(uint8_t *ct, uint8_t *ss, const uint8_t *ek);
int mlkem1024_decaps(uint8_t *ss, const uint8_t *ct, const uint8_t *dk);
int mlkem1024_keypair_derand(uint8_t *ek, uint8_t *dk, const uint8_t *d, const uint8_t *z);
int mlkem1024_encaps_derand(uint8_t *ct, uint8_t *ss, const uint8_t *ek, const uint8_t *m);

#ifdef __cplusplus
}
#endif

#endif /* MLKEM_H */
