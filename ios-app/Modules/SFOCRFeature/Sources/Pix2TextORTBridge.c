#include "Pix2TextORTBridge.h"

#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if __has_include(<onnxruntime/onnxruntime_c_api.h>)
#include <onnxruntime/onnxruntime_c_api.h>
#elif __has_include("onnxruntime_c_api.h")
#include "onnxruntime_c_api.h"
#else
#error "onnxruntime_c_api.h not found in header/framework search paths"
#endif

struct SFPix2TextSession {
    const OrtApi* ort;
    OrtEnv* env;
    OrtMemoryInfo* mem_info;
    OrtAllocator* allocator;
    OrtSession* encoder;
    OrtSession* decoder;

    char* enc_input_name;
    char* enc_output_name;

    size_t dec_input_count;
    char** dec_input_names;
    size_t dec_output_count;
    char** dec_output_names;

    int32_t num_layers;
    int32_t num_heads;
    int32_t head_dim;
    int32_t has_use_cache_branch;
};

static void set_err(char* buf, size_t len, const char* msg) {
    if (!buf || len == 0) return;
    snprintf(buf, len, "%s", msg ? msg : "unknown ONNX Runtime error");
}

static int check_status(const OrtApi* ort, OrtStatus* status, char* err_buf, size_t err_buf_len) {
    if (!status) return 1;
    set_err(err_buf, err_buf_len, ort->GetErrorMessage(status));
    ort->ReleaseStatus(status);
    return 0;
}

static void free_name(const OrtApi* ort, OrtAllocator* allocator, char* name) {
    OrtStatus* status = ort->AllocatorFree(allocator, name);
    if (status) ort->ReleaseStatus(status);
}

static char* dup_cstr(const char* src) {
    if (!src) return NULL;
    size_t n = strlen(src);
    char* copy = (char*)malloc(n + 1);
    if (!copy) return NULL;
    memcpy(copy, src, n + 1);
    return copy;
}

static int find_name_index(char** names, size_t count, const char* target) {
    for (size_t i = 0; i < count; ++i) {
        if (names[i] && strcmp(names[i], target) == 0) {
            return (int)i;
        }
    }
    return -1;
}

static int64_t argmax_last_token(const OrtApi* ort, OrtValue* logits, char* err_buf, size_t err_buf_len) {
    OrtTensorTypeAndShapeInfo* info = NULL;
    if (!check_status(ort, ort->GetTensorTypeAndShape(logits, &info), err_buf, err_buf_len)) {
        return -1;
    }

    ONNXTensorElementDataType elem_type = ONNX_TENSOR_ELEMENT_DATA_TYPE_UNDEFINED;
    size_t dim_count = 0;
    size_t total_elems = 0;
    int ok = check_status(ort, ort->GetTensorElementType(info, &elem_type), err_buf, err_buf_len)
        && check_status(ort, ort->GetDimensionsCount(info, &dim_count), err_buf, err_buf_len)
        && check_status(ort, ort->GetTensorShapeElementCount(info, &total_elems), err_buf, err_buf_len);

    if (!ok || elem_type != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT || dim_count == 0 || total_elems == 0) {
        ort->ReleaseTensorTypeAndShapeInfo(info);
        if (ok) set_err(err_buf, err_buf_len, "logits tensor must be non-empty FLOAT");
        return -1;
    }

    int64_t dims[8] = {0};
    if (dim_count > 8) {
        ort->ReleaseTensorTypeAndShapeInfo(info);
        set_err(err_buf, err_buf_len, "logits tensor rank > 8");
        return -1;
    }
    if (!check_status(ort, ort->GetDimensions(info, dims, dim_count), err_buf, err_buf_len)) {
        ort->ReleaseTensorTypeAndShapeInfo(info);
        return -1;
    }
    ort->ReleaseTensorTypeAndShapeInfo(info);

    int64_t vocab = dims[dim_count - 1];
    if (vocab <= 0 || (size_t)vocab > total_elems) {
        set_err(err_buf, err_buf_len, "logits vocab dimension invalid");
        return -1;
    }

    void* raw_ptr = NULL;
    if (!check_status(ort, ort->GetTensorMutableData(logits, &raw_ptr), err_buf, err_buf_len)) {
        return -1;
    }

    const float* floats = (const float*)raw_ptr;
    size_t start = total_elems - (size_t)vocab;
    int64_t best_idx = 0;
    float best_val = floats[start];
    for (int64_t i = 1; i < vocab; ++i) {
        float v = floats[start + (size_t)i];
        if (v > best_val) {
            best_val = v;
            best_idx = i;
        }
    }
    return best_idx;
}

void sf_p2t_destroy(SFPix2TextSession* s) {
    if (!s) return;
    const OrtApi* ort = s->ort;
    if (s->enc_input_name) free(s->enc_input_name);
    if (s->enc_output_name) free(s->enc_output_name);
    if (s->dec_input_names) {
        for (size_t i = 0; i < s->dec_input_count; ++i) free(s->dec_input_names[i]);
        free(s->dec_input_names);
    }
    if (s->dec_output_names) {
        for (size_t i = 0; i < s->dec_output_count; ++i) free(s->dec_output_names[i]);
        free(s->dec_output_names);
    }
    if (ort) {
        if (s->decoder) ort->ReleaseSession(s->decoder);
        if (s->encoder) ort->ReleaseSession(s->encoder);
        if (s->mem_info) ort->ReleaseMemoryInfo(s->mem_info);
        if (s->env) ort->ReleaseEnv(s->env);
    }
    free(s);
}

SFPix2TextSession* sf_p2t_create(
    const char* encoder_path,
    const char* decoder_path,
    int32_t intra_op_threads,
    int32_t num_layers,
    int32_t num_heads,
    int32_t head_dim,
    char* err_buf,
    size_t err_buf_len
) {
    if (!encoder_path || !decoder_path || num_layers <= 0 || num_layers > 32 || num_heads <= 0 || head_dim <= 0) {
        set_err(err_buf, err_buf_len, "invalid Pix2Text session parameters");
        return NULL;
    }

    const OrtApiBase* api_base = OrtGetApiBase();
    if (!api_base) {
        set_err(err_buf, err_buf_len, "OrtGetApiBase returned NULL");
        return NULL;
    }
    const OrtApi* ort = api_base->GetApi(ORT_API_VERSION);
    if (!ort) {
        set_err(err_buf, err_buf_len, "ONNX Runtime GetApi failed");
        return NULL;
    }

    SFPix2TextSession* s = (SFPix2TextSession*)calloc(1, sizeof(SFPix2TextSession));
    if (!s) {
        set_err(err_buf, err_buf_len, "out of memory allocating SFPix2TextSession");
        return NULL;
    }
    s->ort = ort;
    s->num_layers = num_layers;
    s->num_heads = num_heads;
    s->head_dim = head_dim;

    OrtSessionOptions* opts = NULL;
    if (!check_status(ort, ort->CreateEnv(ORT_LOGGING_LEVEL_WARNING, "sampifolio_pix2text", &s->env), err_buf, err_buf_len)
        || !check_status(ort, ort->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &s->mem_info), err_buf, err_buf_len)
        || !check_status(ort, ort->GetAllocatorWithDefaultOptions(&s->allocator), err_buf, err_buf_len)
        || !check_status(ort, ort->CreateSessionOptions(&opts), err_buf, err_buf_len)) {
        if (opts) ort->ReleaseSessionOptions(opts);
        sf_p2t_destroy(s);
        return NULL;
    }

    int32_t threads = intra_op_threads < 1 ? 1 : (intra_op_threads > 4 ? 4 : intra_op_threads);
    if (!check_status(ort, ort->SetIntraOpNumThreads(opts, threads), err_buf, err_buf_len)
        || !check_status(ort, ort->SetSessionGraphOptimizationLevel(opts, ORT_ENABLE_ALL), err_buf, err_buf_len)
        || !check_status(ort, ort->SetSessionLogSeverityLevel(opts, ORT_LOGGING_LEVEL_WARNING), err_buf, err_buf_len)
        || !check_status(ort, ort->CreateSession(s->env, encoder_path, opts, &s->encoder), err_buf, err_buf_len)
        || !check_status(ort, ort->CreateSession(s->env, decoder_path, opts, &s->decoder), err_buf, err_buf_len)) {
        ort->ReleaseSessionOptions(opts);
        sf_p2t_destroy(s);
        return NULL;
    }
    ort->ReleaseSessionOptions(opts);

    // Resolve encoder input/output names.
    size_t enc_in_count = 0, enc_out_count = 0;
    if (!check_status(ort, ort->SessionGetInputCount(s->encoder, &enc_in_count), err_buf, err_buf_len)
        || !check_status(ort, ort->SessionGetOutputCount(s->encoder, &enc_out_count), err_buf, err_buf_len)
        || enc_in_count == 0 || enc_out_count == 0) {
        if (enc_in_count == 0 || enc_out_count == 0) set_err(err_buf, err_buf_len, "encoder has no inputs/outputs");
        sf_p2t_destroy(s);
        return NULL;
    }
    char* tmp_name = NULL;
    if (!check_status(ort, ort->SessionGetInputName(s->encoder, 0, s->allocator, &tmp_name), err_buf, err_buf_len)) {
        sf_p2t_destroy(s);
        return NULL;
    }
    s->enc_input_name = dup_cstr(tmp_name);
    free_name(ort, s->allocator, tmp_name);
    tmp_name = NULL;
    if (!s->enc_input_name) {
        set_err(err_buf, err_buf_len, "out of memory duplicating encoder input name");
        sf_p2t_destroy(s);
        return NULL;
    }
    for (size_t i = 0; i < enc_in_count; ++i) {
        char* candidate = NULL;
        OrtStatus* probe = ort->SessionGetInputName(s->encoder, i, s->allocator, &candidate);
        if (probe) {
            ort->ReleaseStatus(probe);
            continue;
        }
        if (candidate) {
            if (strcmp(candidate, "pixel_values") == 0) {
                char* dup = dup_cstr(candidate);
                if (!dup) {
                    free_name(ort, s->allocator, candidate);
                    set_err(err_buf, err_buf_len, "out of memory duplicating encoder input name");
                    sf_p2t_destroy(s);
                    return NULL;
                }
                free(s->enc_input_name);
                s->enc_input_name = dup;
            }
            free_name(ort, s->allocator, candidate);
        }
    }

    if (!check_status(ort, ort->SessionGetOutputName(s->encoder, 0, s->allocator, &tmp_name), err_buf, err_buf_len)) {
        sf_p2t_destroy(s);
        return NULL;
    }
    s->enc_output_name = dup_cstr(tmp_name);
    free_name(ort, s->allocator, tmp_name);
    tmp_name = NULL;
    if (!s->enc_output_name) {
        set_err(err_buf, err_buf_len, "out of memory duplicating encoder output name");
        sf_p2t_destroy(s);
        return NULL;
    }
    for (size_t i = 0; i < enc_out_count; ++i) {
        char* candidate = NULL;
        OrtStatus* probe = ort->SessionGetOutputName(s->encoder, i, s->allocator, &candidate);
        if (probe) {
            ort->ReleaseStatus(probe);
            continue;
        }
        if (candidate) {
            if (strcmp(candidate, "last_hidden_state") == 0) {
                char* dup = dup_cstr(candidate);
                if (!dup) {
                    free_name(ort, s->allocator, candidate);
                    set_err(err_buf, err_buf_len, "out of memory duplicating encoder output name");
                    sf_p2t_destroy(s);
                    return NULL;
                }
                free(s->enc_output_name);
                s->enc_output_name = dup;
            }
            free_name(ort, s->allocator, candidate);
        }
    }

    // Collect all decoder input/output names.
    if (!check_status(ort, ort->SessionGetInputCount(s->decoder, &s->dec_input_count), err_buf, err_buf_len)
        || !check_status(ort, ort->SessionGetOutputCount(s->decoder, &s->dec_output_count), err_buf, err_buf_len)
        || s->dec_input_count == 0 || s->dec_output_count == 0) {
        sf_p2t_destroy(s);
        return NULL;
    }
    s->dec_input_names = (char**)calloc(s->dec_input_count, sizeof(char*));
    s->dec_output_names = (char**)calloc(s->dec_output_count, sizeof(char*));
    if (!s->dec_input_names || !s->dec_output_names) {
        set_err(err_buf, err_buf_len, "out of memory allocating decoder names");
        sf_p2t_destroy(s);
        return NULL;
    }
    for (size_t i = 0; i < s->dec_input_count; ++i) {
        char* name = NULL;
        if (!check_status(ort, ort->SessionGetInputName(s->decoder, i, s->allocator, &name), err_buf, err_buf_len)) {
            sf_p2t_destroy(s);
            return NULL;
        }
        s->dec_input_names[i] = dup_cstr(name);
        free_name(ort, s->allocator, name);
        if (!s->dec_input_names[i]) {
            set_err(err_buf, err_buf_len, "out of memory duplicating decoder input name");
            sf_p2t_destroy(s);
            return NULL;
        }
    }
    for (size_t i = 0; i < s->dec_output_count; ++i) {
        char* name = NULL;
        if (!check_status(ort, ort->SessionGetOutputName(s->decoder, i, s->allocator, &name), err_buf, err_buf_len)) {
            sf_p2t_destroy(s);
            return NULL;
        }
        s->dec_output_names[i] = dup_cstr(name);
        free_name(ort, s->allocator, name);
        if (!s->dec_output_names[i]) {
            set_err(err_buf, err_buf_len, "out of memory duplicating decoder output name");
            sf_p2t_destroy(s);
            return NULL;
        }
    }
    s->has_use_cache_branch = find_name_index(s->dec_input_names, s->dec_input_count, "use_cache_branch") >= 0 ? 1 : 0;

    return s;
}

int32_t sf_p2t_run(
    SFPix2TextSession* s,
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
) {
    if (!s || !pixel_values_chw || !out_tokens || out_tokens_capacity <= 0 || max_new_tokens <= 0 || input_size <= 0 || input_size > 4096) {
        set_err(err_buf, err_buf_len, "invalid sf_p2t_run arguments");
        return -1;
    }
    size_t expected_pixels = (size_t)3 * (size_t)input_size * (size_t)input_size;
    if (pixel_count != expected_pixels || pixel_count > SIZE_MAX / sizeof(float)) {
        set_err(err_buf, err_buf_len, "pixel_values size mismatch or overflow");
        return -1;
    }

    const OrtApi* ort = s->ort;
    int32_t result_count = -1;

    OrtValue* enc_input = NULL;
    OrtValue* enc_hidden = NULL;
    OrtValue* dec_kv_k[32] = {0};
    OrtValue* dec_kv_v[32] = {0};
    OrtValue* enc_kv_k[32] = {0};
    OrtValue* enc_kv_v[32] = {0};
    OrtValue* empty_kv = NULL;
    OrtValue* bool_false_val = NULL;
    OrtValue* bool_true_val = NULL;
    const OrtValue** dec_inputs = NULL;
    OrtValue** dec_outputs = NULL;

    if (s->num_layers > 32) {
        set_err(err_buf, err_buf_len, "decoder layer count > 32 unsupported");
        return -1;
    }

    // 1. Run encoder.
    int64_t enc_shape[4] = {1, 3, input_size, input_size};
    if (!check_status(
            ort,
            ort->CreateTensorWithDataAsOrtValue(
                s->mem_info,
                (void*)pixel_values_chw,
                pixel_count * sizeof(float),
                enc_shape, 4,
                ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT,
                &enc_input
            ),
            err_buf, err_buf_len
        )) {
        goto cleanup;
    }

    const char* enc_in_names[1] = {s->enc_input_name};
    const char* enc_out_names[1] = {s->enc_output_name};
    const OrtValue* enc_ins[1] = {enc_input};
    if (!check_status(ort, ort->Run(s->encoder, NULL, enc_in_names, enc_ins, 1, enc_out_names, 1, &enc_hidden), err_buf, err_buf_len)) {
        goto cleanup;
    }

    // 2. Prepare reusable empty KV tensor (+ BOOL branch tensors when decoder exposes `use_cache_branch`).
    static uint8_t empty_dummy = 0;
    int64_t empty_shape[4] = {1, s->num_heads, 0, s->head_dim};
    bool flag_false = false;
    bool flag_true = true;
    int64_t bool_shape[1] = {1};

    if (!check_status(ort, ort->CreateTensorWithDataAsOrtValue(s->mem_info, &empty_dummy, 0, empty_shape, 4, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &empty_kv), err_buf, err_buf_len)) {
        goto cleanup;
    }
    if (s->has_use_cache_branch) {
        if (!check_status(ort, ort->CreateTensorWithDataAsOrtValue(s->mem_info, &flag_false, sizeof(bool), bool_shape, 1, ONNX_TENSOR_ELEMENT_DATA_TYPE_BOOL, &bool_false_val), err_buf, err_buf_len)
            || !check_status(ort, ort->CreateTensorWithDataAsOrtValue(s->mem_info, &flag_true, sizeof(bool), bool_shape, 1, ONNX_TENSOR_ELEMENT_DATA_TYPE_BOOL, &bool_true_val), err_buf, err_buf_len)) {
            goto cleanup;
        }
    }

    dec_inputs = (const OrtValue**)calloc(s->dec_input_count, sizeof(OrtValue*));
    dec_outputs = (OrtValue**)calloc(s->dec_output_count, sizeof(OrtValue*));
    if (!dec_inputs || !dec_outputs) {
        set_err(err_buf, err_buf_len, "out of memory allocating decoder I/O arrays");
        goto cleanup;
    }

    int logits_idx = find_name_index(s->dec_output_names, s->dec_output_count, "logits");
    if (logits_idx < 0) {
        set_err(err_buf, err_buf_len, "decoder missing 'logits' output");
        goto cleanup;
    }

    int64_t current_token = bos_token_id;
    int32_t emitted = 0;
    int32_t repeat_count = 0;
    int64_t last_token = -1;
    int32_t limit = max_new_tokens < out_tokens_capacity ? max_new_tokens : out_tokens_capacity;

    for (int32_t step = 0; step < limit; ++step) {
        int use_cache = (s->has_use_cache_branch && step > 0) ? 1 : 0;
        int64_t tok_buf[1] = {current_token};
        int64_t tok_shape[2] = {1, 1};
        OrtValue* input_ids_val = NULL;
        if (!check_status(
                ort,
                ort->CreateTensorWithDataAsOrtValue(
                    s->mem_info, tok_buf, sizeof(tok_buf), tok_shape, 2,
                    ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64, &input_ids_val
                ),
                err_buf, err_buf_len
            )) {
            goto cleanup;
        }

        for (size_t i = 0; i < s->dec_input_count; ++i) {
            const char* name = s->dec_input_names[i];
            if (strcmp(name, "input_ids") == 0) {
                dec_inputs[i] = input_ids_val;
            } else if (strcmp(name, "encoder_hidden_states") == 0) {
                dec_inputs[i] = enc_hidden;
            } else if (s->has_use_cache_branch && strcmp(name, "use_cache_branch") == 0) {
                dec_inputs[i] = use_cache ? bool_true_val : bool_false_val;
            } else {
                int layer = 0;
                char kind[16] = {0};
                char kv[16] = {0};
                if (sscanf(name, "past_key_values.%d.%15[^.].%15s", &layer, kind, kv) == 3
                    && layer >= 0 && layer < s->num_layers) {
                    if (strcmp(kind, "decoder") == 0) {
                        OrtValue* cached = (strcmp(kv, "key") == 0) ? dec_kv_k[layer] : dec_kv_v[layer];
                        dec_inputs[i] = cached ? cached : empty_kv;
                    } else if (strcmp(kind, "encoder") == 0) {
                        OrtValue* cached = (strcmp(kv, "key") == 0) ? enc_kv_k[layer] : enc_kv_v[layer];
                        dec_inputs[i] = cached ? cached : empty_kv;
                    } else {
                        dec_inputs[i] = empty_kv;
                    }
                } else {
                    dec_inputs[i] = empty_kv;
                }
            }
        }

        memset(dec_outputs, 0, s->dec_output_count * sizeof(OrtValue*));
        OrtStatus* run_status = ort->Run(
            s->decoder, NULL,
            (const char* const*)s->dec_input_names, dec_inputs, s->dec_input_count,
            (const char* const*)s->dec_output_names, s->dec_output_count, dec_outputs
        );
        ort->ReleaseValue(input_ids_val);
        if (!check_status(ort, run_status, err_buf, err_buf_len)) {
            goto cleanup;
        }

        int64_t next_token = argmax_last_token(ort, dec_outputs[logits_idx], err_buf, err_buf_len);
        if (next_token < 0) {
            for (size_t i = 0; i < s->dec_output_count; ++i) {
                if (dec_outputs[i]) { ort->ReleaseValue(dec_outputs[i]); dec_outputs[i] = NULL; }
            }
            goto cleanup;
        }

        // Update KV caches, transferring ownership and releasing superseded tensors immediately.
        for (size_t i = 0; i < s->dec_output_count; ++i) {
            OrtValue* out_val = dec_outputs[i];
            if (!out_val) continue;
            const char* name = s->dec_output_names[i];
            int layer = 0;
            char kind[16] = {0};
            char kv[16] = {0};
            int kept = 0;
            if (sscanf(name, "present.%d.%15[^.].%15s", &layer, kind, kv) == 3
                && layer >= 0 && layer < s->num_layers) {
                if (strcmp(kind, "decoder") == 0) {
                    OrtValue** slot = (strcmp(kv, "key") == 0) ? &dec_kv_k[layer] : &dec_kv_v[layer];
                    if (*slot) ort->ReleaseValue(*slot);
                    *slot = out_val;
                    kept = 1;
                } else if ((!s->has_use_cache_branch || !use_cache) && strcmp(kind, "encoder") == 0) {
                    OrtValue** slot = (strcmp(kv, "key") == 0) ? &enc_kv_k[layer] : &enc_kv_v[layer];
                    if (*slot) ort->ReleaseValue(*slot);
                    *slot = out_val;
                    kept = 1;
                }
            }
            if (!kept) {
                ort->ReleaseValue(out_val);
            }
            dec_outputs[i] = NULL;
        }

        if (next_token == eos_token_id) {
            break;
        }
        out_tokens[emitted++] = next_token;
        if (next_token == last_token) {
            repeat_count++;
            if (repeat_count >= 16) break;
        } else {
            last_token = next_token;
            repeat_count = 0;
        }
        current_token = next_token;
    }

    result_count = emitted;

cleanup:
    if (dec_outputs) {
        for (size_t i = 0; i < s->dec_output_count; ++i) {
            if (dec_outputs[i]) ort->ReleaseValue(dec_outputs[i]);
        }
        free(dec_outputs);
    }
    if (dec_inputs) free(dec_inputs);
    for (int i = 0; i < 32; ++i) {
        if (dec_kv_k[i]) ort->ReleaseValue(dec_kv_k[i]);
        if (dec_kv_v[i]) ort->ReleaseValue(dec_kv_v[i]);
        if (enc_kv_k[i]) ort->ReleaseValue(enc_kv_k[i]);
        if (enc_kv_v[i]) ort->ReleaseValue(enc_kv_v[i]);
    }
    if (bool_true_val) ort->ReleaseValue(bool_true_val);
    if (bool_false_val) ort->ReleaseValue(bool_false_val);
    if (empty_kv) ort->ReleaseValue(empty_kv);
    if (enc_hidden) ort->ReleaseValue(enc_hidden);
    if (enc_input) ort->ReleaseValue(enc_input);
    return result_count;
}
