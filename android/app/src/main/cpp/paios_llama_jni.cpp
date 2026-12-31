#include <jni.h>

#include <cstdint>
#include <string>
#include <vector>

#include "paios_llama_c_api.h"

namespace {

std::string jstring_to_std(JNIEnv * env, jstring s) {
    if (!s) return "";
    const char * chars = env->GetStringUTFChars(s, nullptr);
    if (!chars) return "";
    std::string out(chars);
    env->ReleaseStringUTFChars(s, chars);
    return out;
}

jstring cstr_to_jstring_and_free(JNIEnv * env, const char * ptr) {
    jstring result = env->NewStringUTF(ptr ? ptr : "");
    paios_free_string(ptr);
    return result;
}

struct JniStreamContext {
    JNIEnv * env;
    jobject callback;
    jmethodID onTokenMid;
    jmethodID onPrefillMid;
    jmethodID onDoneMid;
    jmethodID onErrorMid;
    int32_t promptTokens = 0;
};

void jni_on_token(const char * piece, int32_t /* token_count */, void * user_data) {
    auto * ctx = static_cast<JniStreamContext *>(user_data);
    if (!ctx || !piece || piece[0] == '\0' || !ctx->onTokenMid) return;
    jstring js = ctx->env->NewStringUTF(piece);
    if (js) {
        ctx->env->CallVoidMethod(ctx->callback, ctx->onTokenMid, js);
        ctx->env->DeleteLocalRef(js);
    }
}

void jni_on_prefill(int32_t done, int32_t total, void * user_data) {
    auto * ctx = static_cast<JniStreamContext *>(user_data);
    if (!ctx) return;
    ctx->promptTokens = total;
    if (ctx->onPrefillMid) {
        ctx->env->CallVoidMethod(ctx->callback, ctx->onPrefillMid, static_cast<jint>(done), static_cast<jint>(total));
    }
}

void jni_on_done(const char * /* finish_reason */, int32_t total_tokens, int64_t ttft_ms, double decode_tps, void * user_data) {
    auto * ctx = static_cast<JniStreamContext *>(user_data);
    if (!ctx || !ctx->onDoneMid) return;
    ctx->env->CallVoidMethod(
        ctx->callback,
        ctx->onDoneMid,
        static_cast<jint>(ctx->promptTokens),
        static_cast<jint>(total_tokens),
        static_cast<jlong>(ttft_ms),
        static_cast<jdouble>(decode_tps)
    );
}

void jni_on_error(const char * message, void * user_data) {
    auto * ctx = static_cast<JniStreamContext *>(user_data);
    if (!ctx || !ctx->onErrorMid) return;
    jstring js = ctx->env->NewStringUTF(message ? message : "Unknown native error");
    if (js) {
        ctx->env->CallVoidMethod(ctx->callback, ctx->onErrorMid, js);
        ctx->env->DeleteLocalRef(js);
    }
}

} // namespace

extern "C" {

JNIEXPORT jstring JNICALL
Java_page_puzzak_geminilocal_PaiosLlamaBridge_nativeInitBackend(
    JNIEnv * env,
    jobject /* thiz */,
    jstring jKernelDir,
    jstring jPackCacheDir,
    jint npuMode
) {
    const std::string kernelDir = jstring_to_std(env, jKernelDir);
    const std::string packCacheDir = jstring_to_std(env, jPackCacheDir);
    const char * res = paios_init_backend(
        kernelDir.c_str(),
        packCacheDir.c_str(),
        static_cast<int32_t>(npuMode)
    );
    return cstr_to_jstring_and_free(env, res);
}

JNIEXPORT jstring JNICALL
Java_page_puzzak_geminilocal_PaiosLlamaBridge_nativeLoadModel(
    JNIEnv * env,
    jobject /* thiz */,
    jstring jModelPath,
    jint nCtx,
    jint nThreads,
    jint nThreadsBatch,
    jint npuMode,
    jboolean useGpu,
    jint kvCacheType,
    jint gpuLayerPercent,
    jstring jMmprojPath
) {
    const std::string modelPath = jstring_to_std(env, jModelPath);
    const std::string mmprojPath = jstring_to_std(env, jMmprojPath);
    const char * res = paios_load_model(
        modelPath.c_str(),
        static_cast<int32_t>(nCtx),
        static_cast<int32_t>(nThreads),
        static_cast<int32_t>(nThreadsBatch),
        static_cast<int32_t>(npuMode),
        (useGpu == JNI_TRUE) ? 1 : 0,
        static_cast<int32_t>(kvCacheType),
        static_cast<int32_t>(gpuLayerPercent),
        mmprojPath.empty() ? nullptr : mmprojPath.c_str()
    );
    return cstr_to_jstring_and_free(env, res);
}

JNIEXPORT void JNICALL
Java_page_puzzak_geminilocal_PaiosLlamaBridge_nativeUnloadModel(
    JNIEnv * /* env */,
    jobject /* thiz */
) {
    paios_unload_model();
}

JNIEXPORT void JNICALL
Java_page_puzzak_geminilocal_PaiosLlamaBridge_nativeCancel(
    JNIEnv * /* env */,
    jobject /* thiz */
) {
    paios_cancel();
}

JNIEXPORT jstring JNICALL
Java_page_puzzak_geminilocal_PaiosLlamaBridge_nativeFormatChat(
    JNIEnv * env,
    jobject /* thiz */,
    jobjectArray jRoles,
    jobjectArray jContents
) {
    if (!jRoles || !jContents) {
        return env->NewStringUTF("");
    }
    const jsize count = env->GetArrayLength(jRoles);
    std::vector<std::string> roles(static_cast<size_t>(count));
    std::vector<std::string> contents(static_cast<size_t>(count));
    std::vector<const char *> rolePtrs(static_cast<size_t>(count));
    std::vector<const char *> contentPtrs(static_cast<size_t>(count));
    for (jsize i = 0; i < count; ++i) {
        auto r = static_cast<jstring>(env->GetObjectArrayElement(jRoles, i));
        auto c = static_cast<jstring>(env->GetObjectArrayElement(jContents, i));
        roles[static_cast<size_t>(i)] = jstring_to_std(env, r);
        contents[static_cast<size_t>(i)] = jstring_to_std(env, c);
        if (r) env->DeleteLocalRef(r);
        if (c) env->DeleteLocalRef(c);
        rolePtrs[static_cast<size_t>(i)] = roles[static_cast<size_t>(i)].c_str();
        contentPtrs[static_cast<size_t>(i)] = contents[static_cast<size_t>(i)].c_str();
    }

    const char * res = paios_format_chat(
        rolePtrs.data(),
        contentPtrs.data(),
        static_cast<int32_t>(count),
        1,
        1
    );
    return cstr_to_jstring_and_free(env, res);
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
    jstring jGrammar,
    jstring jImagePath
) {
    (void)seed;
    jclass cbClass = env->GetObjectClass(callback);
    jmethodID onTokenMid = env->GetMethodID(cbClass, "onToken", "(Ljava/lang/String;)V");
    jmethodID onDoneMid = env->GetMethodID(cbClass, "onDone", "(IIJD)V");
    jmethodID onErrorMid = env->GetMethodID(cbClass, "onError", "(Ljava/lang/String;)V");
    jmethodID onPrefillMid = env->GetMethodID(cbClass, "onPrefillProgress", "(II)V");
    if (env->ExceptionCheck()) {
        env->ExceptionClear();
        onPrefillMid = nullptr;
    }

    JniStreamContext ctx{
        env,
        callback,
        onTokenMid,
        onPrefillMid,
        onDoneMid,
        onErrorMid,
        0
    };

    const std::string prompt = jstring_to_std(env, jPrompt);
    const std::string grammar = jstring_to_std(env, jGrammar);
    const std::string imagePath = jstring_to_std(env, jImagePath);

    paios_generate_stream(
        prompt.c_str(),
        static_cast<int32_t>(maxTokens),
        static_cast<float>(temperature),
        0.90f,
        static_cast<int32_t>(topK),
        nullptr,
        static_cast<int32_t>(nKeep),
        static_cast<int32_t>(seqId),
        grammar.empty() ? nullptr : grammar.c_str(),
        imagePath.empty() ? nullptr : imagePath.c_str(),
        jni_on_token,
        jni_on_prefill,
        jni_on_done,
        jni_on_error,
        &ctx
    );
}

JNIEXPORT jstring JNICALL
Java_page_puzzak_geminilocal_PaiosLlamaBridge_nativeSaveSessionState(
    JNIEnv * env,
    jobject /* thiz */,
    jstring jPath
) {
    const std::string path = jstring_to_std(env, jPath);
    const char * res = paios_save_session_state(path.c_str(), 0);
    return cstr_to_jstring_and_free(env, res);
}

JNIEXPORT jstring JNICALL
Java_page_puzzak_geminilocal_PaiosLlamaBridge_nativeLoadSessionState(
    JNIEnv * env,
    jobject /* thiz */,
    jstring jPath
) {
    const std::string path = jstring_to_std(env, jPath);
    const char * res = paios_load_session_state(path.c_str(), 0);
    return cstr_to_jstring_and_free(env, res);
}

} // extern "C"
