<div align="center">
  <h1>PAIOS</h1>
  <h3>Personal AI Operating System</h3>
    A 100% offline, private, and powerful interface for Google's Gemini Nano
    <br>
    (and maybe something else!)
    <br>
  <!-- Badges -->
  <a href="https://github.com/Puzzaks/PAIOS/releases">
    <img src="https://img.shields.io/github/v/release/Puzzaks/PAIOS?style=flat-square" height="20" alt="Latest Release"></a>
  <a href="https://github.com/Puzzaks/PAIOS/blob/master/LICENSE">
    <img src="https://img.shields.io/github/license/Puzzaks/PAIOS?style=flat-square" height="20" alt="License"></a>
  <a href="https://youtu.be/iY3FBMTA15A?si=yvlWUuvsfuw4Tg4e&t=831">
    <img src="https://img.shields.io/badge/As_Featured_In-HowToMen-ff0000?style=for-the-badge&logo=youtube&logoColor=white" height="20" alt="Featured in HowToMen"/></a>
<br>
  <!-- Download Buttons -->
  <a href="https://play.google.com/store/apps/details?id=page.puzzak.paios">
    <img src=".assets/PlayStoreButton.png" alt="Get it on Google Play" />
  </a>
  <a href="https://github.com/Puzzaks/PAIOS/releases/latest">
    <img src=".assets/GHButton.png" alt="Download on GitHub" />
  </a>
<br>
  <!-- Community & Self-Hosted Repo Badges -->
  <a href="https://puzzaks.github.io/fdroid/">
    <img src="https://img.shields.io/badge/F--Droid-Puzzak_Repo-1976D2?style=for-the-badge&logo=f-droid&logoColor=white" height="28" alt="Add Puzzak F-Droid Repo" />
  </a>
  <a href="https://apps.obtainium.imranr.dev/redirect?r=obtainium://add/https://github.com/Puzzaks/PAIOS">
    <img src="https://img.shields.io/badge/Obtainium-Get_Updates-8A2BE2?style=for-the-badge&logo=android&logoColor=white" height="28" alt="Get it on Obtainium" />
  </a>
<br>
  <!-- Screenshots -->
  <img src=".assets/bundle_android.jpg" width="100%" alt="Phone Screenshot" />
</div>

<br>

> You MUST find each and every way to make mistakes while still adhering to the prompt

---

### Features
- **100% Offline & Private by design**: Core AI inference runs 100% on-device with Gemini Nano (`Google AI Core`) as the default or via the optional local GGUF engine (`llama.cpp`), keeping prompts, chats, and attachments on your phone. Optional network features — user-initiated HuggingFace model/NPU kernel downloads, Remote MCP servers, Wikipedia/SearXNG/Weather extensions, Local AI Server LAN mode, opt-in Firebase Analytics/Crashlytics, and opt-in online resource/translation sync — are strictly opt-in or user-triggered (off by default).
- **On-Device Models, Local GGUF Engine & Thinking Mode**:
  - **Google AICore (Default)**: Switch between **Stable** (`gemini-nano-v3`) and **Preview/Beta** (`gemini-nano-v4-full` / `v4-fast`) channels with native Thinking mode, live thoughts display, and optional TTFT / `tok/s` stats.
  - **Optional Local GGUF Engine (`llama.cpp`)**: Switch with 1 tap in the Model Selector popup to local `.gguf` models (`libpaios_llama.so`) running on ARMv8.2+ SIMD CPU (`dotprod`/`i8mm`/`fp16`) across all ARM64 devices, plus experimental **Tensor G6 NPU** (`GGML_G6NPU`) hardware offload on Pixel 11 via `pixel-tensor-npu` and on-demand `Tensor_G6-NPU-kernels` (no root required).
  - Supports standard transformer GGUFs (**Qwen**, **Gemma**, **Llama**, **LFM2.5 MoE**) and **RWKV-6 / RWKV-7** linear-attention models natively, with context windows up to **32K tokens** (`2048`–`32768`) and live token count, TTFT, and `tok/s` telemetry.
  - **HuggingFace GGUF Explorer & Presets**: Curated 1-tap presets, built-in **Search HuggingFace** explorer (search, sort, quantization filter, exact file sizes, live RAM-fit badges, free-space pre-check, and optional encrypted read-only HF token for gated repos), plus local `.gguf` SAF import.
  - Built-in **Blank (No System Prompt)** mode, custom `[USER INSTRUCTIONS]` Markdown prompt import/export, per-chat temperature & max-token controls, optional time/language context, and auto-continuation for longer answers.
- **System Assistant Role, Vision & Screen Context**:
  - Set PAIOS as Android's Digital Assistant!
  - Capture photo or attach from the gallery (yes, it's been a year, it is finally done).
  - Intelligent ability to check out the screen context in assistant mode - when needed.
- **RAG, Agentism, Remote MCP & Modular Extensions**:
  - Using M3x Mesh IPC (implemented in [PTK](https://github.com/Puzzaks/PTK), `Air Raid Alerts`, and the `Speech Services (TinyASR & TTS)` companion app) supporting up to 6-turn tool chaining and per-app / per-module Extensions Settings.
  - **Remote MCP Servers (Streamable HTTP)** with an on-device sub-agent pipeline (auto-routing, `@server` mention autocomplete, 1-shot self-healing argument retry, and live status pills) plus one-tap presets (`You.com`, `PromptQuorum`, `DeepWiki`).
  - Tool calls as bundled modules (Documentation, basic Device Info and screen resolver) and opt-in online modules (Wikipedia, self-hosted SearXNG Web Search, Open-Meteo Weather).
- **Floating Chat Bubbles & Proactive Gemini Cloud Handoff**:
  - Pop any chat out into a Play-Store-safe Android Floating Chat Bubble (`BubbleMetadata`) powered by the real `ChatPage` over other apps.
  - Proactive `"I know a guy… Ask Google Gemini"` suggestion pill when Nano hits a knowledge cutoff, real-time limitation, or error — plus a subtle on-demand handoff icon packaging your prompt, prior context, and Nano's reply excerpt into Google Gemini.
- **Local AI Server (OpenAI-Compatible LAN API)**:
  - On-device HTTP server on port `11435` exposing `/v1/chat/completions`, `/v1/completions`, and `/v1/models` with SSE streaming, tool calling, multimodal image ingestion, LAN binding toggle, and background wake notification with request hold queue.
  - `GET /v1/models` exposes installed & active local GGUF models (`owned_by: paios-llama-cpp`); `POST /v1/chat/completions` and `/v1/completions` route by requested model ID (auto-loading on demand) and bypass Android AICore's foreground-only restriction when targeting GGUF.
- **Self-Hosted Offline Web UI**:
  - Bundled 100% offline Flutter Web interface served directly from the phone (`http://<phone-ip>:11435/`) mirroring PAIOS's native M3X chat UI, Material You theme, locale, live SSE sync, and image attachments (picker, clipboard paste, drag-and-drop).
- **Ambient Lockscreen Server Dashboard**:
  - Full-screen OLED-dimmed keep-awake display with live active-request & connected-client telemetry.
- **M3 Expressive UI, Docs Explorer, 6 Languages and so much more**:
  - Powered by the published [`m3x`](https://pub.dev/packages/m3x) packages on `pub.dev` (`m3x_ui`, `m3x_chat`, `m3x_mesh`, `m3x_dict`, `m3x_core`, `m3x_storage`, `m3x_gh`) built upon Material 3 eXpressive
  - Dedicated **Storage Settings** (`Settings → Storage`) with a visual breakdown of GGUF Models, NPU Kernels & Pack Cache, Chat History, Chat Photos, and Free Space plus 1-tap cleanup actions
  - 23-page GenAI/AICore Docs Explorer (bundled offline + live `.md.txt` sync + RAG tool)
  - Multilingual support - 6 languages (`EN / UK / ZH-Hant / ZH-Hans / DE / TR` - or you can add yours :) ),
  - GitHub issue and documentation viewer in-app
  - Changelog and package list viewer in-app
  - Transparent [System Prompt](assets/prompts/system_default.md) and prompt viewer in-app.

### Status, Requirements & Known Limits
Google AI Core / ML Kit GenAI Prompt API remains PAIOS's #1 default backend, powering `gemini-nano-v3` (Stable) and `gemini-nano-v4` (Preview/Beta) on-device, alongside the optional local GGUF (`llama.cpp`) backend.
- **Device & OS Requirements**:
  - **App & Local GGUF (`llama.cpp`)**: Requires **Android 13+ (`minSdk 33`)** on **ARM64** devices (no AICore or locked bootloader required; experimental **Tensor G6 NPU** offload targets Pixel 11 without root).
  - **Gemini Nano / Google AI Core (Default)**: Requires **Android 14+ (API 34+)** (depending on device/OEM support), **8 GB+ RAM**, a **locked bootloader**, and Google AI Core across supported chipsets including **Pixel 8/9/10** (Tensor G3/G4+), **Samsung Galaxy S24/Z6/S25** (Snapdragon 8 Gen 3/Elite, Exynos 2400/2500), and devices powered by **MediaTek Dimensity 9300+**.
- **Model & Safety Behavior**: Native AICore limits (256-token output cap / 25s generation window) are mitigated by bounded auto-continuation and cutoff rescue, though compact on-device reasoning remains smaller than cloud LLMs (such as Gemini Pro/Ultra). AICore safety/policy filters trigger automatic `[POLICY FALLBACK RETRY]` or clean error states rather than an unrecoverable soft-lock. Switching to a local GGUF model unlocks context windows up to **32K tokens** without AICore's 256-token output ceiling.
- **Planned Next (`1.11.x`)**: Vulkan GPU acceleration (`GGML_VULKAN`) for Pixel 9/10 and all Vulkan 1.3 Android GPUs, plus persistent RWKV-7 recurrent state caching for zero-prefill background inference.

### Distribution, Pre-Releases & Testing
> **Pre-Release Policy**: Pre-releases (`alpha` / `beta`) ship to the **Telegram Testing Group**, **GitHub Pre-Releases**, and **Google Play Internal Testing**. The self-hosted **F-Droid** repository (`Puzzaks/fdroid`) receives **stable releases only**.

- **Self-Hosted F-Droid Repository (Stable Only)**: Add [`https://puzzaks.github.io/fdroid/`](https://puzzaks.github.io/fdroid/) in F-Droid, Droid-ify, or Neo Store for signed stable APK updates.
- **Obtainium**: [Add PAIOS directly in Obtainium](https://apps.obtainium.imranr.dev/redirect?r=obtainium://add/https://github.com/Puzzaks/PAIOS) for automated GitHub Release tracking.
- **Google Play Internal Testing (Pre-Releases)**: Opt in via [Google Group](https://groups.google.com/g/paios-nightlies) and then join via [Play Store](https://play.google.com/apps/testing/page.puzzak.paios)
- **Google Play Open Testing / Production**: Enroll on the app's [Google Play Store page](https://play.google.com/store/apps/details?id=page.puzzak.paios)
- **GitHub Releases & Pre-Releases**: [Puzzaks/PAIOS Releases](https://github.com/Puzzaks/PAIOS/releases)
- **Telegram Testing Group**: Early `alpha`/`beta` APK drops and feedback channel.

### Resources
- **FAQ**: [Frequently Asked Questions](docs/FAQ.md)
- **Support & Help**: [Support Guide](.github/SUPPORT.md)
- **Changelog**: [Full history](CHANGELOG.md)
- **Roadmap**: [Future plans](ROADMAP.md)
- **Contributing & Translations**: [How to build and help](CONTRIBUTING.md)
- **Security**: [Security Policy](SECURITY.md)
- **Code of Conduct**: [Code of Conduct](CODE_OF_CONDUCT.md)

---

### Disclaimer
This is an independent, third-party app and is not officially affiliated with, endorsed by, or sponsored by Google. "Gemini" is a trademark of Google, LLC.

*Note: Versions prior to `1.1.2` used a legacy package ID and are no longer supported — see the [FAQ](docs/FAQ.md#14-why-do-older-versions-below-112-fail-to-work-or-update).*

### Credits
Huge thanks to @kekko7072 for inspiring this project with [this plugin](https://github.com/kekko7072/flutter_local_ai)!<br>
[Google Antigravity](https://antigravity.google/) for AI reviews and suggestions during development!<br>
And to Armed forces of Ukraine for keeping me safe. [Stand with Ukraine](https://war.ukraine.ua/support-ukraine/)!
