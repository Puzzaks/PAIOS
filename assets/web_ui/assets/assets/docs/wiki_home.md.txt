# PAIOS — Personal AI Operating System

Welcome to the official **PAIOS (`page.puzzak.paios`)** Wiki (**`v1.11`**).

**PAIOS** is a 100% offline-by-default, private Android AI client and system digital assistant powered locally by **Google Gemini Nano** via **Android AICore** (`com.google.android.aicore`) and **ML Kit GenAI (`com.google.mlkit:genai-prompt:1.0.0` GA)**, plus an optional **Local GGUF Engine (`llama.cpp` + Vulkan GPU)** for any **ARM64 Android 13+ (`minSdk 33`)** device.

> [!NOTE]
> **100% Offline-by-Default Privacy Guarantee**: Prompts, chats, camera captures, gallery photos, and screen inspection context stay on your device. Inference runs locally with zero mandatory cloud LLM keys or remote model servers. Optional online capabilities (**HuggingFace GGUF downloads**, **Remote MCP Servers**, **Self-Hosted SearXNG**, **Wikipedia**, **Open-Meteo Weather**, and user-triggered **Google Gemini Cloud Handoff**) are strictly opt-in or user-initiated and **disabled by default**.

> [!TIP]
> **New to PAIOS or troubleshooting AICore?** Start with the **[[FAQ]]** for offline privacy answers, `ErrorCode 601`/`606`/`-101` fixes, Local GGUF & Vulkan setup, Nano `v3` vs `v4`, `inspect_screen`, and testing channels.

---

## `v1.11` Highlights

- **Local GGUF & Vulkan GPU Engine (`llama.cpp`)**: 1-tap switching to `libpaios_llama.so` on any **ARM64 Android 13+ (`minSdk 33`)** device—featuring silky-smooth ARM64 `+dotprod +i8mm` CPU mode (default), opt-in **Vulkan GPU (`GGML_VULKAN`)** with **GPU Layer Offload (`25%–100%`)** + **`n_batch = 128` SurfaceFlinger yield guard**, experimental **Tensor G6 NPU (`GGML_G6NPU`)** on Pixel 11, **KV Cache Quantization (`F16`, `Q8_0`, `Q4_0`)**, **Context Windows (`2K–65K`)**, configurable **CPU Threads**, **HuggingFace GGUF Explorer** (`Q4_K_S` filters, RAM-fit badges, optional encrypted read-only HF token), **Parallel HTTP `Range` Downloader** (pause/resume + Foreground Service), and **Settings -> Storage**.
- **ML Kit GenAI `1.0.0` GA**: Production Google AI Core integration alongside Gemini Nano `v3` / `v4`, Thinking Mode, native multi-image `ImagePart` lists, and `PromptPrefix` KV-caching.
- **Hardened Local AI Server (`:11435`) & Self-Hosted Web UI**: OpenAI-compatible HTTP server protected by **Bearer Token authentication** and **loopback / same-origin CORS**, serving both Gemini Nano and background Local GGUF models (`owned_by: paios-llama-cpp`), plus an embedded offline Flutter Web UI and OLED Ambient Lockscreen Dashboard.
- **Remote MCP Servers (Streamable HTTP `2025-03-26`), SearXNG & Cloud Handoff**: Connect external MCP servers (`You.com`, `PromptQuorum`, `DeepWiki`, or custom URLs) via a 3-stage on-device sub-agent pipeline with `@server` mentions, self-hosted SearXNG web search, and proactive `"I know a guy…"` Google Gemini Cloud Handoff.
- **Android Floating Chat Bubbles (`BubbleMetadata`) & System Assistant Overlay**: Pop out any chat into a Play-Store-safe Notification Bubble sharing `FlutterEngineCache`, or summon the pure-Kotlin System Assistant Overlay with lazy `inspect_screen`.

---

## Download & Testing Channels

- **Google Play Store**: [Install PAIOS (`page.puzzak.paios`)](https://play.google.com/store/apps/details?id=page.puzzak.paios)
- **GitHub Releases**: Signed release and nightly APKs at [Puzzaks/PAIOS Releases](https://github.com/Puzzaks/PAIOS/releases)
- **F-Droid & Obtainium**: Available on F-Droid (`-PnoFirebase=true` FOSS build) and trackable directly via Obtainium from GitHub Releases
- **Google Play Testing & Nightlies**: Join the [PAIOS Nightlies Google Group](https://groups.google.com/g/paios-nightlies), then opt in at [Google Play Testing](https://play.google.com/apps/testing/page.puzzak.paios)
- **Telegram Testing**: Join Puzzak's Telegram testing community for early builds, release notes, and direct feedback

---

## Wiki Guides

| Guide | What You Will Find |
| :--- | :--- |
| [Frequently Asked Questions (FAQ)](FAQ) | Sole FAQ SSOT: offline privacy, `601`/`606`/`-101` AICore fixes, Local GGUF & Vulkan, Storage, Local Server, `inspect_screen`, `M3x Mesh`, Remote MCP, SearXNG, and Cloud Handoff |
| [Local GGUF & Vulkan Engine](Local-GGUF-and-Vulkan-Engine) | `llama.cpp` (`libpaios_llama.so`), ARM64 `+dotprod +i8mm` CPU, opt-in Vulkan GPU (`25%–100%` offload + `n_batch=128` yield guard), Tensor G6 NPU, `F16`/`Q8_0`/`Q4_0` KV cache, `2K–65K` context, HF Explorer, Parallel Range Downloader, and Settings -> Storage |
| [Architecture & Model Variants](Architecture-and-Model-Variants) | Flutter (`AIEngine`) + Hive `'paios_storage'` + `SharedPreferences` bridge vs native Kotlin Overlay, Gemini Nano `v3`/`v4` (`genai-prompt:1.0.0` GA), Local GGUF engine, and reliability pipeline |
| [Supported Devices & AICore Error Taxonomy](Supported-Devices-and-AICore-Errors) | Qualified AICore hardware matrix (`Pixel 8/9/10`, `Galaxy S24/Z6/S25`, `Dimensity 9300+`), ARM64 Android 13+ Local GGUF fallback, Developer Options setup, and `GenAiException.ErrorCode` recovery guide |
| [System Assistant Overlay & Screen Inspection](System-Assistant-Overlay) | `PaiosVoiceInteractionService`, `MeshOverlayActivity` Mode A & Mode B, lazy `inspect_screen` (`3`-turn TTL), camera/gallery vision, auto-archiving, and Android Floating Chat Bubbles (`BubbleMetadata`) |
| [M3x Mesh Ecosystem & Extensions](M3x-Mesh-and-Extensions) | Inter-app `ContentProvider` (`content://page.puzzak.paios.mesh`), PTK (`page.puzzak.ptk`), Alerts, `Speech Services` (`page.puzzak.speech`), `16s` IPC timeout, and built-in offline/online modules |
| [Remote MCP & Cloud Handoff](Remote-MCP-and-Cloud-Handoff) | Streamable HTTP (`2025-03-26`) Remote MCP servers, 3-stage on-device sub-agent pipeline, `@server` mentions, self-hosted SearXNG web search, and `"I know a guy…"` Google Gemini Cloud Handoff |
| [Building M3x Mesh Extensions](Building-M3x-Mesh-Extensions) | Developer guide for third-party M3x Mesh extensions using [`m3x_mesh`](https://pub.dev/packages/m3x_mesh), Android manifest visibility, JSON-RPC 2.0 IPC, headless handlers, and trust gating |
| [Local AI Server & Eval Suite](Local-AI-Server-and-Eval-Suite) | Embedded OpenAI-compatible HTTP server (`:11435`) with Bearer Auth + same-origin CORS, background GGUF inference, self-hosted Web UI, VS Code Continue guide, and 28-scenario `scripts/paios_eval_runner.py` |
| [Offline Tooling & Built-in Documentation](Offline-Tooling-and-Documentation) | 23-page Docs Explorer, 3-tier SWR sync, `query_aicore_documentation` RAG, and built-in offline/online extension modules |
| [Localization & Prompts](Localization-and-Prompts) | 6 bundled locales, script-aware Chinese resolution, mojibake-immune `Dictionary`, slim `system_default.md`, and SAF UTF-8 `.md` prompt sync |
| [Building from Source](Building-from-Source) | Prerequisites (`minSdk 33`, `targetSdk 36`), `flutter pub get`, Dart & Kotlin test suites, `-PnoFirebase=true`, and `-PallowDebugSigning=true` |
| [Roadmap & Changelog](Roadmap-and-Changelog) | Pointers to [GitHub Project #4](https://github.com/orgs/Puzzaks/projects/4), [Milestones](https://github.com/Puzzaks/PAIOS/milestones), and [CHANGELOG.md](https://github.com/Puzzaks/PAIOS/blob/main/CHANGELOG.md) |

---

## Disclaimer

PAIOS is an independent, third-party open-source client and is not officially affiliated with, endorsed by, or sponsored by Google. "Gemini" is a trademark of Google, LLC. Versions prior to `1.1.2` used a legacy package ID and are no longer supported (see the [[FAQ]]).
