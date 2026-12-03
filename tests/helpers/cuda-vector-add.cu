#include <cuda_runtime.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

#define CHECK_CUDA(call)                                                      \
    do {                                                                      \
        cudaError_t _err = (call);                                            \
        if (_err != cudaSuccess) {                                            \
            fprintf(stderr, "[cuda-test] CUDA error at %s:%d (%s): %s\n",     \
                    __FILE__, __LINE__, #call, cudaGetErrorString(_err));     \
            return 1;                                                         \
        }                                                                     \
    } while (0)

__global__ void vector_add(const float *a, const float *b, float *c, int n)
{
    int idx = blockIdx.x * blockDim.x + threadIdx.x;
    if (idx < n) {
        c[idx] = a[idx] + b[idx];
    }
}

int main(void)
{
    int device_count = 0;
    CHECK_CUDA(cudaGetDeviceCount(&device_count));
    if (device_count < 1) {
        fprintf(stderr, "[cuda-test] No CUDA-capable GPU detected (count=%d)\n", device_count);
        return 1;
    }

    cudaDeviceProp prop;
    CHECK_CUDA(cudaGetDeviceProperties(&prop, 0));
    CHECK_CUDA(cudaSetDevice(0));

    const int n = 65536;
    const size_t bytes = (size_t)n * sizeof(float);

    float *h_a = (float *)malloc(bytes);
    float *h_b = (float *)malloc(bytes);
    float *h_c = (float *)malloc(bytes);
    if (!h_a || !h_b || !h_c) {
        fprintf(stderr, "[cuda-test] Host malloc failed\n");
        free(h_a);
        free(h_b);
        free(h_c);
        return 1;
    }

    for (int i = 0; i < n; i++) {
        h_a[i] = (float)i * 0.5f;
        h_b[i] = (float)i * 1.5f;
        h_c[i] = 0.0f;
    }

    float *d_a = NULL;
    float *d_b = NULL;
    float *d_c = NULL;
    CHECK_CUDA(cudaMalloc((void **)&d_a, bytes));
    CHECK_CUDA(cudaMalloc((void **)&d_b, bytes));
    CHECK_CUDA(cudaMalloc((void **)&d_c, bytes));

    CHECK_CUDA(cudaMemcpy(d_a, h_a, bytes, cudaMemcpyHostToDevice));
    CHECK_CUDA(cudaMemcpy(d_b, h_b, bytes, cudaMemcpyHostToDevice));

    const int threads = 256;
    const int blocks = (n + threads - 1) / threads;
    vector_add<<<blocks, threads>>>(d_a, d_b, d_c, n);
    CHECK_CUDA(cudaGetLastError());
    CHECK_CUDA(cudaDeviceSynchronize());

    CHECK_CUDA(cudaMemcpy(h_c, d_c, bytes, cudaMemcpyDeviceToHost));

    for (int i = 0; i < n; i++) {
        float expected = h_a[i] + h_b[i];
        if (fabsf(h_c[i] - expected) > 1e-4f) {
            fprintf(stderr, "[cuda-test] Verification failed at index %d: got %f, expected %f\n",
                    i, h_c[i], expected);
            cudaFree(d_a);
            cudaFree(d_b);
            cudaFree(d_c);
            free(h_a);
            free(h_b);
            free(h_c);
            return 1;
        }
    }

    cudaFree(d_a);
    cudaFree(d_b);
    cudaFree(d_c);
    free(h_a);
    free(h_b);
    free(h_c);

    printf("[cuda-test] SUCCESS: verified %d vector-add elements on GPU '%s' (sm_%d%d)\n",
           n, prop.name, prop.major, prop.minor);
    return 0;
}
