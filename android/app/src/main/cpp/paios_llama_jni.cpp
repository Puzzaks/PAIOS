#include <jni.h>
#include <android/log.h>

#include <atomic>
#include <chrono>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <sstream>
#include <string>
#include <vector>

#include "llama.h"
#include "ggml-backend.h"

#define LOG_TAG "PaiosLlamaJni"
#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, LOG_TAG, __VA_ARGS__)
#define LOGW(...) __android_log_print(ANDROID_LOG_WARN, LOG_TAG, __VA_ARGS__)
#define LOGE(...) __android_log_print(ANDROID_LOG_ERROR, LOG_TAG, __VA_ARGS__)

namespace {

std::mutex g_mutex;
llama_model * g_model = nullptr;
llama_context * g_ctx = nullptr;
std::string g_loaded_path;
bool g_backend_initialized = false;
bool g_npu_requested = false;
bool g_npu_active = false;
bool g_gpu_active = false;
std::vector<llama_token> g_cached_tokens;
std::atomic<bool> g_cancel{false};

std::string jstring_to_std(JNIEnv * env, jstring s) {
    if (!s) return "";
    const char * chars = env->GetStringUTFChars(s, nullptr);
    if (!chars) return "";
    std::string out(chars);
    env->ReleaseStringUTFChars(s, chars);
    return out;
}

void unload_locked() {
    if (g_ctx) {
        llama_free(g_ctx);
        g_ctx = nullptr;
    }
    if (g_model) {
        llama_model_free(g_model);
        g_model = nullptr;
    }
    g_loaded_path.clear();
    g_cached_tokens.clear();
    g_gpu_active = false;
}

std::string json_escape(const std::string & s) {
    std::string out;
    out.reserve(s.size() + 8);
    for (unsigned char c : s) {
        switch (c) {
            case '"':  out += "\\\""; break;
            case '\\': out += "\\\\"; break;
            case '\b': out += "\\b"; break;
            case '\f': out += "\\f"; break;
            case '\n': out += "\\n"; break;
            case '\r': out += "\\r"; break;
            case '\t': out += "\\t"; break;
            default:
                if (c < 0x20) {
                    char buf[8];
                    snprintf(buf, sizeof(buf), "\\u%04x", c);
                    out += buf;
                } else {
                    out.push_back(static_cast<char>(c));
                }
        }
    }
    return out;
}

bool has_g6npu_backend() {
    const size_t n = ggml_backend_reg_count();
    for (size_t i = 0; i < n; ++i) {
        ggml_backend_reg_t reg = ggml_backend_reg_get(i);
        if (!reg) continue;
        const char * name = ggml_backend_reg_name(reg);
        if (name && (strstr(name, "G6NPU") != nullptr || strstr(name, "g6npu") != nullptr)) {
            if (ggml_backend_reg_dev_count(reg) > 0) {
                return true;
            }
        }
    }
    return false;
}

bool has_vulkan_backend() {
    const size_t n = ggml_backend_reg_count();
    for (size_t i = 0; i < n; ++i) {
        ggml_backend_reg_t reg = ggml_backend_reg_get(i);
        if (!reg) continue;
        const char * name = ggml_backend_reg_name(reg);
        if (name && (strstr(name, "Vulkan") != nullptr || strstr(name, "vulkan") != nullptr)) {
            if (ggml_backend_reg_dev_count(reg) > 0) {
                return true;
            }
        }
    }
    return false;
}

std::string list_backends() {
    std::string res;
    const size_t n = ggml_backend_reg_count();
    for (size_t i = 0; i < n; ++i) {
        ggml_backend_reg_t reg = ggml_backend_reg_get(i);
        if (!reg) continue;
        const char * name = ggml_backend_reg_name(reg);
        if (!name) continue;
        if (!res.empty()) res += ",";
        res += name;
        res += "(";
        res += std::to_string(ggml_backend_reg_dev_count(reg));
        res += ")";
    }
    return res;
}

} // namespace

extern "C" {

JNIEXPORT jstring JNICALL
Java_page_puzzak_geminilocal_PaiosLlamaBridge_nativeInitBackend(
    JNIEnv * env,
    jobject /* thiz */,
    jstring jKernelDir,
    jstring jPackCacheDir,
    jboolean jEnableG6Npu
) {
    std::lock_guard<std::mutex> lock(g_mutex);
    const std::string kernelDir = jstring_to_std(env, jKernelDir);
    const std::string packCacheDir = jstring_to_std(env, jPackCacheDir);
    const bool enableNpu = (jEnableG6Npu == JNI_TRUE);

    setenv("LLAMA_MMAP_NO_PREFETCH", "1", 1);

    if (enableNpu && !kernelDir.empty()) {
        unsetenv("GGML_DISABLE_G6NPU");
        setenv("G6_TRANSPORT", "tachyon", 1);
        setenv("G6_NOLOCK", "1", 1);
        setenv("G6NPU_KERNELS", kernelDir.c_str(), 1);
        if (!packCacheDir.empty()) {
            setenv("G6NPU_PACK_CACHE", packCacheDir.c_str(), 1);
        }
        setenv("G6NPU_ATTN", "1", 1);
        g_npu_requested = true;
    } else {
        setenv("GGML_DISABLE_G6NPU", "1", 1);
        g_npu_requested = false;
    }

    if (!g_backend_initialized) {
        llama_backend_init();
        g_backend_initialized = true;
    }

    g_npu_active = g_npu_requested && has_g6npu_backend();
    const std::string backends = list_backends();
    LOGI("Backend initialized: npu_requested=%d npu_active=%d backends=%s",
         g_npu_requested ? 1 : 0, g_npu_active ? 1 : 0, backends.c_str());

    std::ostringstream oss;
    oss << "{\"ok\":true"
        << ",\"npu_requested\":" << (g_npu_requested ? "true" : "false")
        << ",\"npu_active\":" << (g_npu_active ? "true" : "false")
        << ",\"backends\":\"" << json_escape(backends) << "\"}";
    return env->NewStringUTF(oss.str().c_str());
}

JNIEXPORT jstring JNICALL
Java_page_puzzak_geminilocal_PaiosLlamaBridge_nativeLoadModel(
    JNIEnv * env,
    jobject /* thiz */,
    jstring jModelPath,
    jint nCtx,
    jint nThreads,
    jint nThreadsBatch,
    jboolean useNpu
) {
    std::lock_guard<std::mutex> lock(g_mutex);
    const std::string modelPath = jstring_to_std(env, jModelPath);
    if (modelPath.empty()) {
        return env->NewStringUTF("{\"ok\":false,\"error\":\"Empty model path\"}");
    }

    if (!g_backend_initialized) {
        setenv("LLAMA_MMAP_NO_PREFETCH", "1", 1);
        if (useNpu != JNI_TRUE) {
            setenv("GGML_DISABLE_G6NPU", "1", 1);
        }
        llama_backend_init();
        g_backend_initialized = true;
    }

    unload_locked();

    llama_model_params mparams = llama_model_default_params();
    const bool npuMode = (useNpu == JNI_TRUE) && has_g6npu_backend();
    const bool gpuMode = !npuMode && has_vulkan_backend();
    mparams.n_gpu_layers = (npuMode || gpuMode) ? 999 : 0;
    mparams.use_extra_bufts = !npuMode;

    LOGI("Loading GGUF: %s (ctx=%d, threads=%d/%d, npu=%d, gpu=%d)",
         modelPath.c_str(), nCtx, nThreads, nThreadsBatch, npuMode ? 1 : 0, gpuMode ? 1 : 0);

    g_model = llama_model_load_from_file(modelPath.c_str(), mparams);
    if (!g_model) {
        LOGE("Failed to load GGUF model: %s", modelPath.c_str());
        return env->NewStringUTF("{\"ok\":false,\"error\":\"Failed to load GGUF model\"}");
    }

    llama_context_params cparams = llama_context_default_params();
    cparams.n_ctx = nCtx > 0 ? static_cast<uint32_t>(nCtx) : 4096;
    cparams.n_batch = 512;
    cparams.n_ubatch = 512;
    cparams.n_threads = nThreads > 0 ? nThreads : (npuMode ? 1 : 4);
    cparams.n_threads_batch = nThreadsBatch > 0 ? nThreadsBatch : 4;
    cparams.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_ENABLED;

    g_ctx = llama_init_from_model(g_model, cparams);
    if (!g_ctx) {
        LOGE("Failed to create llama_context");
        unload_locked();
        return env->NewStringUTF("{\"ok\":false,\"error\":\"Failed to create llama context\"}");
    }

    g_loaded_path = modelPath;
    g_npu_active = npuMode;
    g_gpu_active = gpuMode;
    g_cached_tokens.clear();

    char desc[256] = {0};
    llama_model_desc(g_model, desc, sizeof(desc));

    std::ostringstream oss;
    oss << "{\"ok\":true"
        << ",\"model_desc\":\"" << json_escape(desc) << "\""
        << ",\"n_ctx\":" << llama_n_ctx(g_ctx)
        << ",\"npu_active\":" << (npuMode ? "true" : "false")
        << ",\"gpu_active\":" << (gpuMode ? "true" : "false")
        << ",\"backends\":\"" << json_escape(list_backends()) << "\"}";
    return env->NewStringUTF(oss.str().c_str());
}

JNIEXPORT void JNICALL
Java_page_puzzak_geminilocal_PaiosLlamaBridge_nativeUnloadModel(
    JNIEnv * /* env */,
    jobject /* thiz */
) {
    g_cancel.store(true);
    std::lock_guard<std::mutex> lock(g_mutex);
    unload_locked();
    LOGI("Model unloaded");
}

JNIEXPORT void JNICALL
Java_page_puzzak_geminilocal_PaiosLlamaBridge_nativeCancel(
    JNIEnv * /* env */,
    jobject /* thiz */
) {
    g_cancel.store(true);
}

JNIEXPORT jstring JNICALL
Java_page_puzzak_geminilocal_PaiosLlamaBridge_nativeFormatChat(
    JNIEnv * env,
    jobject /* thiz */,
    jobjectArray jRoles,
    jobjectArray jContents
) {
    std::lock_guard<std::mutex> lock(g_mutex);
    if (!g_model) {
        return env->NewStringUTF("");
    }
    const jsize count = env->GetArrayLength(jRoles);
    std::vector<std::string> roles(count);
    std::vector<std::string> contents(count);
    std::vector<llama_chat_message> msgs(count);
    for (jsize i = 0; i < count; ++i) {
        auto r = static_cast<jstring>(env->GetObjectArrayElement(jRoles, i));
        auto c = static_cast<jstring>(env->GetObjectArrayElement(jContents, i));
        roles[i] = jstring_to_std(env, r);
        contents[i] = jstring_to_std(env, c);
        if (r) env->DeleteLocalRef(r);
        if (c) env->DeleteLocalRef(c);
        msgs[i] = { roles[i].c_str(), contents[i].c_str() };
    }

    const char * tmpl = llama_model_chat_template(g_model, nullptr);
    int32_t needed = llama_chat_apply_template(tmpl, msgs.data(), msgs.size(), true, nullptr, 0);
    if (needed <= 0) {
        // Fallback ChatML formatting
        std::ostringstream oss;
        for (jsize i = 0; i < count; ++i) {
            oss << "<|im_start|>" << roles[i] << "\n" << contents[i] << "<|im_end|>\n";
        }
        oss << "<|im_start|>assistant\n";
        return env->NewStringUTF(oss.str().c_str());
    }
    std::vector<char> buf(static_cast<size_t>(needed) + 16, 0);
    int32_t written = llama_chat_apply_template(tmpl, msgs.data(), msgs.size(), true, buf.data(), static_cast<int32_t>(buf.size()));
    if (written < 0) written = 0;
    return env->NewStringUTF(std::string(buf.data(), static_cast<size_t>(written)).c_str());
}

JNIEXPORT void JNICALL
Java_page_puzzak_geminilocal_PaiosLlamaBridge_nativeGenerateStream(
    JNIEnv * env,
    jobject /* thiz */,
    jstring jPrompt,
    jint maxTokens,
    jfloat temperature,
    jint topK,
    jint seed,
    jobject callback
) {
    g_cancel.store(false);
    std::lock_guard<std::mutex> lock(g_mutex);

    jclass cbClass = env->GetObjectClass(callback);
    jmethodID onTokenMid = env->GetMethodID(cbClass, "onToken", "(Ljava/lang/String;)V");
    jmethodID onDoneMid  = env->GetMethodID(cbClass, "onDone",  "(IIJD)V");
    jmethodID onErrorMid = env->GetMethodID(cbClass, "onError", "(Ljava/lang/String;)V");
    jmethodID onPrefillMid = env->GetMethodID(cbClass, "onPrefillProgress", "(II)V");
    if (env->ExceptionCheck()) {
        env->ExceptionClear();
        onPrefillMid = nullptr;
    }

    auto emitError = [&](const std::string & msg) {
        jstring js = env->NewStringUTF(msg.c_str());
        env->CallVoidMethod(callback, onErrorMid, js);
        env->DeleteLocalRef(js);
    };

    if (!g_model || !g_ctx) {
        emitError("No GGUF model is loaded");
        return;
    }

    const std::string prompt = jstring_to_std(env, jPrompt);
    const llama_vocab * vocab = llama_model_get_vocab(g_model);
    llama_memory_t mem = llama_get_memory(g_ctx);

    const int nPromptCap = static_cast<int>(prompt.size()) + 128;
    std::vector<llama_token> promptTokens(nPromptCap);
    int nPrompt = llama_tokenize(
        vocab, prompt.c_str(), static_cast<int32_t>(prompt.size()),
        promptTokens.data(), nPromptCap, true, true
    );
    if (nPrompt < 0) {
        promptTokens.resize(static_cast<size_t>(-nPrompt) + 16);
        nPrompt = llama_tokenize(
            vocab, prompt.c_str(), static_cast<int32_t>(prompt.size()),
            promptTokens.data(), static_cast<int32_t>(promptTokens.size()), true, true
        );
    }
    if (nPrompt <= 0) {
        emitError("Failed to tokenize prompt");
        return;
    }
    promptTokens.resize(static_cast<size_t>(nPrompt));

    const int nCtx = static_cast<int>(llama_n_ctx(g_ctx));
    if (nPrompt >= nCtx - 16) {
        // Keep the newest tokens within context window
        const int keep = std::max(16, nCtx - 256);
        promptTokens.erase(promptTokens.begin(), promptTokens.end() - keep);
        nPrompt = static_cast<int>(promptTokens.size());
    }

    // KV Prefix Caching: compute longest common prefix with cached tokens
    int nKeep = 0;
    const int maxCommon = std::min(static_cast<int>(g_cached_tokens.size()), nPrompt - 1);
    while (nKeep < maxCommon && g_cached_tokens[static_cast<size_t>(nKeep)] == promptTokens[static_cast<size_t>(nKeep)]) {
        ++nKeep;
    }

    if (nKeep > 0) {
        if (!llama_memory_seq_rm(mem, 0, nKeep, -1)) {
            // Recurrent/hybrid architectures (e.g. RWKV) may not support partial seq_rm; fall back cleanly
            llama_memory_clear(mem, true);
            g_cached_tokens.clear();
            nKeep = 0;
        } else {
            g_cached_tokens.resize(static_cast<size_t>(nKeep));
            LOGI("KV prefix cache hit: reused %d / %d prompt tokens", nKeep, nPrompt);
        }
    } else {
        llama_memory_clear(mem, true);
        g_cached_tokens.clear();
    }

    auto tStart = std::chrono::steady_clock::now();

    if (onPrefillMid) {
        env->CallVoidMethod(callback, onPrefillMid, nKeep, nPrompt);
    }

    // Prefill only uncached suffix [nKeep .. nPrompt) in chunks of 256 for responsive progress & cancellation
    const int chunk = 256;
    for (int i = nKeep; i < nPrompt; i += chunk) {
        if (g_cancel.load()) {
            g_cached_tokens.clear();
            llama_memory_clear(mem, true);
            env->CallVoidMethod(callback, onDoneMid, nPrompt, 0, static_cast<jlong>(0), 0.0);
            return;
        }
        const int cur = std::min(chunk, nPrompt - i);
        llama_batch batch = llama_batch_get_one(promptTokens.data() + i, cur);
        if (llama_decode(g_ctx, batch) != 0) {
            g_cached_tokens.clear();
            llama_memory_clear(mem, true);
            emitError("llama_decode failed during prompt prefill");
            return;
        }
        if (onPrefillMid) {
            env->CallVoidMethod(callback, onPrefillMid, i + cur, nPrompt);
        }
    }
    g_cached_tokens = promptTokens;

    auto tPrefillEnd = std::chrono::steady_clock::now();
    const int64_t ttftMs = std::chrono::duration_cast<std::chrono::milliseconds>(tPrefillEnd - tStart).count();

    auto sparams = llama_sampler_chain_default_params();
    llama_sampler * smpl = llama_sampler_chain_init(sparams);
    if (topK > 0) {
        llama_sampler_chain_add(smpl, llama_sampler_init_top_k(topK));
    }
    llama_sampler_chain_add(smpl, llama_sampler_init_top_p(0.95f, 1));
    if (temperature <= 0.01f) {
        llama_sampler_chain_add(smpl, llama_sampler_init_greedy());
    } else {
        llama_sampler_chain_add(smpl, llama_sampler_init_temp(temperature));
        llama_sampler_chain_add(smpl, llama_sampler_init_dist(seed >= 0 ? static_cast<uint32_t>(seed) : LLAMA_DEFAULT_SEED));
    }

    const int limit = maxTokens > 0 ? maxTokens : 512;
    int genCount = 0;
    std::string utf8Pending;

    for (int step = 0; step < limit; ++step) {
        if (g_cancel.load()) break;

        llama_token tok = llama_sampler_sample(smpl, g_ctx, -1);
        if (llama_vocab_is_eog(vocab, tok)) break;

        char piece[256];
        int n = llama_token_to_piece(vocab, tok, piece, sizeof(piece), 0, true);
        if (n > 0) {
            utf8Pending.append(piece, static_cast<size_t>(n));
            // Emit only valid UTF-8 prefix so JNI NewStringUTF never aborts on split multibyte chars
            size_t validLen = utf8Pending.size();
            while (validLen > 0) {
                unsigned char last = static_cast<unsigned char>(utf8Pending[validLen - 1]);
                if ((last & 0x80) == 0) break;
                // Walk back to lead byte
                size_t lead = validLen - 1;
                while (lead > 0 && (static_cast<unsigned char>(utf8Pending[lead]) & 0xC0) == 0x80) {
                    --lead;
                }
                unsigned char b0 = static_cast<unsigned char>(utf8Pending[lead]);
                size_t expected = 1;
                if ((b0 & 0xE0) == 0xC0) expected = 2;
                else if ((b0 & 0xF0) == 0xE0) expected = 3;
                else if ((b0 & 0xF8) == 0xF0) expected = 4;
                if (validLen - lead >= expected) break;
                validLen = lead;
                break;
            }
            if (validLen > 0) {
                std::string chunkStr = utf8Pending.substr(0, validLen);
                utf8Pending.erase(0, validLen);
                jstring js = env->NewStringUTF(chunkStr.c_str());
                if (js) {
                    env->CallVoidMethod(callback, onTokenMid, js);
                    env->DeleteLocalRef(js);
                }
            }
        }

        ++genCount;
        llama_batch nextBatch = llama_batch_get_one(&tok, 1);
        if (llama_decode(g_ctx, nextBatch) != 0) {
            break;
        }
    }

    llama_sampler_free(smpl);

    auto tEnd = std::chrono::steady_clock::now();
    const double decodeSec = std::chrono::duration<double>(tEnd - tPrefillEnd).count();
    const double tps = decodeSec > 0.001 ? (static_cast<double>(genCount) / decodeSec) : 0.0;

    env->CallVoidMethod(callback, onDoneMid, nPrompt, genCount, static_cast<jlong>(ttftMs), tps);
}

} // extern "C"
