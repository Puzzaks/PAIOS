#ifndef PAIOS_LLAMA_EXPORTS
#define PAIOS_LLAMA_EXPORTS
#endif

#include "paios_llama_c_api.h"

#include <algorithm>
#include <atomic>
#include <cctype>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <exception>
#include <filesystem>
#include <mutex>
#include <sstream>
#include <string>
#include <system_error>
#include <thread>
#include <vector>

#include "llama.h"
#include "ggml-backend.h"
#include "gguf.h"
#include "mtmd.h"
#include "mtmd-helper.h"

#ifdef __ANDROID__
#include <android/log.h>
#define LOG_TAG "PaiosLlamaCore"
#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, LOG_TAG, __VA_ARGS__)
#define LOGW(...) __android_log_print(ANDROID_LOG_WARN, LOG_TAG, __VA_ARGS__)
#define LOGE(...) __android_log_print(ANDROID_LOG_ERROR, LOG_TAG, __VA_ARGS__)
#else
#define LOGI(...) do { std::fprintf(stderr, "[PaiosLlamaCore][I] " __VA_ARGS__); std::fprintf(stderr, "\n"); } while (0)
#define LOGW(...) do { std::fprintf(stderr, "[PaiosLlamaCore][W] " __VA_ARGS__); std::fprintf(stderr, "\n"); } while (0)
#define LOGE(...) do { std::fprintf(stderr, "[PaiosLlamaCore][E] " __VA_ARGS__); std::fprintf(stderr, "\n"); } while (0)
#endif

namespace {

std::mutex g_mutex;
std::mutex g_log_mutex;
std::string g_last_llama_error;
llama_model * g_model = nullptr;
llama_context * g_ctx = nullptr;
mtmd_context * g_mtmd_ctx = nullptr;
std::string g_loaded_path;
std::string g_loaded_mmproj_path;
bool g_supports_vision = false;
bool g_backend_initialized = false;
bool g_npu_requested = false;
int g_npu_requested_mode = 0;
bool g_npu_active = false;
bool g_gpu_active = false;
std::vector<llama_token> g_cached_tokens;
std::vector<uint8_t> g_sys_checkpoint_state;
std::vector<llama_token> g_sys_checkpoint_tokens;
std::atomic<bool> g_cancel{false};

void set_env_var(const char * key, const char * value) {
#ifdef _WIN32
    _putenv_s(key, value ? value : "");
#else
    setenv(key, value ? value : "", 1);
#endif
}

void unset_env_var(const char * key) {
#ifdef _WIN32
    _putenv_s(key, "");
#else
    unsetenv(key);
#endif
}

const char * paios_dup_string(const std::string & s) {
    char * buf = static_cast<char *>(std::malloc(s.size() + 1));
    if (!buf) return nullptr;
    if (!s.empty()) {
        std::memcpy(buf, s.data(), s.size());
    }
    buf[s.size()] = '\0';
    return buf;
}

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

void unload_locked() {
    if (g_mtmd_ctx) {
        mtmd_free(g_mtmd_ctx);
        g_mtmd_ctx = nullptr;
    }
    if (g_ctx) {
        llama_free(g_ctx);
        g_ctx = nullptr;
    }
    if (g_model) {
        llama_model_free(g_model);
        g_model = nullptr;
    }
    g_loaded_path.clear();
    g_loaded_mmproj_path.clear();
    g_supports_vision = false;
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
                    std::snprintf(buf, sizeof(buf), "\\u%04x", c);
                    out += buf;
                } else {
                    out.push_back(static_cast<char>(c));
                }
        }
    }
    return out;
}

bool contains_icase(const char * haystack, const char * needle) {
    if (!haystack || !needle || needle[0] == '\0') return false;
    const size_t nLen = std::strlen(needle);
    for (const char * p = haystack; *p != '\0'; ++p) {
        size_t k = 0;
        while (k < nLen && p[k] != '\0' &&
               std::tolower(static_cast<unsigned char>(p[k])) ==
                   std::tolower(static_cast<unsigned char>(needle[k]))) {
            ++k;
        }
        if (k == nLen) return true;
    }
    return false;
}

bool has_g6npu_backend() {
    const size_t n = ggml_backend_reg_count();
    for (size_t i = 0; i < n; ++i) {
        ggml_backend_reg_t reg = ggml_backend_reg_get(i);
        if (!reg) continue;
        const char * name = ggml_backend_reg_name(reg);
        if (contains_icase(name, "g6npu")) {
            if (ggml_backend_reg_dev_count(reg) > 0) {
                return true;
            }
        }
    }
    return false;
}

bool has_g4npu_backend() {
    const size_t n = ggml_backend_reg_count();
    for (size_t i = 0; i < n; ++i) {
        ggml_backend_reg_t reg = ggml_backend_reg_get(i);
        if (!reg) continue;
        const char * name = ggml_backend_reg_name(reg);
        if (contains_icase(name, "g4npu")) {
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
        if (contains_icase(name, "vulkan")) {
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

std::vector<ggml_backend_dev_t> select_devices(int npuMode, bool gpuMode) {
    std::vector<ggml_backend_dev_t> g6Devs;
    std::vector<ggml_backend_dev_t> g4Devs;
    std::vector<ggml_backend_dev_t> vulkanDevs;
    std::vector<ggml_backend_dev_t> cpuDevs;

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
            const bool isG6Npu = contains_icase(name, "g6npu") || contains_icase(regName, "g6npu");
            const bool isG4Npu = contains_icase(name, "g4npu") || contains_icase(regName, "g4npu");
            const bool isVulkan = contains_icase(name, "vulkan") || contains_icase(regName, "vulkan");
            const bool isCpu =
                (ggml_backend_dev_type(dev) == GGML_BACKEND_DEVICE_TYPE_CPU) ||
                (std::strstr(name, "CPU") != nullptr);

            if (isG6Npu && !isVulkan) {
                g6Devs.push_back(dev);
            } else if (isG4Npu && !isVulkan) {
                g4Devs.push_back(dev);
            } else if (isVulkan && !isG6Npu && !isG4Npu) {
                vulkanDevs.push_back(dev);
            } else if (isCpu && !isG6Npu && !isG4Npu && !isVulkan) {
                cpuDevs.push_back(dev);
            }
        }
    }

    std::vector<ggml_backend_dev_t> devs;
    if (npuMode == 1) {
        devs.insert(devs.end(), g6Devs.begin(), g6Devs.end());
        devs.insert(devs.end(), cpuDevs.begin(), cpuDevs.end());
    } else if (npuMode == 2) {
        devs.insert(devs.end(), g4Devs.begin(), g4Devs.end());
        devs.insert(devs.end(), cpuDevs.begin(), cpuDevs.end());
    } else if (gpuMode) {
        devs.insert(devs.end(), vulkanDevs.begin(), vulkanDevs.end());
    } else {
        devs.insert(devs.end(), cpuDevs.begin(), cpuDevs.end());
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
    const size_t suffixLen = std::strlen(kSuffix);
    const int64_t nKv = gguf_get_n_kv(ctx);
    for (int64_t i = 0; i < nKv; ++i) {
        const char * key = gguf_get_key(ctx, i);
        if (!key) continue;
        const size_t keyLen = std::strlen(key);
        if (keyLen >= suffixLen && std::strcmp(key + keyLen - suffixLen, kSuffix) == 0) {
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

bool query_vulkan_vram(size_t & freeBytes, size_t & totalBytes) {
    freeBytes = 0;
    totalBytes = 0;
    try {
        const bool vulkanAvail = has_vulkan_backend();
        const size_t nDev = ggml_backend_dev_count();

        auto tryDevice = [&](ggml_backend_dev_t dev) {
            if (!dev) return;
            size_t f = 0;
            size_t t = 0;
            ggml_backend_dev_memory(dev, &f, &t);
            if (t > totalBytes) {
                freeBytes = f;
                totalBytes = t;
            }
        };

        for (size_t i = 0; i < nDev; ++i) {
            ggml_backend_dev_t dev = ggml_backend_dev_get(i);
            if (!dev) continue;
            const char * devName = ggml_backend_dev_name(dev);
            const char * devDesc = ggml_backend_dev_description(dev);
            if (contains_icase(devName, "vulkan") || contains_icase(devDesc, "vulkan")) {
                tryDevice(dev);
            }
        }

        if (totalBytes == 0 && vulkanAvail) {
            for (size_t i = 0; i < nDev; ++i) {
                ggml_backend_dev_t dev = ggml_backend_dev_get(i);
                if (!dev) continue;
                const enum ggml_backend_dev_type devType = ggml_backend_dev_type(dev);
                if (devType == GGML_BACKEND_DEVICE_TYPE_GPU ||
                    devType == GGML_BACKEND_DEVICE_TYPE_IGPU) {
                    tryDevice(dev);
                }
            }
        }
    } catch (...) {
        freeBytes = 0;
        totalBytes = 0;
        return false;
    }
    return totalBytes > 0;
}

uint64_t compute_gguf_total_bytes(const std::string & modelPath) {
    if (modelPath.empty()) return 0ULL;

    auto fileSizeOrZero = [](const std::string & p) -> uint64_t {
        std::error_code ec;
        const uintmax_t sz = std::filesystem::file_size(std::filesystem::u8path(p), ec);
        return (!ec && sz != static_cast<uintmax_t>(-1)) ? static_cast<uint64_t>(sz) : 0ULL;
    };

    // Detect split GGUF shard pattern: <prefix>-00001-of-0000N.gguf
    constexpr size_t kExtLen = 5; // ".gguf"
    if (modelPath.size() > kExtLen + 6) {
        const size_t dotPos = modelPath.size() - kExtLen;
        const char * ext = modelPath.c_str() + dotPos;
        if (contains_icase(ext, ".gguf")) {
            const size_t ofPos = modelPath.rfind("-of-", dotPos);
            if (ofPos != std::string::npos && ofPos > 1 && ofPos + 4 < dotPos) {
                const size_t totalDigits = dotPos - (ofPos + 4);
                bool totalAllDigits = (totalDigits >= 1 && totalDigits <= 9);
                for (size_t i = ofPos + 4; totalAllDigits && i < dotPos; ++i) {
                    if (!std::isdigit(static_cast<unsigned char>(modelPath[i]))) {
                        totalAllDigits = false;
                    }
                }
                const size_t dashPos = modelPath.rfind('-', ofPos - 1);
                if (totalAllDigits && dashPos != std::string::npos && dashPos + 1 < ofPos) {
                    const size_t idxDigits = ofPos - (dashPos + 1);
                    bool idxAllDigits = (idxDigits >= 1 && idxDigits <= 9);
                    for (size_t i = dashPos + 1; idxAllDigits && i < ofPos; ++i) {
                        if (!std::isdigit(static_cast<unsigned char>(modelPath[i]))) {
                            idxAllDigits = false;
                        }
                    }
                    if (idxAllDigits) {
                        const int totalShards = std::atoi(modelPath.substr(ofPos + 4, totalDigits).c_str());
                        if (totalShards >= 2 && totalShards <= 256) {
                            const std::string prefix = modelPath.substr(0, dashPos + 1);
                            const std::string suffix = modelPath.substr(ofPos);
                            uint64_t sumBytes = 0ULL;
                            for (int shard = 1; shard <= totalShards; ++shard) {
                                char numBuf[16];
                                std::snprintf(numBuf, sizeof(numBuf), "%0*d", static_cast<int>(idxDigits), shard);
                                sumBytes += fileSizeOrZero(prefix + numBuf + suffix);
                            }
                            if (sumBytes > 0ULL) {
                                return sumBytes;
                            }
                        }
                    }
                }
            }
        }
    }

    return fileSizeOrZero(modelPath);
}

} // namespace

extern "C" {

PAIOS_API void paios_free_string(const char * ptr) {
    if (ptr) {
        std::free(const_cast<char *>(ptr));
    }
}

PAIOS_API const char * paios_init_backend(
    const char * kernel_dir,
    const char * pack_cache_dir,
    int32_t enable_g6npu
) {
    std::lock_guard<std::mutex> lock(g_mutex);
    const std::string kernelDir = kernel_dir ? kernel_dir : "";
    const std::string packCacheDir = pack_cache_dir ? pack_cache_dir : "";

    set_env_var("LLAMA_MMAP_NO_PREFETCH", "1");
    // Always keep GGML_DISABLE_G4NPU unset so G4NPU registers in ggml_backend_registry
    // once and stays available; gate activation dynamically via G4NPU_DISABLE.
    unset_env_var("GGML_DISABLE_G4NPU");

    if (enable_g6npu == 1 && !kernelDir.empty()) {
        unset_env_var("GGML_DISABLE_G6NPU");
        set_env_var("G4NPU_DISABLE", "1");
        set_env_var("G6_TRANSPORT", "tachyon");
        set_env_var("G6_NOLOCK", "1");
        set_env_var("G6NPU_KERNELS", kernelDir.c_str());
        if (!packCacheDir.empty()) {
            set_env_var("G6NPU_PACK_CACHE", packCacheDir.c_str());
        }
        set_env_var("G6NPU_ATTN", "1");
        set_env_var("G6NPU_ALLOW_CPU", "1");
        set_env_var("G6NPU_ATTN_MIN", "1024");
        set_env_var("G6NPU_ATTN_SEG", "1024");
        set_env_var("G6NPU_PACK_THREADS", "3");
        g_npu_requested = true;
        g_npu_requested_mode = 1;
    } else if (enable_g6npu == 2 && !kernelDir.empty()) {
        unset_env_var("G4NPU_DISABLE");
        set_env_var("GGML_DISABLE_G6NPU", "1");
        set_env_var("G4_TRANSPORT", "tachyon");
        set_env_var("G4NPU_KERNELS", kernelDir.c_str());
        set_env_var("G4NPU_ALLOW_CPU", "1");
        set_env_var("G4NPU_EXPERTS", "rot");
        set_env_var("G4NPU_MIN_FREE_MB", "3500");
        set_env_var("G4NPU_VERBOSE", "1");
        unset_env_var("G4NPU_EXPERT_CLIENTS");
        set_env_var("G4NPU_MIF", "0");
        set_env_var("G4NPU_TPU_HZ", "0");
        g_npu_requested = true;
        g_npu_requested_mode = 2;
    } else {
        set_env_var("GGML_DISABLE_G6NPU", "1");
        set_env_var("G4NPU_DISABLE", "1");
        g_npu_requested = false;
        g_npu_requested_mode = 0;
    }

    if (!g_backend_initialized) {
        llama_log_set(paios_llama_log_cb, nullptr);
        llama_backend_init();
        g_backend_initialized = true;
    }

    const bool g6npuAvailable = has_g6npu_backend();
    const bool g4npuAvailable = has_g4npu_backend();
    g_npu_active = (g_npu_requested_mode == 1 && g6npuAvailable) ||
                   (g_npu_requested_mode == 2 && g4npuAvailable);
    const bool vulkanAvailable = has_vulkan_backend();
    size_t vramFreeBytes = 0;
    size_t vramTotalBytes = 0;
    if (vulkanAvailable) {
        query_vulkan_vram(vramFreeBytes, vramTotalBytes);
    }
    const std::string backends = list_backends();
    LOGI("Backend initialized: npu_mode=%d npu_requested=%d npu_active=%d g4npu_available=%d vulkan_available=%d vram_free=%zu vram_total=%zu backends=%s",
         g_npu_requested_mode, g_npu_requested ? 1 : 0, g_npu_active ? 1 : 0,
         g4npuAvailable ? 1 : 0, vulkanAvailable ? 1 : 0,
         vramFreeBytes, vramTotalBytes, backends.c_str());

    std::ostringstream oss;
    oss << "{\"ok\":true"
        << ",\"npu_requested\":" << (g_npu_requested ? "true" : "false")
        << ",\"npu_active\":" << (g_npu_active ? "true" : "false")
        << ",\"g4npu_available\":" << (g4npuAvailable ? "true" : "false")
        << ",\"gpu_active\":" << (g_gpu_active ? "true" : "false")
        << ",\"vulkan_available\":" << (vulkanAvailable ? "true" : "false")
        << ",\"vramFreeBytes\":" << vramFreeBytes
        << ",\"vramTotalBytes\":" << vramTotalBytes
        << ",\"backends\":\"" << json_escape(backends) << "\"}";
    return paios_dup_string(oss.str());
}

PAIOS_API const char * paios_load_model(
    const char * model_path,
    int32_t n_ctx,
    int32_t n_threads,
    int32_t n_threads_batch,
    int32_t use_npu,
    int32_t use_gpu,
    int32_t kv_cache_type,
    int32_t gpu_layer_percent,
    const char * mmproj_path
) {
    std::lock_guard<std::mutex> lock(g_mutex);
    clear_last_llama_error();
    const std::string modelPath = model_path ? model_path : "";
    const std::string mmprojPath = mmproj_path ? mmproj_path : "";
    if (modelPath.empty()) {
        return paios_dup_string("{\"ok\":false,\"error\":\"Empty model path\"}");
    }

    // Always keep GGML_DISABLE_G4NPU unset so G4NPU stays registered; gate via G4NPU_DISABLE.
    unset_env_var("GGML_DISABLE_G4NPU");
    if (use_npu == 2) {
        unset_env_var("G4NPU_DISABLE");
    } else {
        set_env_var("G4NPU_DISABLE", "1");
    }

    if (!g_backend_initialized) {
        set_env_var("LLAMA_MMAP_NO_PREFETCH", "1");
        if (use_npu == 0 || use_npu == 2) {
            set_env_var("GGML_DISABLE_G6NPU", "1");
        }
        llama_log_set(paios_llama_log_cb, nullptr);
        llama_backend_init();
        g_backend_initialized = true;
    }

    unload_locked();

    llama_model_params mparams = llama_model_default_params();
    const bool vulkanAvailable = has_vulkan_backend();
    int npuMode = 0;
    if (use_npu == 1 && has_g6npu_backend()) {
        npuMode = 1;
    } else if (use_npu == 2 && has_g4npu_backend()) {
        npuMode = 2;
    }
    const bool npuActive = (npuMode != 0);
    const bool gpuMode = !npuActive && (use_gpu != 0) && vulkanAvailable;
    bool mmprojOnGpu = false;
    size_t freeVram = 0;
    size_t totalVram = 0;
    if (npuActive) {
        mparams.n_gpu_layers = 999;
    } else if (gpuMode) {
        if (gpu_layer_percent <= 0) {
            mparams.n_gpu_layers = 0;
            mmprojOnGpu = false;
        } else {
            query_vulkan_vram(freeVram, totalVram);
            const uint64_t modelBytes = compute_gguf_total_bytes(modelPath);
            const uint64_t mmprojBytes = mmprojPath.empty() ? 0ULL : compute_gguf_total_bytes(mmprojPath);
            const int totalLayers = read_gguf_block_count(modelPath);
            if (totalVram > 0 && freeVram > 0 && modelBytes > 0ULL && totalLayers > 0) {
                const uint64_t freeVramU64 = static_cast<uint64_t>(freeVram);
                const uint64_t totalVramU64 = static_cast<uint64_t>(totalVram);
                const uint64_t reserve = std::clamp<uint64_t>(
                    totalVramU64 / 10ULL,
                    512ULL * 1024ULL * 1024ULL,
                    1536ULL * 1024ULL * 1024ULL
                );
                const uint64_t usableVram = freeVramU64 > reserve ? (freeVramU64 - reserve) : 0ULL;
                const uint64_t budgetBytes =
                    (usableVram * static_cast<uint64_t>(std::clamp<int32_t>(gpu_layer_percent, 0, 100))) / 100ULL;
                mmprojOnGpu = !mmprojPath.empty() && mmprojBytes > 0ULL &&
                              budgetBytes > (mmprojBytes + 512ULL * 1024ULL * 1024ULL);
                const uint64_t kvOverhead = std::max<uint64_t>(
                    256ULL * 1024ULL * 1024ULL,
                    budgetBytes / 7ULL
                );
                const uint64_t reservedForExtras = kvOverhead + (mmprojOnGpu ? mmprojBytes : 0ULL);
                const uint64_t layerBudget = budgetBytes > reservedForExtras ? (budgetBytes - reservedForExtras) : 0ULL;
                const uint64_t bytesPerLayer = std::max<uint64_t>(
                    1ULL,
                    modelBytes / static_cast<uint64_t>(totalLayers + 2)
                );
                const int targetLayers = static_cast<int>(layerBudget / bytesPerLayer);
                if (targetLayers >= totalLayers) {
                    mparams.n_gpu_layers = 999;
                } else {
                    mparams.n_gpu_layers = std::max(0, targetLayers);
                }
                LOGI("Vulkan VRAM budget: freeVram=%zu totalVram=%zu pct=%d%% budgetBytes=%llu modelBytes=%llu mmprojOnGpu=%d layers=%d/%d",
                     freeVram, totalVram, static_cast<int>(gpu_layer_percent),
                     static_cast<unsigned long long>(budgetBytes),
                     static_cast<unsigned long long>(modelBytes),
                     mmprojOnGpu ? 1 : 0, mparams.n_gpu_layers, totalLayers);
            } else {
                if (gpu_layer_percent >= 100) {
                    mparams.n_gpu_layers = 999;
                } else {
                    mparams.n_gpu_layers = std::max(1, (totalLayers * static_cast<int>(gpu_layer_percent)) / 100);
                }
                mmprojOnGpu = gpuMode && gpu_layer_percent >= 80;
                LOGI("Vulkan VRAM unreported; fallback layer-percent: pct=%d%% layers=%d/%d mmprojOnGpu=%d",
                     static_cast<int>(gpu_layer_percent), mparams.n_gpu_layers, totalLayers,
                     mmprojOnGpu ? 1 : 0);
            }
        }
    } else {
        mparams.n_gpu_layers = 0;
    }
    mparams.use_extra_bufts = !npuActive;

    std::vector<ggml_backend_dev_t> selectedDevices = select_devices(npuMode, gpuMode);
    if (selectedDevices.size() > 1) {
        mparams.devices = selectedDevices.data();
    }
    const std::string selectedDevStr = format_device_list(selectedDevices);

    LOGI("Loading GGUF: %s (ctx=%d, threads=%d/%d, npu_mode=%d, gpu=%d, vulkan_avail=%d, kv_cache=%d, gpu_layers=%d, devices=[%s], mmproj=%s)",
         modelPath.c_str(), n_ctx, n_threads, n_threads_batch,
         npuMode, gpuMode ? 1 : 0, vulkanAvailable ? 1 : 0,
         static_cast<int>(kv_cache_type), mparams.n_gpu_layers, selectedDevStr.c_str(),
         mmprojPath.empty() ? "<none>" : mmprojPath.c_str());

    uint32_t nCtxTrain = 0;
    try {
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
            return paios_dup_string(errOss.str());
        }

        const int hwCores = std::max(2, static_cast<int>(std::thread::hardware_concurrency()));
        const int autoThreads = npuActive ? 1 : std::clamp(hwCores / 2, 2, 6);
        const bool isRecurrent = llama_model_is_recurrent(g_model);
        nCtxTrain = static_cast<uint32_t>(std::max<int32_t>(0, llama_model_n_ctx_train(g_model)));
        uint32_t requestedCtx = n_ctx > 0 ? static_cast<uint32_t>(n_ctx) : 4096u;
        if (isRecurrent) {
            constexpr uint32_t kMaxRecurrentCtx = 65536u;
            if (requestedCtx > kMaxRecurrentCtx) {
                LOGW("Requested recurrent n_ctx=%u exceeds safety cap %u; clamping", requestedCtx, kMaxRecurrentCtx);
                requestedCtx = kMaxRecurrentCtx;
            }
        } else if (nCtxTrain > 0 && requestedCtx > nCtxTrain) {
            LOGW("Requested n_ctx=%u exceeds model n_ctx_train=%u; clamping to %u", requestedCtx, nCtxTrain, nCtxTrain);
            requestedCtx = nCtxTrain;
        }

        llama_context_params cparams = llama_context_default_params();
        cparams.n_ctx = requestedCtx;
        cparams.n_batch = gpuMode ? 128 : 512;
        cparams.n_ubatch = gpuMode ? 128 : 512;
        if (!mmprojPath.empty()) {
            cparams.n_batch = std::max<uint32_t>(cparams.n_batch, 512);
            cparams.n_ubatch = std::max<uint32_t>(cparams.n_ubatch, 512);
        }
        cparams.n_seq_max = 2;
        cparams.kv_unified = !isRecurrent;
        cparams.n_threads = n_threads > 0 ? std::min(static_cast<int>(n_threads), hwCores) : autoThreads;
        cparams.n_threads_batch = n_threads_batch > 0 ? std::min(static_cast<int>(n_threads_batch), hwCores) : cparams.n_threads;
        cparams.flash_attn_type = npuActive ? LLAMA_FLASH_ATTN_TYPE_ENABLED : LLAMA_FLASH_ATTN_TYPE_AUTO;
        LOGI("Context params: n_ctx=%u (train=%u, recurrent=%d), n_batch=%u, n_ubatch=%u, n_seq_max=%u, kv_unified=%d, threads=%d/%d (hwCores=%d)",
             cparams.n_ctx, nCtxTrain, isRecurrent ? 1 : 0, cparams.n_batch, cparams.n_ubatch, cparams.n_seq_max,
             cparams.kv_unified ? 1 : 0, cparams.n_threads, cparams.n_threads_batch, hwCores);
        if (kv_cache_type == 1) {
            cparams.type_k = GGML_TYPE_Q8_0;
            cparams.type_v = GGML_TYPE_Q8_0;
        } else if (kv_cache_type == 2) {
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
                return paios_dup_string(errOss.str());
            }
        }

        if (!mmprojPath.empty()) {
            mtmd_context_params mctxParams = mtmd_context_params_default();
            mctxParams.use_gpu = mmprojOnGpu;
            mctxParams.n_threads = cparams.n_threads;
            mctxParams.media_marker = mtmd_default_marker();
            mctxParams.warmup = false;
            try {
                g_mtmd_ctx = mtmd_init_from_file(mmprojPath.c_str(), g_model, mctxParams);
            } catch (const std::exception & e) {
                LOGW("mtmd_init_from_file threw with use_gpu=%d: %s", mctxParams.use_gpu ? 1 : 0, e.what());
                g_mtmd_ctx = nullptr;
            } catch (...) {
                LOGW("mtmd_init_from_file threw unknown exception with use_gpu=%d", mctxParams.use_gpu ? 1 : 0);
                g_mtmd_ctx = nullptr;
            }
            if (!g_mtmd_ctx && mmprojOnGpu) {
                LOGW("mtmd_init_from_file failed on GPU; retrying mmproj on CPU: %s", mmprojPath.c_str());
                mctxParams.use_gpu = false;
                try {
                    g_mtmd_ctx = mtmd_init_from_file(mmprojPath.c_str(), g_model, mctxParams);
                } catch (const std::exception & e) {
                    LOGW("mtmd_init_from_file CPU fallback threw: %s", e.what());
                    g_mtmd_ctx = nullptr;
                } catch (...) {
                    LOGW("mtmd_init_from_file CPU fallback threw unknown exception");
                    g_mtmd_ctx = nullptr;
                }
            }
            if (g_mtmd_ctx) {
                g_supports_vision = mtmd_support_vision(g_mtmd_ctx);
                g_loaded_mmproj_path = mmprojPath;
                LOGI("Initialized mtmd vision projector: %s (supports_vision=%d, use_gpu=%d)",
                     mmprojPath.c_str(), g_supports_vision ? 1 : 0, mctxParams.use_gpu ? 1 : 0);
            } else {
                g_supports_vision = false;
                g_loaded_mmproj_path.clear();
                LOGW("Failed to initialize mtmd context from mmproj '%s'; continuing in text-only mode",
                     mmprojPath.c_str());
            }
        }
    } catch (const std::exception & e) {
        const std::string detail = get_last_llama_error();
        LOGE("Exception during paios_load_model: %s (detail=%s)", e.what(), detail.c_str());
        unload_locked();
        std::string errMsg = std::string("Native model load error: ") + e.what();
        if (!detail.empty()) {
            errMsg += " (" + detail + ")";
        }
        std::ostringstream errOss;
        errOss << "{\"ok\":false,\"error\":\"" << json_escape(errMsg) << "\"}";
        return paios_dup_string(errOss.str());
    } catch (...) {
        const std::string detail = get_last_llama_error();
        LOGE("Unknown exception during paios_load_model (detail=%s)", detail.c_str());
        unload_locked();
        std::string errMsg = "Unknown native model load error";
        if (!detail.empty()) {
            errMsg += ": " + detail;
        }
        std::ostringstream errOss;
        errOss << "{\"ok\":false,\"error\":\"" << json_escape(errMsg) << "\"}";
        return paios_dup_string(errOss.str());
    }

    g_loaded_path = modelPath;
    g_npu_active = npuActive;
    g_gpu_active = gpuMode;
    g_cached_tokens.clear();
    g_sys_checkpoint_state.clear();
    g_sys_checkpoint_tokens.clear();

    if (vulkanAvailable) {
        query_vulkan_vram(freeVram, totalVram);
    }

    char desc[256] = {0};
    llama_model_desc(g_model, desc, sizeof(desc));

    std::ostringstream oss;
    oss << "{\"ok\":true"
        << ",\"model_desc\":\"" << json_escape(desc) << "\""
        << ",\"n_ctx\":" << llama_n_ctx(g_ctx)
        << ",\"n_ctx_train\":" << nCtxTrain
        << ",\"npu_active\":" << (npuActive ? "true" : "false")
        << ",\"gpu_active\":" << (gpuMode ? "true" : "false")
        << ",\"vulkan_available\":" << (vulkanAvailable ? "true" : "false")
        << ",\"vramFreeBytes\":" << freeVram
        << ",\"vramTotalBytes\":" << totalVram
        << ",\"supports_vision\":" << (g_supports_vision ? "true" : "false")
        << ",\"mmproj_path\":\"" << json_escape(g_loaded_mmproj_path) << "\""
        << ",\"backends\":\"" << json_escape(list_backends()) << "\"}";
    return paios_dup_string(oss.str());
}

PAIOS_API void paios_unload_model(void) {
    g_cancel.store(true);
    std::lock_guard<std::mutex> lock(g_mutex);
    unload_locked();
    LOGI("Model unloaded");
}

PAIOS_API void paios_cancel(void) {
    g_cancel.store(true);
}

PAIOS_API const char * paios_format_chat(
    const char * const * roles,
    const char * const * contents,
    int32_t count,
    int32_t add_assistant,
    int32_t enable_thinking
) {
    (void)enable_thinking;
    std::lock_guard<std::mutex> lock(g_mutex);
    if (!g_model || count <= 0 || !roles || !contents) {
        return paios_dup_string("");
    }

    const bool addAss = (add_assistant != 0);
    std::vector<std::string> roleList(static_cast<size_t>(count));
    std::vector<std::string> contentList(static_cast<size_t>(count));
    std::vector<llama_chat_message> msgs(static_cast<size_t>(count));
    for (int32_t i = 0; i < count; ++i) {
        roleList[static_cast<size_t>(i)] = roles[i] ? roles[i] : "";
        contentList[static_cast<size_t>(i)] = contents[i] ? contents[i] : "";
        msgs[static_cast<size_t>(i)] = {
            roleList[static_cast<size_t>(i)].c_str(),
            contentList[static_cast<size_t>(i)].c_str()
        };
    }

    char archBuf[128] = {0};
    llama_model_meta_val_str(g_model, "general.architecture", archBuf, sizeof(archBuf));
    const std::string arch(archBuf);

    // For RWKV models, always use the sanitized RWKV formatter directly so
    // un-sanitized \n\n sequences in System/User/Assistant turns never leak
    // through llama_chat_apply_template and prematurely terminate a turn.
    if (arch.rfind("rwkv", 0) == 0) {
        auto sanitizeRwkvContent = [](const std::string & input) -> std::string {
            std::string normalized;
            normalized.reserve(input.size());
            for (size_t idx = 0; idx < input.size(); ++idx) {
                const char c = input[idx];
                if (c == '\r') {
                    if (idx + 1 < input.size() && input[idx + 1] == '\n') {
                        ++idx;
                    }
                    normalized.push_back('\n');
                } else {
                    normalized.push_back(c);
                }
            }

            std::string collapsed;
            collapsed.reserve(normalized.size());
            bool prevNewline = false;
            for (char c : normalized) {
                if (c == '\n') {
                    if (!prevNewline) {
                        collapsed.push_back('\n');
                        prevNewline = true;
                    }
                } else {
                    collapsed.push_back(c);
                    prevNewline = false;
                }
            }

            size_t start = 0;
            while (start < collapsed.size() &&
                   std::isspace(static_cast<unsigned char>(collapsed[start]))) {
                ++start;
            }
            size_t end = collapsed.size();
            while (end > start &&
                   std::isspace(static_cast<unsigned char>(collapsed[end - 1]))) {
                --end;
            }
            return collapsed.substr(start, end - start);
        };

        std::ostringstream oss;
        for (int32_t i = 0; i < count; ++i) {
            const std::string & role = roleList[static_cast<size_t>(i)];
            const std::string sanitized = sanitizeRwkvContent(contentList[static_cast<size_t>(i)]);
            if (role == "system") {
                if (!sanitized.empty()) {
                    oss << "System: " << sanitized << "\n\n";
                }
            } else if (role == "assistant" || role == "model") {
                if (!sanitized.empty()) {
                    oss << "Assistant: " << sanitized << "\n\n";
                } else {
                    oss << "Assistant:\n\n";
                }
            } else {
                if (!sanitized.empty()) {
                    oss << "User: " << sanitized << "\n\n";
                } else {
                    oss << "User:\n\n";
                }
            }
        }
        if (addAss) {
            oss << "Assistant:";
        }
        return paios_dup_string(oss.str());
    }

    const char * tmpl = llama_model_chat_template(g_model, nullptr);
    int32_t needed = llama_chat_apply_template(tmpl, msgs.data(), msgs.size(), addAss, nullptr, 0);
    if (needed <= 0) {
        std::ostringstream oss;

        if (arch == "gemma" || arch == "gemma2" || arch == "gemma3" || arch == "gemma4") {
            std::string systemText;
            for (int32_t i = 0; i < count; ++i) {
                if (roleList[static_cast<size_t>(i)] == "system") {
                    if (!systemText.empty()) systemText += "\n\n";
                    systemText += contentList[static_cast<size_t>(i)];
                }
            }
            bool systemFolded = false;
            for (int32_t i = 0; i < count; ++i) {
                if (roleList[static_cast<size_t>(i)] == "system") continue;
                const bool isAssistant = (roleList[static_cast<size_t>(i)] == "assistant" || roleList[static_cast<size_t>(i)] == "model");
                const char * mappedRole = isAssistant ? "model" : "user";
                oss << "<start_of_turn>" << mappedRole << "\n";
                if (!isAssistant && !systemFolded && !systemText.empty()) {
                    oss << systemText << "\n\n";
                    systemFolded = true;
                }
                oss << contentList[static_cast<size_t>(i)] << "<end_of_turn>\n";
            }
            if (!systemFolded && !systemText.empty()) {
                oss << "<start_of_turn>user\n" << systemText << "<end_of_turn>\n";
            }
            if (addAss) {
                oss << "<start_of_turn>model\n";
            }
        } else if (arch == "llama") {
            oss << "<|begin_of_text|>";
            for (int32_t i = 0; i < count; ++i) {
                oss << "<|start_of_header_id|>" << roleList[static_cast<size_t>(i)] << "<|end_of_header_id|>\n\n"
                    << contentList[static_cast<size_t>(i)] << "<|eot_id|>";
            }
            if (addAss) {
                oss << "<|start_of_header_id|>assistant<|end_of_header_id|>\n\n";
            }
        } else {
            // Default ChatML formatting
            for (int32_t i = 0; i < count; ++i) {
                oss << "<|im_start|>" << roleList[static_cast<size_t>(i)] << "\n"
                    << contentList[static_cast<size_t>(i)] << "<|im_end|>\n";
            }
            if (addAss) {
                oss << "<|im_start|>assistant\n";
            }
        }
        return paios_dup_string(oss.str());
    }

    std::vector<char> buf(static_cast<size_t>(needed) + 16, 0);
    int32_t written = llama_chat_apply_template(tmpl, msgs.data(), msgs.size(), addAss, buf.data(), static_cast<int32_t>(buf.size()));
    if (written < 0) written = 0;
    return paios_dup_string(std::string(buf.data(), static_cast<size_t>(written)));
}

PAIOS_API void paios_generate_stream(
    const char * prompt,
    int32_t max_tokens,
    float temperature,
    float top_p,
    int32_t top_k,
    const char * stop_sequences_joined,
    int32_t n_keep,
    int32_t seq_id,
    const char * grammar,
    const char * image_path,
    paios_on_token_cb on_token,
    paios_on_prefill_cb on_prefill,
    paios_on_done_cb on_done,
    paios_on_error_cb on_error,
    void * user_data
) {
    g_cancel.store(false);
    std::lock_guard<std::mutex> lock(g_mutex);

    auto emitError = [&](const std::string & msg) {
        if (on_error) {
            on_error(msg.c_str(), user_data);
        }
    };

    try {
    if (!g_model || !g_ctx) {
        emitError("No GGUF model is loaded");
        return;
    }

    const llama_seq_id activeSeq = (seq_id == 1) ? 1 : 0;
    const std::string promptStr = prompt ? prompt : "";
    const std::string grammarStr = grammar ? grammar : "";
    const std::string imagePath = image_path ? image_path : "";
    const bool hasImage = !imagePath.empty();
    const llama_vocab * vocab = llama_model_get_vocab(g_model);
    const bool isRecurrent = llama_model_is_recurrent(g_model);
    llama_memory_t mem = llama_get_memory(g_ctx);

    const int nCtx = static_cast<int>(llama_n_ctx(g_ctx));
    const int rawCtxSeq = static_cast<int>(llama_n_ctx_seq(g_ctx));
    const int nCtxSeq = (rawCtxSeq > 0) ? rawCtxSeq : nCtx;

    auto clearSeq0 = [&]() {
        g_cached_tokens.clear();
        if (isRecurrent || !llama_memory_seq_rm(mem, 0, -1, -1)) {
            llama_memory_clear(mem, true);
        }
    };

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

    auto tStart = std::chrono::steady_clock::now();
    int nPast = 0;

    if (hasImage) {
        if (!g_mtmd_ctx || !g_supports_vision) {
            emitError("Loaded GGUF model does not have a vision projector (mmproj)");
            return;
        }

        std::string mmPrompt = promptStr;
        const char * mediaMarker = mtmd_default_marker();
        if (mmPrompt.find(mediaMarker) == std::string::npos) {
            mmPrompt = std::string(mediaMarker) + "\n" + mmPrompt;
        }

        mtmd_helper_bitmap_wrapper bmpWrap = mtmd_helper_bitmap_init_from_file(
            g_mtmd_ctx, imagePath.c_str(), false, mtmd_helper_init_opt_default()
        );
        struct BitmapGuard {
            mtmd_helper_bitmap_wrapper wrap;
            ~BitmapGuard() {
                if (wrap.bitmap) {
                    mtmd_bitmap_free(wrap.bitmap);
                }
                if (wrap.video_ctx) {
                    mtmd_helper_video_free(wrap.video_ctx);
                }
            }
        } bmpGuard{bmpWrap};

        if (!bmpGuard.wrap.bitmap) {
            emitError("Failed to load image file for vision inference");
            return;
        }

        struct ChunksGuard {
            mtmd_input_chunks * ptr;
            ChunksGuard() : ptr(mtmd_input_chunks_init()) {}
            ~ChunksGuard() {
                if (ptr) {
                    mtmd_input_chunks_free(ptr);
                }
            }
        } chunksGuard;

        if (!chunksGuard.ptr) {
            emitError("Failed to allocate multimodal input chunks");
            return;
        }

        mtmd_input_text text{mmPrompt.c_str(), mmPrompt.size(), true, true};
        const mtmd_bitmap * bmpPtr = bmpGuard.wrap.bitmap;
        const int32_t tokRc = mtmd_tokenize(g_mtmd_ctx, chunksGuard.ptr, &text, &bmpPtr, 1);
        if (tokRc != 0) {
            emitError("Failed to tokenize multimodal prompt (rc=" + std::to_string(tokRc) + ")");
            return;
        }

        if (!llama_memory_seq_rm(mem, activeSeq, -1, -1)) {
            llama_memory_clear(mem, true);
        }
        g_cached_tokens.clear();

        const int32_t totalTokens = static_cast<int32_t>(mtmd_helper_get_n_tokens(chunksGuard.ptr));
        if (on_prefill) {
            on_prefill(0, totalTokens, user_data);
        }

        clear_last_llama_error();
        llama_pos newNPast = 0;
        const int32_t evalRc = mtmd_helper_eval_chunks(
            g_mtmd_ctx,
            g_ctx,
            chunksGuard.ptr,
            0,
            activeSeq,
            chunk,
            true,
            &newNPast
        );
        if (evalRc != 0) {
            const std::string detail = get_last_llama_error();
            if (!llama_memory_seq_rm(mem, activeSeq, -1, -1)) {
                llama_memory_clear(mem, true);
            }
            LOGE("mtmd_helper_eval_chunks failed: rc=%d totalTokens=%d seq=%d detail=%s",
                 evalRc, totalTokens, static_cast<int>(activeSeq), detail.c_str());
            std::ostringstream errOss;
            errOss << "Multimodal vision prefill failed (rc=" << evalRc << ")";
            if (!detail.empty()) {
                errOss << ": " << detail;
            }
            emitError(errOss.str());
            return;
        }

        if (on_prefill) {
            on_prefill(totalTokens, totalTokens, user_data);
        }
        nPast = static_cast<int>(newNPast);
    } else {
        const int nPromptCap = static_cast<int>(promptStr.size()) + 128;
        std::vector<llama_token> promptTokens(static_cast<size_t>(nPromptCap));
        int nPrompt = llama_tokenize(
            vocab, promptStr.c_str(), static_cast<int32_t>(promptStr.size()),
            promptTokens.data(), nPromptCap, true, true
        );
        if (nPrompt < 0) {
            promptTokens.resize(static_cast<size_t>(-nPrompt) + 16);
            nPrompt = llama_tokenize(
                vocab, promptStr.c_str(), static_cast<int32_t>(promptStr.size()),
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

        const int pinnedKeep = (activeSeq == 0) ? std::clamp(static_cast<int>(n_keep), 0, nCtxSeq / 2) : 0;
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
            const int estTitleGen = (max_tokens > 0) ? std::min(static_cast<int>(max_tokens), 256) : 256;
            if (!isRecurrent && canShift &&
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

            if (isRecurrent) {
                if (commonPrefix > 0 && commonPrefix == static_cast<int>(g_cached_tokens.size())) {
                    // Pure append on seq 0: preserve recurrent state intact and prefill only new suffix
                    LOGI("Recurrent prefix cache hit (exact append): reused %d / %d prompt tokens",
                         commonPrefix, nPrompt);
                } else {
                    // Any divergence or cold start: do a clean full memory clear and cold prefill
                    // from i = 0 so Vulkan/CPU recurrent state is never corrupted.
                    if (!g_cached_tokens.empty()) {
                        LOGI("Recurrent prefix diverged (common=%d, cached=%zu); clearing state for clean cold prefill",
                             commonPrefix, g_cached_tokens.size());
                    }
                    llama_memory_clear(mem, true);
                    g_cached_tokens.clear();
                    commonPrefix = 0;
                }
            } else if (commonPrefix > 0) {
                if (commonPrefix < static_cast<int>(g_cached_tokens.size())) {
                    if (!llama_memory_seq_rm(mem, 0, commonPrefix, -1)) {
                        // Hybrid architectures may not support partial seq_rm;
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
                    // Exact prefix append: skip seq_rm
                    LOGI("KV prefix cache hit (exact): reused %d / %d prompt tokens", commonPrefix, nPrompt);
                }
            } else {
                if (!tryRestoreRecurrentCheckpoint()) {
                    clearSeq0();
                }
            }
        }

        if (on_prefill) {
            on_prefill(commonPrefix, nPrompt, user_data);
        }

        const int checkpointPos =
            (activeSeq == 0 && !isRecurrent && !canShift && commonPrefix == 0 && pinnedKeep > 0 && pinnedKeep < nPrompt)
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
                if (on_done) {
                    on_done("cancelled", 0, 0, 0.0, user_data);
                }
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
            if (on_prefill) {
                on_prefill(i, nPrompt, user_data);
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

        nPast = nPrompt;
        if (activeSeq == 0) {
            g_cached_tokens = promptTokens;
        }
    }

    auto tPrefillEnd = std::chrono::steady_clock::now();
    const int64_t ttftMs = std::chrono::duration_cast<std::chrono::milliseconds>(tPrefillEnd - tStart).count();

    auto sparams = llama_sampler_chain_default_params();
    struct SamplerGuard {
        llama_sampler * ptr;
        explicit SamplerGuard(llama_sampler * p) : ptr(p) {}
        ~SamplerGuard() {
            if (ptr) {
                llama_sampler_free(ptr);
            }
        }
    } smplGuard(llama_sampler_chain_init(sparams));
    llama_sampler * smpl = smplGuard.ptr;
    const float effectiveTopP = top_p > 0.0f ? top_p : 0.90f;
    const uint32_t effectiveSeed = static_cast<uint32_t>(
        std::chrono::high_resolution_clock::now().time_since_epoch().count()
    );
    const int32_t penaltyLastN = 256;
    const float penaltyRepeat = isRecurrent ? 1.15f : 1.10f;
    const float penaltyFreq = isRecurrent ? 0.30f : 0.05f;
    const float penaltyPresent = isRecurrent ? 0.30f : 0.05f;
    llama_sampler_chain_add(
        smpl,
        llama_sampler_init_penalties(
            llama_vocab_n_tokens(vocab),
            penaltyLastN,
            penaltyRepeat,
            penaltyFreq,
            penaltyPresent
        )
    );
    static const char * dryBreakers[] = {"\n", ":", "\"", "*"};
    llama_sampler_chain_add(
        smpl,
        llama_sampler_init_dry(
            vocab,
            isRecurrent ? 0.8f : 0.5f,
            1.75f,
            2,
            256,
            dryBreakers,
            4
        )
    );
    llama_sampler_chain_add(smpl, llama_sampler_init_top_k(top_k > 0 ? top_k : 40));
    llama_sampler_chain_add(smpl, llama_sampler_init_top_p(effectiveTopP, 1));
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

    std::vector<std::string> stopMarkers = {
        "<|im_end|>",
        "<end_of_turn>",
        "<|eot_id|>",
        "<|endoftext|>",
        "</s>",
        "\n\nUser:",
        "\nUser:",
        "\n\nSystem:",
        "\n\nAssistant:"
    };
    if (stop_sequences_joined && stop_sequences_joined[0] != '\0') {
        const std::string joined(stop_sequences_joined);
        const char delim = (joined.find('\x1f') != std::string::npos) ? '\x1f' : '\n';
        size_t pos = 0;
        while (pos < joined.size()) {
            const size_t next = joined.find(delim, pos);
            const std::string seg = (next == std::string::npos)
                ? joined.substr(pos)
                : joined.substr(pos, next - pos);
            if (!seg.empty() &&
                std::find(stopMarkers.begin(), stopMarkers.end(), seg) == stopMarkers.end()) {
                stopMarkers.push_back(seg);
            }
            if (next == std::string::npos) break;
            pos = next + 1;
        }
    }

    int genCount = 0;
    auto emitTokenChunk = [&](const std::string & s, int32_t tokCount) {
        if (s.empty() || !on_token) return;
        on_token(s.c_str(), tokCount, user_data);
    };

    const int limit = max_tokens > 0 ? max_tokens : 512;
    std::string utf8Pending;
    std::string emitBuffer;
    bool stoppedByMarker = false;
    bool stoppedByEog = false;
    bool kvDirty = false;
    const char * finishReason = "length";

    for (int step = 0; step < limit; ++step) {
        if (g_cancel.load()) {
            kvDirty = true;
            finishReason = "cancelled";
            break;
        }

        llama_token tok = llama_sampler_sample(smpl, g_ctx, -1);
        if (llama_vocab_is_eog(vocab, tok)) {
            stoppedByEog = true;
            finishReason = "stop";
            break;
        }

        char piece[256];
        int n = llama_token_to_piece(vocab, tok, piece, sizeof(piece), 0, true);
        if (n > 0) {
            utf8Pending.append(piece, static_cast<size_t>(n));
            // Emit only valid UTF-8 prefix so callers never receive split multibyte chars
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
                for (const auto & marker : stopMarkers) {
                    const size_t pos = emitBuffer.find(marker);
                    if (pos != std::string::npos && pos < earliestStop) {
                        earliestStop = pos;
                    }
                }
                if (earliestStop != std::string::npos) {
                    emitTokenChunk(emitBuffer.substr(0, earliestStop), genCount + 1);
                    emitBuffer.clear();
                    stoppedByMarker = true;
                    finishReason = "stop";
                    break;
                }

                // Hold back only a trailing suffix that could be the start of a stop marker
                size_t holdLen = 0;
                for (const auto & marker : stopMarkers) {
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
                    emitTokenChunk(emitBuffer.substr(0, safeLen), genCount + 1);
                    emitBuffer.erase(0, safeLen);
                }
            }
        }

        ++genCount;

        if (nPast + 1 >= nCtxSeq) {
            if (activeSeq == 1) {
                finishReason = "length";
                break;
            }
            const int keep = std::clamp(static_cast<int>(n_keep), 0, nCtxSeq / 2);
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
                finishReason = "length";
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
            finishReason = "error";
            break;
        }
        ++nPast;
        if (activeSeq == 0 && !hasImage) {
            g_cached_tokens.push_back(tok);
        }
    }

    if (!stoppedByMarker && !g_cancel.load() && !emitBuffer.empty()) {
        emitTokenChunk(emitBuffer, genCount);
        emitBuffer.clear();
    }
    (void)stoppedByEog;

    if (activeSeq == 1) {
        llama_memory_seq_rm(mem, 1, -1, -1);
    } else if (kvDirty) {
        clearSeq0();
    }

    auto tEnd = std::chrono::steady_clock::now();
    const double decodeSec = std::chrono::duration<double>(tEnd - tPrefillEnd).count();
    const double tps = decodeSec > 0.001 ? (static_cast<double>(genCount) / decodeSec) : 0.0;

    if (on_done) {
        on_done(finishReason, genCount, ttftMs, tps, user_data);
    }
    } catch (const std::exception & e) {
        LOGE("Exception during paios_generate_stream: %s", e.what());
        emitError(std::string("Native inference error: ") + e.what());
    } catch (...) {
        LOGE("Unknown exception during paios_generate_stream");
        emitError("Unknown native inference error");
    }
}

PAIOS_API const char * paios_save_session_state(const char * state_path, int32_t seq_id) {
    std::lock_guard<std::mutex> lock(g_mutex);
    if (!g_ctx) {
        return paios_dup_string("{\"ok\":false,\"error\":\"No GGUF context is loaded\"}");
    }
    const std::string path = state_path ? state_path : "";
    if (path.empty()) {
        return paios_dup_string("{\"ok\":false,\"error\":\"Empty session state path\"}");
    }
    const llama_seq_id activeSeq = (seq_id == 1) ? 1 : 0;
    const llama_token * tokensData = (activeSeq == 0) ? g_cached_tokens.data() : nullptr;
    const size_t tokensCount = (activeSeq == 0) ? g_cached_tokens.size() : 0;
    const size_t written = llama_state_seq_save_file(
        g_ctx,
        path.c_str(),
        activeSeq,
        tokensData,
        tokensCount
    );
    if (written == 0) {
        return paios_dup_string("{\"ok\":false,\"error\":\"Failed to save session state\"}");
    }
    std::ostringstream oss;
    oss << "{\"ok\":true,\"bytes\":" << written << ",\"tokens\":" << tokensCount << "}";
    return paios_dup_string(oss.str());
}

PAIOS_API const char * paios_load_session_state(const char * state_path, int32_t seq_id) {
    std::lock_guard<std::mutex> lock(g_mutex);
    if (!g_ctx) {
        return paios_dup_string("{\"ok\":false,\"error\":\"No GGUF context is loaded\"}");
    }
    const std::string path = state_path ? state_path : "";
    if (path.empty()) {
        return paios_dup_string("{\"ok\":false,\"error\":\"Empty session state path\"}");
    }
    const llama_seq_id activeSeq = (seq_id == 1) ? 1 : 0;
    const int rawCtxSeq = static_cast<int>(llama_n_ctx_seq(g_ctx));
    const int nCtxSeq = (rawCtxSeq > 0) ? rawCtxSeq : static_cast<int>(llama_n_ctx(g_ctx));
    const size_t cap = std::max<size_t>(1, static_cast<size_t>(nCtxSeq));
    std::vector<llama_token> buf(cap);
    size_t nRead = 0;
    const size_t bytesRead = llama_state_seq_load_file(
        g_ctx,
        path.c_str(),
        activeSeq,
        buf.data(),
        buf.size(),
        &nRead
    );
    if (bytesRead == 0) {
        return paios_dup_string("{\"ok\":false,\"error\":\"Failed to load session state\"}");
    }
    if (nRead > buf.size()) {
        nRead = buf.size();
    }
    if (activeSeq == 0) {
        g_cached_tokens.assign(buf.data(), buf.data() + nRead);
    }
    std::ostringstream oss;
    oss << "{\"ok\":true,\"tokens\":" << nRead << ",\"bytes\":" << bytesRead << "}";
    return paios_dup_string(oss.str());
}

} // extern "C"
