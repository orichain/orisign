/*
 * CPU-only fallback for the GPU verification API (gpu/gpu_verify.h).
 *
 * Linked into liborisign.a when the CUDA backend is not built (no nvcc),
 * e.g. on OpenBSD.  Every function fails gracefully so callers can rely on
 * orisign_gpu_available() == 0 and fall back to the CPU verifier.
 */
#include "gpu_verify.h"

int orisign_gpu_init(void) {
  return -1;
}

int orisign_gpu_available(void) {
  return 0;
}

void orisign_gpu_release(void) {
}

int orisign_gpu_verify_batch(const public_key_t *pk, const signature_t *sigs,
                             const unsigned char *const *msgs, const size_t *msg_lens,
                             size_t n, uint8_t *results) {
  (void)pk;
  (void)sigs;
  (void)msgs;
  (void)msg_lens;
  (void)n;
  (void)results;
  return -1;
}

int orisign_gpu_verify(signature_t *sig, const public_key_t *pk,
                       const unsigned char *m, size_t l) {
  (void)sig;
  (void)pk;
  (void)m;
  (void)l;
  return 0;
}
