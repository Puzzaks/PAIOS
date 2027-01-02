# PAIOS (`geminilocal`) Architecture Guide

This document is the canonical map of the modularized PAIOS codebase for human engineers and autonomous AI agents. Use it to decide **what goes where** and to preserve the architectural invariants that keep Android, Windows, Linux, and Flutter Web builds working together.

---

## 1. High-Level Architecture & Data Flow

```mermaid
flowchart TD
    subgraph UI["UI Layer (lib/pages/)"]
        Pages["chats.dart / chat.dart / settings/ / intro/"]
        Elements["support/elements/ (cards, chatlog, markdown)"]
    end

    subgraph Controllers["Controller Layer (lib/controllers/ & lib/engine.dart)"]
        Contract["PaiosChatController (ChangeNotifier + PaiosStreamTickProvider)"]
        AIEngine["AIEngine (Native: Android / Desktop / VM)"]
        RemoteCtrl["RemotePaiosController (Flutter Web / LAN Client)"]
    end

    subgraph Router["Unified Backend Router (lib/services/backends/)"]
        Adapter["InferenceBackendAdapter"]
        AiCoreAd["AiCoreBackendAdapter"]
        LlamaAd["LlamaBackendAdapter"]
        RemoteAd["RemoteApiBackendAdapter"]
    end

    subgraph NativeNet["Native Bridges & Network Services"]
        AiCoreKt["FlutterLocalAiPlugin.kt + aicore/ (Android AICore / Gemini Nano)"]
        LlamaKt["PaiosLlamaPlugin.kt + PaiosLlamaRuntime.kt (Android JNI)"]
        LlamaFfi["LlamaFfiBridge + llama_ffi/ (Desktop dart:ffi)"]
        CppCore["native/paios_llama_core.cpp (Shared C++20 llama.cpp core)"]
        OpenAiSvc["RemoteOpenAiService (BYOK OpenAI-compatible HTTP/SSE)"]
        LocalSrv["LocalAiServer + local_server/ (Embedded LAN HTTP/SSE)"]
    end

    Pages --> Elements
    Pages --> Contract
    Contract -. implemented by .-> AIEngine
    Contract -. implemented by .-> RemoteCtrl
    AIEngine --> Adapter
    Adapter --> AiCoreAd --> AiCoreKt
    Adapter --> LlamaAd --> LlamaKt --> CppCore
    LlamaAd --> LlamaFfi --> CppCore
    Adapter --> RemoteAd --> OpenAiSvc
    AIEngine <--> LocalSrv
    RemoteCtrl <-- "HTTP / SSE (remote/)" --> LocalSrv
```

### Secondary Android Entrypoints
- **Assistant / Mesh Overlay**: `MeshOverlayActivity.kt` + `overlay/*` runs natively outside the main Flutter UI using `PaiosModelHelper.kt` (`model/*`) and `PaiosLlamaRuntime.kt` directly.
- **Background & Bubbles**: `PaiosBackgroundService.kt`, `PaiosBubbleActivity.kt`, `PaiosBubbleManager.kt`, and `PaiosFlutterEngineHolder.kt` keep inference and chat bubbles alive across Activity lifecycles.

---

## 2. Directory & Module Map ("What Goes Where")

### Entrypoints
| Path | Responsibility |
| :--- | :--- |
| `lib/main.dart` | Native app entrypoint (Android, Windows, Linux, macOS); wires `AIEngine`, Hive/storage, and root Material 3 theme. |
| `lib/main_web.dart` | Flutter Web SPA entrypoint; mounts `RemotePaiosController` with zero `dart:io` or `dart:ffi` imports. |
| `lib/firebase_options.dart` | Generated Firebase configuration. |

### Engine (`lib/engine.dart` + `lib/engine/`)
`AIEngine` (`lib/engine.dart`) extends `AppEngine` and implements `PaiosChatController` + `PaiosStreamTickProvider`. Domain logic is split into `part` files and pure helper modules:

| Path | Responsibility |
| :--- | :--- |
| `lib/engine.dart` | Core `AIEngine` state, `ChangeNotifier` lifecycle, backend router wiring, and `part` declarations. |
| `lib/engine/model_variants.dart` | AICore/Gemini Nano release-stage & variant metadata. |
| `lib/engine/engine_chats.dart` | Chat CRUD, archiving, history formatting, and active thread state. |
| `lib/engine/engine_downloads.dart` | Model download orchestration and progress state. |
| `lib/engine/engine_llama.dart` | Local GGUF configuration, GPU/NPU tuning, and llama runtime bridge. |
| `lib/engine/engine_local_server.dart` | Embedded LAN OpenAI-compatible server lifecycle & pairing hooks. |
| `lib/engine/engine_models.dart` | Active backend selection (`PaiosBackendState`), model availability, and initialization. |
| `lib/engine/engine_remote_api.dart` | BYOK remote OpenAI-compatible provider config and model discovery. |
| `lib/engine/engine_tools_mcp.dart` | MCP server management, internal tools toggle, and tool dispatch. |
| `lib/engine/engine_tool_parsing.dart` | Engine-level glue for tool-call detection and continuation stitching. |
| `lib/engine/engine_voice.dart` | Speech-to-text / TTS voice loop integration. |
| `lib/engine/parsing/tool_call_extractor.dart` | Pure parser extracting structured tool calls from model output. |
| `lib/engine/parsing/cutoff_heuristics.dart` | Detects mid-sentence/code-fence truncations requiring continuation. |
| `lib/engine/parsing/continuation_stitcher.dart` | Overlap-aware deduplication when stitching continued responses. |
| `lib/engine/streaming/stream_lifecycle.dart` | Turn start/stop, cancellation, and `streamTick` throttling. |
| `lib/engine/streaming/stream_turn_runner.dart` | Main streaming generation loop over `InferenceBackendAdapter.generateStream`. |
| `lib/engine/streaming/stream_continuation.dart` | Automatic multi-pass continuation loop when a turn hits token limits. |
| `lib/engine/streaming/stream_tool_synthesis.dart` | Tool execution round-trips and result synthesis back into the stream. |
| `lib/engine/streaming/stream_demo_runner.dart` | Offline/unsupported-device demo streaming via `DemoAiService`. |
| `lib/engine/streaming/stream_diagnostics.dart` | Token/sec telemetry, prefill timing, and eval trace recording. |

### Controllers (`lib/controllers/`)
| Path | Responsibility |
| :--- | :--- |
| `lib/controllers/paios_chat_controller.dart` | Platform-agnostic UI contract (`PaiosChatController`, `PaiosStreamTickProvider`); re-exports `inference_backend.dart`. |
| `lib/controllers/remote_paios_controller.dart` | Flutter Web / remote client implementation of `PaiosChatController`. |
| `lib/controllers/remote/remote_pairing_client.dart` | QR/PIN pairing & bearer token handshake against `LocalAiServer`. |
| `lib/controllers/remote/remote_chats_client.dart` | REST sync for remote chat lists and message history. |
| `lib/controllers/remote/remote_config_sync.dart` | Remote backend status, model list, and settings sync. |
| `lib/controllers/remote/remote_sse_client.dart` | Cross-platform SSE event stream consumer. |
| `lib/controllers/remote/remote_stream_runner.dart` | Remote chat turn streaming and cancellation state machine. |
| `lib/controllers/web_image_picker_{stub,web}.dart` | Conditional web image attachment bridge. |
| `lib/controllers/web_stream_client_{stub,web}.dart` | Conditional Fetch/ReadableStream SSE transport for Web. |

### Services (`lib/services/`)
| Path | Responsibility |
| :--- | :--- |
| `lib/services/inference_backend.dart` | `PaiosBackendId`, `PaiosBackendCapabilities`, `PaiosBackendState`. |
| `lib/services/backends/inference_backend_adapter.dart` | `InferenceBackendAdapter`, `BackendInitRequest`/`Result`, `BackendStreamRequest`. |
| `lib/services/backends/{aicore,llama,remote_api}_backend_adapter.dart` | Concrete adapters routing to AICore, `LlamaLocalService`/`LlamaFfiBridge`, and `RemoteOpenAiService`. |
| `lib/services/llama_local_service.dart` | **Facade** for local GGUF inference, catalog, and downloads (delegates to `llama/`). |
| `lib/services/llama/` | `llama_models.dart`, `llama_model_catalog.dart`, `llama_download_manager.dart`, `llama_inference_runner.dart`, `llama_npu_kernels.dart`, `llama_think_parser.dart`. |
| `lib/services/llama_ffi_bridge.dart` + `_stub.dart` | Desktop `dart:ffi` bridge to `paios_llama_core.dll` / `.so` (stubbed on Web). |
| `lib/services/llama_ffi/` | `llama_c_bindings.dart` (C ABI structs/typedefs), `win32_native_helpers.dart` (DLL loading & GPU/RAM probes). |
| `lib/services/local_ai_server.dart` | **Facade** for the embedded LAN HTTP/SSE server (delegates to `local_server/`). |
| `lib/services/local_server/` | `server_models.dart`, `server_auth_pairing.dart`, `server_sse_hub.dart`, `routes_openai_chat.dart`, `routes_openai_completions.dart`, `routes_openai_passthrough.dart`, `routes_eval_and_chats.dart`, `routes_system_and_pairing.dart`. |
| `lib/services/local_ai_openai_codec.dart` & `local_ai_provider.dart` & `local_ai_eval_trace.dart` | OpenAI wire-format codec, provider interface for `LocalAiServer`, and structured eval trace logger. |
| `lib/services/mcp_client_service.dart` | **Facade** for MCP JSON-RPC/SSE client (delegates to `mcp/`). |
| `lib/services/mcp/` | `mcp_models.dart`, `mcp_response_codec.dart`. |
| `lib/services/mcp_oauth_service.dart` + `mcp_oauth_loopback_{io,stub}.dart` | OAuth 2.0 PKCE + localhost loopback callback for remote MCP servers. |
| `lib/services/mcp_subagent_pipeline.dart` | Multi-step isolated MCP tool subagent execution pipeline. |
| `lib/services/internal_tools_service.dart` + `internal_tools/` | Built-in offline/online tools: `internal_tool_registry.dart`, `internal_tool_formatter.dart`, `weather_tool.dart`, `web_search_tool.dart`, `wikipedia_tool.dart`. |
| `lib/services/dart_parallel_downloader{,_io,_stub}.dart` | Multi-connection HTTP Range downloader with resume/retry (Web-safe conditional export). |
| `lib/services/remote_openai_service.dart` | BYOK OpenAI-compatible HTTP/SSE client. |
| `lib/services/hf_gguf_service.dart` | Hugging Face GGUF repo/file search and metadata client. |
| `lib/services/keyboard_shortcuts_service.dart` | Desktop/tablet hardware keyboard shortcut bindings & persistence. |
| `lib/services/` (other) | `chat_bubble_service.dart`, `cloud_handoff_service.dart`, `demo_ai_service.dart`, `doc_service.dart`, `frame_jank_monitor.dart`, `github_service.dart`, `runtime_policy.dart`, `shizuku_service.dart`, `speech_bridge_service.dart`, `toast_service.dart`, `web_image_picker{,_stub,_web}.dart`, `web_token_storage{,_stub,_web}.dart`. |

### Pages & UI (`lib/pages/`)
| Path | Responsibility |
| :--- | :--- |
| `lib/pages/chats.dart`, `chat.dart`, `archived_chats.dart` | Adaptive split-view chat list, active conversation screen, and archive view. |
| `lib/pages/news.dart`, `github_explorer_page.dart` | In-app changelog/news feed and GitHub repo explorer. |
| `lib/pages/intro.dart` + `lib/pages/intro/` | Onboarding flow split into `intro_shared_slides.dart`, `intro_branch_a_slides.dart` (AICore), `intro_branch_b_slides.dart` (GGUF/Remote). |
| `lib/pages/settings.dart` + `lib/pages/settings/` | Settings hub and sub-pages: `model.dart`, `model_aicore.dart`, `model_llama.dart` (+ `llama/*`), `model_remote_api.dart`, `hf_explorer.dart` (+ `hf_explorer/*`), `local_server.dart` (+ `local_server/*`), `ambient_server_dashboard.dart`, `extensions.dart` (+ `extensions/*`, `extensions_add_mcp_page.dart`, `extensions_add_mcp/*`, `extensions_mcp_details_sheet.dart`, `extensions_searxng_sheet.dart`), `chat.dart`, `prompts.dart`, `prompt_editor.dart`, `prompt_viewer.dart`, `storage.dart`, `resources.dart`, `doc_explorer.dart`, `feature_matrix.dart`, `keyboard_shortcuts.dart`, `logs.dart`. |
| `lib/pages/support/elements.dart` + `elements/` | **Barrel** exporting `cards.dart`, `card_contents.dart`, `chatlog_builder.dart`, `chat_markdown_helpers.dart`, `chat_message_actions.dart`. |
| `lib/pages/support/` (other) | `model_selector_dialog.dart`, `paios_motion_blur.dart`, `platform_bridge_{io,stub}.dart`, `thought_process_bubble.dart`, `tool_call_bubble.dart`. |
| `lib/pages/widgets/` | `mcp_mention_strip.dart`, `voice_status_pill.dart`. |

### Parts, Storage & Utils (`lib/parts/`, `lib/storage/`, `lib/utils/`)
- `lib/parts/`: `gemini.dart` (AICore MethodChannel/EventChannel bridge & `AiEvent`/`GenerationConfig`), `prompt.dart` (system prompt models), `translator.dart` (localization dictionary loader).
- `lib/storage/`: `app_config.dart`, `chat_repository.dart`, `prompt_repository.dart`, `resource_repository.dart`, `intro_slide_repository.dart`, `mcp_directory_repository.dart`, `news_repository.dart`, `file_access_service.dart`, `migration.dart`, `analytics_service.dart`.
- `lib/utils/`: `think_tag_parser.dart` (streaming `<think>...</think>` parser).

### Native C++ Core (`native/`)
| Path | Responsibility |
| :--- | :--- |
| `native/paios_llama_c_api.h` | Stable C ABI exported to both Android JNI and Desktop `dart:ffi` (`paios_llama_core`). |
| `native/paios_llama_core.cpp` | Shared C++20 `llama.cpp` runtime: Vulkan/CPU/Hexagon backend init, VRAM-budget layer offloading, KV cache quantization, context management, and token streaming. |

### Android Native Layer (`android/app/src/main/kotlin/page/puzzak/geminilocal/`)
| Path | Responsibility |
| :--- | :--- |
| `MainActivity.kt` | FlutterActivity host, plugin registration, share/assist intent routing. |
| `PaiosModelHelper.kt` + `model/` | **Facade** for AICore request building, streaming, and parsing: `PaiosModelConfig.kt`, `PaiosRequestBuilder.kt`, `PaiosBitmapDecoder.kt`, `PaiosContinuationStitcher.kt`, `PaiosToolCallExtractor.kt`, `PaiosLenientJsonParser.kt`, `PaiosErrorClassifier.kt`. |
| `FlutterLocalAiPlugin.kt` + `aicore/` | AICore Flutter plugin: `AiCoreStreamController.kt`, `AiCoreStatusReporter.kt`, `AiCoreVariantDownloader.kt`, `AiCoreSettingsIntents.kt`. |
| `PaiosLlamaPlugin.kt` + `llama/` | GGUF Flutter plugin: `LlamaDeviceTelemetry.kt`, `LlamaParallelDownloader.kt`, `LlamaSafImporter.kt`, `LlamaStorageAndSessions.kt`. |
| `PaiosLlamaRuntime.kt` & `PaiosLlamaBridge.kt` | Singleton native lifecycle/locking around JNI calls into `paios_llama_core`. |
| `MeshOverlayActivity.kt` + `overlay/` | Native Android assistant overlay: `OverlaySheetUi.kt`, `OverlayBubbleRenderer.kt`, `OverlayInferenceOrchestrator.kt`, `OverlayGgufStreamBridge.kt`, `OverlayToolExecutor.kt`, `OverlaySpeechController.kt`, `OverlayHeadlessModes.kt`, `OverlayAssistContextStore.kt`, `OverlayVisualSummaryArchiver.kt`, `OverlayThemeAndPrefs.kt`, `OverlayTranslations.kt`, `OverlayVectorDrawables.kt`. |
| Platform Services & Bridges | `InternalToolsHelper.kt`, `PaiosSpeechBridge.kt`, `FileAccessPlugin.kt`, `PaiosShizukuPlugin.kt`, `PaiosShizukuUserService.kt`, `PaiosBackgroundService.kt`, `PaiosBubbleActivity.kt`, `PaiosBubbleManager.kt`, `PaiosFlutterEngineHolder.kt`, `PaiosVoiceInteractionService.kt`, `PaiosBackupAgent.kt`. |

### Scripts, Tests & Translations
- `scripts/`:
  - `scripts/build_windows_llama_dll.ps1` — Builds `paios_llama_core.dll` locally with MSVC + Vulkan SDK.
  - `scripts/build_android_llama_syluet.ps1` — Offloads Android NDK `arm64-v8a` / `x86_64` `libpaios_llama_core.so` builds to LAN companion `syluet`.
  - `scripts/build_web_ui.ps1` — Builds the Flutter Web SPA (`lib/main_web.dart`) for embedding in `LocalAiServer`.
  - `scripts/paios_eval_runner.py` — Automated prompt/tool-call evaluation runner against `LocalAiServer` eval endpoints.
- `test/`: 26 Dart test suites covering adaptive layout (`adaptive_ui_layout_test.dart`, `viewport_scroll_test.dart`), cutoff/continuation regressions (`engine_cutoff_regression_test.dart`, `continuation_url_restart_test.dart`, `prompt_continuation_regression_test.dart`), parsers (`think_tag_parser_test.dart`), services (`local_ai_server_test.dart`, `mcp_client_and_pipeline_test.dart`, `mcp_subagent_pipeline_test.dart`, `mcp_auth_test.dart`, `internal_tools_service_test.dart`, `dart_parallel_downloader_test.dart`, `cloud_handoff_service_test.dart`, `demo_ai_service_test.dart`, `doc_service_test.dart`), storage/privacy (`storage_and_migration_test.dart`, `privacy_analytics_audit_test.dart`), i18n (`translation_parity_and_refs_test.dart`, `bugfix_v3_translator_test.dart`), and regressions (`hardening_184_test.dart`, `regression_181_test.dart`, `issue43_features_test.dart`, `mesh_test.dart`, `intro_test.dart`, `unsupported_device_test.dart`, `widget_test.dart`).
- `assets/translations/`: `en.json`, `de.json`, `tr.json`, `uk.json`, `zh.json`, `zh-Hans.json` + `languages.json`.

---

## 3. Key Architectural Invariants & Contracts

### 1. 100% Backwards-Compatible Facade / Barrel Rule
When refactoring a large module into sub-files, the original top-level file **must** remain a stable public facade or barrel so existing callers, tests, and `m3x` integrations never break:
- `lib/pages/support/elements.dart` — Barrel exporting `Cards`, `CardContents`, chatlog builders, and markdown/action helpers.
- `lib/services/llama_local_service.dart` — Facade delegating to `lib/services/llama/*`.
- `lib/services/local_ai_server.dart` — Facade delegating to `lib/services/local_server/*`.
- `lib/services/mcp_client_service.dart` — Facade delegating to `lib/services/mcp/*`.
- `android/.../PaiosModelHelper.kt` — Kotlin facade delegating to `android/.../model/*`.

### 2. Unified Backend Router Contract
All inference backends are addressed exclusively through `lib/services/inference_backend.dart` and `lib/services/backends/inference_backend_adapter.dart`:
- **Identifiers**: `PaiosBackendId` (`aicore`, `llamaCpp`, `remoteApi`) with canonical wire strings (`'aicore'`, `'llama_cpp'`, `'remote_api'`).
- **Capabilities & State**: `PaiosBackendCapabilities` (`supportsVision`, `supportsAudio`, `supportsThinking`, `supportsBackgroundExecution`, `supportsIsolatedSubagent`, `requiresAndroid`) and immutable `PaiosBackendState`. UI pages must gate features off `controller.backendState.capabilities` rather than hardcoding backend checks.
- **Adapter Interface**: Every backend implements `InferenceBackendAdapter` (`id`, `initialize(BackendInitRequest) -> BackendInitResult`, `cancel()`, `generateStream(BackendStreamRequest) -> Stream<AiEvent>`). Adding a new backend requires only a new adapter + `PaiosBackendId` entry without rewriting `stream_turn_runner.dart`.

### 3. Safety, Performance & Quality Invariants
- **No `physicalSize` Widget Math**: Never size widgets using `View.of(context).physicalSize` or raw screen-pixel arithmetic. Always use `Expanded`, `Flexible`, `LayoutBuilder`, or `MediaQuery.sizeOf(context)` breakpoints.
- **No `BuildContext` Stored on `AIEngine`**: `AIEngine` must never hold or mutate a `BuildContext`. Use `ToastService`, callbacks, or navigator keys where UI feedback is needed.
- **High-Frequency Stream Isolation**: Token chunks, thought deltas, and prefill ticks must emit via `PaiosStreamTickProvider.streamTick` (`ValueListenable<int>`) rather than calling `notifyListeners()` on every token.
- **6-Locale Translation Parity**: Every UI string added to `assets/translations/en.json` must be mirrored across `de.json`, `tr.json`, `uk.json`, `zh.json`, and `zh-Hans.json` (enforced by `test/translation_parity_and_refs_test.dart`).
- **VRAM-Budget GPU Offloading & OOM Guards**: Local GGUF loading (`PaiosLlamaRuntime.kt`, `LlamaFfiBridge`, `paios_llama_core.cpp`) must respect device RAM/VRAM telemetry, `gpuLayerPercent`, KV cache quantization (`kvCacheType`), and safe `nCtx` caps to prevent native OOM kills.
- **Web-Safe Conditional Imports**: Any service touching `dart:io`, `dart:ffi`, or native platform channels that is reachable from shared UI or `RemotePaiosController` must provide a `*_stub.dart` (and `*_web.dart` / `*_io.dart` pair) using Dart conditional imports so `lib/main_web.dart` always compiles cleanly.
