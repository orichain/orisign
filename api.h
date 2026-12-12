#ifndef api_h
#define api_h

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
 */

#define CRYPTO_SECRETKEYBYTES 353
#define CRYPTO_PUBLICKEYBYTES 65
#define CRYPTO_BYTES 164

#define CRYPTO_ALGNAME "SQIsign_lvl1"

/* 128-bit binding of the whole signature (incl. the basis-change matrix):
 * makes signatures unique — any mutation changes the binding. */
static inline void sqisign_bind(uint8_t *bind, const signature_t *sig, const unsigned char *pk, const unsigned char *m, size_t mlen) {
  public_key_t pkt = { 0 };
  public_key_from_bytes(&pkt, (const char *)pk);
  compute_bind(bind, sig, &pkt, m, mlen);
}

static inline int sqisign_keypair(unsigned char *pk, unsigned char *sk) {
  int ret = 0;
  secret_key_t skt;
  public_key_t pkt = { 0 };
  secret_key_init(&skt);
  ret = !protocols_keygen(&pkt, &skt);
  secret_key_to_bytes((char *)sk, &skt, &pkt);
  public_key_to_bytes((char *)pk, &pkt);
  secret_key_finalize(&skt);
  return ret;
}

static inline int sqisign_sign(unsigned char *sm, unsigned long long *smlen, const unsigned char *m, unsigned long long mlen, const unsigned char *sk) {
  int ret = 0;
  secret_key_t skt;
  public_key_t pkt = { 0 };
  signature_t sigt;
  secret_key_init(&skt);
  secret_key_from_bytes(&skt, &pkt, (const char *)sk);
  memmove(sm + CRYPTO_BYTES, m, mlen);
  ret = !protocols_sign(&sigt, &pkt, &skt, sm + CRYPTO_BYTES, mlen);
  if (ret != 0) {
    *smlen = 0;
    goto err;
  }
  signature_to_bytes((char *)sm, &sigt);
  /* the first CRYPTO_PUBLICKEYBYTES bytes of sk are the public key */
  sqisign_bind(sigt.bind, &sigt, sk, sm + CRYPTO_BYTES, mlen);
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
  public_key_from_bytes(&pkt, (const char *)pk);
  signature_from_bytes(&sigt, (const char *)sig);
  /* check the binding first (cheap early reject; also pins the matrix) */
  {
    uint8_t expect[ORISIGN_BIND_BYTES];
    sqisign_bind(expect, &sigt, pk, m, mlen);
    for (int i = 0; i < ORISIGN_BIND_BYTES; i++) {
      if (expect[i] != sigt.bind[i]) {
        return ret;
      }
    }
  }
  ret = !protocols_verify(&sigt, &pkt, m, mlen);
  return ret;
}

#endif /* api_h */
