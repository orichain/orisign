#pragma once
/*
 * GPU-accelerated SQIsign verification backend (CUDA).
 *
 * The verify kernel is a bit-exact port of protocols_verify() from
 * orisign.h: it accepts the same signature_t / public_key_t values (decoded
 * on the host) and produces the same accept/reject decisions as the CPU
 * implementation.
 *
 * The batch entry point verifies many signatures in one kernel launch:
 * one CUDA thread per signature.
 *
 * If no CUDA GPU/driver is available, orisign_gpu_available() returns 0 and
 * all other entry points fail gracefully — the rest of the library
 * (including the CPU verifier and ML-KEM) keeps working.
 */

#include <stddef.h>
#include <stdint.h>

#include "../types.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Probe the CUDA runtime; returns 0 on success. Optional (lazy init). */
int orisign_gpu_init(void);

/* 1 if a usable CUDA device is present, 0 otherwise. */
int orisign_gpu_available(void);

/* Release any CUDA context resources held by this process. */
void orisign_gpu_release(void);

/*
 * Verify `n` signatures in parallel on the GPU.
 *
 *   pk       : the public key all signatures are checked against
 *   sigs     : array of n signature_t
 *   msgs     : array of n pointers to messages
 *   msg_lens : array of n message lengths in bytes
 *   results  : array of n uint8_t; results[i] = 1 if sigs[i] is valid
 *
 * Returns 0 on success, -1 on error (no GPU, allocation failure, ...).
 * On error the contents of `results` are undefined.
 */
int orisign_gpu_verify_batch(const public_key_t *pk, const signature_t *sigs,
                             const unsigned char *const *msgs, const size_t *msg_lens,
                             size_t n, uint8_t *results);

/* Verify a single signature on the GPU. Returns 1 if valid, 0 if invalid
 * or the GPU is unavailable. */
int orisign_gpu_verify(signature_t *sig, const public_key_t *pk,
                       const unsigned char *m, size_t l);

#ifdef __cplusplus
}
#endif
