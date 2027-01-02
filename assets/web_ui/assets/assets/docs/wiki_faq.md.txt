# Frequently Asked Questions (FAQ)

Everything you need to know about **PAIOS** (**Personal AI Operating System**, `page.puzzak.paios`): Assistant Mode & screen context, 100% offline privacy, optional **Local GGUF Engine (`llama.cpp` + Vulkan GPU)**, **Google AI Core / Gemini Nano** troubleshooting (`ErrorCode 601`/`606`/`-101`), `M3x Mesh` extensions, Remote MCP, SearXNG, Cloud Handoff, storage management, and distribution channels.

## Table of Contents

- [Assistant Mode and Screen Context](#assistant-mode-and-screen-context)
  - [1. How does Assistant Mode screen context work?](#1-how-does-assistant-mode-screen-context-work)
  - [2. How does PAIOS decide when to ignore screen context?](#2-how-does-paios-decide-when-to-ignore-screen-context)
  - [3. How do I turn off screen context?](#3-how-do-i-turn-off-screen-context)
- [Privacy and On-Device Inference](#privacy-and-on-device-inference)
  - [4. Does PAIOS send any data to external servers?](#4-does-paios-send-any-data-to-external-servers)
  - [5. Why does PAIOS refuse system or network commands (like `ping`) and external web access?](#5-why-does-paios-refuse-system-or-network-commands-like-ping-and-external-web-access)
  - [6. Where are my chats and settings stored, and how does multi-turn history work?](#6-where-are-my-chats-and-settings-stored-and-how-does-multi-turn-history-work)
- [Mesh Tools, Remote MCP, SearXNG & Cloud Handoff](#mesh-tools-remote-mcp-searxng--cloud-handoff)
  - [7. What is M3x Mesh and how do Extensions work?](#7-what-is-m3x-mesh-and-how-do-extensions-work)
  - [8. How do I enable, disable, or inspect connected extensions?](#8-how-do-i-enable-disable-or-inspect-connected-extensions)
- [Camera and Image Attachments](#camera-and-image-attachments)
  - [9. How do Camera and Gallery attachments work in the Assistant overlay?](#9-how-do-camera-and-gallery-attachments-work-in-the-assistant-overlay)
  - [10. Why does attaching a photo replace the background screen capture?](#10-why-does-attaching-a-photo-replace-the-background-screen-capture)
  - [11. Does the Assistant overlay remember my attached photo on follow-up questions?](#11-does-the-assistant-overlay-remember-my-attached-photo-on-follow-up-questions)
- [Troubleshooting, AICore Errors & Known Limits](#troubleshooting-aicore-errors--known-limits)
  - [12. Why does PAIOS say my device or AI Core is unsupported?](#12-why-does-paios-say-my-device-or-ai-core-is-unsupported)
  - [13. What do AICore `ErrorCode 601`, `606`, and `-101` mean, and how do I fix them?](#13-what-do-aicore-errorcode-601-606-and--101-mean-and-how-do-i-fix-them)
  - [14. What is the difference between Gemini Nano `v3` and `v4`, and why are answers shorter than cloud LLMs?](#14-what-is-the-difference-between-gemini-nano-v3-and-v4-and-why-are-answers-shorter-than-cloud-llms)
  - [15. Why do older versions (below `1.1.2`) fail to work or update?](#15-why-do-older-versions-below-112-fail-to-work-or-update)
  - [16. Where can I download PAIOS, join testing, or report a bug?](#16-where-can-i-download-paios-join-testing-or-report-a-bug)
- [Local GGUF Models, Vulkan GPU, Storage & Local Server](#local-gguf-models-vulkan-gpu-storage--local-server)
  - [17. How does the optional Local GGUF Engine (`llama.cpp`) work, and what models/hardware are supported?](#17-how-does-the-optional-local-gguf-engine-llamacpp-work-and-what-modelshardware-are-supported)
  - [18. How do I manage GGUF model storage and cache space?](#18-how-do-i-manage-gguf-model-storage-and-cache-space)
  - [19. Can the Local AI Server (`:11435`) serve GGUF models in the background, and how is it secured?](#19-can-the-local-ai-server-11435-serve-gguf-models-in-the-background-and-how-is-it-secured)

---

## Assistant Mode and Screen Context

### 1. How does Assistant Mode screen context work?
When PAIOS is set as Android's **Default digital assistant app**, summoning the native Kotlin Assistant Overlay (`MeshOverlayActivity`) allows Android to provide passive screen context from what is behind the sheet:
- **Screen capture (`Use screenshot`)**: A snapshot of the visible screen (trimmed of status bar, navigation bar, and display cutout insets; gated on Android's `assist_screenshot_enabled` setting).
- **On-screen text (`AssistStructure`)**: Structured text extracted from the foreground app's UI hierarchy (gated on Android's `assist_structure_enabled` setting).

PAIOS buffers this silently for up to **3 turns (`SCREEN_CONTEXT_TTL_TURNS = 3`)** without cluttering the overlay. When you open the Assistant overlay directly inside PAIOS itself, passive screen capture is skipped automatically unless you attach an image. Everything stays **100% on-device**.

### 2. How does PAIOS decide when to ignore screen context?
PAIOS uses **lazy on-demand `inspect_screen`** rather than force-attaching screenshots to every prompt:
- **Used** only when you explicitly ask about what is visible on your screen or inside the open app (e.g., *"Summarize this page"* or *"What does this error mean?"*), prompting the model to invoke `inspect_screen`.
- **Ignored** for unrelated prompts—including general knowledge questions, **M3x Mesh** tool queries (such as Alerts, Battery, or PTK StatusPages), unsupported commands, or questions about a photo you attached—so whatever was open behind the overlay never hijacks your answer. After 3 turns (or on photo attachment/reset), the buffered bitmap is recycled and dropped.

### 3. How do I turn off screen context?
If you prefer zero passive screen capture or text reading while still using the Assistant overlay:

1. Open Android **Settings**.
2. Go to **Apps -> Default apps -> Digital assistant app**.
3. Open the assistant settings (tap the **gear icon** or **Digital assistant app**, depending on your device) and toggle off **Use screenshot** and/or **Use text from screen** (`AssistStructure`).

Once disabled, Android stops sending screen captures and UI text to PAIOS. You can still attach images manually anytime using the **Gallery** or **Camera** buttons in the overlay.

---

## Privacy and On-Device Inference

### 4. Does PAIOS send any data to external servers?
Core AI inference is **100% offline and on-device** through **Google AI Core** (`Gemini Nano` via **ML Kit GenAI `com.google.mlkit:genai-prompt:1.0.0`** GA, default) or the optional local **GGUF engine (`llama.cpp`)**. No prompt text, screenshot, camera photo, or conversation history is sent to cloud AI servers during local inference.

All network features in PAIOS are **strictly opt-in or user-initiated and OFF by default** until you explicitly enable or trigger them:
- **HuggingFace GGUF & NPU kernel downloads (`huggingface.co`)**: Strictly user-initiated when you browse the built-in **Search HuggingFace** explorer, download a curated or custom `.gguf` model, or fetch on-demand `Tensor_G6-NPU-kernels` on Pixel 11. No chat content is ever sent to HuggingFace, and optional read-only HF tokens for gated repos are stored in encrypted local storage (excluded from Android Cloud Backup).
- **Opt-in online extensions**: **Wikipedia**, **self-hosted SearXNG Web Search**, and **Open-Meteo Weather** (`Settings -> Extensions`).
- **Remote MCP servers**: Only contacted when you manually add and enable an external Streamable HTTP (`2025-03-26`) MCP server (`Settings -> Extensions`).
- **Local AI Server (`:11435`)**: Binds to `127.0.0.1` (device-only) by default; LAN exposure (`0.0.0.0`) is opt-in and protected by **Bearer Token authentication** and **loopback / same-origin CORS**.
- **Google Gemini Cloud Handoff**: Only packages and shares context when you explicitly tap `"I know a guy… Ask Google Gemini"` or the sparkle handoff icon.
- **Opt-in online resource sync**: Fetching updated translations, prompts, or remote documentation/onboarding slides (bundled offline fallbacks are always included; online sync is off by default).
- **Opt-in telemetry**: Firebase Analytics, Crashlytics, and Remote Config are **OFF by default** and controlled by the user (and omitted entirely in `-PnoFirebase=true` / F-Droid builds).

### 5. Why does PAIOS refuse system or network commands (like `ping`) and external web access?
By default, PAIOS operates in a **100% offline, sandboxed on-device privacy architecture**:
- **No automatic internet access**: On-device models cannot browse the web or reach external servers on their own. Live web/API lookups only occur if you explicitly enable an opt-in online extension (Wikipedia, self-hosted SearXNG, Weather) or add a Remote MCP server.
- **No shell or OS command execution**: PAIOS cannot run terminal/network utilities like `ping` or access arbitrary system internals.
- **Explicit tool boundaries**: Live actions and device/app integrations only run through enabled **M3x Mesh** extensions (such as PTK, Alerts, or Speech Services), enabled built-in/opt-in modules, or configured Remote MCP servers (`Settings -> Extensions`).

When a request requires an unsupported OS command, external access you haven't enabled, or a tool that isn't installed, PAIOS refuses honestly rather than fabricating output.

### 6. Where are my chats and settings stored, and how does multi-turn history work?
- **Local app-private storage**: Multi-turn conversations, personas, prompts, downloaded GGUF models, NPU kernel packs, and preferences are stored locally in app-private **Hive** (`'paios_storage'`), `SharedPreferences`, and internal app directories under Android's app data sandbox (`/data/data/page.puzzak.paios/`). Overlay sessions are queued in `pending_assistant_chats` and drained into Hive on cold boot and foreground resume. You can inspect and clean up storage anytime in **Settings -> Storage**.
- **Backup & Secret Isolation**: Android Cloud Backup is **disabled by default** and toggleable by the user, while MCP secrets, OAuth tokens, and optional HuggingFace read-only tokens are always stored in encrypted local storage and excluded from backups via `PaiosBackupAgent` and `data_extraction_rules.xml` (see [SECURITY.md](https://github.com/Puzzaks/PAIOS/blob/main/SECURITY.md)).
- **Multi-turn conversational history**: Previous turns in the active chat are kept locally and fed back to the active on-device model using a token-budgeted sliding window so follow-up questions preserve context without overflowing the model's context limit. Starting a new chat or archiving clears the active turn window.

---

## Mesh Tools, Remote MCP, SearXNG & Cloud Handoff

### 7. What is M3x Mesh and how do Extensions work?
**M3x Mesh** (`m3x_mesh`) is an on-device Android IPC layer (`ContentProvider`-based `*.mesh` endpoints) that lets PAIOS discover and call tools exposed by compatible apps locally—with zero cloud relays:
- **PAIOS built-in offline modules (ON by default)**: Battery status (`paios.device`), offline/SWR AI Core & PAIOS documentation search (`paios.docs` / `query_aicore_documentation`), and overlay `inspect_screen`.
- **PAIOS built-in online modules (OFF by default)**: Wikipedia (`paios.wikipedia`), **Self-Hosted SearXNG Web Search** (`paios.search`, with Wikipedia fallback), and Open-Meteo Weather (`paios.weather`).
- **Companion M3x Mesh apps**: **PTK (Puzzak's ToolKit)** (`page.puzzak.ptk`), **Alerts** (`page.puzzak.alerts`), and **Speech Services** (`page.puzzak.speech`, offline `TinyASR` + `TTS`).
- **Remote MCP & Cloud Handoff (Opt-in)**: Connect external Streamable HTTP (`2025-03-26`) MCP servers (`@server` mentions, 3-stage sub-agent pipeline) or escalate complex prompts to Google Gemini via `"I know a guy…"` handoff. See [Remote MCP & Cloud Handoff](Remote-MCP-and-Cloud-Handoff).

PAIOS supports multi-turn tool chaining (up to **6 chained tool calls** per turn) and suppresses raw JSON flicker with live status pills.

### 8. How do I enable, disable, or inspect connected extensions?
Open **Settings -> Extensions** inside PAIOS:
- **First-party extensions** (`page.puzzak.*`, `com.puzzak.*`) are enabled by default.
- **Third-party extensions** are disabled by default unless you enable them individually or turn on the **"Allow all new extensions"** master switch.
- Tap any connected extension to open its **schema inspector** and view its package ID, live status, exposed tools, and parameter schemas. Disabled extensions are excluded from prompts and blocked at execution time.

---

## Camera and Image Attachments

### 9. How do Camera and Gallery attachments work in the Assistant overlay?
In the Assistant overlay input bar, you can attach visuals using:
- **Gallery**: Pick one or more existing images from your device.
- **Camera (`Take Photo`)**: Launch Android's system camera (`ACTION_IMAGE_CAPTURE`) via a secure `FileProvider` cache file—without requiring PAIOS itself to hold the `CAMERA` runtime permission. Captured images are automatically EXIF-orientation corrected and temporary cache files are cleaned up after processing.

### 10. Why does attaching a photo replace the background screen capture?
When you pick an image from **Gallery** or take one with **Camera** inside the Assistant sheet, PAIOS automatically drops the passive background screenshot (and clears prior visual turn memory).

Multiple attached images are passed natively as an **ML Kit `ImagePart` list** (`com.google.mlkit:genai-prompt:1.0.0`, with optional `768px` fast NPU downsampling and explicit `.recycle()` cleanup—not vertical bitmap stitching). Even with native multi-image `ImagePart` support, keeping an unrelated background screenshot would still consume **Gemini Nano's** shared vision token and resolution budget, so dropping the passive screenshot guarantees **100% of the vision budget** is dedicated to your photo.

### 11. Does the Assistant overlay remember my attached photo on follow-up questions?
Yes. Within an active Assistant overlay session, PAIOS summarizes your visual turn in the background after the initial reply so text-only follow-up questions retain context about your photo without re-encoding raw bitmaps on every turn. Closing or resetting the overlay session, removing the attachment, or attaching a new photo clears the previous visual memory.

---

## Troubleshooting, AICore Errors & Known Limits

### 12. Why does PAIOS say my device or AI Core is unsupported?
PAIOS supports **Android 13+ (`minSdk = 33`)** overall, with two distinct backend requirements:
- **Google AI Core / Gemini Nano (Default)**: Requires **Android 14+ (API 34+)** on Google's [supported devices list](https://developers.google.com/ml-kit/genai#prompt-device), Google Play Services + **Android AICore** (`com.google.android.aicore`) up to date, **8 GB+ RAM**, **2.5–3.5 GB free storage**, and a **locked bootloader** with valid Play Integrity attestation. Unlocked bootloaders and non-GMS custom ROMs typically cause AI Core to report the model as unavailable (`ErrorCode 606`).
- **No AI Core or Unlocked Bootloader? Use Local GGUF**: You can switch with 1 tap in the Model Selector popup to PAIOS's optional **Local GGUF Engine (`llama.cpp`)**, which works on **any ARM64 Android 13+ (`minSdk 33`)** device—no AI Core or locked bootloader required.

### 13. What do AICore `ErrorCode 601`, `606`, and `-101` mean, and how do I fix them?
| Error Code | Constant | Cause | How to Fix |
| :--- | :--- | :--- | :--- |
| **`601`** | `BINDING_FAILURE` (`4-CONNECTION_ERROR`) | Failed to bind to the Android AICore system service (common right after phone setup or an AICore update). | Update **Android AICore** on Google Play, reboot your device, or reinstall PAIOS. |
| **`606`** | `FEATURE_NOT_FOUND` (`3-PREPARATION_ERROR`) | AICore stub is present, but Google Play / OEM firmware has not provisioned the Gemini Nano feature catalog yet (also appears on unlocked bootloaders and some Xiaomi/Poco firmwares). | PAIOS shows a dedicated **OEM provisioning diagnostic card** in Setup and Model Settings. Keep internet connected, update AICore + Play System Update, and reboot—or switch to **Local GGUF**. |
| **`-101`** | `AICORE_INCOMPATIBLE` | AICore APK is missing or too old for ML Kit GenAI `1.0.0` GA (note: runtime hardware busy is `ErrorCode.BUSY = 9`, which PAIOS auto-retries). | Install or update **Android AICore** (`com.google.android.aicore`) from the Play Store. |

For the full error table (`9`, `12`, `4`/`11`, `27`, `30`, `8`/`16`, `1-DOWNLOAD_ERROR`), see [Supported Devices & AICore Error Taxonomy](Supported-Devices-and-AICore-Errors).

### 14. What is the difference between Gemini Nano `v3` and `v4`, and why are answers shorter than cloud LLMs?
Gemini Nano is a compact on-device model tuned for mobile NPU memory, latency, and battery:
- **Nano `v3` (`Stable`) vs `v4` (`Preview / Beta`)**: `v3` provides a `4,096`-token window, while `v4` expands up to `8,192` tokens with native **Thinking Mode** (`thoughtProcess`) and native `<ctrl42>` / `FunctionCall` tool calling.
- **Output token cap (AI Core)**: Google AI Core enforces a per-generation `maxOutputTokens` ceiling of **1–256 tokens** (`Settings -> Model parameters -> Max response tokens`). PAIOS bridges cutoffs automatically with tail-bounded `[CONTINUATION]` turns—or you can switch to a local **GGUF** model, which supports context windows up to **65K tokens (`2K–65K`)** without AI Core's 256-token output cap.
- **Safety filters**: Profanity or sensitive content can trigger AI Core's built-in safety filters (`4`/`11`).

### 15. Why do older versions (below `1.1.2`) fail to work or update?
Starting with `1.1.2`, PAIOS moved from the legacy `page.puzzak.geminilocal` package ID to **`page.puzzak.paios`**. Versions older than `1.1.2` are deprecated and no longer supported. Install the latest release from any official channel below.

### 16. Where can I download PAIOS, join testing, or report a bug?
- **Distribution Channels**:
  - [Google Play Store](https://play.google.com/store/apps/details?id=page.puzzak.paios)
  - [GitHub Releases](https://github.com/Puzzaks/PAIOS/releases/latest) (signed APKs & nightlies)
  - **F-Droid** & **Obtainium** (track GitHub Releases directly)
  - **Telegram Testing** & **Google Play Testing**: Join the [PAIOS Nightlies Google Group](https://groups.google.com/g/paios-nightlies) and opt in via [Google Play Testing](https://play.google.com/apps/testing/page.puzzak.paios).
- **Bug Reports & Compatibility**: Check [Issue #15 — Compatibility thread](https://github.com/Puzzaks/PAIOS/issues/15), see our [Support Guide](https://github.com/Puzzaks/PAIOS/blob/main/.github/SUPPORT.md), or open an issue at [Puzzaks/PAIOS Issues](https://github.com/Puzzaks/PAIOS/issues) with your **device model**, **Android version**, **PAIOS version**, **active backend/model** (Gemini Nano or local GGUF), and **bootloader / AI Core status**.

---

## Local GGUF Models, Vulkan GPU, Storage & Local Server

### 17. How does the optional Local GGUF Engine (`llama.cpp`) work, and what models/hardware are supported?
You can switch with **1 tap** in the Model Selector popup to PAIOS's optional **Local GGUF Engine** (`libpaios_llama.so`, see [Local GGUF & Vulkan Engine](Local-GGUF-and-Vulkan-Engine)):
- **Hardware & Compute Backends**:
  - **ARM64 `+dotprod +i8mm` CPU** (default, silky-smooth) on all **ARM64 Android 13+ (`minSdk 33`)** devices.
  - **Opt-in Vulkan GPU (`GGML_VULKAN`)** with configurable **GPU Layer Offload (`25%–100%`)** and **`n_batch = 128` SurfaceFlinger yield guard** for smooth UI compositing.
  - **Experimental Tensor G6 NPU (`GGML_G6NPU`)** hardware offload on Pixel 11 via `pixel-tensor-npu` and on-demand `Tensor_G6-NPU-kernels` (no root required).
- **Model Architectures & Tuning**: Runs **Qwen**, **Gemma**, **Llama**, **LFM2.5 MoE**, and **RWKV-6 / RWKV-7** linear-attention models natively, with **Context Windows (`2K–65K`)**, **KV Cache Quantization (`F16`, `Q8_0`, `Q4_0`)**, configurable **CPU Threads**, and live token count, TTFT, and `tok/s` stats.
- **Getting Models**: Pick curated 1-tap presets, browse the built-in **HuggingFace GGUF Explorer** (quantization filters including `Q4_K_S`, exact file sizes, live RAM-fit badges, free-space pre-check, optional encrypted read-only HF token), download via the **Parallel HTTP `Range` Downloader** (pause/resume + Foreground Service), or import a local `.gguf` file via Android SAF.

### 18. How do I manage GGUF model storage and cache space?
Open **Settings -> Storage** for a visual breakdown of space used by **GGUF Models**, **NPU Kernels & Pack Cache**, **Chat History**, **Chat Photos**, and **Free Space**, along with 1-tap cleanup actions to reclaim space safely.

### 19. Can the Local AI Server (`:11435`) serve GGUF models in the background, and how is it secured?
Yes. When the OpenAI-compatible Local AI Server (`:11435`) is running:
- `GET /v1/models` exposes your installed and active GGUF models with **`owned_by: paios-llama-cpp`** alongside Gemini Nano.
- `POST /v1/chat/completions` and `POST /v1/completions` route requests by the specified `model` ID (auto-loading the requested GGUF model on demand).
- **Background Execution**: Requests targeting a local GGUF model **bypass Android AI Core's foreground-only restriction**, enabling true background inference without waking the screen.
- **Security**: Binds to `127.0.0.1` by default (LAN `0.0.0.0` is opt-in with an explicit warning) and is protected by **Bearer Token authentication** (`Authorization: Bearer <token>`) and **loopback / same-origin CORS** restrictions.

---

**Related Pages:** [Home](Home) · [Local GGUF & Vulkan Engine](Local-GGUF-and-Vulkan-Engine) · [Supported Devices & AICore Error Taxonomy](Supported-Devices-and-AICore-Errors) · [Architecture & Model Variants](Architecture-and-Model-Variants) · [Local AI Server & Eval Suite](Local-AI-Server-and-Eval-Suite) · [Remote MCP & Cloud Handoff](Remote-MCP-and-Cloud-Handoff)
