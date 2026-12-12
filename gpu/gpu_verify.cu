/*
 * CUDA backend for SQIsign verification.
 *
 * Host side: thin wrappers that upload signature_t / public_key_t values and
 * messages, launch the device kernel (one thread per signature) and copy the
 * accept/reject results back.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <limits.h>

#include <cuda_runtime.h>

#include "../types.h"
#include "gpu_verify.h"
#include "gpu_types.cuh"
#include "gpu_constants.cuh"
#include "gpu_field.cuh"
#include "gpu_mp.cuh"
#include "gpu_shake.cuh"
#include "gpu_ec.cuh"
#include "gpu_theta.cuh"
#include "gpu_verify.cuh"

/* Layout parity between the host POD types and the device structs. */
typedef char host_pk_matches_device[(sizeof(public_key_t) == sizeof(gpk_t)) ? 1 : -1];
typedef char host_sig_matches_device[(sizeof(signature_t) == sizeof(gsig_t)) ? 1 : -1];

#define GPU_VERIFY_BLOCK 128
#define GPU_VERIFY_MAX_MSG_LEN (16U * 1024U * 1024U) /* per-message cap (sanity) */

static int gpu_inited = 0;
static int gpu_available = 0;

int orisign_gpu_init(void) {
  if (gpu_inited) {
    return gpu_available ? 0 : -1;
  }
  gpu_inited = 1;

  int count = 0;
  if (cudaGetDeviceCount(&count) != cudaSuccess || count <= 0) {
    return -1;
  }
  if (cudaSetDevice(0) != cudaSuccess) {
    return -1;
  }
  cudaDeviceProp prop;
  if (cudaGetDeviceProperties(&prop, 0) != cudaSuccess) {
    return -1;
  }
  /* Force the context to be created and check we can actually run. */
  if (cudaDeviceSynchronize() != cudaSuccess) {
    return -1;
  }
  /* The verifier uses a deep chain of real (non-inlined) device calls;
   * give the ABI call stack plenty of room. */
  size_t stacksz = 0;
  cudaDeviceGetLimit(&stacksz, cudaLimitStackSize);
  if (stacksz < 16384) {
    cudaDeviceSetLimit(cudaLimitStackSize, 16384);
  }
  gpu_available = 1;
  fprintf(stderr, "[orisign-gpu] using CUDA device 0: %s (sm_%d%d, %d SMs)\n",
          prop.name, prop.major, prop.minor, prop.multiProcessorCount);
  return 0;
}

int orisign_gpu_available(void) {
  if (!gpu_inited) {
    (void)orisign_gpu_init();
  }
  return gpu_available;
}

void orisign_gpu_release(void) {
  if (gpu_available) {
    cudaDeviceReset();
  }
  gpu_available = 0;
  gpu_inited = 0;
}

__global__ void __launch_bounds__(GPU_VERIFY_BLOCK, 1)
orisign_gpu_verify_kernel(const gpk_t *pk, const gsig_t *sigs,
                          const unsigned char *msg_buf, const size_t *msg_offsets,
                          uint8_t *results, size_t n) {
  size_t tid = blockIdx.x * (size_t)blockDim.x + threadIdx.x;
  if (tid >= n) {
    return;
  }
  const gsig_t *sig = &sigs[tid];
  const unsigned char *m = msg_buf + msg_offsets[tid];
  size_t len = msg_offsets[tid + 1] - msg_offsets[tid];
  results[tid] = gpu_protocols_verify(sig, pk, m, len) ? 1 : 0;
}

int orisign_gpu_verify_batch(const public_key_t *pk, const signature_t *sigs,
                             const unsigned char *const *msgs, const size_t *msg_lens,
                             size_t n, uint8_t *results) {
  if (!orisign_gpu_available()) {
    return -1;
  }
  if (n == 0) {
    return 0;
  }
  if (pk == NULL || sigs == NULL || msgs == NULL || msg_lens == NULL || results == NULL) {
    return -1;
  }
  /* Reject batch sizes whose allocation/offset arithmetic could overflow
   * size_t ((n+1) offsets, n signatures) before allocating anything. */
  if (n > ((size_t)-1 - 1) / sizeof(size_t)) return -1;
  if (n > ((size_t)-1) / sizeof(gsig_t)) return -1;

  int ret = -1;
  gpk_t *d_pk = NULL;
  gsig_t *d_sigs = NULL;
  unsigned char *d_msgbuf = NULL;
  size_t *d_offsets = NULL;
  uint8_t *d_results = NULL;
  size_t *h_offsets = NULL;
  unsigned char *h_msgbuf = NULL;
  size_t blocks = 0;
  size_t total = 0;

  /* Flatten the messages into one buffer with a prefix-offset table. */
  h_offsets = (size_t *)malloc((n + 1) * sizeof(size_t));
  if (h_offsets == NULL) {
    goto out;
  }
  h_offsets[0] = 0;
  total = 0;
  for (size_t i = 0; i < n; i++) {
    if (msg_lens[i] > GPU_VERIFY_MAX_MSG_LEN || (msgs[i] == NULL && msg_lens[i] > 0)) {
      goto out;
    }
    if (msg_lens[i] > (size_t)-1 - total) goto out;
    total += msg_lens[i];
    h_offsets[i + 1] = total;
  }
  h_msgbuf = (unsigned char *)malloc(total ? total : 1);
  if (h_msgbuf == NULL) {
    goto out;
  }
  for (size_t i = 0; i < n; i++) {
    if (msg_lens[i] > 0) memcpy(h_msgbuf + h_offsets[i], msgs[i], msg_lens[i]);
  }

  if (cudaMalloc(&d_pk, sizeof(gpk_t)) != cudaSuccess) goto out;
  if (cudaMalloc(&d_sigs, n * sizeof(gsig_t)) != cudaSuccess) goto out;
  if (cudaMalloc(&d_msgbuf, total ? total : 1) != cudaSuccess) goto out;
  if (cudaMalloc(&d_offsets, (n + 1) * sizeof(size_t)) != cudaSuccess) goto out;
  if (cudaMalloc(&d_results, n * sizeof(uint8_t)) != cudaSuccess) goto out;

  if (cudaMemcpy(d_pk, pk, sizeof(gpk_t), cudaMemcpyHostToDevice) != cudaSuccess) goto out;
  if (cudaMemcpy(d_sigs, sigs, n * sizeof(gsig_t), cudaMemcpyHostToDevice) != cudaSuccess) goto out;
  if (total && cudaMemcpy(d_msgbuf, h_msgbuf, total, cudaMemcpyHostToDevice) != cudaSuccess) goto out;
  if (cudaMemcpy(d_offsets, h_offsets, (n + 1) * sizeof(size_t), cudaMemcpyHostToDevice) != cudaSuccess) goto out;

  blocks = (n + GPU_VERIFY_BLOCK - 1) / GPU_VERIFY_BLOCK;
  if (blocks > (size_t)UINT_MAX) goto out;
  orisign_gpu_verify_kernel<<<(unsigned int)blocks, GPU_VERIFY_BLOCK>>>(d_pk, d_sigs, d_msgbuf, d_offsets, d_results, n);
  if (cudaGetLastError() != cudaSuccess) {
    goto out;
  }
  if (cudaDeviceSynchronize() != cudaSuccess) {
    goto out;
  }
  if (cudaMemcpy(results, d_results, n * sizeof(uint8_t), cudaMemcpyDeviceToHost) != cudaSuccess) {
    goto out;
  }

  ret = 0;

out:
  if (d_pk != NULL) cudaFree(d_pk);
  if (d_sigs != NULL) cudaFree(d_sigs);
  if (d_msgbuf != NULL) cudaFree(d_msgbuf);
  if (d_offsets != NULL) cudaFree(d_offsets);
  if (d_results != NULL) cudaFree(d_results);
  free(h_offsets);
  free(h_msgbuf);
  return ret;
}

int orisign_gpu_verify(signature_t *sig, const public_key_t *pk,
                       const unsigned char *m, size_t l) {
  uint8_t res = 0;
  const unsigned char *msgs[1] = { m };
  size_t lens[1] = { l };
  if (orisign_gpu_verify_batch(pk, sig, msgs, lens, 1, &res) != 0) {
    return 0;
  }
  return (int)res;
}
