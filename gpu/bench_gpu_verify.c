/*
 * GPU verification benchmark & correctness test for SQIsign.
 *
 *  1. Sign a few messages on the CPU.
 *  2. Cross-check CPU vs GPU verification (including tampered signatures).
 *  3. Benchmark GPU batch verification throughput.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "../api.h"
#include "../orisign.h"
#include "../utilities.h"
#include "gpu_verify.h"

#define NSIGS 4
#define BATCH_DEFAULT 2048

static void tamper(signature_t *dst, const signature_t *src) {
  *dst = *src;
  dst->E_aux_A.re[0] ^= 0x1;
}

int main(int argc, char **argv) {
  int BATCH = BATCH_DEFAULT;
  if (argc > 1) {
    BATCH = atoi(argv[1]);
    if (BATCH < 1) BATCH = BATCH_DEFAULT;
  }
  unsigned char pk[CRYPTO_PUBLICKEYBYTES];
  unsigned char sk[CRYPTO_SECRETKEYBYTES];
  /* sqisign_sign returns signature || message, i.e. CRYPTO_BYTES + mlen */
  unsigned char sig_bytes[NSIGS][CRYPTO_BYTES + 1024];
  unsigned long long siglen;

  const char *msg = "GPU verification benchmark message";
  size_t msglen = strlen(msg);

  printf("=== GPU VERIFY SELF-TEST ===\n");
  if (sqisign_keypair(pk, sk) != 0) {
    printf("keypair failed\n");
    return 1;
  }
  printf("keypair OK\n");

  signature_t sigs[NSIGS];
  public_key_t pkt = { 0 };
  public_key_from_bytes(&pkt, (const char *)pk);

  for (int i = 0; i < NSIGS; i++) {
    if (sqisign_sign(sig_bytes[i], &siglen, (const unsigned char *)msg, msglen, sk) != 0) {
      printf("sign %d failed\n", i);
      return 1;
    }
    signature_from_bytes(&sigs[i], (const char *)sig_bytes[i]);
  }
  printf("%d signatures produced\n", NSIGS);

  /* CPU reference results */
  uint8_t cpu_valid[NSIGS];
  signature_t tampered;
  tamper(&tampered, &sigs[0]);
  for (int i = 0; i < NSIGS; i++) {
    cpu_valid[i] = protocols_verify(&sigs[i], &pkt, (const unsigned char *)msg, msglen) ? 1 : 0;
  }
  uint8_t cpu_tampered = protocols_verify(&tampered, &pkt, (const unsigned char *)msg, msglen) ? 1 : 0;
  printf("CPU: valid = %d/%d, tampered accepted = %d (expect 1/1/0)\n",
         cpu_valid[0] + cpu_valid[1] + cpu_valid[2] + cpu_valid[3], NSIGS, cpu_tampered);
  if (!cpu_valid[0] || cpu_tampered) {
    printf("CPU reference itself failed — aborting\n");
    return 1;
  }

  if (!orisign_gpu_available()) {
    printf("GPU unavailable (no CUDA device/driver); skipping GPU checks\n");
    return 1;
  }

  /* Single-signature GPU verify vs CPU */
  {
    uint8_t g1 = (uint8_t)orisign_gpu_verify(&sigs[0], &pkt, (const unsigned char *)msg, msglen);
    uint8_t g2 = (uint8_t)orisign_gpu_verify(&tampered, &pkt, (const unsigned char *)msg, msglen);
    printf("GPU single: valid = %d (expect 1), tampered = %d (expect 0)\n", g1, g2);
    if (g1 != 1 || g2 != 0) {
      printf("GPU/CPU MISMATCH\n");
      return 1;
    }
  }

  /* Batch verification: NSIGS valid sigs + tampered copies interleaved */
  {
    signature_t batch_sigs[BATCH];
    const unsigned char *msgs[BATCH];
    size_t lens[BATCH];
    uint8_t results[BATCH];

    for (int i = 0; i < BATCH; i++) {
      int t = i % (NSIGS + 1);
      if (t < NSIGS) {
        batch_sigs[i] = sigs[t];
      } else {
        tamper(&batch_sigs[i], &sigs[i % NSIGS]);
      }
      msgs[i] = (const unsigned char *)msg;
      lens[i] = msglen;
    }

    if (orisign_gpu_verify_batch(&pkt, batch_sigs, msgs, lens, BATCH, results) != 0) {
      printf("GPU batch launch failed\n");
      return 1;
    }

    int bad = 0;
    for (int i = 0; i < BATCH; i++) {
      int t = i % (NSIGS + 1);
      int expect = (t < NSIGS) ? 1 : 0;
      if ((int)results[i] != expect) {
        printf("batch entry %d: got %d, expected %d\n", i, results[i], expect);
        bad++;
      }
    }
    printf("GPU batch (%d signatures): %s\n", BATCH, bad ? "MISMATCH" : "PASS");
    if (bad) {
      return 1;
    }
  }

  /* Throughput benchmark */
  {
    signature_t *batch_sigs = (signature_t *)malloc((size_t)BATCH * sizeof(signature_t));
    const unsigned char **msgs = (const unsigned char **)malloc((size_t)BATCH * sizeof(*msgs));
    size_t *lens = (size_t *)malloc((size_t)BATCH * sizeof(size_t));
    uint8_t *results = (uint8_t *)malloc((size_t)BATCH * sizeof(uint8_t));
    if (!batch_sigs || !msgs || !lens || !results) {
      printf("allocation failed\n");
      return 1;
    }
    for (int i = 0; i < BATCH; i++) {
      batch_sigs[i] = sigs[i % NSIGS];
      msgs[i] = (const unsigned char *)msg;
      lens[i] = msglen;
    }

    /* warmup */
    if (orisign_gpu_verify_batch(&pkt, batch_sigs, msgs, lens, 16, results) != 0) {
      printf("GPU warmup failed\n");
      return 1;
    }

    int reps = 3;
    double best = 1e30;
    for (int r = 0; r < reps; r++) {
      uint64_t t0 = get_time_monotonic_ns();
      if (orisign_gpu_verify_batch(&pkt, batch_sigs, msgs, lens, BATCH, results) != 0) {
        printf("GPU bench launch failed\n");
        return 1;
      }
      uint64_t t1 = get_time_monotonic_ns();
      double secs = (double)(t1 - t0) / 1e9;
      if (secs < best) best = secs;
    }
    free(batch_sigs); free(msgs); free(lens); free(results);
    printf("\n=== GPU VERIFY BENCH ===\n");
    printf("Batch size   : %d signatures\n", BATCH);
    printf("Total time   : %.3f ms (best of %d)\n", best * 1e3, reps);
    printf("Per verify   : %.3f us\n", best / BATCH * 1e6);
    printf("Verify/s     : %.2f ops/sec\n", BATCH / best);
  }

  printf("=== GPU VERIFY: ALL CHECKS PASSED ===\n");
  return 0;
}
