## Update 1.12.8 ([1.12.8] - 2027-01-02) — Pre-Release
#### Multi-Turn Session Caching, GPU VRAM Safety, In-App Wiki, Cloud Handoff & Unified Inference Router
- **ML Kit GenAI `sessionId` Multi-Turn Caching (`#107`)**: Deterministic rotating per-chat & Android Overlay session IDs with graceful legacy AICore fallback.
- **GPU Offloading, VRAM Telemetry & Memory Safety (`#159`)**: VRAM-budget GPU offload (`5%`–`100%` slider), live post-load `Free VRAM`, Vulkan OOM crash guard + `mmproj` CPU fallback, auto-unload of Local GGUF when switching backends, and Android `onTrimMemory(TRIM_MEMORY_RUNNING_CRITICAL)` guard.
- **In-App PAIOS Wiki Reader (`#123`)**: 14 bundled PAIOS Wiki pages with 3-Tier SWR caching, `PAIOS` / `ML Kit` switcher, in-app cross-links, and top-bar Search.
- **In-Character Cloud Gemini Handoff (`#112`)**: On-device in-character handoff note composer, Material 3 preview & edit sheet, and `escalate_to_cloud` internal tool.
- **Performance & Virtualization (`#78`)**: Root `Selector` rebuild isolation, `IntroPage` unmount after onboarding, `ListView.builder` / `SliverList.builder` virtualization for Chat & Logs.
- **Desktop, Keyboard & UX Polish (`#170`)**: Remappable keyboard shortcuts, configurable `Escape` behavior, mouse back/forward navigation, wide-screen Chat Settings unlocked during active generation, opaque Settings split-pane surfaces, user message select/copy, and 8-connection parallel HTTP Range HF downloader.
- **Unified Inference Router, BYOK & MCP**: Unified `InferenceBackendAdapter` router (Phases 1 & 2), BYOK periodic `/models` reachability pings with greyed-out unreachable status & backend-aware error banner, MCP sub-tool alias routing, in-place tool call preambles, structured-role prompt cleanup, GGUF thinking triggers & `<reasoning>`/`<|begin_of_thought|>`/`<|thought|>` tag parsing, plus 4-wave domain-driven modularization & `ARCHITECTURE.md`.

## Update 1.12.7 ([1.12.7] - 2027-01-01) — Pre-Release
#### Vision GGUF Tool-Hallucination Fix & WebUI Session Pairing Gate
- **Fixed Vision GGUF Hallucinating `{"tool": "query_image"}` (`#168`, `engine_streaming.dart`, `prompt.dart`, `llama_local_service.dart`)**: Suppressed `### [AVAILABLE TOOLS]` injection on attached-image turns, strengthened the plain-text vision cue so vision GGUFs describe attached images directly instead of inventing tool JSON, added `_isKnownActiveTool()` validation to route unknown/hallucinated tool JSON into tool-free fallback while preserving `lastImagePath`, and hardened `mmproj` auto-pairing when `_localModels` is empty.
- **Fixed WebUI Session Pairing Bypass & Added Material 3 Pairing Gate (`#167` / `#146`, `local_ai_server.dart`, `remote_paios_controller.dart`, `main_web.dart`, `web_token_storage*.dart`)**: Removed legacy unauthenticated master-token injection and `Set-Cookie` on `GET /` / `index.html`, issued a per-session `SameSite=Strict` cookie strictly upon phone-approved pairing (`_handlePairStatus`), added browser `localStorage` session persistence and `401` session-revocation handling, and built the Material 3 **6-digit Pairing Gate** screen (with optional manual Bearer token entry) in the freshly rebuilt embedded WebUI (`assets/web_ui/`).

## Update 1.12.6 ([1.12.6] - 2027-01-01) — Pre-Release
#### GGUF Vision Picker, Remote API Lockout, Perf Stats, Wide-Screen Split-Pane & Tensor G4 NPU Guard
- **Fixed Vision GGUF "Add Image" Picker (`#165`, `engine.dart`)**: Replaced a stale `if (isLlamaBackend) return;` early return in `pickImageAttachment()` with `if (!isActiveBackendVisionAvailable) return;` so tapping **Add Image** on vision-capable Local GGUF models opens the Android image picker instead of silently returning after haptic feedback.
- **Fixed Remote API (BYOK) AICore Lockout (`#166`, `engine_streaming.dart`, `engine_models.dart`, `engine_remote_api.dart`, `engine_downloads.dart`, `engine_tools_mcp.dart`, `chat.dart`)**: Fixed Dart extension shadowing in `AIEngineStreaming.initEngine` that bypassed `isRemoteApiBackend` and called `gemini.init(...)` on non-AICore devices (e.g., Pixelbook `x86_64`), cancelling stale AICore download subscriptions on Remote API switch, wiring `remoteApiService.cancelGeneration()`, and routing `query_local_ai` tool calls to Remote API when active.
- **Fixed Missing Local GGUF Performance Stats in Chats & WebUI (`#164`, `PaiosLlamaPlugin.kt`, `gemini.dart`, `llama_local_service.dart`, `engine_chats.dart`, `engine_streaming.dart`, `local_ai_server.dart`, `remote_paios_controller.dart`, `elements.dart`)**: Isolated per-`seqId` cancellation maps in Android `PaiosLlamaPlugin.kt` so background `seqId = 1` title generation never cancels a finishing `seqId = 0` chat turn's `Done` telemetry; attached `ttftMs` & `tokPerSec` directly onto `AiResponse`; preserved `0 ms` KV-prefix cache-hit TTFT; fixed `0`-token fallback & Hybrid GGUF stats; wired `showPerformanceStats` & SSE `paios_trace` end-to-end into the embedded WebUI (`assets/web_ui/` rebuilt with Web-safe `llama_ffi_bridge_stub.dart`).
- **Fixed Wide-Screen / Pixelbook Settings Split-Pane & x64 Vulkan Label (`#163`, `settings.dart`, `platform_bridge_io.dart`, `main.dart`, `model_selector_dialog.dart`, `model_llama.dart`, `model_aicore.dart`, `hf_explorer.dart`, `model_remote_api.dart`, `prompt_editor.dart`, `prompt_viewer.dart`)**: Routed wide-screen shortcuts to **Local GGUF**, **Remote API**, and **Logs** through `SettingsPage` nested split-pane navigation; wrapped Settings subpages in `M3xAdaptiveContentFrame(maxWidth: 880.0)`; and fixed the Vulkan GPU Acceleration subtitle to use x64-safe copy on Android `x86_64` (Pixelbook / ChromeOS) instead of `"ARM64 CPU mode"`.
- **Tensor G4 NPU Dynamic Memory Guard & Native Stderr Log Piping (`#162`, `PaiosLlamaRuntime.kt`, `PaiosLlamaPlugin.kt`, `llama_local_service.dart`, `engine_llama.dart`, `model_llama.dart`)**: Added a process-wide POSIX `Os.pipe()` + `Os.dup2()` `stderr` forwarder (`page.puzzak.paios/llama_native_logs`) piping `ggml-g4npu` / `libg4_helper.so` and `[PaiosMem]` logs straight into **Logs & Analytics**; raised and dynamically scaled `G4NPU_MIN_FREE_MB` (disabling `G4NPU_EXPERTS=rot` when free RAM is below threshold to prevent LMKD OOM crashes); and rendered `Tight` / `May OOM` RAM fit badges on local GGUF cards.

## Update 1.12.5 ([1.12.5] - 2027-01-01) — Pre-Release
#### Shizuku Provider Permission Fix
- **Fixed `ShizukuProvider` Manifest Permission (`AndroidManifest.xml`)**: Corrected `android:permission` on `rikka.shizuku.ShizukuProvider` from the non-existent `android.permission.INTERACT_BETWEEN_USERS` to **`android.permission.INTERACT_ACROSS_USERS_FULL`** so `shizuku_server` (ADB `shell` UID 2000) is no longer rejected with `SecurityException` when delivering the binder to PAIOS.

## Update 1.12.4 ([1.12.4] - 2027-01-01) — Pre-Release
#### Shizuku Release R8 Fix & In-App Diagnostics
- **Fixed Shizuku "Service not running" in Release Builds (`proguard-rules.pro`, `PaiosFlutterEngineHolder.kt`, `PaiosShizukuPlugin.kt`, `model_llama.dart`)**: Added `-keep` rules for `rikka.shizuku.**`, `moe.shizuku.**`, `IPaiosShizukuService**`, and `PaiosShizukuUserService` (preventing R8 from stripping `IShizukuApplication$Stub` and obfuscating `BinderContainer.binder`), registered `PaiosShizukuPlugin` directly in `PaiosFlutterEngineHolder`, added sticky `BinderReceived` / `BinderDead` listeners + `requestBinderForNonProviderProcess` fallback, and added Shizuku status & action logging into **Logs & Analytics**.

## Update 1.12.3 ([1.12.3] - 2026-12-31) — Pre-Release
#### Optional Shizuku Power Tools & Low-RAM Headroom
- **Optional Shizuku Integration (`#111`, `PaiosShizukuPlugin.kt`, `PaiosShizukuUserService.kt`, `IPaiosShizukuService.aidl`, `shizuku_service.dart`, `model_llama.dart`, `engine_llama.dart`)**: Added optional `dev.rikka.shizuku:api/provider:13.1.5` support with a strictly allowlisted `UserService` (`am kill-all`, `dumpsys deviceidle whitelist`, `dumpsys meminfo`, `logcat`), **Shizuku Power Tools (Optional)** section in **Local GGUF** settings with live status, 1-tap **Grant Shizuku**, **Reclaim Background RAM** (with live freed-MB readout), **Auto-reclaim RAM before loading GGUF** toggle (`shizukuAutoReclaimRam`), and 1-tap **Whitelist from Doze** (`858` verified keys across all 6 locales).
- **Low-RAM Pre-Load Cache Flush & Tensor G4 Badge (`engine_llama.dart`, `PaiosLlamaPlugin.kt`, `model.dart`)**: Automatically flushes Flutter's image caches and hints ART GC right before native GGUF model allocation to maximize headroom on 6 GB devices (e.g., Pixel 4), and fixed Master **Model Parameters** to display the **Tensor G4 NPU** badge when active on Pixel 9.

## Update 1.12.2 ([1.12.2] - 2026-12-31) — Pre-Release
#### Tensor G4 & G6 NPU Reliability + Split-GGUF Shard Recovery
- **Low-RAM Pre-Load Cache Flush (`engine_llama.dart`, `PaiosLlamaPlugin.kt`)**: Automatically clears Flutter's image caches and hints ART GC right before native GGUF model allocation to maximize available headroom on 6 GB devices.
- **Pixel 9 Pro Tensor G4 NPU Full APK Fix (`paios_llama_core.cpp`, `build-native-llama.yml`, `PaiosLlamaRuntime.kt`, `AndroidManifest.xml`)**:
  - Fixed `G4NPU` silently failing to register (`backends=Vulkan(1),CPU(1), npu=false`) caused by `GGML_DISABLE_G4NPU=1` on first boot permanently excluding `G4NPU` from `ggml_backend_registry`, plus patched `ggml-g4npu` `ready()` and `allow_cpu()` to evaluate dynamically instead of caching `false` forever.
  - Added `<uses-native-library android:name="libedgetpu_litert.so" android:required="false" />` (`targetSdk 36`), bundled standalone ARM64 **`libg4_helper.so`** (`G4_HELPER_EXE` + `LD_LIBRARY_PATH=/system/lib64:/vendor/lib64`) so non-root Tachyon MoE spawns 6 helper clients cleanly instead of `execve("/proc/self/exe")`, enabled `G4NPU_EXPERTS=rot` + `G4NPU_MIN_FREE_MB=3500` (patching low-memory `GGML_ABORT` to a graceful fallback), and strengthened G4 kernel verification (`manifest.txt` downloaded last + `lfm2moe_d1.bin` & `fx_expert_m16.dgc0` checks).
- **Pixel 11 Pro Tensor G6 NPU Upstream Memory Fix (`pixel-tensor-npu@4efc7a4`)**: Pulled Thr45hx's `4efc7a4` fix hooking `llama.cpp` buffer free callbacks so `llama_model_free()` releases packed weights and `llama_free()` releases & detaches Tachyon attention mirrors cleanly on model unload/switch (fixing `#159` / `pixel-tensor-npu#7`), and cleared `cacheDir/g4npu` alongside `g6npu` in Storage cache cleanup.
- **Split-GGUF Missing-Shard Recovery (`hf_gguf_service.dart`, `hf_explorer.dart`, `storage.dart`)**: Added per-shard disk verification (`SplitShardStatus`), `Incomplete (X/N)` badges, 1-tap **Resume (M left)** / **Download Missing Shards** (skipping already-completed shards and `mmproj` projectors), and a recoverable **Retry Failed** banner when a multi-part download drops mid-network (`838` verified translation keys across all 6 locales).

## Update 1.12.1 ([1.12.1] - 2026-12-31) — Pre-Release
#### Multimodal Local GGUF & Zero-Root Tensor G4 NPU
- **Local GGUF Multimodality — Vision via `libmtmd` + `mmproj-*.gguf` (`#148`)**: Enabled `LLAMA_BUILD_MTMD=ON` across `arm64-v8a`, `x86_64`, and Windows `paios_llama.dll`; extended `paios_llama_c_api.h` / `paios_llama_core.cpp`, Android JNI/Kotlin, and Windows FFI (`mmprojPath` + `imagePath`); preserved & auto-enqueued companion `mmproj` projectors in HuggingFace Explorer with collision-free naming; paired local models with `mmproj` (`Vision` badge); and enabled image attachments + `<__media__>` prompts in `ChatPage` whenever a vision-capable GGUF is loaded.
- **Zero-Root Tensor G4 (Pixel 9) NPU Backend (`#150`, `GGML_G4NPU`)**: Wired upstream `pixel-tensor-npu` `g4/backends/ggml/wire_g4npu.sh` + `GGML_G4NPU=ON` into `arm64-v8a` builds; added Pixel 9 Tensor G4 detection (`isTensorG4`), `G4_TRANSPORT=tachyon` routing, **Tensor G4 NPU Acceleration (Experimental)** toggle, and in-app kernel pack downloader/remover for `xThr45hx/Tensor_G4-NPU-kernels` (`g4npu_kernels16/`).
#### Adaptive Split-Pane, Predictive Back, Windows Desktop & RWKV-7 Fixes
- **Restored Android 14+ Predictive Back (`m3x_ui` `0.1.7`)**: Replaced `PopScope(canPop: false)` + `AnimatedSwitcher` in `M3xAdaptiveMasterDetail` compact mode with a real pushed `MaterialPageRoute`, restoring native interactive predictive-back gestures across Chats and Settings.
- **Wide-Screen Split-Pane Master-Detail (`settings.dart`, `archived_chats.dart`, `news.dart`, `chats.dart`)**: Added a nested detail-pane `Navigator` inside `SettingsPage` so all 9 sub-pages (**Local GGUF**, **HF Explorer**, **Remote OpenAI API**, **Google AICore**, **Prompt Editor/Viewer**, **Add MCP Server**) keep the Settings sidebar visible on tablets, foldables, Chromebooks, and Windows; wrapped **Archived Chats** in `M3xAdaptiveMasterDetail`; and rendered **News & Updates** inside the Chats right pane on wide screens.
- **Fixed Desktop / Non-AICore Lockout (`chat.dart`, `engine.dart`, `app_config.dart`, `model.dart`, `model_llama.dart`)**: Eliminated `dynamic` extension-getter calls (`dyn.isLlamaBackend`) in `chat.dart` that caused `"AICore / Gemini Nano Unavailable"` to lock the composer even when Local GGUF or Remote OpenAI API was active; defaulted Windows to `llama_cpp`; hid Android-only AICore/Hybrid/Assistant toggles on Desktop; and showed architecture-aware CPU labels (`x64 CPU Mode` on Windows/x86_64).
- **RWKV-7 Context Recall & Endless Loop Fixes (`paios_llama_core.cpp`, `engine_llama.dart`, `llama_local_service.dart`, `llama_ffi_bridge.dart`)**: Sanitized `\n\n` inside RWKV-7 messages so system prompts & multi-paragraph turns never corrupt turn boundaries; bypassed `n_ctx_train` clamping and `kv_unified` for recurrent models with clean cold-prefill fallback on divergence; added `llama_sampler_init_dry` + `256`-token penalty window with `0.30` frequency/presence penalties to eliminate endless repetition loops; added `\nUser:` / `\n\nSystem:` / `\n\nAssistant:` stop markers; and aligned `enableThinking` + `topP = 0.90` across Android & Windows.
#### Security, Hybrid Orchestration & Trust
- **Phone-Approved WebUI Session Pairing & Session Manager (`#146`, `local_ai_server.dart`, `engine_local_server.dart`, `local_server.dart`)**: Added `POST /paios/v1/pair/request` (6-digit human-verifiable code, 120s TTL) and `GET /paios/v1/pair/status/<id>` one-shot session token handoff, prominent **Pending Pairing Requests** Approve/Deny card and **Paired Sessions** Revoke/Revoke All manager in **Local AI Server** settings with Hive persistence.
- **Mesh Extension Explicit Trust Verification (`#96`, `app_config.dart`, `engine_tools_mcp.dart`, `extensions.dart`)**: Replaced implicit package-name prefix auto-trust with explicit Hive-persisted trust (`trustedMeshPackages`), holding newly discovered external `m3x_mesh` packages under **Pending Trust Verification** (`Unverified App` badge + confirmation dialog) until the user taps **Trust & Enable** (with 1-tap **Revoke Trust**).
- **Hybrid Android AICore Foreground + Local GGUF Background Fallback (`#109`, `engine_llama.dart`, `model.dart`)**: Added opt-in **Background GGUF Fallback (Hybrid)** toggle in Master **Model Parameters** so backgrounded AICore turns (e.g., LAN API / screen-off) transparently route to a loaded Local GGUF model instead of blocking.

## Update 1.12.0 ([1.12.0] - 2026-12-31) — Pre-Release
#### Major New Features
- **OpenAI-Compatible Remote API Client — BYOK (`#158`, `remote_openai_service.dart`, `engine_remote_api.dart`, `model_remote_api.dart`, `model.dart`, `model_selector_dialog.dart`)**: Added a third first-class inference backend (`remote_api`) alongside Local GGUF and Android AICore, letting PAIOS consume any OpenAI-compatible API (**Google AI Studio**, **Ollama**, **LM Studio**, **OpenRouter**, **OpenAI**, or custom endpoints) with multiple saved profiles, live `/models` discovery + connection latency test, SSE streaming (`delta.reasoning_content` + `<think>` blocks), multimodal base64 image input, and 1-tap switching inside the unified **Switch Model** picker.
- **First-Party In-App News & Top-Bar Unread Badge (`#151`, `news_repository.dart`, `news.dart`, `chats.dart`)**: Added a blackout-resilient GitHub-hosted SWR news feed (`assets/data/news.json`) with a Material 3 **News & Updates** page and an unread-count `Badge` icon in the **Chats** top AppBar alongside Archive.
- **Curated MCP Server Directory (`#121`, `mcp_directory_repository.dart`, `extensions_add_mcp_page.dart`)**: Added a GitHub-hosted SWR curated MCP server directory (`assets/data/mcp_directory.json`) inside **Add MCP Server** with category filter chips, auth/setup badges, and 1-tap form prefill.
- **Scoped Streaming UI Rebuilds (`#78`, `paios_chat_controller.dart`, `engine.dart`, `engine_streaming.dart`, `chat.dart`)**: Decoupled high-frequency token, thought-chunk, and prefill ticks onto a dedicated `streamTick` (`ValueNotifier<int>`) so only the active streaming AI bubble and composer prefill helper rebuild per token instead of the entire widget tree.
- **ML Kit GenAI `1.0.0` `sessionId` Multi-Turn Caching (`#107`, `FlutterLocalAiPlugin.kt`, `gemini.dart`, `engine_llama.dart`)**: Wired stable per-chat `sessionId` (`paios_<chatId>`) into `GenerateContentRequest.Builder` with regex validation and automatic fallback on older AICore runtimes.
- **Device Capabilities Matrix & Contributor Credits (`#120`, `feature_matrix.dart`, `settings.dart`)**: Added a live **Device Capabilities & Credits** dashboard under **Settings → Diagnostics & Resources** summarizing Local GGUF (CPU/Vulkan/Tensor G6 NPU), Android AICore, Remote OpenAI API, Assistant/Bubbles, M3x Mesh/MCP, and Local Server status alongside clickable open-source credits.
- **Cross-Architecture Foundation (Android `x86_64` & Windows Desktop Preview)**: Extracted the native `llama.cpp` engine into a shared pure-C++17 C API (`native/paios_llama_c_api.h`, `native/paios_llama_core.cpp`), added Android `x86_64` (Pixelbook/ChromeOS) & Windows `paios_llama.dll` (AVX2 + Vulkan) CI builds, and added a zero-dependency `dart:ffi` Windows bridge (`llama_ffi_bridge.dart`).

## Update 1.11.101 ([1.11.101] - 2026-12-31) — Hotfix (Memory Safety, NPU Stability & Architecture)
#### Reliability, Memory Safety & Diagnostics
- **RAM Stability Reserve, Critical Memory Alerts & NPU Memory Telemetry (`#159`)**:
  - Added a configurable **RAM Stability Reserve** slider (`0 MB – 4.0 GB`, default `1.5 GB`) in **Local GGUF** settings wired into `evaluateRamFit()` & pre-load checks (factoring in `~1.8×` Tensor G6 NPU DMA-BUF overhead), with an explicit IME/LMKD crash warning whenever set below `1 GB` or to `0 MB`.
  - Added urgent Android high-priority **`Critical memory usage`** notifications on `TRIM_MEMORY_RUNNING_CRITICAL` / `onLowMemory()` (throttled to 60s, deep-linking directly to **Local GGUF** settings).
  - Clarified the device RAM telemetry readout to **`Free RAM: X / Y`** (plus `App: X MB` PSS when Verbose Debug is enabled), added `[PaiosMem]` system/app/DMA-BUF before/after load & unload delta logging, auto-unloaded Local GGUF when switching back to AICore, and applied safer Tensor G6 NPU defaults (`G6NPU_ATTN_MIN=1024`, `G6NPU_ATTN_SEG=1024`, `G6NPU_PACK_THREADS=3`; `824` verified keys across all 6 locales).
#### Architecture & Maintainability
- **Modularized Core Codebase (`#95`)**: Decomposed `lib/engine.dart` (`11,338 → 1,145` lines, `-89.9%`) into 10 domain `part` files under `lib/engine/`, split `extensions.dart`, `elements.dart`, `local_ai_server.dart`, and `chat.dart` composer widgets, unified 5 duplicated think-tag/control-token parsers into `lib/utils/think_tag_parser.dart` with unit tests, deduplicated `chats.dart` model selector chips, and upgraded 24 silent `catch (_) {}` blocks with diagnostic logging.
- **Live SWR Feeds, Credits & Dependencies**: Added GitHub-hosted SWR feed schemas (`assets/data/news.json` for `#151`, `assets/data/mcp_directory.json` for `#121`), added `llama.cpp`, `pixel-tensor-npu`, and `Tensor_G6-NPU-kernels` to in-app Resources & `README.md`, fixed `cancelGeneration()` during active tool execution, and merged Dependabot updates (Gradle 9.9.4, Firebase BOM 35.3.0, Play Services Tasks 18.4.1, GitHub Actions v7).

## Update 1.11.100 ([1.11.100] - 2026-12-30) — Public Release (Standalone Upgrade from v1.10)
#### Major New Features
- **Local GGUF Engine (`llama.cpp`) & Universal Android Support**: Run open-weight GGUF models (Llama 3.2, Gemma 3/4, Qwen 2.5/3, RWKV-7, LFM2.5, etc.) 100% offline directly on-device alongside Google AICore (Gemini Nano v3/v4) — unlocking PAIOS even on devices without Google AICore.
- **Built-In HuggingFace Explorer, Split GGUFs & Download Queue**: Search HuggingFace GGUFs directly in-app with parameter/quantization filters (`Q4_K_M`, `Q4_K_S`, `Q8_0`, etc.), automatic non-chat filtering (excludes ASR/TTS/embeddings/rerankers/image-gen), `Vision` (`mmproj`) badges, live KV-aware RAM-fit indicators, grouped multi-part split GGUF support (`-00001-of-0000N.gguf`), sequential multi-model FIFO download queue with pause/resume/cancel & ~1 Hz smoothed speed/ETA, plus a dedicated **Settings → Storage** manager.
- **Zero-Root Hardware Acceleration & Tuning**: Fast universal ARMv8.2-A (`+dotprod+fp16`) CPU backend, opt-in **Vulkan GPU** acceleration with configurable layer offload (`25%–100%`), and experimental zero-root **Tensor G6 NPU** support on Pixel 11 (with full-length NPU attention, NPU memory-leak fix on unload, and strict NPU/Vulkan mutual exclusivity). Also adds KV cache quantization (`F16` / `Q8_0` / `Q4_0`), dynamic device-aware CPU thread chips, context windows up to `65536` (clamped to `n_ctx_train`), and dynamic `Runtime.availableProcessors()` scaling.
- **Native `llama.cpp` Engine Upgrades & Reasoning UI**: Pinned system instructions (`n_keep`) with in-place KV shifting, unified KV cache (`kv_unified = true`, `n_seq_max = 2`) isolating background chat auto-titling on `seq_id = 1`, persistent KV / RWKV-7 state cache (`llama_state_seq_save_file` / `load_file`) + in-memory RWKV system-prompt checkpoints, native GBNF grammar-constrained decoding, and toggleable **Thinking Mode** (auto-detected from GGUF metadata, defaulted ON) streaming `<think>...</think>` and Gemma 4 `<|channel>thought...<channel|>` directly into the collapsible `ChatThoughtsBlock`.
- **Assistant Overlay & Embedded WebUI Parity**: Shared `PaiosLlamaRuntime` singleton brings full Local GGUF streaming, thinking blocks, live **Stop** button, real model attribution, and text-only `inspect_screen` to the Android Digital Assistant overlay; rebuilt embedded WebUI adds live reasoning blocks, an interactive header Model Switcher + Thinking Mode toggle, and OpenAI passthrough `reasoning_content` streaming.
- **Screen-Locked GGUF Inference & UX Polish**: Added `WAKE_LOCK` + Foreground Service promotion so Local GGUF loads and generations keep running with the screen off; split **Model Parameters** into Master + **Google AICore** + **Local GGUF** subpages with a unified **Switch Model** picker; added a 1-tap non-AICore Local GGUF setup banner on **Chats**, a **Motion Blur on Scroll** toggle & intensity slider (`25%–200%`), and an opt-in **Verbose Debug & UI Frame-Time (Jank) Monitor** in **Settings → Logs & Analytics**.
#### Key Fixes & Toolchain Upgrades Since v1.10
- **Onboarding & AICore Reliability**: Fixed Pixel 10 Pro `"Model version was not reported"` loop, added native Android `ConnectivityManager` metered/roaming Wi-Fi guards + Slide A-4 download gate & `"Use Local GGUF instead"` escape hatch, fixed Demo Mode exit when loading a GGUF, and fixed multi-line download progress wrapping.
- **Small-Model & Chat Reliability**: Accommodated small GGUFs on their native level (Qwen/Hermes `<tool_call>` & Gemma 4 `call:fn{...}` tool-call dialects, plain tool-result framing without `<untrusted_tool_output>` echoes, gentle model identity, leaked control-token sanitizer), fixed stop-generation so cancelling mid-stream preserves the user prompt & partial reply, fixed disabling **Inter-App Agentic Mesh** to strip mesh tool instructions, hid the Add Image button on text-only GGUFs, and fixed Light Mode chat canvas & chip contrast.
- **Android Toolchain**: Migrated PAIOS `:app` to AGP 9.4.0 Built-in Kotlin (JVM 17) and upgraded `m3x_mesh` to `^1.2.0`.

## Update 1.11.18 ([1.11.18] - 2026-12-29)
#### Parity, Bug Fixes & Toolchain Upgrades
- **Assistant Overlay Local GGUF Parity (`#149`, `PaiosLlamaRuntime.kt`, `PaiosLlamaPlugin.kt`, `MeshOverlayActivity.kt`)**: Lifted native Llama state and single-threaded executor into a shared singleton (`PaiosLlamaRuntime`) so the Main App and Android Digital Assistant overlay share 1 loaded GGUF safely; wired GGUF warmup, streaming, tool synthesis, inline `<think>` / `<|channel>thought` parsing, Stop-generation button, real active model author attribution, and text-only `inspect_screen` (hiding Camera/Gallery & skipping bitmap vision on text-only GGUFs).
- **Hide Add Image on Text-Only GGUFs & Filter Non-Chat Models in HF Explorer (`#147`, `chat.dart`, `engine.dart`, `hf_gguf_service.dart`, `hf_explorer.dart`)**: Hid the composer Add Image button (and drag/drop image attach + `[Image attached]` prompt injection) while Local GGUF is active; parsed HuggingFace `pipeline_tag`, `gguf.chat_template`, and `siblings` to filter out ASR (`parakeet`/`whisper`), TTS, embeddings, rerankers, and image-gen repos while surfacing a `Vision` badge on multimodal `mmproj` repos.
- **Built-in Kotlin Migration (`#135`, `#108`, `android/app/build.gradle.kts`, `pubspec.yaml`)**: Migrated PAIOS `:app` off the deprecated legacy `kotlin-android` plugin to AGP 9.4.0 Built-in Kotlin (Java/JVM 17) and bumped `m3x_mesh` to `^1.2.0` (already Built-in Kotlin), eliminating both `:app` and `m3x_mesh` KGP deprecation warnings.

## Update 1.11.17 ([1.11.17] - 2026-12-29)
#### New Features
- **Split / Sharded GGUF Support (`#143`, `llama_local_service.dart`, `hf_gguf_service.dart`, `hf_explorer.dart`, `model_llama.dart`, `storage.dart`)**: Automatically groups multi-part GGUF shards (`-00001-of-0000N.gguf`) into a single logical model across HuggingFace Explorer, Local GGUF settings, and Storage (combined total size, shard count & incomplete-shard badges, sequential download of all shards, shard-1 loading in `llama.cpp`, and unified sibling-shard deletion).
- **HuggingFace Multi-Model Download Queue (`#144`, `llama_local_service.dart`, `hf_explorer.dart`, `model_llama.dart`)**: Replaced the single-download lock with a FIFO download queue (`QueuedGgufDownload`, `enqueueDownload`, per-item cancel & clear) so users can queue multiple models and multi-part shards seamlessly.
- **1-Tap Non-AICore Local GGUF Setup Banner (`chats.dart`, `platform_bridge_io.dart`)**: Added a prominent Material 3 banner card at the top of `ChatsPage` on unsupported / Demo Mode devices with no GGUF loaded yet, jumping directly to **Local GGUF** settings in 1 tap.
#### Engine, Small-Model & UX Fixes
- **Native Reasoning & Tool-Call Dialects for Small GGUFs (`#139`, `#145`, `paios_llama_jni.cpp`, `PaiosLlamaPlugin.kt`, `llama_local_service.dart`, `engine.dart`, `elements.dart`, `local_ai_server.dart`, `remote_paios_controller.dart`)**: Enabled `special = true` in `llama_token_to_piece` (fixing dropped `</think>` and Gemma 4 `<|channel>thought` / `<channel|>` tokens), added native Gemma 4 thinking & Qwen/Hermes/Gemma 4 tool-call dialect parsing, tightened RWKV stop marker (`\n\nUser:`), added thought-only empty-turn retry, replaced `<untrusted_tool_output>` XML wrappers with plain framing on GGUF, and stripped leaked control tokens across app & WebUI.
- **RWKV Zero-Prefill & System-Prompt State Checkpoint (`paios_llama_jni.cpp`, `engine.dart`, `prompt.dart`)**: Made Local GGUF system prompts 100% static across turns (omitting dynamic per-turn doc tool toggling, tool reordering, and second-level timestamps), skipped `seq_id = 1` KV headroom wipes on recurrent models, and added an in-memory system-prompt recurrent state checkpoint (`llama_state_seq_get_data` / `set_data`).
- **De-Hardened Local GGUF Identity (`#133`, `prompt.dart`)**: Softened the Local GGUF identity prompt so small models only mention their name/model when asked instead of reciting it on every greeting.
- **Agentic Mesh Master Toggle Prompt Fix (`#141`, `engine.dart`)**: Disabling the master **Inter-App Agentic Mesh** toggle now immediately strips all sibling/mesh extension tool instructions and blocks mesh tool execution.
- **Stop Generation Preserves Turn (`#142`, `engine.dart`)**: Stopping generation mid-stream now commits the user's prompt and any partial AI response/thoughts already generated instead of erasing the entire turn.

## Update 1.11.16 ([1.11.16] - 2026-12-27)
#### New Features & Engine Upgrades
- **Toggleable Local GGUF Thinking Mode (`#28`, `PaiosLlamaPlugin.kt`, `llama_local_service.dart`, `engine.dart`, `model.dart`, `model_llama.dart`, `elements.dart`)**: Automatically detects reasoning GGUF models (RWKV-7 G1, Qwen3, DeepSeek-R1, QwQ, etc.) from GGUF metadata (`tokenizer.chat_template` / `tokenizer.ggml.tokens`), defaults Thinking Mode **ON**, streams `<think>...</think>` live into `ChatThoughtsBlock` (eliminating the CommonMark blank-pill bug), supports toggling Thinking OFF via `<think>\n</think>\n` prefill, makes auto-titling `<think>`-proof, and retroactively renders existing raw `<think>` messages in Hive.
- **Screen-Locked Local GGUF Inference (`#29`, `AndroidManifest.xml`, `PaiosBackgroundService.kt`, `PaiosLlamaPlugin.kt`)**: Added `WAKE_LOCK` permission, ref-counted `PARTIAL_WAKE_LOCK` (15-min safety timeout), and Foreground Service promotion during active GGUF model loading and generation so inference keeps running cleanly when the screen turns off.
- **WebUI Model Switcher, Thinking Toggle & Reasoning Streams (`#26`, `local_ai_server.dart`, `remote_paios_controller.dart`, `chats.dart`, `assets/web_ui/`)**: Split `<think>...</think>` into `delta.reasoning_content` in OpenAI passthrough, added defense-in-depth `<think>` parsing in `RemotePaiosController`, made the WebUI header model chip interactive (live `/v1/models` switcher + Thinking Mode toggle), and rebuilt the embedded WebUI bundle.
#### Critical Fixes
- **Fixed `200: llama_decode failed during prompt prefill` on Large OpenAI/IDE Prompts (`paios_llama_jni.cpp`)**: Enabled `cparams.kv_unified = true` alongside `n_seq_max = 2` so `seq_id = 0` uses the full `n_ctx` pool instead of being halved to `n_ctx / 2`, switched truncation/shift checks to `llama_n_ctx_seq(g_ctx)`, added unified-KV headroom guard for `seq_id = 1`, added RWKV exact-prefix recurrent state guard, added `gemma4` template fallback, and surfaced detailed `llama_decode` error diagnostics (`rc`, `pos`, `nCtxSeq`, `lastError`).

## Update 1.11.15 ([1.11.15] - 2026-12-26)
#### Critical Fixes
- **Fixed Local GGUF CPU Mode Crash (`SIGILL`) on Pixel 7 Pro / Tensor G2 & ARMv8.2 Devices (`.github/workflows/build-native-llama.yml`, `libpaios_llama.so`)**: Removed the hardcoded ARMv8.6/ARMv9 `+i8mm` instruction flag (and set `-DGGML_NATIVE=OFF`) when compiling `libpaios_llama.so`, keeping `-march=armv8.2-a+dotprod+fp16` so CPU-mode quantized matmuls run cleanly on Tensor G1/G2 (Pixel 6/7 series), Snapdragon 855/865/888, and newer ARMv9 devices alike without crashing.

## Update 1.11.14 ([1.11.14] - 2026-12-26)
#### New Features & Native `llama.cpp` Engine Upgrades
- **Pinned Primary Instructions (`n_keep`) & In-Place KV Context Shifting (`paios_llama_jni.cpp`, `lib/engine.dart`)**: Keeps system instructions permanently pinned in the KV cache and shifts out only the oldest middle turns when long chats approach `n_ctx` (with clean fallback on recurrent RWKV models), eliminating unnecessary full re-prefills.
- **Dedicated `seq_id` Slot for Title / Internal Inference (`paios_llama_jni.cpp`, `PaiosLlamaPlugin.kt`, `llama_local_service.dart`)**: Configured `n_seq_max = 2` so background chat title generation runs on `seq_id = 1` without ever evicting the user's `seq_id = 0` KV prefix cache.
- **Serialized Session State Cache (`#113`, `paios_llama_jni.cpp`, `PaiosLlamaBridge.kt`, `PaiosLlamaPlugin.kt`, `llama_local_service.dart`)**: Added `saveSessionState` / `loadSessionState` (`llama_state_seq_save_file` / `load_file`) backed by a 3-file LRU cache in `cacheDir/llama_state` (cleared alongside temp media in **Settings → Storage**) for fast KV & RWKV-7 recurrent state restore.
- **GBNF Grammar-Constrained Decoding (`paios_llama_jni.cpp`, `PaiosLlamaBridge.kt`, `PaiosLlamaPlugin.kt`, `llama_local_service.dart`)**: Added optional `grammar` (`llama_sampler_init_grammar`) support to `nativeGenerateStream` for guaranteed valid structured/tool JSON decoding.
- **Dynamic Device-Aware Hardware Limits (`#122`, `paios_llama_jni.cpp`, `PaiosLlamaPlugin.kt`, `llama_local_service.dart`, `engine.dart`, `model_llama.dart`, `hf_explorer.dart`)**: Fixed the `65536` context clamp in `engine.dart`, clamped `n_ctx` against `llama_model_n_ctx_train`, exposed `cpuCores` (`availableProcessors()`) to dynamically adapt CPU thread chips & `n_threads_batch`, and factored `kvCacheType` (`F16`/`Q8_0`/`Q4_0`) + live `availRamBytes`/`lowMemory` into `evaluateRamFit()`.
#### Fixes & UX Polish
- **Dynamic Model Identity in System Prompts (`lib/parts/prompt.dart`, `lib/engine.dart`)**: Local GGUF models now receive their real active model name (`llama.cpp`) in system instructions instead of hardcoded `"Gemini Nano"` / `"Google AICore"`.
- **Clean Text-Only Prefill Status & Pure Decode `tok/s` (`lib/pages/chat.dart`, `lib/engine.dart`)**: Removed the separate prefill progress bar box and folded `Reading prompt X / Y` cleanly into the text-only composer footer; verified pure decode `tok/s` excludes TTFT.
- **Onboarding Progress & Slide A-4 Gate (`#130`, `lib/pages/support/elements.dart`, `lib/pages/intro.dart`)**: Fixed `CardContents.progress` text truncation on narrow screens using a responsive `Wrap`, and blocked swiping/tapping **Next** past Slide A-4 while Gemini Nano is still downloading (with **Use Local GGUF instead** always available).
- **Removed Duplicate Model Selector in AICore Settings (`lib/pages/settings/model_aicore.dart`)**: Removed the redundant `Select Model` card from **Google AICore** settings (unified **Switch Model** lives on Master **Model Parameters**).

## Update 1.11.0-beta.13 ([1.11.0-beta.13] - 2026-12-26)
#### Fixes & UI Polish
- **Tensor G6 NPU / Vulkan GPU Mutual Exclusivity (`#127`, `app_config.dart`, `engine.dart`, `model_llama.dart`)**: Enforced strict mutual exclusivity between Tensor G6 NPU and Vulkan GPU toggles (auto-normalizing existing configs on load and masking `useGpu` at all `loadModel` call sites) so both accelerators can never be active simultaneously and hang on the final prefill batch; kept both toggles visible on Tensor G6 for 1-tap NPU ↔ GPU ↔ CPU switching.
- **Light Theme Contrast Fixes (`chat.dart`, `chats.dart`, `main.dart`)**: Replaced fixed-dark `ColorScheme.onPrimaryFixed` on the chat message canvas (`surfaceContainerLow`) and Chats model version chip (`surfaceContainerHigh`) so Light Mode renders with crisp, legible Material 3 contrast; upgraded fallback non-dynamic-color schemes to `ColorScheme.fromSeed`.
- **Local GGUF Status Card Pill Layout (`model_llama.dart`)**: Stacked the `Vulkan GPU Ready` badge cleanly in the right-hand column directly beneath `Tensor G6 NPU Ready` instead of below the RAM line on the left.
- **Local AI Server GGUF Passthrough Timeout (`engine.dart`)**: Raised `runOpenAiPassthroughTurn` timeout from `90s` → `240s` when running Local GGUF so large models (`RWKV-7 2.9B/7.2B`) don't time out during long prefills or multi-turn verbose replies.

## Update 1.11.0-beta.12 ([1.11.0-beta.12] - 2026-12-26)
#### Critical Fixes
- **Pixel 10 Pro `"Model version was not reported"` False-Negative Loop Fix (`FlutterLocalAiPlugin.kt`, `lib/engine.dart`)**: When Google AICore confirms `FeatureStatus.AVAILABLE` (`available == true`) but `getBaseModelName()` returns `"Unknown"` (observed on Pixel 10 Pro / regional / VPN AICore builds), PAIOS now falls back cleanly to `"gemini-nano"` instead of rejecting a ready model and looping retries.
- **Native Metered / Roaming Network Guard & Slide A-4 Wi-Fi Notice (`FlutterLocalAiPlugin.kt`, `lib/engine.dart`, `lib/pages/intro.dart`, `model_aicore.dart`, `model_selector_dialog.dart`, `assets/translations/*`)**: Added Android `ConnectivityManager` (`isActiveNetworkMetered` + `NET_CAPABILITY_NOT_ROAMING`) checks so PAIOS no longer silently auto-starts 3–4 GB Gemini Nano downloads on boot over metered/cellular/roaming networks, restored the `"AI Core is waiting for WiFi"` notice on Slide A-4's active download card, and added a confirmation dialog before manual Nano downloads over metered/roaming data (`820` verified matching keys across all 6 locales).

## Update 1.11.0-beta.11 ([1.11.0-beta.11] - 2026-12-26)
#### Critical Fixes
- **Demo Mode Exit Lock with Local GGUF (`lib/engine.dart`)**: Automatically exits Demo Mode (clearing `demo_mode_enabled` in Hive and mock `modelInfo`) whenever the user switches to Local GGUF or loads a `.gguf` model, prevents manual `setDemoMode(false)` and `checkEngine()` from letting AICore's unavailable status clobber a loaded GGUF, and guards debug auto-demo against `isLlamaBackend`.
- **Onboarding Blink / Branch Flip Fix (`lib/pages/intro.dart`, `lib/engine.dart`)**: Holds Branch A cleanly in `Checking...` while initial AICore probing is in flight and latches `_everSawAiCoreSupported` so transient timeouts never flip a supported Pixel back and forth between 7-slide Branch A and 3-slide Branch B; added a 2s backoff on `1-DOWNLOAD_ERROR` auto-retries and preserved `modelDownloadLog` across auto-retries so Slide A-4 no longer flashes.

## Update 1.11.0-beta.10 ([1.11.0-beta.10] - 2026-12-26)
#### Critical Tester Fixes
- **Pixel 11 Pro (Tensor G6) `Failed to create llama context` Fix (`paios_llama_jni.cpp`)**: Explicitly restricted `mparams.devices` to the selected backend (`[G6NPU]` vs `[Vulkan]` vs `[CPU]`) so `GGML_G6NPU` and `GGML_VULKAN` never collide inside `llama_init_from_model`, added automatic context fallback (`LLAMA_FLASH_ATTN_TYPE_DISABLED` + `F16` KV cache on retry), hooked `llama_log_set` to surface exact C++ error details in-app and in `logcat`, and clamped prefill chunk size to `llama_n_batch(g_ctx)`.
- **Pixel 10 Pro AICore Timeout & Parallel Probe Fix (`PaiosModelHelper.kt`, `lib/engine.dart`)**: Parallelized `probeAllComboStatuses()` across all 4 AICore combos with per-combo `3s` `withTimeoutOrNull` guards (preventing a slow/cold preview combo over roaming/VPN from stalling `getModelInfo()`), bumped Dart `getModelInfo` / `refreshModelInfo` timeouts from `4s`/`5s` → `12s`, and stopped clobbering cached `modelInfo` with `{}` on timeout.
- **Branch A Onboarding `"Use Local GGUF instead"` Escape Hatch (`lib/pages/intro.dart`, `assets/translations/*`)**: Added a secondary **Use Local GGUF instead** button on Slide A-4 (when AICore isn't ready/fails) and in the final-slide bottom bar so supported Pixel users are never trapped on onboarding if AICore is unavailable or slow.
- **Motion Blur on Scroll Toggle & Intensity Slider (`#110`, `lib/pages/support/paios_motion_blur.dart`, `app_config.dart`, `engine.dart`, `settings.dart` + all 15 scroll surfaces)**: Added a **Motion Blur on Scroll** toggle (zero overhead when off) and `25%–200%` intensity slider under **Settings → App & System**, wired across every scrollable screen in the app (`816` verified matching keys across all 6 locales).

## Update 1.11.0-beta.9 ([1.11.0-beta.9] - 2026-12-26)
#### New Features & Fixes
- **Verbose Debug Telemetry & UI Frame-Time (Jank) Monitor (`#106`, `lib/services/frame_jank_monitor.dart`, `analytics_service.dart`, `app_config.dart`, `engine.dart`, `settings/logs.dart`)**: Added a zero-overhead opt-in **Verbose Debug & Frame Jank Monitor** toggle under **Settings → Logs & Analytics → Developer & Testing**. Tracks UI frame drops (`>16.7ms` / `>50ms`) with 500ms anti-feedback cooldown, live frame telemetry summary (`total`, `jank`, `severe`, `worst ms`), 500-entry ring buffer cap on in-app logs, and Android `logcat` forwarding (`[PaiosJank]` / `[PaiosDiag]`) even in release builds when enabled.
- **Auto-RAG Guard & Prompt Budget on Local GGUF (`lib/engine.dart`)**: Gated `query_aicore_documentation` on Local GGUF behind PAIOS/app/device intent detection so trivial prompts (`"What is 2 + 2?"`, `"What is the capital of France?"`) no longer trigger 3,840-token doc prefills, capped injected doc payloads to `<= 1600` chars, and eliminated duplicate `[TOOL RESULT]` history injection during synthesis.
- **Pure Decode `tok/s` on Local GGUF (`lib/services/llama_local_service.dart`, `lib/engine.dart`)**: Preserved native `llama.cpp` `lastDoneTps` & `lastDoneTtftMs`, reset generation stopwatches on tool synthesis turns, and excluded TTFT prefill duration from final decode `tok/s` calculations.
- **Eager Vulkan Backend Probe & AICore Subpage Polish (`lib/services/llama_local_service.dart`, `lib/pages/settings/model_aicore.dart`)**: Automatically initializes the native backend once on first status refresh so the **Vulkan GPU** toggle is immediately visible before loading a GGUF, and cleaned up the `Select Model` subtitle inside **Google AICore** (`812` verified matching keys across all 6 locales).

## Update 1.11.0-beta.8 ([1.11.0-beta.8] - 2026-12-26)
#### New Features & UX
- **Model Settings Subpage Architecture (`lib/pages/settings/model.dart`, `model_aicore.dart`, `model_llama.dart`)**: Split the growing Model Parameters page into a clean Master **Model Parameters** hub (Active Model card with 1-tap **Switch Model** unified Nano + GGUF picker, shared generation defaults, and no redundant backend radio toggle) plus two dedicated subpages: **Google AICore (Gemini Nano)** and **Local GGUF (`llama.cpp`)**.
- **Granular `llama.cpp` Performance Controls (`paios_llama_jni.cpp`, `PaiosLlamaPlugin.kt`, `app_config.dart`, `llama_local_service.dart`, `engine.dart`, `model_llama.dart`)**:
  - **KV Cache Quantization (`type_k` / `type_v`)**: Choose `F16 (Default)`, `Q8_0 (Balanced, ~50% less KV RAM)`, or `Q4_0 (Max Context, ~75% less KV RAM)`.
  - **GPU Layer Offload (`25% / 50% / 75% / 100%`)**: Reads the model's exact `*.block_count` from the GGUF header in <1ms so Vulkan GPU users can balance speed vs Android UI smoothness on shared mobile GPUs.
  - **Expanded Context & CPU Threads**: Added `65536` context window preset and `CPU Threads` selector (`Auto`, `2`, `4`, `6`, `8`).
- **Smoothed Download Speed, ETA & Unified AICore-Style Progress Card (`llama_local_service.dart`, `model_llama.dart`, `hf_explorer.dart`)**: Switched GGUF downloads to a ~1 Hz EMA-smoothed `MB/s` readout with live `~Xm Ys left` ETA and upgraded Settings download cards to use `CardContents.progress(...)` matching Gemini Nano's download UI.
- **HuggingFace Explorer `Q4_K_S` Filter (`hf_gguf_service.dart`)**: Added `Q4_K_S` quantization filter chip alongside `Q4_K_M`, `Q5_K_M`, `Q6_K`, `Q8_0`, and `IQ4_XS` (809 verified matching keys across all 6 locales).

## Update 1.11.0-beta.7 ([1.11.0-beta.7] - 2026-12-26)
#### Fixes & Stability
- **Opt-In Vulkan GPU Toggle (`paios_llama_jni.cpp`, `PaiosLlamaPlugin.kt`, `app_config.dart`, `settings/model.dart`)**: Made Vulkan GPU offloading explicitly **opt-in (OFF by default)** via **Settings → Model Parameters → Vulkan GPU Acceleration (Experimental)** so Mali-G715 devices (Pixel 9/10) stay fast and responsive on ARM64 `+i8mm` CPU while Adreno/Snapdragon testers can still experiment with Vulkan; when GPU mode is enabled, capped `n_batch`/`n_ubatch` to `128` to prevent Android SurfaceFlinger UI freezes.
- **Large-Model Hallucination Fixes (`paios_llama_jni.cpp`, `lib/engine.dart`)**:
  - Eliminated duplicate chat history injection (no longer embedding formatted Nano history inside the GGUF system prompt alongside structured multi-turn messages) and removed the `"User's request: "` prompt wrapper on Local GGUF.
  - Switched `flash_attn_type` from forced `ENABLED` to `LLAMA_FLASH_ATTN_TYPE_AUTO` (fixing Gemma 2/3 softcapping, RWKV-7 recurrent models, and mobile Vulkan logit corruption).
  - Stripped duplicate leading BOS tokens after `llama_tokenize`, upgraded the sampler chain with `penalties(64, 1.10)` and `min_p(0.05)`, added architecture-aware chat template fallbacks (`gemma*`, `llama`, `rwkv*`, ChatML), added trailing stop-sequence holdback (`<|im_end|>`, `<end_of_turn>`, `<|eot_id|>`, `<|endoftext|>`, `</s>`, `\nUser:`), and cleared KV cache on mid-decode cancel/error.
- **GGUF-to-GGUF Switching Fixes (`PaiosLlamaPlugin.kt`, `lib/engine.dart`, `lib/pages/chat.dart`, `lib/pages/support/model_selector_dialog.dart`)**: Cancel active inference before switching models, clear stale `loadedModelPath` on load failure so C++ and Dart never desync, prevent AICore's `modelInfo` status from locking out the chat composer when Local GGUF is active/loading, and show the loading spinner on the target GGUF in the Model Selector.

## Update 1.11.0-beta.6 ([1.11.0-beta.6] - 2026-12-25)
#### New Features & Performance
- **Vulkan GPU Acceleration (`libpaios_llama.so`, `GGML_VULKAN=ON` + `GGML_G6NPU=ON`)**: Replaced the CPU-only `libpaios_llama.so` with the GitHub Actions CI-compiled Vulkan + Tensor G6 NPU build (`libvulkan.so` dynamically linked, SPIR-V compute shaders embedded). Devices with Vulkan-capable GPUs (Pixel 9/10 Mali-G715, Adreno, Immortalis, Xclipse) now automatically offload GGUF layers (`n_gpu_layers = 999`) to the GPU with zero root or Shizuku required, showing the **Vulkan GPU Ready** badge in Model Parameters.

## Update 1.11.0-beta.5 ([1.11.0-beta.5] - 2026-12-25)
#### Fixes & Performance
- **Parallel GGUF Downloader Throughput Fix (`PaiosLlamaPlugin.kt`)**: Fixed flash write-amplification & TCP contention in the native Range downloader by accumulating TCP reads into a **1 MB userspace write buffer** before flushing to `RandomAccessFile` (eliminating per-packet 4–16 KB random-offset syscalls), tuning concurrency from 6 → **3** parallel connections for steady Wi-Fi/CDN throughput, and sending `Accept-Encoding: identity` to skip transparent gzip wrapper overhead on binary `.gguf` files.

## Update 1.11.0-beta.4 ([1.11.0-beta.4] - 2026-12-25)
#### New Features & Performance
- **Native 6-Connection Parallel HTTP `Range` Downloader with Pause/Resume (`PaiosLlamaPlugin.kt`, `PaiosBackgroundService.kt`, `lib/services/llama_local_service.dart`)**: Replaced single-stream Dart downloads on Android with a native Kotlin 6-coroutine parallel HTTP `Range` downloader using 512 KB buffered `RandomAccessFile` writes, `.part.meta` chunk-level resume support, GGUF magic validation, and `StatFs` free-space checks.
- **Android Foreground Service for Background Server & Downloads (`PaiosBackgroundService.kt`, `AndroidManifest.xml`, `lib/engine.dart`)**: Added a lightweight `dataSync` foreground service that keeps PAIOS's LAN Local AI Server and multi-GB GGUF downloads alive when backgrounded or screen-off (fixing Android's Cached Apps Freezer killing the web server in the background).
- **ML Kit GenAI Prompt `1.0.0` GA & Exact `countTokens()` (`android/app/build.gradle.kts`, `FlutterLocalAiPlugin.kt`)**: Upgraded `com.google.mlkit:genai-prompt` from `1.0.0-beta5` to General Availability `1.0.0` and wired real `countTokens()` on AICore completions (with safe fallback).

## Update 1.11.0-beta.3 ([1.11.0-beta.3] - 2026-12-25)
#### Fixes & UX
- **Chats Header GGUF Loading State (`lib/pages/chats.dart`, `lib/engine.dart`)**: Show `Loading…` (`gguf_loading`) in the Chats header chip and `activeModelName` while a local GGUF model is loading instead of flashing `"No GGUF Loaded"`.
- **HuggingFace Explorer Parameter/Size & Fits-RAM Filters (`lib/services/hf_gguf_service.dart`, `lib/pages/settings/hf_explorer.dart`, `lib/pages/settings/model.dart`)**: Added `expand[]=gguf` metadata parsing (`paramCount`, `architecture`, `contextLength`, `tags`), Parameter/Size filter chips (`All`, `≤ 2B`, `2–4B`, `4–9B`, `9B+`), a `Fits RAM` file filter chip, compact `params · architecture · context` badges on every repo card, moved active custom GGUF download cards into **Installed Models** (instead of the active model status card), and resolved 2 `use_build_context_synchronously` lint infos.

## Update 1.11.0-beta.2 ([1.11.0-beta.2] - 2026-12-25)
#### New Features & Performance
- **KV Prefix Caching & Live Prefill Progress (`paios_llama_jni.cpp`, `PaiosLlamaBridge.kt`, `PaiosLlamaPlugin.kt`, `lib/services/llama_local_service.dart`, `lib/pages/chat.dart`)**: Reuses the longest common prompt prefix in the KV cache across turns (dramatically slashing follow-up TTFT on multi-turn & MCP chats, with safe fallback for recurrent RWKV models), and streams live 256-token prefill progress (`Reading prompt X / Y` + determinate progress bar) during long TTFT spool-up.
- **Thermal Status & Vulkan GPU CI Pipeline (`PaiosLlamaPlugin.kt`, `lib/pages/settings/model.dart`, `.github/workflows/build-native-llama.yml`)**: Added Android `PowerManager` thermal throttle warning badge (`Device warm — speed may throttle`), Vulkan GPU detection (`has_vulkan_backend()` / `Vulkan GPU Ready`), and a dedicated Ubuntu GitHub Actions workflow (`build-native-llama.yml`) to cross-compile `libpaios_llama.so` with `GGML_G6NPU=ON` + `GGML_VULKAN=ON`.
- **Non-AICore Branch B Onboarding (`lib/pages/intro.dart`, `assets/translations/*`)**: Added a dedicated Local GGUF / HuggingFace welcome card and 1-tap **Use Local GGUF** button on Branch B onboarding for phones without Google AICore (791 verified matching strings across all 6 locales).
#### Fixes
- **Web UI Background GGUF & SSE Keepalive (`lib/services/local_ai_server.dart`, `lib/controllers/remote_paios_controller.dart`)**: Fixed `/paios/v1/config` reporting `isBackgrounded: true` when Local GGUF is active (removing the false "Reopen PAIOS" blocker in Web UI) and added 8-second SSE `: keepalive` heartbeats so 3B/8B models never time out during long prefills.

## Update 1.11.0-beta.1 ([1.11.0-beta.1] - 2026-12-25)
#### New Features
- **HuggingFace GGUF Explorer (`lib/services/hf_gguf_service.dart`, `lib/pages/settings/hf_explorer.dart`, `lib/pages/settings/model.dart`)**: Added a built-in **Search HuggingFace** explorer alongside curated presets with 1-tap quick-search chips (`rwkv-7`, `qwen3`, `lfm2.5`, `gemma-3`, `llama-3.2`), sort (`Downloads`, `Likes`, `Recent`), quantization filters (`Q4_K_M`, `Q5_K_M`, `Q6_K`, `Q8_0`, `IQ4_XS`), exact file sizes, live RAM-fit badges, gated-repo filtering, and an optional read-only HuggingFace token dialog.
- **Dedicated Storage Settings Page (`lib/pages/settings/storage.dart`, `lib/pages/settings.dart`, `PaiosLlamaPlugin.kt`)**: Added **Settings → Storage** with a visual storage breakdown bar (Local GGUF Models, Tensor G6 NPU Kernels, NPU Pack Cache, Chat History & Config, Chat Photos & Temp Media, Free Device Space), 1-tap cleanup actions (`Clear NPU Pack Cache`, `Clear Temp Media & Partial Downloads`), and direct GGUF model deletion.
- **Device RAM Info, RAM-Fit Badges, Free-Space Guard & Unified Nano-Style Download Cards (`PaiosLlamaPlugin.kt`, `lib/services/llama_local_service.dart`, `lib/pages/settings/model.dart`)**: Added real Android `ActivityManager.MemoryInfo` & `StatFs` telemetry, `Fits RAM` / `Tight RAM` / `May exceed RAM` badges, pre-download free-storage checks, and upgraded GGUF downloads to match PAIOS's Nano download card (`%`, live `MB/s` speed, remaining size, Cancel).
- **Localization & Repo Docs (`assets/translations/*`, `README.md`, `docs/FAQ.md`, `SECURITY.md`, `CONTRIBUTING.md`, `.github/SUPPORT.md`, `ROADMAP.md`, `.agents/docs/TECHNICAL_LORE.md`)**: Added 36 new strings across all 6 locales (**785** verified matching keys) and audited/updated all user-facing repository documentation and `1.11.x` roadmap (`GGML_VULKAN` GPU acceleration & persistent RWKV-7 state caching).

## Update 1.11.0-alpha.3 ([1.11.0-alpha.3] - 2026-12-25)
#### New Features & Fixes
- **Model Selector GGUF Support (`lib/pages/support/model_selector_dialog.dart`)**: Added a **Local GGUF** section to the Select Model popup listing all installed `.gguf` models for 1-tap switching alongside Gemini Nano variants, and fixed the Gemini Nano active indicator/tap guard so switching back to AICore works cleanly when GGUF is active.
- **GGUF Live Token Counting & `tok/s` Metrics (`PaiosLlamaPlugin.kt`, `lib/engine.dart`)**: Emitted live `tokenCount` and `generationTimeMs` on every streaming token, reset stale `response` state between turns, and fixed all 4 `Done` event handlers so final token counts and `t/s` are never dropped when the final text matches the streamed text.
- **Expanded GGUF Context Windows (`lib/pages/settings/model.dart`, `lib/engine.dart`)**: Expanded Context Window options to `2048`, `4096`, `8192`, `16384`, and `32768`, raised GGUF's default output token ceiling (no longer capped at 512), and scaled chat history turns with context size (`12` / `24` / `48`).
- **Local AI Server OpenAI GGUF Exposure (`lib/services/local_ai_server.dart`, `lib/engine.dart`)**: Exposed installed and active local GGUF models in `GET /v1/models` (`owned_by: paios-llama-cpp`), added GGUF status fields to `/health` and `/paios/v1/config`, routed `POST /v1/chat/completions` and `POST /v1/completions` by requested model ID (auto-loading the requested GGUF if installed), and bypassed the AICore foreground-only guard for GGUF API requests.

## Update 1.11.0-alpha.2 ([1.11.0-alpha.2] - 2026-12-25)
#### Fixes
- **Local GGUF Model Loading (`lib/services/llama_local_service.dart`, `PaiosLlamaPlugin.kt`)**: Fixed the `PlatformException(BAD_ARGS, modelPath is required)` argument key mismatch when tapping **Load** on downloaded/imported `.gguf` models and gated `useNpu` strictly on Tensor G6 devices with installed kernels.
- **Tensor G6 NPU UI Guard (`lib/pages/settings/model.dart`)**: Hid the **Tensor G6 NPU Acceleration** toggle and **Tensor G6 NPU Kernels** download card on non-G6 devices (e.g., Pixel 9 / Tensor G4, Pixel 10 / Tensor G5).
- **GGUF In-App Logging (`lib/services/llama_local_service.dart`, `lib/engine.dart`)**: Wired GGUF model downloads, loads, unloads, native errors, and generation speed metrics (`tokens`, `ms`, `t/s`, `ttftMs`) into PAIOS's in-app **Logs and Analytics** view.

## Update 1.11.0-alpha.1 ([1.11.0-alpha.1] - 2026-12-25)
#### New Features
- **Experimental Local GGUF Engine (`llama.cpp` + Tensor G6 NPU `GGML_G6NPU`, `android/app/src/main/cpp/paios_llama_jni.cpp`, `PaiosLlamaBridge.kt`, `PaiosLlamaPlugin.kt`, `lib/services/llama_local_service.dart`, `lib/pages/settings/model.dart`, `lib/engine.dart`)**: Embedded a native ARM64 `llama.cpp` inference library (`libpaios_llama.so`) with `pixel-tensor-npu` (`GGML_G6NPU`) support alongside Google AICore (which remains the #1 default). Includes an Inference Engine switcher in Model Settings, curated 1-tap HuggingFace GGUF presets (Qwen2.5 1.5B, Gemma 3 1B, Llama 3.2 3B), SAF `.gguf` local file import, context window selector (`2048`/`4096`/`8192`), and an on-demand **Tensor G6 NPU Kernels** downloader (`xThr45hx/Tensor_G6-NPU-kernels`).
- **Localization (`assets/translations/*`)**: Added 34 new Local GGUF & Tensor NPU strings across all 6 supported locales (`en`, `uk`, `de`, `tr`, `zh`, `zh-Hans`, 749 verified matching keys).
#### Fixes
- **AICore Download Isolation & Stall Guard (`FlutterLocalAiPlugin.kt`, `lib/engine.dart`)**: Isolated `initAiCoreFlow()` onto its own `GenerativeModel` client guarded by `activeDownloadCount` so concurrent `getModelInfo(forceRefresh = true)` calls can no longer close the model underneath an active download (`requestDownloadableFeatureFuture` GC error), serialized `checkEngine()` status probing, raised the stall threshold to 60s, and capped auto-retries at 2 to eliminate infinite `0 B / 4.3 GB` retry loops.
- **AICore App-Resume Re-Detection (`lib/engine.dart`, `lib/pages/intro.dart`)**: Added a single-flight `_refreshAiCoreOnResume()` check in `onAppResumed()` that clears stale AICore error state when AICore is re-enabled in Android Settings (no longer requiring a force-stop), and clamped onboarding slide indices safely on branch transitions.
- **Stable Chat Session Transition on First Answer (`lib/pages/chats.dart`)**: Stabilized `M3xAdaptiveMasterDetail`'s `detailKey` when a new chat transitions from draft (`"0"`) to its first saved timestamp ID so `ChatPage` no longer disposes and re-animates on the first reply, and gated background completion so backing out while generating never forces `ChatPage` back open.

## Update 1.10.3 ([1.10.3] - 2026-12-24)
#### Security & Privacy
- **Local AI Server Bearer Auth, CORS & Body Cap (`#88`, `lib/services/local_ai_server.dart`, `lib/controllers/remote_paios_controller.dart`, `lib/pages/settings/local_server.dart`, `lib/engine.dart`)**: Added cryptographically generated API Bearer Token authentication (`requireAuth: true` by default) with reveal/copy/regenerate controls in Local Server Settings and seamless built-in Web UI session injection, replaced wildcard `Access-Control-Allow-Origin: *` with explicit same-origin/loopback reflection (`Vary: Origin`), and capped JSON request bodies at 20 MB (`HTTP 413`).
- **Assistant Overlay & Mesh Security (`#89`, `MeshOverlayActivity.kt`)**: Restricted `decodeVisualBitmap` to safe granted `content://` URIs (blocking raw filesystem paths and PAIOS private app data), gated silent headless mode using OS-verified `callingActivity`/`launchedFromPackage` (never spoofable intent extras), replaced `page.puzzak.`/`com.puzzak.` package-prefix trust with `PackageManager.checkSignatures(...) == SIGNATURE_MATCH`, and switched exception handling to fail closed.
- **Firebase Consent, Crashlytics, Remote Config & Opt-In Online Sync (`#70`, `#71`, `#91`, `lib/storage/analytics_service.dart`, `lib/storage/app_config.dart`, `lib/storage/prompt_repository.dart`, `lib/storage/resource_repository.dart`, `lib/parts/translator.dart`, `lib/pages/intro.dart`, `lib/pages/settings.dart`, `lib/main.dart`, `AndroidManifest.xml`)**: Fixed the manifest key typo (`firebase_analytics_collection_enabled="false"`), defaulted analytics to `false` until explicit opt-in, eliminated the Firebase init race, wired Crashlytics + `PlatformDispatcher.instance.onError` on opt-in, added the Telemetry slide to unsupported-device onboarding, gated Firebase Remote Config and GitHub `main` sync behind a new **Auto-sync online resources** toggle + **Sync now** button in Privacy & Data settings, and protected bundled `system_default` from remote overwrite.
- **Toggleable Android Cloud Backup & MCP Transport Security (`#92`, `PaiosBackupAgent.kt`, `backup_rules.xml`, `data_extraction_rules.xml`, `AndroidManifest.xml`, `lib/services/mcp_client_service.dart`, `lib/services/mcp_oauth_service.dart`, `lib/pages/settings/extensions.dart`)**: Added a user-facing **Android Cloud Backup** toggle (default OFF) enforced by `PaiosBackupAgent` while unconditionally excluding secure-storage/MCP secret files from cloud backup and device transfer; enforced PKCE `S256` without silent downgrade; and blocked plaintext `http://` credential transmission to public hosts (requiring explicit opt-in for RFC1918 LAN hosts).
#### Fixes
- **MCP OAuth Persistence, Rollback, Expiry, Redirects & Protocol Compliance (`#58`–`#61`, `#90`, Tester OAuth Report, `lib/services/mcp_client_service.dart`, `lib/services/mcp_subagent_pipeline.dart`, `lib/pages/settings/extensions.dart`, `lib/engine.dart`)**: Auto-saved OAuth credentials on sign-in for existing servers (with unsaved-state banner + discard confirmation for new servers), stopped `updateMcpServer` from rolling back saved credentials on discovery failure, honored `oauthTokenExpiresAt` and URL changes on the "Authorized" badge, handled HTTP redirects explicitly without stripping `Authorization`, added per-server OAuth refresh locking and ephemeral loopback `client_id` isolation, sent `notifications/initialized` + HTTP `DELETE` session teardown, switched retries to structured `isError` (`callToolDetailed`), removed dangerous `shortlisted.first` router fallback, wired Stop cancellation & write-tool confirmation hooks, wrapped tool outputs in `<untrusted_tool_output>` delimiters, and fixed concurrent MCP list mutations.
- **Chat Persistence, Data-Loss Guards, Titles & Concurrency (`#45`–`#47`, `#50`–`#57`, `#68`, `#69`, `#79`, `#87`, `#94`, `lib/engine.dart`, `lib/storage/chat_repository.dart`, `lib/storage/migration.dart`, `lib/storage/prompt_repository.dart`, `lib/storage/file_access_service.dart`, `lib/parts/gemini.dart`, `lib/pages/*`)**: Snapshotted chat history before async saves, moved title generation onto `generateInternalInference` (fixing `#52` EventChannel hangs, `#56` "Regenerate title" always returning `"Still loading"`, and removing global `isLoading` lock), added `chatsLoadedSuccessfully` guards & removed `prefs.clear()` in `MigrationService`, gated "Reset Demo Chats" behind `isDemoMode` + destructive confirmation, made SAF prompt filenames collision-free, added Prompt Editor delete/unsaved-changes dialogs, bound replies to originating `chatId`, cleared composer on send, fixed nested-list stutter-loop truncation, consumed final `Done` event text, fixed error-606 log key (`entry['thread']`), removed redundant `saveChat` calls, and fixed the post-dispose `HiveError` race in `bugfix_v3_translator_test.dart`.
- **Local AI Server Reliability (`#62`–`#67`, `lib/services/local_ai_server.dart`, `lib/controllers/remote_paios_controller.dart`, `lib/engine.dart`)**: Honored multi-turn history and system prompts without `session_id`, returned HTTP `5xx` on generation errors and closed all SSE streams in `try/finally`, wired Web UI Stop and client disconnect cancellation + cancelable passthrough streams, prevented API turns from overwriting phone drafts or killing active phone turns, persisted `webUiEnabled`/port/LAN without dummy socket binds, and cleaned up `paios_api_images` temp files.
- **Android Native Stability (`#48`, `#49`, `#52`, `#73`–`#77`, `MainActivity.kt`, `PaiosBubbleActivity.kt`, `PaiosFlutterEngineHolder.kt`, `FlutterLocalAiPlugin.kt`, `PaiosModelHelper.kt`, `MeshOverlayActivity.kt`, `PaiosSpeechBridge.kt`)**: Prevented Bubble switches from permanently detaching `MainActivity`, moved `speechEventSink` and bubble MethodChannel to `PaiosFlutterEngineHolder` so voice input survives Activity recreation, added EXIF orientation + 2048px OOM cap + explicit image decode errors, added bounded ExecutorService timeouts for blocking Mesh Binder IPC, prioritized on-device STT when available, added `configChanges` + archive-before-clear + Main-thread `turnId`-scoped tool synthesis to `MeshOverlayActivity`, and guaranteed cold-start assistant chat handoff delivery.
- **Build, No-Firebase F-Droid Flavor, PR CI, Docs, A11y & Localization (`#72`, `#78`, `#80`–`#86`, `#93`, `#94`)**: Made Firebase Gradle plugins conditional (`-PnoFirebase=true` for F-Droid & clean clones), fixed debug/release keystore signing, added `.github/workflows/ci.yml`, reordered `publish_nightly.ps1` to commit/tag before building, removed unused/discontinued deps (`flutter_markdown`, `pubspec_yaml`, `plugin_platform_interface`), stopped idle pulse animation in Ambient Dashboard, replaced hardcoded Security tab copy, added screen-reader tooltips/`MergeSemantics`/`Semantics`, audited & updated all user-facing repo docs (`README.md`, `CONTRIBUTING.md`, `SECURITY.md`, `docs/FAQ.md`, `.github/SUPPORT.md`, `ROADMAP.md`, `TECHNICAL_LORE.md`), and expanded all 6 locales to **715 verified matching keys**.

## Update 1.10.2 ([1.10.2] - 2026-12-23)
#### Changes
- **Nano v4 Thinking Mode & Live CoT Toggles (`lib/engine.dart`, `lib/storage/app_config.dart`, `lib/pages/settings/model.dart`, `lib/pages/support/elements.dart`)**: Re-exposed **Thinking mode** (`enableThinking`, default ON for Gemini Nano v4) so users can disable thinking for maximum TPU speed, plus a separate **Show live thoughts** (`showLiveThoughts`) toggle to hide real-time reasoning trace rendering while streaming.
- **One-Tap Copy Response, Share Message & Conversation Export (`lib/pages/support/elements.dart`, `lib/pages/settings/chat.dart`, `lib/engine.dart`)**: Added tap-to-reveal **Copy** and **Share** icon buttons beneath completed AI bubbles (fixing `flutter_markdown` per-paragraph text selection) alongside the subtle Cloud Gemini handoff icon, plus **Copy conversation** and **Share conversation** actions in Chat Settings.
- **Optional Performance Stats (`lib/engine.dart`, `lib/storage/chat_repository.dart`, `lib/pages/settings/model.dart`, `lib/pages/support/elements.dart`)**: Added an opt-in **Show performance stats** toggle displaying measured **TTFT**, **decode tok/s**, and **token count** beneath completed AI replies.
- **Built-in Blank (No System Prompt) Mode (`assets/prompts/prompts_index.json`, `assets/prompts/system_blank.md`, `lib/parts/prompt.dart`, `lib/storage/prompt_repository.dart`, `MeshOverlayActivity.kt`)**: Added a built-in **Blank (No System Prompt)** entry in Prompts that omits `## [SYSTEM INSTRUCTIONS]` and `## [GUIDELINES]` completely (zero injected tokens when Extensions, Date/Time, and Language are off), preserved bundled-only prompts across background GitHub refreshes, and added matching Assistant Overlay support.
- **Localization (`assets/translations/*`)**: Added 13 new strings across all 6 supported locales (`en`, `uk`, `de`, `tr`, `zh`, `zh-Hans`, 621 verified matching keys).
#### Fixes
- **Flavor-Aware Extension Store Links (`assets/data/mesh_proposals.json`, `lib/pages/settings/extensions.dart`)**: Added `githubUrl` alongside Play Store URLs for companion apps (`PTK`, `Alerts`, `Speech Services`) so `-GitHub` builds open GitHub Releases directly while `-PlayStore` builds open Google Play Store.

## Update 1.10.1 ([1.10.1] - 2026-12-23)
#### Changes
- **Flexible Remote MCP Authorization (`None`, `Bearer`, `API Key`, `OAuth 2.0` PKCE) & Server Editing (`lib/services/mcp_oauth_service.dart`, `lib/services/mcp_client_service.dart`, `lib/engine.dart`, `lib/pages/settings/extensions.dart`, `AndroidManifest.xml`, `MainActivity.kt`)**: Added Postman-style **API Key** authentication with custom key name, value, and placement (`Header` or `Query Params`, e.g., `api-key`), full **OAuth 2.0 PKCE (`S256`) browser sign-in** with RFC 9728 / RFC 8414 / OIDC + Home Assistant `/auth/providers` auto-discovery, RFC 7591 dynamic client registration, loopback callback with `paios://oauth/done` auto-return, transparent expiry & `401` token refresh, and an **Edit MCP Server** flow in `_McpServerDetailsSheet`.
- **Localization (`assets/translations/*`)**: Added 30 new MCP authorization and Web UI handoff strings across all 6 supported locales (`en`, `uk`, `de`, `tr`, `zh`, `zh-Hans`, 608 verified matching keys).
#### Fixes
- **Connected Extensions Virtual `paios_mcp` Filter (`lib/pages/settings/extensions.dart`, `lib/engine.dart`)**: Filtered the virtual `paios_mcp` container out of **Connected Extensions** (where it appeared toggled OFF even while Remote MCP servers were active) since Remote MCP servers are managed directly in their dedicated section.
- **Tap-to-Reveal Subtle Sparkle Action (`lib/pages/support/elements.dart`)**: Hid the subtle Cloud Gemini sparkle icon beneath AI bubbles by default and revealed it on message tap (alongside timestamps), while keeping the proactive `"I know a guy… Ask Google Gemini"` pill visible whenever triggered.
- **Web UI `"I know a guy…"` Handoff & Split-Pane SnackBars (`lib/services/cloud_handoff_service.dart`, `lib/pages/support/elements.dart`, `lib/pages/chat.dart`, `lib/pages/chats.dart`)**: Fixed LAN `http://` Web UI handoff failures by initiating `launchUrl` synchronously before clipboard writes, adding a selectable fallback copy dialog when browser clipboard access is restricted on non-HTTPS origins, and scoping split-pane `ScaffoldMessenger` instances so SnackBars no longer duplicate across both panes.

## Update 1.10.0 ([1.10.0] - 2026-12-20)
#### Changes
- **Remote MCP (Streamable HTTP `2025-03-26`) & On-Device Sub-Agent Pipeline (`lib/services/mcp_client_service.dart`, `lib/services/mcp_subagent_pipeline.dart`, `lib/engine.dart`, `lib/pages/settings/extensions.dart`, `lib/pages/chat.dart`)**: Added Streamable HTTP JSON/SSE Remote MCP client with a 3-stage on-device sub-agent pipeline (Orchestrator → Tool Router → 2-chunk Map-Reduce Distiller), 0ms lexical auto-routing, Material 3 `@server` mention autocomplete (`@You.com`, `@DeepWiki`, `@PromptQuorum`, etc.) on Android & Web UI, 1-shot self-healing MCP argument retry on actionable validation/format errors, live sub-agent status pills (`Routing…`, `Calling…`, `Retrying…`, `Distilling…`), and a PTK-style full-screen Add MCP Server page with filtered sparkle presets.
- **Proactive "I know a guy…" Google Gemini Cloud Handoff (`lib/services/cloud_handoff_service.dart`, `lib/pages/support/elements.dart`, `lib/pages/chat.dart`, `MainActivity.kt`)**: Added deterministic refusal/cutoff/error detection that displays a compact Material 3 `"I know a guy… Ask Google Gemini"` suggestion pill beneath AI bubbles and error banners (plus a subtle on-demand sparkle icon next to Read Aloud), packaging the user prompt, recent prior turns, and Nano's reply excerpt into `ACTION_SEND` targeting Google Gemini (with Android Share Sheet / clipboard + `gemini.google.com/app` Web UI fallback).
- **Android Floating Chat Bubbles (`BubbleMetadata`) (`PaiosFlutterEngineHolder.kt`, `PaiosBubbleManager.kt`, `PaiosBubbleActivity.kt`, `FlutterLocalAiPlugin.kt`, `MainActivity.kt`, `lib/services/chat_bubble_service.dart`, `lib/main.dart`, `lib/pages/chat.dart`)**: Added Play-Store-safe Android Notification Bubbles (`ShortcutInfoCompat` + `MessagingStyle` + `BubbleMetadata`) powered by a shared single `FlutterEngineCache` rendering the real `ChatPage(isBubble: true)` with full MCP, `@mentions`, tool pills, thinking blocks, TTS, and Gemini handoff, `excludeFromRecents` isolation, and one-tap Bubble Settings navigation when disabled.
- **Self-Hosted SearXNG Web Search & Wikipedia Fallback (`lib/services/internal_tools_service.dart`, `lib/pages/settings/extensions.dart`)**: Replaced legacy DuckDuckGo scraping with configurable self-hosted SearXNG (`web_search`, preserving `duckduckgo_search` compatibility) with live connection testing, instant Wikipedia fallback, and a toggle guard requiring a configured SearXNG URL before enabling.
#### Fixes
- **ReDoS ANR & Main-Thread Stream Safety (`lib/engine.dart`, `FlutterLocalAiPlugin.kt`)**: Eliminated exponential regex backtracking in `detectAndTrimStutterLoop` (flat quantifier + 600-char tail window) and moved `generateTextStreamFlow` off `Dispatchers.Main` via `.flowOn(Dispatchers.IO)` with `StringBuilder` accumulation.
- **Continuation, Cutoff & Tool-Call Hardening (`lib/engine.dart`, `lib/parts/prompt.dart`, `lib/services/local_ai_server.dart`, `lib/controllers/remote_paios_controller.dart`)**: Prevented false auto-continuations on complete trailing `https://` URLs, trimmed 3x whole-list continuation restarts across intro paragraphs while preserving multi-product comparisons, caught broken trailing Markdown/identifier cutoffs, eliminated duplicate MCP tool pills, grounded tool synthesis, fixed Web UI live `ToolCallBubble` sync & ghost `{` drafts, and prevented Ambient Dashboard keyboard popups from background routes.
- **Localization & Repo Hygiene (`assets/translations/*`, `lib/services/github_service.dart`)**: Repaired 18 corrupted `voice_*` UTF-8 strings across `uk`, `zh`, and `zh-Hans`, expanded all 6 locales to 578 verified matching keys, and cleaned up `GitHubService.presetRepos` to list only public PAIOS ecosystem repositories.

## Update 1.9.1 ([1.9.1] - 2026-12-18)
#### Changes
- **Nano v4 Pain-Point Eval Scenarios (`#25`–`#28`) (`scripts/paios_eval_runner.py`)**: Added `"hello"`, `"вася связь"`, `"what battery level"`, and `"what device am I using?"` scenarios plus immediate `aicore_error` detection and a `--scenarios` filter to `scripts/paios_eval_runner.py`.
#### Fixes
- **Chat Keyboard Scroll Pinning (`lib/pages/chat.dart`)**: Tracked `MediaQuery.viewInsetsOf(context).bottom` growth so opening the soft keyboard keeps the chat pinned to the bottom when already near the latest messages (without yanking scroll position when reading earlier history).
- **Native `SystemInstruction` ≤140-Word Split (`PaiosModelHelper.kt`)**: Kept only the concise persona in native `SystemInstruction(...)` and moved `## [GUIDELINES]`, `### [AVAILABLE TOOLS]`, and `### [CHAT HISTORY]` into the user `TextPart` prefix to fix Gemini Nano v4 TPU `ErrorCode 5 (COMPUTE_ERROR)` on Pixel 11.
- **Nano v4 Tool Synthesis Hardening (`lib/engine.dart`)**: Disabled thinking during Nano v4 tool synthesis (`enableThinking: false`) and added transient `ErrorCode 5 (COMPUTE_ERROR)` / `BUSY` retry with compact tool-free prompt fallback.
- **Broke Nano v4 Thinking Retry Loop (`lib/engine.dart`)**: Added `enableThinkingOverride` to `generateStream()`, automatically falling back to `enableThinking: false` when Nano v4 exhausts its 256-token budget on thoughts (0 visible text) or hits a stream error, and stopped error retries from resetting `_emptyStreamRetryCount`.
- **Immediate Eval & Local Server Error Surfacing (`lib/engine.dart`)**: Completed `_activeTurnTraceCollector` on all terminal error paths so `/paios/v1/eval` and Local AI Server report AICore errors immediately instead of hanging until timeout; classified `5-COMPUTE_ERROR` accurately as `compute_error` instead of `npu_unavailable`.

## Update 1.9.0 ([1.9.0] - 2026-12-17)
#### Changes
- **Self-Hosted Flutter Web UI, Multimodal Image Ingestion & Ambient Lockscreen Dashboard (`lib/main_web.dart`, `ambient_server_dashboard.dart`, `MainActivity.kt`, `local_ai_server.dart`, `settings.dart`, `scripts/build_web_ui.ps1`)**: Embedded a 100% offline-capable Material 3 Flutter Web UI (`assets/web_ui/`) served directly by PAIOS on `:11435` with live phone chat sync (`GET /paios/v1/chats`), SSE streaming, multimodal image ingestion (file picker, clipboard `Ctrl+V` paste, drag-and-drop) with `downsampleImages` setting sync from the phone, live server tracker, and `X-PAIOS-Client` identification; added an OLED **Ambient Lockscreen Server Dashboard** (`FLAG_KEEP_SCREEN_ON`, `setShowWhenLocked`, `setTurnScreenOn`, dim-screen toggle) so Android AICore stays foreground while serving; and updated the Installed Packages modal so published `m3x_*` packages link directly to `pub.dev`.
- **Background Wake Notification, 60s Request Hold Queue & Onboarding Slide A-7 (`local_ai_server.dart`, `MainActivity.kt`, `lib/pages/intro.dart`)**: Added a background wake notification with a 60-second request hold queue that automatically resumes queued Local AI Server inference once PAIOS is foregrounded, requested runtime `POST_NOTIFICATIONS` permission on Android 13+, and added Onboarding Slide A-7 introducing the Local AI Server, Offline Web UI, and Ambient Lockscreen Dashboard.
- **Settings IA Reorganization & Dedicated Local AI Server Dashboard (`lib/pages/settings.dart`, `lib/pages/settings/local_server.dart`, `extensions.dart`, `model.dart`, `prompts.dart`, `logs.dart`, `assets/docs/devices.md.txt`)**: Reorganized root Settings into 4 AI-first groups (`AI & Behavior`, `Tools, Mesh & Local API`, `App & System`, `Diagnostics & Resources`), promoted **Local AI Server** to its own page with live telemetry (active request status, tok/s, connected clients by IP/User-Agent, configurable port, IP refresh, LAN security warning, generic OpenAI/ADB/`curl` copy), moved `Inter-App Agentic Mesh` into Extensions (with AppBar refresh & Offline/Online built-in tool split), moved `Prompt file directory` into Prompt Manager and `Demo Mode` into Logs (with Copy/Clear logs), retired the archaic `Retry on error` & no-op `Thinking Mode` switches, deleted dead `context.dart`, moved `System Default (Auto)` into the language dialog, expanded `ChatSettingsPage` modal height, and added IDE/Android Studio Local AI Server guidance to offline PAIOS docs.
- **Local AI Server & OpenAI-Compatible API (`lib/services/local_ai_server.dart`, `lib/engine.dart`, `lib/pages/settings/model.dart`, `scripts/paios_eval_runner.py`)**: Added an on-device HTTP server (port `11435`) with optional LAN binding (`127.0.0.1` / `0.0.0.0`), exposing `/v1/models`, `/v1/chat/completions`, legacy `/v1/completions` (for IDE Edit/Autocomplete clients like Continue), `/paios/v1/eval`, and `/paios/v1/control`. Supports pure IDE pass-through mode (`gemini-nano-v3`, `gemini-nano-v4-full`, `gemini-nano-v4-fast`) with OpenAI `tools` → `finish_reason: "tool_calls"` and monotonic SSE streaming, plus PAIOS Mesh Agent mode (`paios-local` / `paios-agent`). Includes the 24-scenario `scripts/paios_eval_runner.py` benchmark tool for contributors.
- **Speech Services Companion Integration (`PaiosSpeechBridge.kt`, `lib/services/speech_bridge_service.dart`, `MeshOverlayActivity.kt`, `lib/pages/chat.dart`)**: Integrated `page.puzzak.speech` (`RECORD_AUDIO`, `RecognitionService` query, foreground STT & serialized `speak_text`/`stop_speaking` TTS IPC), strictly gated on the companion app being installed.
- **Adaptive UI Layout & Demo Mode (`lib/services/demo_ai_service.dart`, `lib/services/toast_service.dart`, `lib/pages/*`)**: Refactored chat, chats list, archive, onboarding, doc explorer, and settings pages for adaptive large-screen layouts, added Lorem Ipsum Demo Mode (`--dart-define=PAIOS_DEMO_MODE=true`), and added platform-safe `showAppToast` SnackBar fallback.
- **Published `m3x*` Packages & Privacy Hardening (`pubspec.yaml`, `lib/storage/analytics_service.dart`)**: Switched `m3x*` packages from local path dependencies to published pub.dev releases, added `flutter_markdown_plus`, and hardened analytics logging (`formatSafeToolCallLog`) to strip tool argument values and default to local-only logging.
#### Fixes
- **AICore Continuation Thinking-Budget & Loop Hardening (`lib/engine.dart`, `lib/parts/prompt.dart`, `FlutterLocalAiPlugin.kt`, `PaiosModelHelper.kt`)**: Forced `enableThinking: false` on continuation rounds so Gemini Nano gets the full 256-token output budget instead of burning ~150–200 tokens re-thinking (~100-char `MAX_TOKENS` cutoffs), updated `"init"` fast-path cache hits to refresh `instructions` and thinking flags, stripped echoed `Assistant:` speaker prefixes in OpenAI pass-through mode, added repeated bulleted-list loop detection, and scrubbed trailing partial markdown stubs (`*   **`).
- **Landscape Assistant Overlay Insets & Connected Extensions Filtering (`MeshOverlayActivity.kt`, `lib/pages/settings/extensions.dart`)**: Applied display-cutout and navigation-bar safe margins to the Assistant Overlay in landscape orientation, and filtered 0-tool M3x apps out of Connected Extensions.

## Update 1.8.9 ([1.8.9] - 2026-11-20)
#### Changes
- **ML Kit GenAI `1.0.0-beta5` Integration (`FlutterLocalAiPlugin.kt`, `PaiosModelHelper.kt`, `MeshOverlayActivity.kt`, `lib/engine.dart`, `assets/docs/genai.md.txt`)**: Integrated `model.warmup()`, `PromptPrefix` caching, native multi-image `Content` `ImagePart`s replacing vertical canvas stitching, `countTokens`/`getTokenLimit`, `FunctionCall` streaming capture, `topK`/`seed` sampling parameters, non-deprecated `getAvailableFeatures()`, and fixed `GenAiException.ErrorCode` `BUSY (9)` vs `AICORE_INCOMPATIBLE (-101)` classification (updating the `genai.md.txt` Error Taxonomy table to match verified `beta5` bytecode constants).
- **Lifecycle Sync & Voice Extension Roadmap (`lib/engine.dart`, `assets/data/mesh_proposals.json`, `ROADMAP.md`)**: Added `AppLifecycleState.resumed` sync for dismissed Assistant Overlay chats and updated `mesh_proposals.json` and `ROADMAP.md` for the upcoming standalone **PAIOS Voice (`TinyASR` + TTS)** Companion M3x Extension (`android.speech.RecognitionService` + `TextToSpeech` + offline Live Voice loop).
#### Fixes
- **Simplified Chinese (`zh-Hans`) Asset & PR `#36` Localization Parity (`pubspec.yaml`, `assets/translations/*`, `assets/prompts/*`, `assets/additional_resources.json`, `lib/pages/*`, `MeshOverlayActivity.kt`)**: Registered `assets/translations/zh-Hans.json` in `pubspec.yaml` and completed PR `#36` localization across built-in prompts, resources, extension modules, UI pages, and System Assistant Overlay tool/thought labels.
- **Kotlin Lifecycle, SAF I/O & Bitmap Memory Fixes (`FlutterLocalAiPlugin.kt`, `MainActivity.kt`, `FileAccessPlugin.kt`, `MeshOverlayActivity.kt`)**: Fixed `FlutterLocalAiPlugin.dispose()` coroutine scope cancellation, `MainActivity` headless handler Activity leak, `FileAccessPlugin` main-thread SAF I/O, and unrecycled/unscaled bitmap allocations.
- **Token-Budgeted Sliding Window, Cutoff Trimming & Performance (`lib/engine.dart`, `lib/pages/chats.dart`)**: Added token-budgeted sliding window context management and unpunctuated multi-sentence cutoff trimming (`"...for enhanced reasoning"`) in `AIEngine`, and eliminated the per-token 500ms streaming delay, per-turn background `syncRemoteDocs()` HTTP calls, and background `ChatsPage` full-history JSON re-parsing.

## Update 1.8.8 ([1.8.8] - 2026-11-16)
#### Changes
- **Bare-Minimum Default System Prompt & Runtime PAIOS Self-Knowledge (`system_default.md`, `doc_service.dart`, `internal_tools_service.dart`, `InternalToolsHelper.kt`, `devices.md.txt`, `genai.md.txt`)**: Slimmed `system_default.md` to a 2-sentence baseline (always refreshed from bundled assets in `PromptRepository.initFromHive` and `MeshOverlayActivity.resolveActivePersonaContent`) and expanded `query_aicore_documentation` (plus aliases `about_paios`, `paios_info`, `get_paios_info`) with comprehensive offline PAIOS self-knowledge sections (`PAIOS Overview, Identity & Privacy`, `Model Variants & Thinking Mode`, `System Assistant Overlay & inspect_screen`, `Extensions & M3x Mesh`) so `"who are you?"` and `"tell me about yourself"` queries retrieve detailed, accurate context on demand without bloating every turn's system prompt.
- **Simplified Chinese (`zh-Hans`) Localization & Script-Aware Auto-Detection (`assets/translations.json`, `translator.dart`, `MeshOverlayActivity.kt`, PR `#36`)**: Added full Simplified Chinese (`zh-Hans`) translation alongside Traditional Chinese (`zh`) and implemented script/region-aware Chinese locale resolution (`Hans` / `CN` / `SG` / `MY` -> `zh-Hans`, `Hant` / `TW` / `HK` / `MO` -> `zh`) across the main app and Assistant Overlay.
- **AICore `ErrorCode 606` (`FEATURE_NOT_FOUND`) OEM Provisioning Diagnostics (`engine.dart`, `intro.dart`, `model.dart`, Issues `#37`, `#35`)**: Added `isAiCoreFeatureNotFoundError` detection and a dedicated troubleshooting diagnostic card in Setup (`IntroPage`) and Model Settings explaining OEM AICore feature table provisioning restrictions when AICore is installed and updated on Android 14+.
- **Android 13+ Monochrome Adaptive Launcher Icon & Release Keystore Fallback (`ic_launcher.xml`, `android/app/build.gradle.kts`, Issue `#10`, PR `#39`)**: Restored the `<monochrome android:drawable="@drawable/ic_launcher_monochrome" />` layer for Android 13+ themed icons and guarded `signingConfigs.release` with `hasReleaseKeystore` so contributor and CI release builds without `key.properties` fall back cleanly to debug signing.
#### Fixes
- **Earlier-Sentence Loop Deduplication & Final-Round `trimTrailingIncompleteSentence` (Dart + Kotlin)**: Added `>= 24`-char earlier-sentence/clause repetition stripping and loop termination in `stitchContinuation` / `detectAndTrimStutterLoop` / `stitchOverlayContinuation` / `hasContinuationStutter` (preventing multi-round continuations from restarting earlier sentences), raised `maxNullReasonContinuations` to `3`, and added `trimTrailingIncompleteSentence` at all final commit paths in `AIEngine` and `MeshOverlayActivity` so responses with at least one complete sentence cleanly trim any dangling post-continuation tail fragment (`"The wind is blowing at"`, `"illustrates how an"`).
- **Prompt Export/Import, Storage Sanitization & UI Polish (`file_access.dart`, `prompts.dart`, `resource_repository.dart`, `chats.dart`, `chat_settings.dart`, `translations.json`)**: Fixed UTF-8 `.md` prompt export encoding (`utf8.encode`), preserved Unicode CJK/Cyrillic characters in SAF prompt filenames (`nameToFilename`), triggered immediate prompt folder import after SAF directory selection (`pickPromptsFolder`), sanitized legacy `https://puzzak.page/PAIOS` resource URLs in `ResourceRepository`, guarded `ChatsPage` token counter against null message text, fixed `ChatSettingsPage` previous title dropdown selection, and added missing archived-chat/overlay localization keys across all 6 locales.
- **Verification**: Added `translation_parity_and_refs_test.dart`, `storage_and_migration_test.dart`, and `InternalToolsHelperTest.kt`, and expanded `geminilocal` Dart tests (`test/hardening_184_test.dart`: `33` tests), Kotlin unit tests (`PaiosModelHelperTest.kt`: `35` tests), and `m3x_dict`/`m3x_core`/`m3x_ui` unit test suites.

## Update 1.8.7 ([1.8.7] - 2026-11-16)
#### Fixes
- **Truncated `inspect_screen` Repair & Fallback Continuation (`PaiosModelHelper.kt`, `MeshOverlayActivity.kt`, `InternalToolsHelper.kt`)**: Added string/brace-aware truncated tool JSON closure repair (recovering `109`-char `inspect_screen` drafts missing `"}}`), raised `MAX_TOOL_JSON_CONTINUATIONS` to `2` with open-string continuation cues and `args: {}` preference, gave `runToolFreeFallbackAttempt` an auto-continue loop (fixing `"and do not"` cutoffs) + stripped `"PAIOS:"` transcript prefix echoes, and preserved screen TTL across aborted/unparseable attempts.
- **Nano v4 Native `<ctrl42>call:...` Function Calling (`m3x_mesh 1.1.5+26111601`, `FlutterLocalAiPlugin.kt`, `MeshOverlayActivity.kt`, `lib/engine.dart`)**: Parsed Gemma/Nano v4 `<ctrl\d+>call:tool{unquoted_key: "val"}<ctrl\d+>` tokens (and `app:tool` prefixes), scrubbed raw control tags from `thought` bubbles (`stripControlToolTags`), promoted thought-trapped tool calls to tool execution when `text` is empty, and bounded empty-stream `errorRetry` retries (`maxEmptyStreamRetries = 1`).
- **Synthesis Preposition, `-ing` Participle & Negation `STOP` Rescue (Dart + Kotlin)**: Lifted the synthesis exclusion on `STOP` mid-clause rescue (`"The forecast for"`), added trailing transitive `-ing` participle cutoff rules (`"and ensuring"`) and short-preposition/negation rules (`"and do not"`).
- **Verification**: Expanded `m3x_mesh` (`50` tests), `geminilocal` Dart (`test/hardening_184_test.dart`: `27` tests), and Kotlin (`PaiosModelHelperTest.kt`: `32` tests).

## Update 1.8.6 ([1.8.6] - 2026-11-16)
#### Changes
- **`m3x_chat` `ChatThoughtsBlock` Smart Auto-Scroll (`0.2.3+26111602`)**: Added `ScrollController` auto-follow in expanded `ChatThoughtsBlock` while streaming chunks append, pausing cleanly whenever the user scrolls up manually (`24dp` threshold).
#### Fixes
- **Overlay Tool JSON & `inspect_screen` Reliability (Kotlin)**: Moved tool JSON parsing/repair (`extractToolCallJson`, `looksLikeIncompleteToolCall`, `sanitizeJsonLikeString` with missing-value and dangling-key repair + `"name"`/`"method"` and `"parameters"`/`"args"`/`"arguments"` normalization) into `PaiosModelHelper`; compacted `InternalToolsHelper.getInspectScreenPromptSpec()` & internal tool specs; removed mandatory `"description"` bloat from `getMeshToolSchemaPrompt`; removed the `incompleteTool` continuation loop bypass (`MAX_TOOL_JSON_CONTINUATIONS = 1`, never continuing tool drafts on `STOP`); omitted persona/question bloat from `isJsonDraft` continuation prompts; and added automatic tool-free fallback retry in `MeshOverlayActivity` before emitting `"Unable to parse completed tool request"`.
- **Disabled Extension Filtering & Synthesis Contraction Rescue (`engine.dart`, `prompt.dart`, `InternalToolsHelper.kt`)**: Synchronized `toolRegistry` (`_syncInternalToolRegistrations`) on init and `setExtensionEnabled` so disabled internal modules (e.g. `paios.wikipedia`) are excluded from `M3xMesh` tool discovery, `IntroPage`, and `Prompt.generate` guidance; gated Kotlin `executeDuckDuckGoSearch`'s `wikipedia_summary` hint on `MODULE_WIKIPEDIA`; and allowed 1 bounded `STOP` rescue even during synthesis for hard mid-token contraction/open-delimiter cutoffs (`"Right now, I can'"`).
- **Onboarding State Clarity & Composer Draft Isolation (`intro.dart`, `chat.dart`, `chats.dart`, `engine.dart`)**: Distinguished **Ready**, **Downloading**, **Downloadable**, and **Checking** states cleanly on `IntroPage` Slide A-4 across all 5 locales (`en`, `uk`, `zh`, `de`, `tr`), fixed `handleDownloadStatus('Available=Available=0')` missing-version ready detection, and added `AIEngine.startNewChat()` + exit cleanup so cancelled drafts do not leak across new chats.
- **Verification**: Expanded Kotlin (`PaiosModelHelperTest.kt`: 28 tests), Dart (`hardening_184_test.dart`, `intro_test.dart`), and `m3x_chat` widget tests (`13` tests).

## Update 1.8.5 ([1.8.5] - 2026-11-16)
#### Changes
- **On-Demand Assistant Screen Context Tool (`inspect_screen`)**: Replaced passive force-attached screenshots and `[BACKGROUND SCREEN CONTEXT]` system bloat in the Assistant Overlay with a lazy `inspect_screen` (`app: "paios"`) tool held for a `3`-turn TTL (`SCREEN_CONTEXT_TTL_TURNS = 3`) and silently dropped/recycled if irrelevant, preventing unrelated prompts (e.g. general questions while on the home screen) from misinterpreting the current screen image while still enabling VLM + `AssistStructure` inspection whenever asked about the screen.
#### Fixes
- **Mid-Clause `STOP` Cutoff Rescue & Prompt Coherence (Dart + Kotlin)**: Added preposition/determiner + trailing modifier mid-phrase detection (`isLikelyMidClauseCutoff` / `isTruncationHeuristic` catching cutoffs like `"with advanced"`), bounded 1-shot `STOP` / `"0"` rescue (`maxStopCutoffContinuations = 1` / `MAX_STOP_CUTOFF_RETRIES = 1`), and aligned `buildOverlayContinuationPrompt` to preserve trailing tokens in `Partial answer tail:` rather than deleting whole words from the prompt context.
- **Verification**: Added unit tests covering `isLikelyMidClauseCutoff` / `STOP` rescue (`test/hardening_184_test.dart`) and `inspect_screen` 3-turn TTL + Kotlin cutoff rescue (`PaiosModelHelperTest.kt`).

## Update 1.8.4 ([1.8.4] - 2026-11-16)
#### Fixes
- **Cancel & Stream Lifecycle Hardening (`AIEngine.cancelGeneration()`)**: Bumps `_streamGenerationId++` on cancel, nulls `_aiSubscription`, resets all active turn flags (`isLoading`, `isGenerating`, `isContinuing`, `_isSynthesizing`, `_activeToolHandling`, `_forcedFinalSynthesis`), clears pending turn buffers, prevents double-entry before `initEngine`, fixes `errorRetry` backoff deadlocks, and cleanly unlocks unexpected stream closures (`onDone`).
- **Continuation Overlap Deduplication, Mid-Word Recovery & Stutter Guard (Dart + Kotlin Overlay)**: Expanded `stitchContinuation` / `stitchOverlayContinuation` suffix-prefix overlap window (`240` chars, re-evaluated dynamically on cumulative streaming chunks), strips trailing/leading ellipsis seams (`...`, `..`, `. . .`, `…`), backs off mid-word cutoff tails cleanly (`splitTrailingPartialWord` / `MID_WORD_BACKOFF_MAX_CHARS = 28`) to prevent subword drops (`Eliezer Yud sky`), computes progress post-stitching, and halts runaway repetition loops (`detectAndTrimStutterLoop` / `hasContinuationStutter`).
- **Tool-Call Recovery & `InternalToolsService` Hardening**: Rescues invalid/incomplete Turn-1 tool JSON with one automatic tool-free fallback pass (`includeTools: false`), stops aborting streams solely for extra `"description"` keys, normalizes common argument aliases (`q`/`topic`/`title` -> `query`) with `wikipedia_details` -> `wikipedia_summary` fallback, prompts Nano to prefer `wikipedia_summary` for general explanations, gates `duckDuckGoSearch`'s `try wikipedia_summary` hint on module enablement, races `checkOnline()` DNS/TCP checks in parallel, and adds explicit `25s` timeout fallback around `readerAgent` in `wikipediaDetails`.
- **Verification**: Added 18 Dart unit tests (`test/hardening_184_test.dart`) and expanded `PaiosModelHelperTest.kt` Kotlin tests.

## Update 1.8.3 ([1.8.3] - 2026-11-16)
#### Changes
- Integrated the standardized `m3x_chat` message schema across the in-app chat (`ChatMessage`, `ChatMessageBubble` with `showAvatar: false`, inline collapsible `ChatThoughtsBlock`, and `ChatAnimatedSkeleton` for initial waiting and auto-continuation that transitions smoothly out as text arrives).
- Added assistant author attribution (`"Gemini Nano vX"` / `"You"`) and live per-chunk timestamp metadata persisted to `ChatRepository` and revealed on bubble tap.
- Added native `modelVariants` enumeration (`ComboStatuses` / `probeAllComboStatuses` in `FlutterLocalAiPlugin.kt` & `PaiosModelHelper.kt`) alongside a unified Language-style list Model Selector dialog (`showModelSelectorDialog`) accessible from both the `"nano-v3"`/`"nano-v4"` main header chip and Model Settings.
- Added decoupled multi-model background downloading (`FlutterLocalAiPlugin.variantDownloadJobs` independent of `activeResolvedClient`, reporting real `DownloadStarted.bytesToDownload` totals) with `AIEngine.downloadVariant` and `PaiosVariantDownloadState` live progress, speed (`B/s`–`GB/s`), and remaining-bytes UI in both the Model Selector dialog and Model Settings.
- Added a single-stable-model onboarding gate in `IntroPage` (`hasAnySupportedModel` / `hasAnyAvailableModel`), keeping supported devices with 0 downloaded models on Branch A until a default stable model finishes downloading.
- CI/CD: hardened `build_releases.ps1` (`-ApkOnly`, `-AabOnly`, fail-fast exits) and added `publish_nightly.ps1` (`dev` branch commit/push, GitHub Prerelease, Play Store Internal Testing `internal` upload with <=500-char notes).
#### Fixes
- Fixed Gemini Nano v3 premature truncation in both `ChatPage` and Assistant Overlay (`FlutterLocalAiPlugin.kt` emitting terminal `"done"` + `finishReason` from `generateContentStream`, tail-only `Prompt.generateContinuation` preserving v3 output headroom, and multi-round auto-continuation + compact v3 context budgets in `MeshOverlayActivity` / `PaiosModelHelper`).
- Eliminated continuation `...` / `…` seam artifacts (`AIEngine.stripLeadingEllipsis`, `Prompt.generateContinuation` anti-ellipsis directive, and `PaiosModelHelper.stitchOverlayContinuation`), capped normal prose auto-continuation (`maxProseContinuations = 3`, soft/hard stops at `1600`/`2400` chars, while keeping `maxContinuations = 10` inside open code blocks), and aborted malformed/empty-argument tool JSON continuation loops (`_isMalformedToolJsonDraft`).
- Fixed double User bubbles and duplicate synthesis AI bubbles during tool-call turns (`AIEngine` clearing `lastPrompt` / `streamingUserMessageTime` on tool commit and resetting `responseText` + `streamingMessageTime` via `_commitSynthesisMessage`), and localized tool fallback messages (`tool_fallback_infra_error`, `tool_fallback_partial_error`, `tool_fallback_invalid_request`).
- Fixed collapsed `ChatThoughtsBlock` (`m3x_chat v0.2.2+26111601`) and `ToolCallBubble(embeddedInBubble: true)` failing to shrink-wrap tightly, and removed double card nesting around embedded tool call bubbles.
- Fixed tapping Open/Expand on Assistant Overlay returning to `SettingsPage` instead of opening the Assistant chat (`appNavigatorKey` popping pushed routes via `popUntil` and pushing `ChatPage` for live and cold-start unarchived chats, plus preventing duplicate `pending_assistant_chats` writes).
- Fixed nested thought-block scroll leaking velocity blur to parent `ChatPage` (`m3x_ui` `depth != 0` guard + `ChatThoughtsBlock` isolated `MotionBlurContainer`).
- Fixed short user/AI chat bubbles failing to shrink-wrap (`ChatMessageBubble` `SizeTransition(fixedCrossAxisSizeFactor: 1.0)` + `MarkdownBody(fitContent: true, shrinkWrap: true)`).
- Fixed static `selectorModelVariants` list ordering, radio indicators, internal model IDs (`internalModelName`, e.g. `gemini-nano-v3`, `gemini-nano-v4-fast`), inverted `FeatureStatus` `'1'`/`'2'` in `ModelSettings`, and active-inference model-switching lock (`FlutterLocalAiPlugin.activeGenerationCount` + `AIEngine.isLoading` guard).
- Hardened `Dictionary` (`translator.dart`) against mojibaked remote/cached translations (auto-repairing CP1251/Latin-1 artifacts and preventing poisoned GitHub/Hive strings like `"Continuing responseвЂ¦"` from overwriting clean bundled strings) and switched remaining repository/doc HTTP decodes to `utf8.decode(response.bodyBytes)`.
- Added unit and widget regression tests in `test/bugfix_v3_translator_test.dart`, `test/viewport_scroll_test.dart`, and `PaiosModelHelperTest.kt`.

## Update 1.8.2 ([1.8.2] - 2026-11-15)
#### Fixes
- Added `isAiCoreKnownUnavailable` / `isAiCoreAvailable` checks on `AIEngine` handling lowercase `"unavailable"`, `available: false`, `statusCode: 0`, and `modelDownloadLog` AICore errors.
- Stopped `lateProgressCheck()` and `lateNetCheck()` from endlessly looping and re-triggering `checkEngine()` every 15 seconds on unsupported devices (including Play Console Pre-Launch Report emulators).
- Suppressed duplicate `"Gemini Nano is unavailable"` toasts during first-launch onboarding, limited post-onboarding unavailable toasts to once per session, and wrapped `Fluttertoast.showToast` calls so headless tests never throw `MissingPluginException`.
- Added fail-fast unavailable handling in `generateStream()` and `initEngine()` so chat generation cleanly reports `isError = true` and a clear status without spinning or crashing.
- Fixed Play Pre-Launch & Broken Functionality (`26111304`) startup/responsiveness hangs: made `AppConfig.initFromHive()` remote config fetching non-blocking, added explicit timeouts to Firebase/plugin startup calls (`main.dart`, `AnalyticsService`, `AIEngine.start()`), and capped recursive `1-DOWNLOAD_ERROR` retries (`maxDownloadErrorRetries = 2`).
- Fixed responsive layout and narrow-viewport (`320x480` / `360x640`) scroll issues in `elements.dart` (removed `physicalSize` / hardcoded pixel offsets and added `Expanded`, `Flexible`, and `IntrinsicHeight`) and `chat.dart` (bounded status banner with `ConstrainedBox` and scrollable banner content so the chatlog never gets squished).
- Fixed Assistant Overlay (`MeshOverlayActivity`, `PaiosVoiceInteractionService`, `PaiosModelHelper`) `[ErrorCode 4]` (`REQUEST_PROCESSING_ERROR`) failures: stripped status bar, navigation bar, and display cutout insets from passive OS screenshots, filtered `com.android.systemui` from `AssistStructure`, prevented passive screenshots from latching across turns in `activeSessionBitmap`, kept user `TextPart` clean by moving history/context out, aligned `enableThinking`/`maxTokens` with `ChatPage`, and added automatic multi-tier `[POLICY FALLBACK RETRY]` recovery.
- Added regression test coverage: `test/viewport_scroll_test.dart` (10 narrow-viewport tests), `PaiosModelHelperTest.kt` (8 JVM unit tests), and startup timeout / retry cap tests in `test/unsupported_device_test.dart`.

## Update 1.8.1 ([1.8.1] - 2026-11-15)
#### Fixes
- Fixed UTF-8/Windows-1251 mojibake characters in English translations and GitHub Explorer metadata labels.
- Shortened the `Preview` channel segment label to prevent ellipsis truncation across all 5 languages, localized `Downloadable`/`Downloading` version status fallbacks, and disabled unavailable `Fast`/`Full` segments per channel with explanatory notes and clean config syncing.
- Updated tool prompt instructions (`"args": {}` for parameterless tools), fixed `Prompt.generateContinuation` JSON draft detection (`"tool"` + `"args"`), hid plain-fenced streaming tool drafts (` ```\n{...`), corrected `Candidate.FinishReason` constants (`STOP=0`, `MAX_TOKENS=1`, `OTHER=-100`), and hid the `"Continuing response…"` chip as soon as continuation streaming produces thoughts or text.
- Converted internal/Wikipedia tool payloads into clean human-readable notes before synthesis and added anti-echo Markdown instructions so raw JSON keys like `found`, `title`, `description`, `extract`, and `url` are never echoed verbatim.

## Update 1.8.0 ([1.8.0] - 2026-11-15)
#### Changes
- Added AICore Model Config Switcher in Model Parameters (`Stable` vs `Preview (Nano v4 Beta)` release channel and `Full` vs `Fast` preference), live capability badges, fallback notices, and one-tap preview model download.
- Added Thinking Mode support with persisted toggle on Nano v2/v3 (auto-enabled and locked on when Gemini Nano v4 is active) and per-turn `thoughtProcess` persistence in chat history.
- Added collapsible Material 3 "Thought process" / "Thinking..." bubbles above assistant replies for both live thought streaming and completed turns across all 5 languages.

## Update 1.7.0 ([1.7.0] - 2026-11-15)
#### Changes
- Added modular built-in extensions: offline PAIOS documentation and battery status tools, plus opt-in online Wikipedia, DuckDuckGo search, and Open-Meteo weather forecast tools (online modules are off by default for privacy and fail gracefully when offline).
- Added a "PAIOS Built-in Extensions" section in Extensions Settings with per-module toggles, tool schema inspection, and "Online" badges, translated across all 5 languages.
- Added background post-turn visual memory caching so attached images are summarized automatically after the first reply.
- Streamlined system prompt resetting and removed legacy prompt assets.

## Update 1.6.2 ([1.6.2] - 2026-11-15)
#### Changes
- Tool call cards in both the main chat and assistant overlay now appear immediately as soon as a tool response starts streaming, showing a localized "Selecting a tool..." label and concise 2–4 word titles.
- Updated assistant overlay prompting so casual greetings get a warm reply without triggering unnecessary tools.
#### Fixes
- Fixed an AICore crash caused by requesting more than the 256-token output limit.

## Update 1.6.1 ([1.6.1] - 2026-11-15)
#### Changes
- Assistant overlay now uses the configured max-token budget and skips redundant background screenshots when opened directly inside PAIOS.
- Shortened external extension tool descriptions so enabled tools fit comfortably inside Gemini Nano's context window.
#### Fixes
- Prevented empty streaming chunks from wiping the "Thinking..." indicator in the assistant overlay, and added an automatic retry (plus clear fallback message) when a response comes back blank.

## Update 1.6.0 ([1.6.0] - 2026-11-14)
#### Changes
- Added a Take Photo camera button next to Gallery in the assistant overlay, with automatic EXIF orientation correction and temporary file cleanup.
- Streamlined the empty assistant overlay by removing the opening greeting card, tip banner, and visible screen-context chip while keeping screen context available when enabled in Android Assist settings.
- Improved vision isolation in the overlay so attaching a photo clears background screen context and prior visual memory, preventing earlier turns from bleeding into new photos.
- Brought assistant overlay prompts in line with the in-app chat (time/language context, persona placeholders, temperature setting, and respecting the Extensions toggle).

## Update 1.5.10 ([1.5.10] - 2026-11-13)
#### Changes
- Replaced remaining hardcoded app names, version fallbacks, and English-only strings in Extensions, Settings, and Onboarding with dynamic metadata and full 5-language localization.
#### Fixes
- Fixed stale GitHub and Play Store links pointing to the old `geminilocal` repository/package, and added the missing Alerts icon in extension proposals.

## Update 1.5.9 ([1.5.9] - 2026-11-13)
#### Fixes
- Improved tool result synthesis so Gemini Nano writes natural replies instead of echoing internal `[TOOL RESULT]` wrappers, with an automatic retry or clean summary fallback if output is empty or raw.
- Separated temporary tool parameter mistakes (allowing one self-correction retry) from unreachable/offline extension errors (disabling tools immediately and preventing hallucinated "everything looks normal" answers).

## Update 1.5.8 ([1.5.8] - 2026-11-13)
#### Fixes
- Fixed native stream cancellation and completion ordering so cancelled or failed generations never emit spurious completion events.
- Hardened JSON tool-call parsing and auto-continuation across both in-app chat and the assistant overlay, preventing broken JSON drafts from leaking into chat history.
- Eliminated cross-stream race conditions and tool-turn loops, and added an explicit unavailable-data notice when overlay extension calls fail.

## Update 1.5.7 ([1.5.7] - 2026-11-12)
#### Changes
- Added a dedicated Extensions Settings page with a master "Allow all new extensions" switch, per-app toggles, live tool schema inspection, and a "Works with PAIOS" discovery list.
- Enabled multi-turn tool chaining and pagination (up to 6 turns) while blocking disabled extensions from prompts and execution.
- Preserved attached/screenshot vision context across follow-up turns in the assistant overlay, and preserved the user's language during tool synthesis.
- Redesigned the onboarding mesh slide around private on-device IPC, sibling app cards, and permission controls across all 5 languages.
#### Fixes
- Added strict rules preventing tools like battery status from being called on visual or screenshot questions.

## Update 1.5.6 ([1.5.6] - 2026-11-12)
#### Changes
- Steered the default persona and tool rules so Gemini Nano identifies properly as the on-device assistant and avoids calling tools for general knowledge or casual conversation.
- Refined the documentation search tool description to target official ML Kit GenAI and AICore specs.
#### Fixes
- Fixed AI message bubble margins, rounded corners, and responsive max-width constraints so bubbles no longer clip against the left edge of the screen.

## Update 1.5.5 ([1.5.5] - 2026-11-12)
#### Changes
- Switched documentation syncing from HTML scraping to official Google `.md.txt` Markdown guides across all 23 ML Kit GenAI & AICore topics, with bundled offline copies, one-tap manual refresh, and "Open in Browser" links.
- Simplified tool call bubbles by removing the redundant "Complete" badge.
- Enriched Android screen context extraction to capture focused controls, browser domains/links, and input hints for better on-screen assistance.
#### Fixes
- Fixed image caption alignment and compact-screen sizing inside chat bubbles.

## Update 1.5.4 ([1.5.4] - 2026-11-12)
#### Changes
- Added velocity-aware drag physics to the assistant overlay handle (expanding to full screen past 80% height while respecting the keyboard and system bars).
- Added on-device extension tool execution directly inside the assistant overlay.
- Expanded the offline and synced documentation hub to 23 ML Kit GenAI guides, and polished tool call bubbles with readable summaries and expandable payloads.
- Refined Settings (hiding "Set as Default Assistant" when already active, improving Play Store review prompts) and Onboarding (live model download status and filtered sibling app proposals).
#### Fixes
- Fixed runaway recursive auto-continuation loops and preserved the synthesis prompt across continued turns.
- Fixed message ordering around tool bubbles and a race condition that could save new chats under ID `0`.
- Stripped a stray UTF-8 BOM from English translations and filled in 163 missing keys across Ukrainian, German, Turkish, and Chinese.

## Update 1.5.3
#### Changes
- Upgraded the in-app documentation explorer to a 3-tier cache (bundled offline assets, disk cache, and non-blocking background refresh) covering 8 ML Kit GenAI guides.
- Added category selector tabs, sync status badges, section jump chips, and cross-page search, plus multi-page results in the documentation tool.

## Update 1.5.0
#### Changes
- Redesigned generation analytics into a single atomic completion event (`ai_generation_completed`) for accurate success rates, error breakdowns, latency, and token throughput.
- Added dual-branch onboarding: supported devices get privacy, diagnostics, default assistant setup, live model download progress, GitHub prompt sync, and mesh intro slides; unsupported devices get a compatibility check, copyable diagnostic report, and instant re-check.
- Added the in-app Google GenAI Documentation Explorer and local `query_aicore_documentation` assistant tool.
- Added Default Assistant status/setup, Google Play in-app review prompt, and a dependency viewer in Settings.

## Update 1.4.2
#### Changes
- Added full chat archiving: archive/unarchive chats (except pinned chats), an expandable "Archived" section in the chat list, a dedicated Archived Chats page, and an auto-archive toggle for assistant overlay sessions.
- Added a symmetrical "Open in Full App" button in the assistant overlay to continue the conversation in the main app.
- Anchored the assistant overlay drag handle to the keyboard and navigation bar so dragging stretches the sheet smoothly, and injected the active persona prompt into overlay replies.
#### Fixes
- Fixed cross-session leaks in the assistant overlay so screenshots, snippets, and visual memory are strictly reset per session with a short freshness timeout.

## Update 1.4.1
#### Changes
- Switched inter-app extension discovery to query all installed compatible apps dynamically without hardcoded package names.
#### Fixes
- Updated Android DataStore dependencies to fix 16 KB memory page-size alignment warnings and crashes on Android 15/16 devices like Pixel 9 Pro.

## Update 1.4.0
#### Changes
- Overhauled the Android assistant overlay: removed background dimming and clutter pills, added 28dp rounded corners, smooth 1:1 drag-to-expand/dismiss physics, and proper keyboard/navigation inset handling.
- Added rotating localized persona greetings across all 5 languages, Material You (Monet) dynamic colors, compact image attachment chips with multi-turn visual memory, and a 1x1 headless mode for background tasks.
- Removed outdated "Tensor TPU" references across code and translations.
#### Fixes
- Removed a 750ms timer that could prematurely dismiss the assistant overlay before user interaction.

## Update 1.3.0
#### Changes
- Added on-device multimodal image attachments to chat: photo picker button, preview bar, rounded image thumbnails inside message bubbles, tap-to-zoom viewer, and persistent local image storage that cleans up on chat deletion.
- Added a Fast Vision Downsampling (768px) toggle and an Inter-App Agentic Mesh toggle in Settings (localized in all 5 languages), and extended `query_local_ai` to accept image inputs.

## Update 1.2.14
#### Changes
- Replaced hardcoded app queries with dynamic discovery of installed mesh tools.
#### Fixes
- Added 16 KB page-size alignment fix for Android DataStore on Android 15/16 and Pixel 9 Pro.

## Update 1.2.13
#### Fixes
- Configured the assistant overlay as a non-focusable, non-modal floating window so background apps can keep scrolling smoothly during AI inference.

## Update 1.2.12
#### Changes
- Exposed pill styling constants for easier theming.
#### Fixes
- Enabled touch passthrough outside the floating status pill so underlying apps stay interactive.

## Update 1.2.9
#### Changes
- Added `<uses-feature android:name="android.hardware.npu" android:required="true" />` to require NPU hardware in the Android manifest.

## Update 1.2.7
#### Fixes
- Replaced the invalid AICore `<uses-library>` manifest tag with `<uses-feature android:name="android.hardware.npu" android:required="true" />`, fixing `INSTALL_FAILED_MISSING_SHARED_LIBRARY` installation failures on supported devices.

## Update 1.2.6
#### Changes
- Added a manifest `<uses-library>` declaration for Google AICore to restrict distribution to supported devices.

## Update 1.2.5
#### Changes
- Added the 3-card Material 3 Expressive Bento header to Settings (brand card, interactive version/changelog sheet, and connected modules inspector).
- Integrated `M3x.init()` to automatically read app identity, build date, and changelog content from bundled assets.

## Update 1.2.0 `OBT`
#### Changes
- Added inter-app agentic tool calling via `m3x_mesh` and Android `ContentProvider` IPC, enabling PAIOS to run local AI tools and discover tools from sibling apps (like PTK and 2048).
- Added the translucent bottom status pill overlay so background AI requests from other apps satisfy Google AICore's foreground requirement.
- Added an in-app GitHub Explorer (docs, issues, releases, and license info), AICore Beta track detection with quick access to Developer Settings, and directional scroll motion blur across pages.
- Replaced template tests with regression and widget tests.
#### Fixes
- Fixed self-deadlocks/ANRs on local tool calls, startup hangs when sibling apps are missing, and unprompted tool calling on casual greetings.
- Fixed duplicate streaming/history bubbles, chat list header filters, Intro page Material 3 theming, unsafe Markdown links, non-English locale fallback, and analyzer warnings.

## Update 1.1.8 `OBT`
#### Changes
- Reworked and optimized settings and other parts
- Updated prompt manager
- Prompt exports in .md
- Prompt imports in .md
#### Fixes
- Fixed issue with chats not being saved
- Fixed issue with resource names not being translated
- Fixed issue with prompts not being downloaded from GH
#### Known Issues
 - Autocoplete still may behave weirdly, still testing it
 - Chat from "Testing prompt" still mau count towards total chat counter

## Update 1.1.7 `OBT`
#### Changes
- Auto-continue on long responses
- Per-chat temperature
- Reworked and optimized settings 
#### Known Issues
 - Chats may not save
 - Prompts are not loaded from GitHub
 - Chat from "Testing prompt" counts towards total chat counter
 - Autocoplete is in testing and may not behave correctly:
   - It may prompt model to continue when it's answer is finished (especially if the answer took exactly 25 seconds to complete)
   - It may NOT prompt model to continue even if it was cut-off

## Update 1.1.6 `OBT`
#### Changes
- Prompt manager
- Prompt editor
- Per-chat prompts
- System and user prompts are replacing master and user prompts, now you are in control!
- DB storage instead of shared preferences
- Early implementation of remote configs from Firebase

## Update 1.1.5 `OBT`
#### Fixes
 - Fixed Google Analytics misreporting
 - Added Google Crashalitics
 - Fixed app getting stuck in offline mode
 - Fixed downloading logs
#### Changes
 - Added logs to the intro screen for debugging (Sorry, Basim)
#### Contributions
 - [@mikropsoft](https://github.com/mikropsoft) added Turkish translation
 - [@NewNiklas](https://github.com/NewNiklas) added German translation

## Update 1.1.3 `OBT`
#### Fixes
 - Fixed analytics preventing app from starting in offline mode
#### Contributions
 - [@abc0922001](https://github.com/abc0922001) added Chinese translation

## Update 1.1.2 `OBT`
#### Changes
 - Added optional analytics for debugging and crash reporting
 - Added internal logs for the app

## Update 1.1.1 `OBT`
#### Changes
 - Chat list now shows status of generation in the correct chat
 - You now can jump only to the chat that is being generated now
 - New chat card is at the top of the list
 - "AI Title" function now describes the whole chat, not the first message only
 - Some code refactoring
#### Fixes
 - Fixed that "Pinned" category would appear even if there are none
 - Fixed that "Other chats" category was not shown when there are pinned chats
 - Fixed the issue with messages appearing in wrong chats
 - Fixed the issue where messages were not in order
#### Miscellaneous
 - Changed color variables throughout the app (you shouldn't notice any changes visually, it was internal)

## Update 1.1.0 `OBT`
#### Changes
 - Multichats!
   - You can now have more than one chat and switch between them.
   - You can now pin chats to the top of the list.
   - You can now rename chats yourself or get a title from Gemini Nano.
 - Updated Settings
   - Adding per-chat settings, some options were moved from settings to per-chat ones.
 - Refactoring and optimisation
   - Rewrited dart-side of the generator,
   - Removed obsolete files,
   - Optimized file structure.
 - Bug fixes
   - (some of them were fixed just by changing the structure)
 - Master Prompt changes
 - Ability to go instruction-less
   - When toggled, model will only receive minimal instructions with chat history.
   - This WILL produce weird and incorrect responses, with lots of hallucinations.
   - Use at your own risk!
 - Auto-retry now works better and in more situations 
#### Fixes
 - Fixed some unwanted prompting behavior in the master prompt
#### Known Issues
 - Rapidly switching between chats (especially when the AI is still generating) may cause messages to not save.
 - Exiting the chat into the chat menu when generating may cause some temporary lagging.
 - Closing the app before response generates may cause loss of the last generated text.
 - Closing the chat before the name of the chat changes will likely make chat history empty.
 - Typing curses or slurs may soft-lock the app if the auto-retry is enabled
   - This happens because model hits an internal censorship and reports an error;
   - When encountering error while generating, with auto-retry, app sends the same input back, getting the same error;
   - This feedback loop will not end untill the app is restarted, and it also consumes huge amount of battery life.

  
## Update 1.0.1 `OBT`
#### Changes
 - New Intro page
 - Model download status display
 - Updated Settings
 - Code optimisation
 - Bug fixes
 - Master Prompt changes
#### Fixes
 - Fixed the issue with app skipping the initialization when model is unavailable
 - Fixed issue with app not requesting model download
 - Fixed issue with translations not being loaded from repository
#### Known Issues
 - The AI is unstable so it can:
   - Ignore requests
   - Generate erroneous information
   - Mix historical events with current time
   - Hallucinate
   - Ignore instructions
   - Mix requests and responses in chat log


 ## Update 1.0.0 `OBT`
#### Changes
 - Initial Release


---
> Template for later updates
```Markdown
## Update 1.0.0 `OBT`
#### Changes
#### Fixes
#### Known Issues
#### Miscellaneous
```
