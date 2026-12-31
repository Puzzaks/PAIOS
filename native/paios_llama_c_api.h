#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#if defined(_WIN32)
  #if defined(PAIOS_LLAMA_EXPORTS)
    #define PAIOS_API __declspec(dllexport)
  #else
    #define PAIOS_API __declspec(dllimport)
  #endif
#else
  #define PAIOS_API __attribute__((visibility("default")))
#endif

typedef void (*paios_on_token_cb)(const char* piece, int32_t token_count, void* user_data);
typedef void (*paios_on_prefill_cb)(int32_t done, int32_t total, void* user_data);
typedef void (*paios_on_done_cb)(const char* finish_reason, int32_t total_tokens, int64_t ttft_ms, double decode_tps, void* user_data);
typedef void (*paios_on_error_cb)(const char* message, void* user_data);

PAIOS_API void        paios_free_string(const char* ptr);
PAIOS_API const char* paios_init_backend(const char* kernel_dir, const char* pack_cache_dir, int32_t enable_g6npu);
PAIOS_API const char* paios_load_model(const char* model_path, int32_t n_ctx, int32_t n_threads, int32_t n_threads_batch, int32_t use_npu, int32_t use_gpu, int32_t kv_cache_type, int32_t gpu_layer_percent, const char* mmproj_path);
PAIOS_API void        paios_unload_model(void);
PAIOS_API void        paios_cancel(void);
PAIOS_API const char* paios_format_chat(const char* const* roles, const char* const* contents, int32_t count, int32_t add_assistant, int32_t enable_thinking);
PAIOS_API void        paios_generate_stream(const char* prompt, int32_t max_tokens, float temperature, float top_p, int32_t top_k, const char* stop_sequences_joined, int32_t n_keep, int32_t seq_id, const char* grammar, const char* image_path, paios_on_token_cb on_token, paios_on_prefill_cb on_prefill, paios_on_done_cb on_done, paios_on_error_cb on_error, void* user_data);
PAIOS_API const char* paios_save_session_state(const char* state_path, int32_t seq_id);
PAIOS_API const char* paios_load_session_state(const char* state_path, int32_t seq_id);

#ifdef __cplusplus
}
#endif
