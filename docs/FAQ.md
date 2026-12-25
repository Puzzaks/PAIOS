# Frequently Asked Questions (FAQ)

Everything you need to know about **PAIOS** (Personal AI Operating System): Assistant Mode, screen context, on-device privacy, optional local GGUF models (`llama.cpp`), M3x Mesh cross-app tools, camera/image attachments, storage management, and known limits. For an overview and downloads, see the [README](../README.md).

## Table of Contents

- [Assistant Mode and Screen Context](#assistant-mode-and-screen-context)
  - [1. How does Assistant Mode screen context work?](#1-how-does-assistant-mode-screen-context-work)
  - [2. How does PAIOS decide when to ignore screen context?](#2-how-does-paios-decide-when-to-ignore-screen-context)
  - [3. How do I turn off screen context?](#3-how-do-i-turn-off-screen-context)
- [Privacy and On-Device Gemini Nano](#privacy-and-on-device-gemini-nano)
  - [4. Does PAIOS send any data to external servers?](#4-does-paios-send-any-data-to-external-servers)
  - [5. Why does PAIOS refuse system or network commands (like `ping`) and external web access?](#5-why-does-paios-refuse-system-or-network-commands-like-ping-and-external-web-access)
  - [6. Where are my chats and settings stored, and how does multi-turn history work?](#6-where-are-my-chats-and-settings-stored-and-how-does-multi-turn-history-work)
- [Mesh Tools and Cross-App Integration](#mesh-tools-and-cross-app-integration)
  - [7. What is M3x Mesh and how do Extensions work?](#7-what-is-m3x-mesh-and-how-do-extensions-work)
  - [8. How do I enable, disable, or inspect connected extensions?](#8-how-do-i-enable-disable-or-inspect-connected-extensions)
- [Camera and Image Attachments](#camera-and-image-attachments)
  - [9. How do Camera and Gallery attachments work in the Assistant overlay?](#9-how-do-camera-and-gallery-attachments-work-in-the-assistant-overlay)
  - [10. Why does attaching a photo replace the background screen capture?](#10-why-does-attaching-a-photo-replace-the-background-screen-capture)
  - [11. Does the Assistant overlay remember my attached photo on follow-up questions?](#11-does-the-assistant-overlay-remember-my-attached-photo-on-follow-up-questions)
- [Troubleshooting and Known Limits](#troubleshooting-and-known-limits)
  - [12. Why does PAIOS say my device or AI Core is unsupported?](#12-why-does-paios-say-my-device-or-ai-core-is-unsupported)
  - [13. Why are answers short, cut off, or less detailed than cloud LLMs?](#13-why-are-answers-short-cut-off-or-less-detailed-than-cloud-llms)
  - [14. Why do older versions (below 1.1.2) fail to work or update?](#14-why-do-older-versions-below-112-fail-to-work-or-update)
  - [15. Where can I report a bug or request a feature?](#15-where-can-i-report-a-bug-or-request-a-feature)
- [Local GGUF Models, Storage & Local Server](#local-gguf-models-storage--local-server)
  - [16. How does the optional Local GGUF Engine (`llama.cpp`) work, and what models/hardware are supported?](#16-how-does-the-optional-local-gguf-engine-llamacpp-work-and-what-modelshardware-are-supported)
  - [17. How do I manage GGUF model storage and cache space?](#17-how-do-i-manage-gguf-model-storage-and-cache-space)
  - [18. Can the Local AI Server (`:11435`) serve GGUF models in the background?](#18-can-the-local-ai-server-11435-serve-gguf-models-in-the-background)
- [More Resources](#more-resources)

---

## Assistant Mode and Screen Context

### 1. How does Assistant Mode screen context work?
When PAIOS is set as Android's **Default digital assistant app**, summoning the Assistant overlay allows Android to automatically provide passive screen context from what is behind the sheet:
- **Screen capture (`Use screenshot`)**: A snapshot of the visible screen (gated on Android's `assist_screenshot_enabled` setting).
- **On-screen text (`AssistStructure`)**: Structured text extracted from the foreground app's UI hierarchy (gated on Android's `assist_structure_enabled` setting).

PAIOS picks this up automatically and silently whenever those Android Assist toggles are enabled—without cluttering the overlay with preview chips or *"Enable screenshot"* tooltips. When you open the Assistant overlay directly inside PAIOS itself, passive screen capture is skipped automatically unless you attach an image. Everything stays **100% on-device** and is processed locally by Gemini Nano via Google AI Core.

### 2. How does PAIOS decide when to ignore screen context?
Passive screen captures and foreground app telemetry are **not** treated as your main question. PAIOS explicitly frames them as **optional background context** (`[OPTIONAL BACKGROUND SCREEN & APP CONTEXT — USE ONLY IF USER ASKS]`).

- **Used** only when you explicitly ask about what is visible on your screen or inside the open app (e.g., *"Summarize this page"* or *"What does this error mean?"*).
- **Ignored** for unrelated prompts—including general knowledge questions, **M3x Mesh** tool queries (such as Alerts, Battery, or PTK StatusPages), unsupported commands, or questions about a photo you attached—so whatever was open behind the overlay won't hijack your answer.

### 3. How do I turn off screen context?
If you prefer zero passive screen capture or text reading while still using the Assistant overlay:

1. Open Android **Settings**.
2. Go to **Apps** -> **Default apps** -> **Digital assistant app**.
3. Open the assistant settings (tap the **gear icon** or **Digital assistant app**, depending on your device) and toggle off **Use screenshot** and/or **Use text from screen** (`AssistStructure`).

Once disabled, Android stops sending screen captures and UI text to PAIOS. You can still attach images manually anytime using the **Gallery** or **Camera** buttons in the overlay.

---

## Privacy and On-Device Gemini Nano

### 4. Does PAIOS send any data to external servers?
Core AI inference is **100% offline and on-device** through **Google AI Core** (`Gemini Nano`, default) or the optional local **GGUF engine (`llama.cpp`)**. No prompt text, screenshot, camera photo, or conversation history is sent to cloud AI servers during local inference.

All network features in PAIOS are **strictly opt-in or user-initiated and OFF by default** until you explicitly enable or trigger them:
- **HuggingFace GGUF & NPU kernel downloads (`huggingface.co`)**: Strictly user-initiated when you browse the built-in **Search HuggingFace** explorer, download a curated or custom `.gguf` model, or fetch on-demand `Tensor_G6-NPU-kernels` on Pixel 11. No chat content is ever sent to HuggingFace, and optional read-only HF tokens for gated repos are stored in encrypted local storage (excluded from Android Cloud Backup).
- **Opt-in online extensions**: Wikipedia, self-hosted SearXNG Web Search, and Open-Meteo Weather (`Settings` -> `Extensions`).
- **Remote MCP servers**: Only contacted when you manually add and enable an external MCP server (`Settings` -> `Extensions`).
- **Local AI Server (LAN mode)**: Binds to `127.0.0.1` (device-only) by default; LAN exposure (`0.0.0.0`) is opt-in and protected by Bearer Token authentication.
- **Google Gemini Cloud Handoff**: Only packages and shares context when you explicitly tap `"I know a guy… Ask Google Gemini"` or the handoff icon.
- **Opt-in online resource sync**: Fetching updated translations, prompts, or remote documentation/onboarding slides (bundled offline fallbacks are always included; online sync is off by default).
- **Opt-in telemetry**: Firebase Analytics, Crashlytics, and Remote Config are **OFF by default** and controlled by the user.

### 5. Why does PAIOS refuse system or network commands (like `ping`) and external web access?
By default, PAIOS operates in a **100% offline, sandboxed on-device privacy architecture**:
- **No automatic internet access**: Gemini Nano runs locally on your phone via Google AI Core and cannot browse the web or reach external servers on its own. Live web/API lookups only occur if you explicitly enable an opt-in online extension (Wikipedia, self-hosted SearXNG, Weather) or add a Remote MCP server.
- **No shell or OS command execution**: PAIOS cannot run terminal/network utilities like `ping` or access arbitrary system internals.
- **Explicit tool boundaries**: Live actions and device/app integrations only run through enabled **M3x Mesh** extensions (such as PTK, Alerts, or Speech Services), enabled built-in/opt-in modules, or configured Remote MCP servers (`Settings` -> `Extensions`).

When a request requires an unsupported OS command, external access you haven't enabled, or a tool that isn't installed, PAIOS refuses honestly rather than fabricating output.

### 6. Where are my chats and settings stored, and how does multi-turn history work?
- **Local app-private storage**: Multi-turn conversations, personas, prompts, downloaded GGUF models, NPU kernel packs, and preferences are stored locally in app-private **Hive** storage, `SharedPreferences`, and internal app directories under Android's app data sandbox (`page.puzzak.paios`). You can inspect and clean up storage anytime in **Settings -> Storage**. Android Cloud Backup is **disabled by default** and toggleable by the user, while MCP secrets, optional HuggingFace read-only tokens, and secure credentials are always stored in encrypted local storage and excluded from backups via `PaiosBackupAgent` and `data_extraction_rules.xml` (see the [Security Policy](../SECURITY.md) for details).
- **Multi-turn conversational history**: Previous turns in the active chat are kept locally and fed back to the active on-device model using a token-budgeted sliding window so follow-up questions preserve context without overflowing the model's context limit. Starting a new chat or archiving clears the active turn window.

---

## Mesh Tools and Cross-App Integration

### 7. What is M3x Mesh and how do Extensions work?
**M3x Mesh** is an on-device Android IPC layer (`ContentProvider`-based `*.mesh` endpoints) that lets PAIOS discover and call tools exposed by compatible apps locally—with zero cloud relays.

Compatible apps in the ecosystem include:
- **PAIOS built-in tools**: On-device helpers such as battery status and the offline/SWR AI Core documentation search (`query_aicore_documentation`).
- **PTK (Puzzak's ToolKit)** (`page.puzzak.ptk`): Server telemetry, Statuspage incident monitoring, and TCP ping diagnostics.
- **Alerts** (`page.puzzak.alerts`): Ukraine air raid alerts and map status.
- **Speech Services** (`page.puzzak.speech`): Offline voice input (`TinyASR`) and text-to-speech (`TTS`) companion app.

PAIOS supports multi-turn tool chaining (up to 6 chained tool calls per turn) and suppresses raw JSON flicker with clean tool-status indicators while a tool is being selected or executed. If an extension is disabled, timed out, or unavailable, PAIOS reports the failure honestly instead of inventing live data.

### 8. How do I enable, disable, or inspect connected extensions?
Open **Settings** -> **Extensions** inside PAIOS:
- **First-party extensions** (`page.puzzak.*`, `com.puzzak.*`) are enabled by default.
- **Third-party extensions** are disabled by default unless you enable them individually or turn on the **"Allow all new extensions"** master switch.
- Tap any connected extension to open its schema inspector and view its package ID, live status, exposed tools, and parameter schemas. Disabled extensions are excluded from prompts sent to Gemini Nano and blocked at execution time.

---

## Camera and Image Attachments

### 9. How do Camera and Gallery attachments work in the Assistant overlay?
In the Assistant overlay input bar, you can attach visuals using:
- **Gallery**: Pick one or more existing images from your device.
- **Camera (`Take Photo`)**: Launch Android's system camera (`ACTION_IMAGE_CAPTURE`) via a secure `FileProvider` cache file—without requiring PAIOS itself to hold the `CAMERA` runtime permission. Captured images are automatically EXIF-orientation corrected and temporary cache files are cleaned up after processing.

### 10. Why does attaching a photo replace the background screen capture?
When you pick an image from **Gallery** or take one with **Camera** inside the Assistant sheet, PAIOS automatically drops the passive background screenshot (and clears prior visual turn memory).

Multiple images in a single prompt are stitched vertically into one composite image (and optionally downsampled), which means keeping the background screenshot would split **Gemini Nano's** vision resolution budget between your photo and an unrelated screen capture. Dropping the passive screenshot guarantees **100% of the vision resolution budget** is dedicated to your photo.

### 11. Does the Assistant overlay remember my attached photo on follow-up questions?
Yes. Within an active Assistant overlay session, your attached image remains active across text-only follow-up questions so you can ask multiple questions about the same photo without re-attaching it. Closing or resetting the overlay session, removing the attachment, or attaching a new photo clears the previous visual memory.

---

## Troubleshooting and Known Limits

### 12. Why does PAIOS say my device or AI Core is unsupported?
PAIOS uses **Google AI Core / ML Kit GenAI (`Gemini Nano`)** as its #1 default backend:
- **Device & OS support**: For Gemini Nano, your device must be on Google's [supported devices list](https://developers.google.com/ml-kit/genai#prompt-device) with Google AI Core installed and up to date.
- **Bootloader state**: Google AI Core requires a **locked bootloader** and valid device attestation on stock builds; unlocked bootloaders typically cause AI Core to report the model as unavailable.
- **Model download**: On supported devices, Gemini Nano weights are managed and downloaded by Google AI Core in the background. You can check status and troubleshooting details in the onboarding wizard or in-app AI Core documentation.
- **No AI Core? Use Local GGUF**: If your device does not support AI Core (or has an unlocked bootloader), you can switch to PAIOS's optional **Local GGUF Engine (`llama.cpp`)** on any **ARM64 Android 13+** device via the Model Selector popup.

### 13. Why are answers short, cut off, or less detailed than cloud LLMs?
Gemini Nano is a compact on-device model designed for privacy, speed, and battery efficiency—not a massive cloud model like Gemini Pro/Ultra or GPT-4:
- **Output token cap (AI Core)**: Google AI Core enforces a per-generation `maxOutputTokens` ceiling of **1–256 tokens** (`Settings` -> `Model parameters` -> `Max response tokens`). Long answers may require using the continuation feature—or switching to a local **GGUF** model, which supports context windows up to **32K tokens** (`2048`–`32768`) without AI Core's 256-token output cap.
- **Hallucinations & context window**: Complex multi-step reasoning or long chat histories can exceed the on-device context window. Try starting a new chat or keeping custom instructions concise.
- **Safety filters**: Profanity or slurs can trigger AI Core's built-in safety filters; if auto-retry is enabled, repeated filter hits can stall generation.

### 14. Why do older versions (below 1.1.2) fail to work or update?
Starting with `1.1.2`, PAIOS moved to the `page.puzzak.paios` package ID on Google Play and GitHub Releases. Versions older than `1.1.2` are deprecated and no longer supported. Install the latest release from [Google Play](https://play.google.com/store/apps/details?id=page.puzzak.paios) or [GitHub Releases](https://github.com/Puzzaks/PAIOS/releases/latest).

### 15. Where can I report a bug or request a feature?
See our [Support Guide](../.github/SUPPORT.md) for quick routing, or open an issue at [Puzzaks/PAIOS Issues](https://github.com/Puzzaks/PAIOS/issues) with your **device model**, **Android version**, **PAIOS version**, **active backend/model** (Gemini Nano or local GGUF), and **bootloader/AI Core status**.

---

## Local GGUF Models, Storage & Local Server

### 16. How does the optional Local GGUF Engine (`llama.cpp`) work, and what models/hardware are supported?
While **Google AI Core (Gemini Nano)** remains PAIOS's #1 default, you can switch with **1 tap** in the Model Selector popup to an optional local GGUF inference backend powered by `llama.cpp` (`libpaios_llama.so`):
- **Hardware support**: Runs with ARMv8.2+ SIMD CPU acceleration (`dotprod` / `i8mm` / `fp16`) on all **ARM64 Android 13+** devices, plus experimental **Tensor G6 NPU** (`GGML_G6NPU`) hardware offload on Pixel 11 via `pixel-tensor-npu` and on-demand `Tensor_G6-NPU-kernels` (no root required).
- **Model architectures**: Supports standard transformer GGUFs (**Qwen**, **Gemma**, **Llama**, **LFM2.5 MoE**) and **RWKV-6 / RWKV-7** linear-attention models natively, with configurable context windows up to **32K tokens** (`2048`–`32768`) and live token count, TTFT, and `tok/s` stats.
- **Getting models**: Choose from curated 1-tap presets, browse the built-in **Search HuggingFace** explorer (with search, sort, quantization filter, exact file sizes, live RAM-fit badges, free-space pre-check, and optional encrypted read-only HF token for gated repos), or import a local `.gguf` file via Android's Storage Access Framework (SAF).
- **Planned next (`1.11.x`)**: Vulkan GPU acceleration (`GGML_VULKAN`) for Pixel 9/10 and all Vulkan 1.3 Android GPUs, plus persistent RWKV-7 recurrent state caching for zero-prefill background inference.

### 17. How do I manage GGUF model storage and cache space?
Open **Settings -> Storage** for a visual breakdown of space used by **GGUF Models**, **NPU Kernels & Pack Cache**, **Chat History**, **Chat Photos**, and **Free Space**, along with 1-tap cleanup actions to reclaim space safely.

### 18. Can the Local AI Server (`:11435`) serve GGUF models in the background?
Yes. When the OpenAI-compatible Local AI Server is running:
- `GET /v1/models` exposes your installed and active GGUF models with `owned_by: paios-llama-cpp` alongside Gemini Nano.
- `POST /v1/chat/completions` and `POST /v1/completions` route requests by the specified `model` ID (auto-loading the requested GGUF model on demand).
- Requests targeting a local GGUF model **bypass Android AI Core's foreground-only restriction**, allowing true background inference without waking the screen.

---

## More Resources
- **Overview**: [README](../README.md)
- **Support & Help Routing**: [Support Guide](../.github/SUPPORT.md)
- **Transparency**: [System Prompt](../assets/prompts/system_default.md)
- **Roadmap**: [Project Roadmap](../ROADMAP.md)
- **Security**: [Security Policy](../SECURITY.md)
- **Contributing & Bug Reports**: [Contributing Guide](../CONTRIBUTING.md) · [Puzzaks/PAIOS Issues](https://github.com/Puzzaks/PAIOS/issues)
