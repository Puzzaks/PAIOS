# Project Roadmap
  - [ ] Planned/ indev change
  - [x] Implemented change
  - `~version` Upstream version of this change
  - `version` Downstream version of this change

---
## Phase 1 `AI Core - Basic` 13/16
 - [x] **Release** `1.0.0`
    - Text-only interface for the AI Core API (Gemini Nano / Flan T-5) implementation, Play Store and source release
 - [x] **UI and UX** `1.0.1`
    - Multi-chat application with finalized MD3 style and state control for model download
 - [x] **Basic features** `1.1.0`
    - Multichat, chat pinning, basic per-chat settings
 - [x] **Hotfixes and monitoring** `~1.1.1`, `~1.1.2`, `1.1.5`
    - Optional analytics and crash reporting, logging, issue fixes in UI and backend
 - [x] **Additional features** `~1.1.6`, `~1.1.7`
    - Per-chat personas, temperature and token limit settings, etc.
 - [x] **Generation extension** `~1.1.7`, `1.1.8`
    - Workaround for 25s response generation time that ends answers prematurely
 - [x] **AICore controls** `1.2.0`, `1.8.0`, `1.8.3`, `1.8.8`, `1.8.9`
    - Shipped Stable (`gemini-nano-v3`) & Preview/Beta (`gemini-nano-v4-full` / `fast`) switching, unified Multi-Model Manager & parallel background downloader, live capability badges, ML Kit GenAI `1.0.0-beta5` (`warmup()`, `PromptPrefix` caching, native multi-image `Content` `ImagePart`s, `countTokens`/`getTokenLimit`, `FunctionCall` streaming, `topK`/`seed`, non-deprecated `getAvailableFeatures()`), accurate `GenAiException.ErrorCode` classification (`BUSY (9)` vs `AICORE_INCOMPATIBLE (-101)` / `FEATURE_NOT_FOUND (606)`), and auto-continuation with mid-clause/contraction `STOP` cutoff rescue
 - [x] **Documentation in-app & 3-Tier SWR Multi-Page Explorer** `1.5.3`, `1.5.4`, `1.5.5`
    - In-app Google ML Kit GenAI & AICore 23-page comprehensive offline & SWR documentation hub (`DocExplorerPage`), authentic Google developer specifications (`com.google.mlkit:genai-prompt:1.0.0-beta5`), live Google DevSite `.md.txt` SWR synchronization engine with fallback fetching, canonical Google developer URL routing, cross-page term-frequency search engine, and `query_aicore_documentation` on-device RAG mesh tool
 - [x] **Dual-Branch Onboarding & SWR Remote Slides** `1.5.0`
    - PTK-style Material 3 onboarding wizard with animated pill indicators, device hardware validation, SWR remote slides from GitHub, assistant setup, and troubleshooting dashboard
 - [ ] **Contributions and open-source licenses**
    - *Partial (`1.5.0`)*: Dependency & license viewer shipped in Settings; dedicated contributor attribution credits still planned
 - [x] **Change in storage and updates** `~1.1.6`, `~1.1.8`
    - Use Firebase Remote Config for delivering data updates and storage instead of GitHub, move to a real DB instead of shared prefs
    - It would look like Remote Config would not work for collaboration (prompts and translations) so only the *config* part will move there
 - [x] **GitHub issue and update browser** `1.2.0`
    - A neat dashboard of contributions and issue list from this repo, in-app
 - [x] **Master Prompt selector and editor** `~1.1.6`, `~1.1.7`, `~1.1.8`
    - Collection of different Master Prompts and ability to create own ones
 - [x] **Master Prompt fixes** `1.2.0`, `1.8.8`
    - Slimmed default system prompt (`system_default.md`) to a 2-sentence baseline refreshed from bundled assets, moving PAIOS self-knowledge to on-demand `query_aicore_documentation` RAG lookup for consistent tool/chat behavior and maximum token headroom
 - [ ] **Monetization**
    - Monetize the project to allocate more time to the project
 - [ ] **Finalization**
    - Polishing and fixing issues, supporting users and optimisations


## Phase 2 `AI Core - Improved` 20/25
 - [x] **Agentism** `1.2.0`
    - Add agentic and RAG capabilities to the model with tool use loops, tool usage protocol
 - [ ] **Context expansion**
    - Find a way to allow model to use more data simultaneously, without overflowing the context window
 - [x] **Multimodality** `1.3.0`
    - Add image recognition that is supported by Gemini Nano
 - [x] **System Assistant & Multi-Turn Overlay** `1.4.0`
    - Distraction-free Material You (Monet) dynamic assistant bubble, rotating persona greetings, zero-flicker IME insets, smooth gestures, multi-turn visual context memory, and headless Mode C.
 - [x] **Assistant Session Isolation, Persona Injection & Chat Archive** `1.4.2`
    - Hotkey assist session isolation with 1500ms TTL, active persona system prompt injection, anchored bottom stretching drag handle, symmetrical "Open in Full App" header button, and complete Chat Archive & auto-archive ecosystem.
 - [x] **Dual-Branch Onboarding & Atomic Telemetry** `1.5.0`
    - Hardware-aware dual-branch onboarding (`IntroPage`), unskewed atomic Google Analytics generation telemetry (`generation_count: 1`), and Default Assistant system integration.
 - [x] **Assistant Overlay Expansion, Mesh Tool Loop & Synthesis Recovery** `1.5.4`
    - Full-screen fill drag physics, autonomous mesh tool execution and synthesis loop, bubble UX polish, Chat ID "0" persistence race resolution, and onboarding & settings refinements.
 - [x] **Modular Extensions & Built-in/Online Tools** `1.5.7`, `1.7.0`, `1.8.6`
    - Dedicated Extensions Settings (`Allow all new extensions`, per-app & per-module toggles, live schema inspector), 6-turn tool chaining, built-in offline modules (**AICore Docs**, **Device & Battery**), opt-in online modules (**Wikipedia**, **self-hosted SearXNG Web Search**, **Open-Meteo Weather**), and synchronized `toolRegistry` filtering.
 - [x] **Nano v4, Thinking Mode & Multi-Model Downloader** `1.8.0`, `1.8.3`
    - `Stable` (`gemini-nano-v3`) & `Preview` (`gemini-nano-v4-full` / `fast`) model switcher, live capability badges, collapsible streaming `ChatThoughtsBlock`, and decoupled parallel background downloader with speed (`B/s`–`GB/s`) & remaining-bytes progress.
 - [x] **Overlay Camera & On-Demand `inspect_screen` (3-Turn TTL)** `1.6.0`, `1.8.5`, `1.8.6`
    - Assistant overlay `Take Photo` camera capture with EXIF orientation fix, 768px fast vision downsampling + background visual memory, and lazy `inspect_screen` tool (`3`-turn TTL) replacing passive auto-attached screenshots.
 - [x] **`m3x_chat` UI, Cutoff Rescue & Cancel Hardening** `1.8.3`, `1.8.4`, `1.8.5`, `1.8.6`, `1.8.7`, `1.8.8`, `1.8.9`, `1.9.0`
    - Standardized `m3x_chat` shrink-wrap bubbles with author attribution & tap-to-reveal timestamps, auto-continuation + mid-clause/contraction `STOP` rescue, 240-char overlap + earlier-sentence & bulleted-list loop deduplication, `enableThinking: false` continuation budget recovery, `trimTrailingIncompleteSentence` + trailing partial-markdown scrubbing, token-budgeted sliding window, stutter guard, tool JSON repair/fallback, and stream cancel lifecycle hardening.
 - [x] **Local AI Server (OpenAI API Bridge) & QA Eval Runner** `1.9.0`
    - On-device OpenAI-compatible HTTP server (`:11435`, LAN toggle) supporting `/v1/models`, `/v1/chat/completions`, `/v1/completions`, OpenAI `tools` (`tool_calls`), monotonic SSE streaming, and the 24-scenario `scripts/paios_eval_runner.py` benchmark suite.
 - [x] **Self-Hosted Offline Web UI & Ambient Lockscreen Server Dashboard** `1.9.0`
    - Serves a bundled 100% offline Flutter Web (`kIsWeb`) PAIOS UI directly from the phone's Local AI Server (`:11435`) with live SSE chat sync, multimodal image ingestion (file picker, clipboard paste, drag-and-drop), Material You theme & locale mirroring, paired with an OLED-dimmed keep-awake Ambient Lockscreen Server Dashboard showing LAN URLs, active model, active requests, connected clients, and tok/s.
 - [x] **Nightly CI/CD & Release Automation** `1.8.3`
    - Hardened `build_releases.ps1` (`-ApkOnly` / `-AabOnly`) and `publish_nightly.ps1` (`dev` branch push, GitHub Nightly Prereleases, Google Play Internal Testing upload).
 - [ ] **Ephemeral Context**
    - Implementing a "Short-Term Memory" buffer for heavy data (files/logs) that doesn't pollute the long-term chat history.
 - [x] **Remote MCP (Streamable HTTP), OAuth 2.0 / API Key Auth & On-Device Sub-Agent Pipeline** `1.10.0`, `1.10.1`
    - Streamable HTTP (`2025-03-26`) remote MCP client with flexible auth (`None`, `Bearer`, `API Key` in Header/Query Params, and `OAuth 2.0` PKCE browser sign-in with RFC 9728/8414/7591 + Home Assistant auto-discovery & token refresh), 3-stage Orchestrator → Tool Router → Map-Reduce Distiller sub-agent pipeline, lexical auto-routing + `@server` mention autocomplete, 1-shot self-healing argument retry, and PTK-style Add/Edit MCP Server page with filtered presets.
 - [x] **Floating Chat Bubbles (`BubbleMetadata`)** `1.10.0`
    - Play-Store-safe Android Notification Bubbles (`MessagingStyle` + `ShortcutInfo` + shared `FlutterEngineCache`) rendering the real `ChatPage(isBubble: true)` over other apps with full MCP, `@mentions`, thinking blocks, and foreground AICore eligibility.
 - [ ] **Curated MCP Server Directory & Setup Presets** *(Planned `1.11.0`)*
    - PTK-style curated catalog of verified remote MCP servers surfaced both during onboarding/setup ("you can try these") and in the Add MCP Server screen, automatically hiding servers already added.
 - [ ] **In-Character PAIOS → Cloud Gemini Handoff Composer** *(Planned `1.11.0`)*
    - Instead of forwarding a static prompt template, let on-device Gemini Nano (via a lightweight `escalate_to_cloud` tool or on-tap composer) draft a playful, in-character handoff note to Cloud Gemini (*"Hey Gemini, I'm PAIOS running on-device — I hit my limit on this one, here's the exact context and what the user needs..."*) so escalating feels like PAIOS calling in its big brother.
 - [x] **Extensions UI: `paios_mcp` Virtual Host Filter** `1.10.1`
    - Filtered virtual `paios_mcp` out of **Connected Extensions** since Remote MCP servers are managed directly in their own dedicated section.
 - [x] **Chat Bubble Action Row: Tap-to-Reveal Sparkle** `1.10.1`
    - Kept the subtle Cloud Gemini sparkle icon hidden by default under AI messages and revealed it on message tap (alongside timestamps); still evaluating whether the TTS voiceover button should follow suit.
 - [x] **Web UI: Fix "I know a guy…" Cloud Gemini Handoff & Split-Pane SnackBars** `1.10.1`
    - Preserved browser user-gesture launch, added a selectable copy dialog fallback for non-HTTPS LAN HTTP origins, and isolated split-pane `ScaffoldMessenger` instances.
 - [x] **Nano v4 Thinking/CoT Controls, Copy/Share, Perf Stats, Blank Prompt & Self-Hosted F-Droid Repo** `1.10.2`
    - Re-exposed Nano v4 **Thinking mode** and **Show live thoughts** toggles, added one-tap Copy/Share response & conversation export, opt-in TTFT/tok/s performance stats, built-in **Blank (No System Prompt)** mode, flavor-aware extension store links, and launched the self-hosted F-Droid repository (`https://puzzaks.github.io/fdroid/`).
 - [x] **Privacy, Backup, Local Server & Inter-App Security Hardening + Full Docs Audit** `1.10.3`
    - Enforced strict opt-in defaults for telemetry/online sync, added `PaiosBackupAgent` + `data_extraction_rules.xml` excluding MCP secrets, hardened Local AI Server with Bearer Token auth & loopback/same-origin CORS, added `MeshOverlayActivity` signing-certificate verification, and audited all user-facing docs & localizations.
 - [ ] **UI Polish: Blur on Scroll Toggle & Intensity Slider** *(Planned `1.12.x`)*
    - Optional frosted-glass blur-on-scroll toggle and intensity slider for app bars and floating chrome, letting users balance visual depth against GPU overhead.

## Phase 3 `Model-agnosticizm` 2/8
 - [ ] **Custom models**
    - Allow users to set up and run custom models (like Gemma 2B) besides Gemini Nano for redundancy
 - [x] **Local GGUF Engine (`llama.cpp` + Tensor G6 NPU), HuggingFace GGUF Explorer & Storage Manager** `1.11.0-beta.1`
    - Optional offline GGUF backend alongside the Google AICore default, with RWKV-6/7 support, 32K context, OpenAI Local AI Server GGUF exposure + background inference, live RAM-fit & free-space guards, and Storage breakdown & cleanup.
 - [ ] **Vulkan GPU Acceleration (`GGML_VULKAN`)** *(Planned `1.11.x`)*
    - Cross-device GPU prefill/decode acceleration for Pixel 9 (Tensor G4 / Mali-G715), Pixel 10 (Tensor G5), and all Vulkan 1.3 Android GPUs.
 - [ ] **Persistent RWKV-7 Recurrent State Caching** *(Planned `1.11.x`)*
    - Keep RWKV's constant-$O(1)$ recurrent state warm across turns for near-instant background inference without re-prefill.
 - [ ] **Connectivity**
    - Create a companion app that allows bigger models to run in other environment to connect the *PAIOS* to better hardware (prolly via Ollama)
    - This has to be made in a way that allows even users who are not tech-savvy to just install the model and run it
 - [ ] **Failover**
    - Auto-switch to local model if the remote connection drops.
 - [ ] **Hybrid Nano Foreground + Local GGUF Background Fallback & Orchestration** *(Planned `1.12.x`)*
    - Use Gemini Nano as the fast foreground primary/orchestrator model and seamlessly hand off to an installed Local GGUF model whenever PAIOS is backgrounded (e.g., during LAN Web UI / MCP / long tasks) so inference never stalls.
 - [x] **Voice Assistant & Voice Confirmation (`M3x Mesh` Companion: Speech Services)** `1.9.0`
    - Standalone **Speech Services (`TinyASR` + TTS)** companion M3x Extension app (`page.puzzak.speech`, `android.speech.RecognitionService` + `TextToSpeech` + `M3xMesh` IPC), integrated into PAIOS chat and Assistant Overlay while keeping PAIOS dependency-light.

## Phase 4 `PAIOS` 0/∞
 - [ ] **File System Access**
    - Read access to files on the device, in the network or online for more capabilities
 - [ ] **Scripting**
    - Allow the AI to use scripts to interact with other devices and use better tools like smart home integration
 - [ ] **Extensions "market"**
    - Create a way for users to create extensions and publish them for other users to use
 - [ ] **`m3x_mesh` ↔ Android `AppFunctions` Optional Bridge**
    - Add an opt-in Android Jetpack `androidx.appfunctions` bridge to `m3x_mesh` so third-party developers and Puzzak apps can build once for `m3x_mesh` and optionally expose safe actions to Android 16/17+ system Automation / AppFunctions as well.
 - [ ] **Voice chat**
    - Real-time, low-latency voice interaction (running locally). Possibly, ability to join chats on social media apps or act on behalf of user
 - [ ] **Optional Shizuku Integration — Background Server Whitelist & Live Native `logcat`** *(Planned `1.11.0-beta.3`)*
    - Opt-in Shizuku (`uid=2000 shell`) helper to whitelist PAIOS from Android Doze/App Standby (`dumpsys deviceidle whitelist`) for rock-solid background GGUF / LAN Local AI Server uptime and capture native C++/AICore `logcat` directly in **Logs and Analytics** for 1-tap bug reports.
 - [ ] **Optional Shizuku Integration — Offline UI Automation & Silent Screen Context** *(Planned `1.12.x`)*
    - Use `uiautomator dump` (compact UI hierarchy XML), `screencap -p` (no MediaProjection popup), and user-confirmed `input tap/swipe/text` so PAIOS's on-device agent can inspect and automate any Android app completely offline.
 - [ ] **Optional Shizuku Integration — System Control Agent Tools** *(Planned later)*
    - Safe, user-confirmed OS control tools (`settings put`, app launch/stop, connectivity/Doze toggles) without requiring root or companion apps for every system setting.
 - [ ] **And much, much more**

## Phase 4.5 `Context Compacting & Local RAG` 0/2
 - [ ] **Context Compacting via On-Device Summarization API (`genai-summarization`)**
    - Integrate Android AICore On-Device Summarization API to automatically compact long conversation histories when approaching token boundaries without losing key conversational facts or user instructions.
 - [ ] **Markdown Transcript Local RAG**
    - Local in-memory retrieval-augmented generation (RAG) over exported `.md` conversation transcripts and project notes, allowing Gemini Nano to reference past chats and offline knowledge bases.

## Phase 4.6 `Google ML Kit GenAI Suite Integration` 1/5
 - [x] **ML Kit GenAI Prompt API `1.0.0` GA & Exact `countTokens()`** `1.11.0-beta.4`
    - Upgraded `com.google.mlkit:genai-prompt` to General Availability `1.0.0` with exact `countTokens()` output reporting.
 - [ ] **ML Kit `genai-decision` Tool Gatekeeper & Confidence Scorer (Nano v4)**
    - Optional fast-path MCP/Mesh tool gatekeeper & calibrated confidence scorer using `com.google.mlkit:genai-decision` (Alpha, Nano v4-only) with lexical fallback on Nano v3 / Local GGUF.
 - [ ] **Structured Outputs & `sessionId` Prefix Caching (`@OptIn(ExperimentalGenAiApi)`)**
    - Adopt `genai-prompt` `1.0.0` experimental Structured Outputs for rock-solid MCP/Mesh tool JSON schemas and `sessionId` session prefix caching.
 - [ ] **On-Device Neural Speech-to-Text (STT)**
    - Real-time on-device voice transcription allowing hands-free prompt input without external cloud API roundtrips.
 - [ ] **On-Device Neural Text-to-Speech (TTS)**
    - Expressive, low-latency spoken conversational assistant audio responses synthesized entirely on-device.
 - [ ] **Feature Support Dashboard**
    - *Partial (`1.5.0`, `1.8.0`, `1.8.3`)*: Device hardware validation & live Nano v3/v4 capability badges (`System Prompt`, `Thinking Mode`, `Prefix Caching`) shipped in Onboarding & Model Parameters; full NPU/TPU matrix dashboard across devices and Android versions still planned.

## Phase 4.7 `Cloud Model Escalation & Handoff` 1/1
 - [x] **Google Gemini Cloud Handoff ("I know a guy...") via `ACTION_SEND` intent** `1.10.0`
    - Proactive refusal/cutoff/error pill and subtle on-demand escalation icon from local Gemini Nano to cloud Google Gemini via Android `ACTION_SEND` intent (with Share Sheet / Web UI clipboard fallback).
    - Packages user prompt, recent prior turns, and on-device reply excerpt so complex queries continue smoothly in cloud Gemini.
