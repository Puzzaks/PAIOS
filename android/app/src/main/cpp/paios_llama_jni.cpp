#include <jni.h>
#include <android/log.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

#include "llama.h"
#include "ggml-backend.h"
#include "gguf.h"

#define LOG_TAG "PaiosLlamaJni"
#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, LOG_TAG, __VA_ARGS__)
#define LOGW(...) __android_log_print(ANDROID_LOG_WARN, LOG_TAG, __VA_ARGS__)
#define LOGE(...) __android_log_print(ANDROID_LOG_ERROR, LOG_TAG, __VA_ARGS__)

namespace {

std::mutex g_mutex;
std::mutex g_log_mutex;
std::string g_last_llama_error;
llama_model * g_model = nullptr;
llama_context * g_ctx = nullptr;
std::string g_loaded_path;
bool g_backend_initialized = false;
bool g_npu_requested = false;
bool g_npu_active = false;
bool g_gpu_active = false;
std::vector<llama_token> g_cached_tokens;
std::vector<uint8_t> g_sys_checkpoint_state;
std::vector<llama_token> g_sys_checkpoint_tokens;
std::atomic<bool> g_cancel{false};

void clear_last_llama_error() {
    std::lock_guard<std::mutex> lock(g_log_mutex);
    g_last_llama_error.clear();
}

std::string get_last_llama_error() {
    std::lock_guard<std::mutex> lock(g_log_mutex);
    return g_last_llama_error;
}

void paios_llama_log_cb(ggml_log_level level, const char * text, void * /* user_data */) {
    if (!text) return;
    if (level == GGML_LOG_LEVEL_ERROR) {
        LOGE("%s", text);
        std::string line(text);
        while (!line.empty() && (line.back() == '\n' || line.back() == '\r' || line.back() == ' ')) {
            line.pop_back();
        }
        size_t start = 0;
        while (start < line.size() && (line[start] == '\n' || line[start] == '\r' || line[start] == ' ')) {
            ++start;
        }
        if (start > 0) {
            line.erase(0, start);
        }
        if (!line.empty()) {
            std::lock_guard<std::mutex> lock(g_log_mutex);
            if (!g_last_llama_error.empty()) {
                g_last_llama_error += " | ";
            }
            g_last_llama_error += line;
            constexpr size_t kMaxErrorChars = 300;
            if (g_last_llama_error.size() > kMaxErrorChars) {
                g_last_llama_error = g_last_llama_error.substr(g_last_llama_error.size() - kMaxErrorChars);
            }
        }
    } else if (level == GGML_LOG_LEVEL_WARN) {
        LOGW("%s", text);
    }
}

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
    g_sys_checkpoint_state.clear();
    g_sys_checkpoint_tokens.clear();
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

std::vector<ggml_backend_dev_t> select_devices(bool npuMode, bool gpuMode) {
    std::vector<ggml_backend_dev_t> devs;
    const size_t nReg = ggml_backend_reg_count();
    for (size_t i = 0; i < nReg; ++i) {
        ggml_backend_reg_t reg = ggml_backend_reg_get(i);
        if (!reg) continue;
        const char * regName = ggml_backend_reg_name(reg);
        const size_t nDev = ggml_backend_reg_dev_count(reg);
        for (size_t j = 0; j < nDev; ++j) {
            ggml_backend_dev_t dev = ggml_backend_reg_dev_get(reg, j);
            if (!dev) continue;
            const char * devName = ggml_backend_dev_name(dev);
            const char * name = devName ? devName : (regName ? regName : "");
            const bool isNpu =
                (strstr(name, "G6NPU") != nullptr || strstr(name, "g6npu") != nullptr) ||
                (regName && (strstr(regName, "G6NPU") != nullptr || strstr(regName, "g6npu") != nullptr));
            const bool isVulkan =
                (strstr(name, "Vulkan") != nullptr || strstr(name, "vulkan") != nullptr) ||
                (regName && (strstr(regName, "Vulkan") != nullptr || strstr(regName, "vulkan") != nullptr));
            const bool isCpu =
                (ggml_backend_dev_type(dev) == GGML_BACKEND_DEVICE_TYPE_CPU) ||
                (strstr(name, "CPU") != nullptr);

            if (npuMode) {
                if (isNpu && !isVulkan) {
                    devs.push_back(dev);
                }
            } else if (gpuMode) {
                if (isVulkan && !isNpu) {
                    devs.push_back(dev);
                }
            } else {
                if (isCpu && !isNpu && !isVulkan) {
                    devs.push_back(dev);
                }
            }
        }
    }
    devs.push_back(nullptr);
    return devs;
}

std::string format_device_list(const std::vector<ggml_backend_dev_t> & devs) {
    std::string out;
    for (ggml_backend_dev_t dev : devs) {
        if (!dev) break;
        const char * name = ggml_backend_dev_name(dev);
        if (!out.empty()) out += ",";
        out += name ? name : "?";
    }
    return out.empty() ? "default" : out;
}

int read_gguf_block_count(const std::string & path) {
    gguf_init_params gp = { /*no_alloc=*/true, /*ctx=*/nullptr };
    gguf_context * ctx = gguf_init_from_file(path.c_str(), gp);
    if (!ctx) return 32;

    int blocks = 32;
    constexpr const char * kSuffix = ".block_count";
    const size_t suffixLen = strlen(kSuffix);
    const int64_t nKv = gguf_get_n_kv(ctx);
    for (int64_t i = 0; i < nKv; ++i) {
        const char * key = gguf_get_key(ctx, i);
        if (!key) continue;
        const size_t keyLen = strlen(key);
        if (keyLen >= suffixLen && strcmp(key + keyLen - suffixLen, kSuffix) == 0) {
            const gguf_type t = gguf_get_kv_type(ctx, i);
            int64_t val = 0;
            if (t == GGUF_TYPE_UINT32) {
                val = static_cast<int64_t>(gguf_get_val_u32(ctx, i));
            } else if (t == GGUF_TYPE_INT32) {
                val = static_cast<int64_t>(gguf_get_val_i32(ctx, i));
            } else if (t == GGUF_TYPE_UINT64) {
                val = static_cast<int64_t>(gguf_get_val_u64(ctx, i));
            }
            if (val > 0) {
                blocks = static_cast<int>(std::max<int64_t>(1, std::min<int64_t>(256, val)));
                break;
            }
        }
    }
    gguf_free(ctx);
    return blocks;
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
        setenv("G6NPU_ALLOW_CPU", "1", 1);
        setenv("G6NPU_ATTN_MIN", "1024", 1);
        setenv("G6NPU_ATTN_SEG", "1024", 1);
        setenv("G6NPU_PACK_THREADS", "3", 1);
        g_npu_requested = true;
    } else {
        setenv("GGML_DISABLE_G6NPU", "1", 1);
        g_npu_requested = false;
    }

    if (!g_backend_initialized) {
        llama_log_set(paios_llama_log_cb, nullptr);
        llama_backend_init();
        g_backend_initialized = true;
    }

    g_npu_active = g_npu_requested && has_g6npu_backend();
    const bool vulkanAvailable = has_vulkan_backend();
    const std::string backends = list_backends();
    LOGI("Backend initialized: npu_requested=%d npu_active=%d vulkan_available=%d backends=%s",
         g_npu_requested ? 1 : 0, g_npu_active ? 1 : 0, vulkanAvailable ? 1 : 0, backends.c_str());

    std::ostringstream oss;
    oss << "{\"ok\":true"
        << ",\"npu_requested\":" << (g_npu_requested ? "true" : "false")
        << ",\"npu_active\":" << (g_npu_active ? "true" : "false")
        << ",\"gpu_active\":" << (g_gpu_active ? "true" : "false")
        << ",\"vulkan_available\":" << (vulkanAvailable ? "true" : "false")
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
    jboolean useNpu,
    jboolean useGpu,
    jint kvCacheType,
    jint gpuLayerPercent
) {
    std::lock_guard<std::mutex> lock(g_mutex);
    clear_last_llama_error();
    const std::string modelPath = jstring_to_std(env, jModelPath);
    if (modelPath.empty()) {
        return env->NewStringUTF("{\"ok\":false,\"error\":\"Empty model path\"}");
    }

    if (!g_backend_initialized) {
        setenv("LLAMA_MMAP_NO_PREFETCH", "1", 1);
        if (useNpu != JNI_TRUE) {
            setenv("GGML_DISABLE_G6NPU", "1", 1);
        }
        llama_log_set(paios_llama_log_cb, nullptr);
        llama_backend_init();
        g_backend_initialized = true;
    }

    unload_locked();

    llama_model_params mparams = llama_model_default_params();
    const bool vulkanAvailable = has_vulkan_backend();
    const bool npuMode = (useNpu == JNI_TRUE) && has_g6npu_backend();
    const bool gpuMode = !npuMode && (useGpu == JNI_TRUE) && vulkanAvailable;
    if (npuMode) {
        mparams.n_gpu_layers = 999;
    } else if (gpuMode) {
        if (gpuLayerPercent >= 100) {
            mparams.n_gpu_layers = 999;
        } else if (gpuLayerPercent <= 0) {
            mparams.n_gpu_layers = 0;
        } else {
            const int totalLayers = read_gguf_block_count(modelPath);
            mparams.n_gpu_layers = std::max(1, (totalLayers * static_cast<int>(gpuLayerPercent)) / 100);
        }
    } else {
        mparams.n_gpu_layers = 0;
    }
    mparams.use_extra_bufts = !npuMode;

    std::vector<ggml_backend_dev_t> selectedDevices = select_devices(npuMode, gpuMode);
    if (selectedDevices.size() > 1) {
        mparams.devices = selectedDevices.data();
    }
    const std::string selectedDevStr = format_device_list(selectedDevices);

    LOGI("Loading GGUF: %s (ctx=%d, threads=%d/%d, npu=%d, gpu=%d, vulkan_avail=%d, kv_cache=%d, gpu_layers=%d, devices=[%s])",
         modelPath.c_str(), nCtx, nThreads, nThreadsBatch,
         npuMode ? 1 : 0, gpuMode ? 1 : 0, vulkanAvailable ? 1 : 0,
         static_cast<int>(kvCacheType), mparams.n_gpu_layers, selectedDevStr.c_str());

    g_model = llama_model_load_from_file(modelPath.c_str(), mparams);
    if (!g_model) {
        const std::string err = get_last_llama_error();
        LOGE("Failed to load GGUF model: %s (%s)", modelPath.c_str(), err.c_str());
        std::string msg = "Failed to load GGUF model";
        if (!err.empty()) {
            msg += ": " + err;
        }
        std::ostringstream errOss;
        errOss << "{\"ok\":false,\"error\":\"" << json_escape(msg) << "\"}";
        return env->NewStringUTF(errOss.str().c_str());
    }

    const int hwCores = std::max(2, static_cast<int>(std::thread::hardware_concurrency()));
    const int autoThreads = npuMode ? 1 : std::clamp(hwCores / 2, 2, 6);
    const uint32_t nCtxTrain = static_cast<uint32_t>(std::max<int32_t>(0, llama_model_n_ctx_train(g_model)));
    uint32_t requestedCtx = nCtx > 0 ? static_cast<uint32_t>(nCtx) : 4096u;
    if (nCtxTrain > 0 && requestedCtx > nCtxTrain) {
        LOGW("Requested n_ctx=%u exceeds model n_ctx_train=%u; clamping to %u", requestedCtx, nCtxTrain, nCtxTrain);
        requestedCtx = nCtxTrain;
    }

    llama_context_params cparams = llama_context_default_params();
    cparams.n_ctx = requestedCtx;
    cparams.n_batch = gpuMode ? 128 : 512;
    cparams.n_ubatch = gpuMode ? 128 : 512;
    cparams.n_seq_max = 2;
    cparams.kv_unified = true;
    cparams.n_threads = nThreads > 0 ? std::min(static_cast<int>(nThreads), hwCores) : autoThreads;
    cparams.n_threads_batch = nThreadsBatch > 0 ? std::min(static_cast<int>(nThreadsBatch), hwCores) : cparams.n_threads;
    cparams.flash_attn_type = npuMode ? LLAMA_FLASH_ATTN_TYPE_ENABLED : LLAMA_FLASH_ATTN_TYPE_AUTO;
    LOGI("Context params: n_ctx=%u (train=%u), n_seq_max=%u, kv_unified=%d, threads=%d/%d (hwCores=%d)",
         cparams.n_ctx, nCtxTrain, cparams.n_seq_max, cparams.kv_unified ? 1 : 0, cparams.n_threads, cparams.n_threads_batch, hwCores);
    if (kvCacheType == 1) {
        cparams.type_k = GGML_TYPE_Q8_0;
        cparams.type_v = GGML_TYPE_Q8_0;
    } else if (kvCacheType == 2) {
        cparams.type_k = GGML_TYPE_Q4_0;
        cparams.type_v = GGML_TYPE_Q4_0;
    } else {
        cparams.type_k = GGML_TYPE_F16;
        cparams.type_v = GGML_TYPE_F16;
    }

    g_ctx = llama_init_from_model(g_model, cparams);
    if (!g_ctx) {
        const std::string firstErr = get_last_llama_error();
        if (cparams.flash_attn_type == LLAMA_FLASH_ATTN_TYPE_ENABLED || cparams.type_k != GGML_TYPE_F16) {
            LOGW("llama_init_from_model failed (%s); retrying with flash_attn=DISABLED, kv=F16",
                 firstErr.c_str());
            clear_last_llama_error();
            cparams.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_DISABLED;
            cparams.type_k = GGML_TYPE_F16;
            cparams.type_v = GGML_TYPE_F16;
            g_ctx = llama_init_from_model(g_model, cparams);
        }
        if (!g_ctx) {
            const std::string retryErr = get_last_llama_error();
            const std::string & detail = !retryErr.empty() ? retryErr : firstErr;
            LOGE("Failed to create llama_context: %s", detail.c_str());
            unload_locked();
            std::string errMsg = "Failed to create llama context";
            if (!detail.empty()) {
                errMsg += ": " + detail;
            }
            std::ostringstream errOss;
            errOss << "{\"ok\":false,\"error\":\"" << json_escape(errMsg) << "\"}";
            return env->NewStringUTF(errOss.str().c_str());
        }
    }

    g_loaded_path = modelPath;
    g_npu_active = npuMode;
    g_gpu_active = gpuMode;
    g_cached_tokens.clear();
    g_sys_checkpoint_state.clear();
    g_sys_checkpoint_tokens.clear();

    char desc[256] = {0};
    llama_model_desc(g_model, desc, sizeof(desc));

    std::ostringstream oss;
    oss << "{\"ok\":true"
        << ",\"model_desc\":\"" << json_escape(desc) << "\""
        << ",\"n_ctx\":" << llama_n_ctx(g_ctx)
        << ",\"n_ctx_train\":" << nCtxTrain
        << ",\"npu_active\":" << (npuMode ? "true" : "false")
        << ",\"gpu_active\":" << (gpuMode ? "true" : "false")
        << ",\"vulkan_available\":" << (vulkanAvailable ? "true" : "false")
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
        char archBuf[128] = {0};
        llama_model_meta_val_str(g_model, "general.architecture", archBuf, sizeof(archBuf));
        const std::string arch(archBuf);
        std::ostringstream oss;

        if (arch == "gemma" || arch == "gemma2" || arch == "gemma3" || arch == "gemma4") {
            std::string systemText;
            for (jsize i = 0; i < count; ++i) {
                if (roles[i] == "system") {
                    if (!systemText.empty()) systemText += "\n\n";
                    systemText += contents[i];
                }
            }
            bool systemFolded = false;
            for (jsize i = 0; i < count; ++i) {
                if (roles[i] == "system") continue;
                const bool isAssistant = (roles[i] == "assistant" || roles[i] == "model");
                const char * mappedRole = isAssistant ? "model" : "user";
                oss << "<start_of_turn>" << mappedRole << "\n";
                if (!isAssistant && !systemFolded && !systemText.empty()) {
                    oss << systemText << "\n\n";
                    systemFolded = true;
                }
                oss << contents[i] << "<end_of_turn>\n";
            }
            if (!systemFolded && !systemText.empty()) {
                oss << "<start_of_turn>user\n" << systemText << "<end_of_turn>\n";
            }
            oss << "<start_of_turn>model\n";
        } else if (arch == "llama") {
            oss << "<|begin_of_text|>";
            for (jsize i = 0; i < count; ++i) {
                oss << "<|start_of_header_id|>" << roles[i] << "<|end_of_header_id|>\n\n"
                    << contents[i] << "<|eot_id|>";
            }
            oss << "<|start_of_header_id|>assistant<|end_of_header_id|>\n\n";
        } else if (arch.rfind("rwkv", 0) == 0) {
            for (jsize i = 0; i < count; ++i) {
                if (roles[i] == "system") {
                    oss << "System: " << contents[i] << "\n\n";
                } else if (roles[i] == "assistant") {
                    oss << "Assistant: " << contents[i] << "\n\n";
                } else {
                    oss << "User: " << contents[i] << "\n\n";
                }
            }
            oss << "Assistant:";
        } else {
            // Default ChatML formatting
            for (jsize i = 0; i < count; ++i) {
                oss << "<|im_start|>" << roles[i] << "\n" << contents[i] << "<|im_end|>\n";
            }
            oss << "<|im_start|>assistant\n";
        }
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
    jobject callback,
    jint nKeep,
    jint seqId,
    jstring jGrammar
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

    const llama_seq_id activeSeq = (seqId == 1) ? 1 : 0;
    const std::string prompt = jstring_to_std(env, jPrompt);
    const std::string grammarStr = jstring_to_std(env, jGrammar);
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

    // Double-BOS guard: strip duplicate leading BOS if chat template already included one
    const llama_token bos = llama_vocab_bos(vocab);
    if (bos != LLAMA_TOKEN_NULL && promptTokens.size() >= 2 &&
        promptTokens[0] == bos && promptTokens[1] == bos) {
        promptTokens.erase(promptTokens.begin());
        nPrompt = static_cast<int>(promptTokens.size());
    }

    const int nCtx = static_cast<int>(llama_n_ctx(g_ctx));
    const int rawCtxSeq = static_cast<int>(llama_n_ctx_seq(g_ctx));
    const int nCtxSeq = (rawCtxSeq > 0) ? rawCtxSeq : nCtx;
    const int pinnedKeep = (activeSeq == 0) ? std::clamp(static_cast<int>(nKeep), 0, nCtxSeq / 2) : 0;
    if (nPrompt >= nCtxSeq - 32) {
        const int targetLen = std::max(pinnedKeep + 16, nCtxSeq - 256);
        if (nPrompt > targetLen) {
            const int dropCount = nPrompt - targetLen;
            const int eraseStart = std::min(pinnedKeep, nPrompt);
            const int eraseEnd = std::min(nPrompt, eraseStart + dropCount);
            if (eraseEnd > eraseStart) {
                promptTokens.erase(promptTokens.begin() + eraseStart, promptTokens.begin() + eraseEnd);
                nPrompt = static_cast<int>(promptTokens.size());
            }
        }
    }

    auto clearSeq0 = [&]() {
        g_cached_tokens.clear();
        if (!llama_memory_seq_rm(mem, 0, -1, -1)) {
            llama_memory_clear(mem, true);
        }
    };

    const bool canShift = llama_memory_can_shift(mem);
    int commonPrefix = 0;

    auto tryRestoreRecurrentCheckpoint = [&]() -> bool {
        if (canShift || g_sys_checkpoint_state.empty() || g_sys_checkpoint_tokens.empty()) {
            return false;
        }
        const size_t cpLen = g_sys_checkpoint_tokens.size();
        if (cpLen >= static_cast<size_t>(nPrompt)) {
            return false;
        }
        if (!std::equal(g_sys_checkpoint_tokens.begin(), g_sys_checkpoint_tokens.end(), promptTokens.begin())) {
            return false;
        }
        llama_memory_clear(mem, true);
        const size_t restored = llama_state_seq_set_data(
            g_ctx,
            g_sys_checkpoint_state.data(),
            g_sys_checkpoint_state.size(),
            0
        );
        if (restored == 0) {
            LOGW("Failed to restore recurrent system-prompt checkpoint; falling back to cold prefill");
            g_cached_tokens.clear();
            commonPrefix = 0;
            return false;
        }
        g_cached_tokens = g_sys_checkpoint_tokens;
        commonPrefix = static_cast<int>(cpLen);
        LOGI("Restored recurrent system-prompt checkpoint: %d / %d tokens (%zu bytes)",
             commonPrefix, nPrompt, restored);
        return true;
    };

    if (activeSeq == 1) {
        // Slot 1 (internal/title inference): preserve seq_id = 0 unless unified KV pool lacks headroom
        llama_memory_seq_rm(mem, 1, -1, -1);
        const int estTitleGen = (maxTokens > 0) ? std::min(static_cast<int>(maxTokens), 256) : 256;
        if (canShift &&
            static_cast<int>(g_cached_tokens.size()) + nPrompt + estTitleGen > nCtx) {
            LOGW("Unified KV headroom tight for seq 1 (cached=%zu + prompt=%d + gen=%d > nCtx=%d); clearing seq 0",
                 g_cached_tokens.size(), nPrompt, estTitleGen, nCtx);
            llama_memory_clear(mem, true);
            g_cached_tokens.clear();
        }
    } else {
        // Slot 0 (user chat): KV Prefix Caching against g_cached_tokens
        const int maxCommon = std::min(static_cast<int>(g_cached_tokens.size()), nPrompt - 1);
        while (commonPrefix < maxCommon &&
               g_cached_tokens[static_cast<size_t>(commonPrefix)] == promptTokens[static_cast<size_t>(commonPrefix)]) {
            ++commonPrefix;
        }

        if (commonPrefix > 0) {
            if (commonPrefix < static_cast<int>(g_cached_tokens.size())) {
                if (!llama_memory_seq_rm(mem, 0, commonPrefix, -1)) {
                    // Recurrent/hybrid architectures (e.g. RWKV) may not support partial seq_rm;
                    // try restoring the system-prompt checkpoint before falling back to a full clear.
                    if (!tryRestoreRecurrentCheckpoint()) {
                        llama_memory_clear(mem, true);
                        g_cached_tokens.clear();
                        commonPrefix = 0;
                    }
                } else {
                    g_cached_tokens.resize(static_cast<size_t>(commonPrefix));
                    LOGI("KV prefix cache hit: reused %d / %d prompt tokens", commonPrefix, nPrompt);
                }
            } else {
                // Exact prefix append: skip seq_rm so RWKV recurrent state is preserved intact
                LOGI("KV prefix cache hit (exact): reused %d / %d prompt tokens", commonPrefix, nPrompt);
            }
        } else {
            if (!tryRestoreRecurrentCheckpoint()) {
                clearSeq0();
            }
        }
    }

    auto tStart = std::chrono::steady_clock::now();

    if (onPrefillMid) {
        env->CallVoidMethod(callback, onPrefillMid, commonPrefix, nPrompt);
    }

    // Prefill only uncached suffix [commonPrefix .. nPrompt) in chunks <= n_batch for responsive progress & cancellation
    int chunk = g_gpu_active ? 128 : 256;
    const int nBatch = static_cast<int>(llama_n_batch(g_ctx));
    if (nBatch > 0) {
        chunk = std::min(chunk, nBatch);
    }
    chunk = std::max(1, chunk);

    struct BatchGuard {
        llama_batch batch;
        explicit BatchGuard(int32_t cap) : batch(llama_batch_init(cap, 0, 1)) {}
        ~BatchGuard() { llama_batch_free(batch); }
    };
    BatchGuard batchGuard(chunk);
    llama_batch & batch = batchGuard.batch;

    const int checkpointPos =
        (activeSeq == 0 && !canShift && commonPrefix == 0 && pinnedKeep > 0 && pinnedKeep < nPrompt)
            ? pinnedKeep
            : -1;

    clear_last_llama_error();
    for (int i = commonPrefix; i < nPrompt; ) {
        if (g_cancel.load()) {
            if (activeSeq == 1) {
                llama_memory_seq_rm(mem, 1, -1, -1);
            } else {
                clearSeq0();
            }
            env->CallVoidMethod(callback, onDoneMid, nPrompt, 0, static_cast<jlong>(0), 0.0);
            return;
        }
        int stepEnd = std::min(i + chunk, nPrompt);
        if (checkpointPos > i && stepEnd > checkpointPos) {
            stepEnd = checkpointPos;
        }
        const int cur = stepEnd - i;
        batch.n_tokens = cur;
        for (int k = 0; k < cur; ++k) {
            batch.token[k] = promptTokens[static_cast<size_t>(i + k)];
            batch.pos[k] = i + k;
            batch.n_seq_id[k] = 1;
            batch.seq_id[k][0] = activeSeq;
            batch.logits[k] = (i + k == nPrompt - 1) ? 1 : 0;
        }
        const int rc = llama_decode(g_ctx, batch);
        if (rc != 0) {
            const std::string detail = get_last_llama_error();
            if (activeSeq == 1) {
                llama_memory_seq_rm(mem, 1, -1, -1);
            } else {
                clearSeq0();
            }
            LOGE("llama_decode prefill failed: rc=%d pos=%d/%d commonPrefix=%d nCtx=%d nCtxSeq=%d seq=%d detail=%s",
                 rc, i, nPrompt, commonPrefix, nCtx, nCtxSeq, static_cast<int>(activeSeq), detail.c_str());
            std::ostringstream errOss;
            errOss << "llama_decode failed during prompt prefill"
                   << " (rc=" << rc
                   << ", pos=" << i << "/" << nPrompt
                   << ", commonPrefix=" << commonPrefix
                   << ", nCtx=" << nCtx
                   << ", nCtxSeq=" << nCtxSeq
                   << ", seq=" << static_cast<int>(activeSeq) << ")";
            if (!detail.empty()) {
                errOss << ": " << detail;
            }
            emitError(errOss.str());
            return;
        }
        i = stepEnd;
        if (onPrefillMid) {
            env->CallVoidMethod(callback, onPrefillMid, i, nPrompt);
        }
        if (i == checkpointPos) {
            constexpr size_t kMaxCheckpointBytes = 64u * 1024u * 1024u;
            const size_t stateSize = llama_state_seq_get_size(g_ctx, 0);
            if (stateSize > 0 && stateSize <= kMaxCheckpointBytes) {
                g_sys_checkpoint_state.resize(stateSize);
                const size_t copied = llama_state_seq_get_data(
                    g_ctx,
                    g_sys_checkpoint_state.data(),
                    stateSize,
                    0
                );
                if (copied > 0) {
                    g_sys_checkpoint_state.resize(copied);
                    g_sys_checkpoint_tokens.assign(
                        promptTokens.begin(),
                        promptTokens.begin() + checkpointPos
                    );
                    LOGI("Saved recurrent system-prompt checkpoint: %d tokens (%zu bytes)",
                         checkpointPos, copied);
                } else {
                    g_sys_checkpoint_state.clear();
                    g_sys_checkpoint_tokens.clear();
                }
            } else if (stateSize > kMaxCheckpointBytes) {
                LOGW("Skipping recurrent system-prompt checkpoint: state size %zu exceeds 64MB cap", stateSize);
                g_sys_checkpoint_state.clear();
                g_sys_checkpoint_tokens.clear();
            }
        }
    }

    int nPast = nPrompt;
    if (activeSeq == 0) {
        g_cached_tokens = promptTokens;
    }

    auto tPrefillEnd = std::chrono::steady_clock::now();
    const int64_t ttftMs = std::chrono::duration_cast<std::chrono::milliseconds>(tPrefillEnd - tStart).count();

    auto sparams = llama_sampler_chain_default_params();
    llama_sampler * smpl = llama_sampler_chain_init(sparams);
    const float topP = 0.90f;
    const uint32_t effectiveSeed = seed >= 0
        ? static_cast<uint32_t>(seed)
        : static_cast<uint32_t>(
              std::chrono::high_resolution_clock::now().time_since_epoch().count()
          );
    llama_sampler_chain_add(smpl, llama_sampler_init_penalties(llama_vocab_n_tokens(vocab), 64, 1.10f, 0.0f, 0.0f));
    llama_sampler_chain_add(smpl, llama_sampler_init_top_k(topK > 0 ? topK : 40));
    llama_sampler_chain_add(smpl, llama_sampler_init_top_p(topP > 0.0f ? topP : 0.90f, 1));
    llama_sampler_chain_add(smpl, llama_sampler_init_min_p(0.05f, 1));
    llama_sampler_chain_add(smpl, llama_sampler_init_temp(temperature >= 0.0f ? temperature : 0.7f));
    if (!grammarStr.empty()) {
        llama_sampler * gSmpl = llama_sampler_init_grammar(vocab, grammarStr.c_str(), "root");
        if (gSmpl != nullptr) {
            llama_sampler_chain_add(smpl, gSmpl);
            LOGI("GBNF grammar sampler attached (%zu bytes)", grammarStr.size());
        } else {
            LOGW("Failed to initialize GBNF grammar sampler; proceeding unconstrained");
        }
    }
    llama_sampler_chain_add(smpl, llama_sampler_init_dist(effectiveSeed));

    static const std::vector<std::string> kStopMarkers = {
        "<|im_end|>",
        "<end_of_turn>",
        "<|eot_id|>",
        "<|endoftext|>",
        "</s>",
        "\n\nUser:"
    };

    auto emitTokenChunk = [&](const std::string & s) {
        if (s.empty()) return;
        jstring js = env->NewStringUTF(s.c_str());
        if (js) {
            env->CallVoidMethod(callback, onTokenMid, js);
            env->DeleteLocalRef(js);
        }
    };

    const int limit = maxTokens > 0 ? maxTokens : 512;
    int genCount = 0;
    std::string utf8Pending;
    std::string emitBuffer;
    bool stoppedByMarker = false;
    bool kvDirty = false;

    for (int step = 0; step < limit; ++step) {
        if (g_cancel.load()) {
            kvDirty = true;
            break;
        }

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
                emitBuffer.append(utf8Pending, 0, validLen);
                utf8Pending.erase(0, validLen);

                // Check for stop markers in the accumulated emit buffer
                size_t earliestStop = std::string::npos;
                for (const auto & marker : kStopMarkers) {
                    const size_t pos = emitBuffer.find(marker);
                    if (pos != std::string::npos && pos < earliestStop) {
                        earliestStop = pos;
                    }
                }
                if (earliestStop != std::string::npos) {
                    emitTokenChunk(emitBuffer.substr(0, earliestStop));
                    emitBuffer.clear();
                    stoppedByMarker = true;
                    break;
                }

                // Hold back only a trailing suffix that could be the start of a stop marker
                size_t holdLen = 0;
                for (const auto & marker : kStopMarkers) {
                    const size_t maxCheck = std::min(emitBuffer.size(), marker.size() - 1);
                    for (size_t k = maxCheck; k > holdLen; --k) {
                        if (emitBuffer.compare(emitBuffer.size() - k, k, marker, 0, k) == 0) {
                            holdLen = k;
                            break;
                        }
                    }
                }
                const size_t safeLen = emitBuffer.size() - holdLen;
                if (safeLen > 0) {
                    emitTokenChunk(emitBuffer.substr(0, safeLen));
                    emitBuffer.erase(0, safeLen);
                }
            }
        }

        ++genCount;

        if (nPast + 1 >= nCtxSeq) {
            if (activeSeq == 1) {
                break;
            }
            const int keep = std::clamp(static_cast<int>(nKeep), 0, nCtxSeq / 2);
            const int nLeft = nPast - keep;
            const int nDiscard = std::max(1, nLeft / 2);
            const bool rmOk = (nLeft > 1) && llama_memory_can_shift(mem) &&
                llama_memory_seq_rm(mem, 0, keep, keep + nDiscard);
            if (rmOk) {
                llama_memory_seq_add(mem, 0, keep + nDiscard, -1, -nDiscard);
                nPast -= nDiscard;
                if (static_cast<int>(g_cached_tokens.size()) >= keep + nDiscard) {
                    g_cached_tokens.erase(
                        g_cached_tokens.begin() + keep,
                        g_cached_tokens.begin() + keep + nDiscard
                    );
                } else {
                    g_cached_tokens.clear();
                }
                LOGI("Context shift (seq 0): kept=%d discarded=%d nPast=%d/%d", keep, nDiscard, nPast, nCtxSeq);
            } else {
                LOGW("Context shift unsupported on this model/memory; stopping cleanly at nPast=%d/%d", nPast, nCtxSeq);
                break;
            }
        }

        batch.n_tokens = 1;
        batch.token[0] = tok;
        batch.pos[0] = nPast;
        batch.n_seq_id[0] = 1;
        batch.seq_id[0][0] = activeSeq;
        batch.logits[0] = 1;
        if (llama_decode(g_ctx, batch) != 0) {
            kvDirty = true;
            break;
        }
        ++nPast;
        if (activeSeq == 0) {
            g_cached_tokens.push_back(tok);
        }
    }

    if (!stoppedByMarker && !g_cancel.load() && !emitBuffer.empty()) {
        emitTokenChunk(emitBuffer);
        emitBuffer.clear();
    }

    if (activeSeq == 1) {
        llama_memory_seq_rm(mem, 1, -1, -1);
    } else if (kvDirty) {
        clearSeq0();
    }

    llama_sampler_free(smpl);

    auto tEnd = std::chrono::steady_clock::now();
    const double decodeSec = std::chrono::duration<double>(tEnd - tPrefillEnd).count();
    const double tps = decodeSec > 0.001 ? (static_cast<double>(genCount) / decodeSec) : 0.0;

    env->CallVoidMethod(callback, onDoneMid, nPrompt, genCount, static_cast<jlong>(ttftMs), tps);
}

JNIEXPORT jstring JNICALL
Java_page_puzzak_geminilocal_PaiosLlamaBridge_nativeSaveSessionState(
    JNIEnv * env,
    jobject /* thiz */,
    jstring jPath
) {
    std::lock_guard<std::mutex> lock(g_mutex);
    if (!g_ctx) {
        return env->NewStringUTF("{\"ok\":false,\"error\":\"No GGUF context is loaded\"}");
    }
    const std::string path = jstring_to_std(env, jPath);
    if (path.empty()) {
        return env->NewStringUTF("{\"ok\":false,\"error\":\"Empty session state path\"}");
    }
    const size_t written = llama_state_seq_save_file(
        g_ctx,
        path.c_str(),
        0,
        g_cached_tokens.data(),
        g_cached_tokens.size()
    );
    if (written == 0) {
        return env->NewStringUTF("{\"ok\":false,\"error\":\"Failed to save session state\"}");
    }
    std::ostringstream oss;
    oss << "{\"ok\":true,\"bytes\":" << written << ",\"tokens\":" << g_cached_tokens.size() << "}";
    return env->NewStringUTF(oss.str().c_str());
}

JNIEXPORT jstring JNICALL
Java_page_puzzak_geminilocal_PaiosLlamaBridge_nativeLoadSessionState(
    JNIEnv * env,
    jobject /* thiz */,
    jstring jPath
) {
    std::lock_guard<std::mutex> lock(g_mutex);
    if (!g_ctx) {
        return env->NewStringUTF("{\"ok\":false,\"error\":\"No GGUF context is loaded\"}");
    }
    const std::string path = jstring_to_std(env, jPath);
    if (path.empty()) {
        return env->NewStringUTF("{\"ok\":false,\"error\":\"Empty session state path\"}");
    }
    const int rawCtxSeq = static_cast<int>(llama_n_ctx_seq(g_ctx));
    const int nCtxSeq = (rawCtxSeq > 0) ? rawCtxSeq : static_cast<int>(llama_n_ctx(g_ctx));
    const size_t cap = std::max<size_t>(1, static_cast<size_t>(nCtxSeq));
    std::vector<llama_token> buf(cap);
    size_t nRead = 0;
    const size_t bytesRead = llama_state_seq_load_file(
        g_ctx,
        path.c_str(),
        0,
        buf.data(),
        buf.size(),
        &nRead
    );
    if (bytesRead == 0) {
        return env->NewStringUTF("{\"ok\":false,\"error\":\"Failed to load session state\"}");
    }
    if (nRead > buf.size()) {
        nRead = buf.size();
    }
    g_cached_tokens.assign(buf.data(), buf.data() + nRead);
    std::ostringstream oss;
    oss << "{\"ok\":true,\"tokens\":" << nRead << ",\"bytes\":" << bytesRead << "}";
    return env->NewStringUTF(oss.str().c_str());
}

} // extern "C"
