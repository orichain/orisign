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
#define ORISIGN_MESSAGE_ID_BYTES 32

#define CRYPTO_ALGNAME "SQIsign_lvl1"

/* Compute the public 256-bit digest of the key, message and signature
 * prefix. A matching digest is a consistency check. */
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
  /* protocols_sign() has already computed the digest of this signature. */
  signature_to_bytes((char *)sm, &sigt);
  *smlen = CRYPTO_BYTES + mlen;
err:
  secret_key_finalize(&skt);
  return ret;
}

static inline int sqisign_verify(const unsigned char *m, unsigned long long mlen, const unsigned char *sig, unsigned long long siglen, const unsigned char *pk) {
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
  return protocols_verify_status(&sigt, &pkt, m, (size_t)mlen);
}

/* Verify the detached signature and write ORISIGN_MESSAGE_ID_BYTES to id.
 * The identifier depends only on the serialized key and signed message.
 * A failed verification returns its error code and leaves id untouched. */
static inline int sqisign_verify_with_message_id(unsigned char *id, const unsigned char *m, unsigned long long mlen, const unsigned char *sig, unsigned long long siglen, const unsigned char *pk) {
  if (id == NULL) return -1;
  int status = sqisign_verify(m, mlen, sig, siglen, pk);
  if (status != 0) return status;

  static const unsigned char domain[] = "Orisign/SQIsign/message-id/v1";
  shake256incctx ctx;
  shake256_inc_init(&ctx);
  shake256_inc_absorb(&ctx, domain, sizeof(domain) - 1);
  shake256_inc_absorb(&ctx, pk, CRYPTO_PUBLICKEYBYTES);
  shake256_inc_absorb(&ctx, m, (size_t)mlen);
  shake256_inc_finalize(&ctx);
  shake256_inc_squeeze(id, ORISIGN_MESSAGE_ID_BYTES, &ctx);
  return 0;
}

#endif /* api_h */
