#ifndef SF_PIX2TEXT_ORT_BRIDGE_H
#define SF_PIX2TEXT_ORT_BRIDGE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct SFPix2TextSession SFPix2TextSession;

/// Creates a Pix2Text encoder + merged KV-cache decoder session using the ONNX Runtime C API
/// (supports `ONNX_TENSOR_ELEMENT_DATA_TYPE_BOOL`, which `OnnxRuntimeBindings` Obj-C wrapper omits).
SFPix2TextSession* sf_p2t_create(
    const char* encoder_path,
    const char* decoder_path,
    int32_t intra_op_threads,
    int32_t num_layers,
    int32_t num_heads,
    int32_t head_dim,
    char* err_buf,
    size_t err_buf_len
);

/// Runs the DeiT encoder and greedy KV-cached autoregressive decoder.
/// Returns the number of generated token IDs (>= 0), or -1 on error (with message in `err_buf`).
int32_t sf_p2t_run(
    SFPix2TextSession* session,
    const float* pixel_values_chw,
    size_t pixel_count,
    int32_t input_size,
    int64_t bos_token_id,
    int64_t eos_token_id,
    int32_t max_new_tokens,
    int64_t* out_tokens,
    int32_t out_tokens_capacity,
    char* err_buf,
    size_t err_buf_len
);

void sf_p2t_destroy(SFPix2TextSession* session);

#ifdef __cplusplus
}
#endif

#endif /* SF_PIX2TEXT_ORT_BRIDGE_H */
