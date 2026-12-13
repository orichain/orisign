#ifndef api_h
#define api_h

#include <string.h>

#include "orisign.h"
#include "types.h"
#include "mlkem/mlkem.h"
#include "gpu/gpu_verify.h"

/*
 * orisign public API — single entry point for:
 *
 *   SIG : SQIsign (level 1) isogeny-based signatures
 *         sqisign_keypair / sqisign_sign / sqisign_verify   (CPU)
 *         orisign_gpu_verify / orisign_gpu_verify_batch     (CUDA, optional)
 *
 *   KEM : ML-KEM (FIPS 203) key encapsulation
 *         mlkem{512,768,1024}_keypair / _encaps / _decaps   (and _derand
 *         variants for testing)
 *
 * The GPU functions are declared unconditionally; they simply fail when no
 * CUDA device is available (see gpu/gpu_verify.h), so this header builds
 * and links everywhere, including OpenBSD.
 *
 * Return conventions (signature API):
 *   sqisign_keypair / sqisign_sign : 0 on success, nonzero on failure.
 *   sqisign_verify                 : 0 iff the signature is valid,
 *                                    nonzero otherwise (including NULL
 *                                    arguments, wrong siglen, non-canonical
 *                                    encodings and binding mismatches).
 *                                    Verification always fails closed.
 */

#define CRYPTO_SECRETKEYBYTES 353
#define CRYPTO_PUBLICKEYBYTES 65
#define CRYPTO_BYTES 180

#define CRYPTO_ALGNAME "SQIsign_lvl1"

/* 256-bit binding of the whole signature (incl. the basis-change matrix):
 * makes signatures unique — any mutation changes the binding. */
static inline void sqisign_bind(uint8_t *bind, const signature_t *sig, const unsigned char *pk, const unsigned char *m, size_t mlen) {
  public_key_t pkt = { 0 };
  if (bind == NULL) return;
  if (sig == NULL || pk == NULL || (m == NULL && mlen > 0)) {
    memset(bind, 0, ORISIGN_BIND_BYTES);
    return;
  }
  public_key_from_bytes(&pkt, (const char *)pk);
  compute_bind(bind, sig, &pkt, m, mlen);
}

static inline int sqisign_keypair(unsigned char *pk, unsigned char *sk) {
  int ret = 0;
  secret_key_t skt;
  public_key_t pkt = { 0 };
  if (pk == NULL || sk == NULL) return -1;
  secret_key_init(&skt);
  ret = protocols_keygen(&pkt, &skt);
  if (!ret) {
    memset(pk, 0, CRYPTO_PUBLICKEYBYTES);
    memset(sk, 0, CRYPTO_SECRETKEYBYTES);
    secret_key_finalize(&skt);
    return -1;
  }
  secret_key_to_bytes((char *)sk, &skt, &pkt);
  public_key_to_bytes((char *)pk, &pkt);
  secret_key_finalize(&skt);
  return 0;
}

static inline int sqisign_sign(unsigned char *sm, unsigned long long *smlen, const unsigned char *m, unsigned long long mlen, const unsigned char *sk) {
  int ret = -1;
  secret_key_t skt;
  public_key_t pkt = { 0 };
  signature_t sigt;
  if (sm == NULL || smlen == NULL || sk == NULL) return -1;
  if (mlen > 0 && m == NULL) return -1;
  if (mlen > (unsigned long long)-1 - CRYPTO_BYTES) return -1;
  if (mlen > (unsigned long long)(size_t)-1) return -1;
  /* The first 65 bytes of sk are the public key; reject a non-canonical
   * curve encoding instead of decoding it to an unrelated field element. */
  if (!fp2_encoding_is_canonical(sk)) return -1;
  secret_key_init(&skt);
  if (!secret_key_from_bytes(&skt, &pkt, (const char *)sk)) {
    *smlen = 0;
    goto err;
  }
  if (mlen > 0) memmove(sm + CRYPTO_BYTES, m, (size_t)mlen);
  ret = protocols_sign(&sigt, &pkt, &skt, sm + CRYPTO_BYTES, (size_t)mlen) ? 0 : -1;
  if (ret != 0) {
    *smlen = 0;
    goto err;
  }
  signature_to_bytes((char *)sm, &sigt);
  /* The first CRYPTO_PUBLICKEYBYTES bytes of sk are the public key.
   * (protocols_sign already canonicalizes the matrix and sets this same
   * binding; recomputing here keeps the serialized form self-consistent.) */
  sqisign_bind(sigt.bind, &sigt, sk, sm + CRYPTO_BYTES, (size_t)mlen);
  memcpy(sm + CRYPTO_BYTES - ORISIGN_BIND_BYTES, sigt.bind, ORISIGN_BIND_BYTES);
  *smlen = CRYPTO_BYTES + mlen;
err:
  secret_key_finalize(&skt);
  return ret;
}

static inline int sqisign_verify(const unsigned char *m, unsigned long long mlen, const unsigned char *sig, unsigned long long siglen, const unsigned char *pk) {
  int ret = 0;
  public_key_t pkt = { 0 };
  signature_t sigt;
  /* Fail closed on every malformed-input class before touching the
   * buffers: exact length, non-NULL arguments, and canonical Fp
   * encodings for both curve coefficients (pk A and E_aux A). Without
   * the length check this function would read CRYPTO_BYTES bytes from a
   * shorter caller buffer. */
  if (sig == NULL || pk == NULL) return -1;
  if (siglen != CRYPTO_BYTES) return -1;
  if (mlen > 0 && m == NULL) return -1;
  if (mlen > (unsigned long long)(size_t)-1) return -1;
  if (!fp2_encoding_is_canonical(pk) || !fp2_encoding_is_canonical(sig)) return -1;
  public_key_from_bytes(&pkt, (const char *)pk);
  signature_from_bytes(&sigt, (const char *)sig);
  /* Check the binding first (cheap early reject; also pins the matrix).
   * A mismatch is a verification FAILURE — it must never fall through to
   * a success return. */
  {
    uint8_t expect[ORISIGN_BIND_BYTES];
    uint8_t diff = 0;
    sqisign_bind(expect, &sigt, pk, m, (size_t)mlen);
    for (int i = 0; i < ORISIGN_BIND_BYTES; i++) {
      diff |= (uint8_t)(expect[i] ^ sigt.bind[i]);
    }
    if (diff != 0) return -1;
  }
  ret = !protocols_verify(&sigt, &pkt, m, (size_t)mlen);
  return ret;
}

#endif /* api_h */
