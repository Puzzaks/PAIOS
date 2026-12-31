<div align="center">
  <h1>PAIOS</h1>
  <h3>Personal AI Operating System</h3>
  A 100% offline, private, and powerful on-device AI assistant for Android
  <br>
  Powered by <b>Google Gemini Nano (AICore)</b> &amp; <b>Local GGUF (<code>llama.cpp</code>)</b>
  <br><br>
  <!-- Badges -->
  <a href="https://github.com/Puzzaks/PAIOS/releases">
    <img src="https://img.shields.io/github/v/release/Puzzaks/PAIOS?style=flat-square" height="20" alt="Latest Release"></a>
  <a href="https://github.com/Puzzaks/PAIOS/blob/main/LICENSE">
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
  <br><br>
  <!-- Screenshots -->
  <img src=".assets/bundle_android.jpg" width="100%" alt="PAIOS Android Screenshots" />
</div>

---

### Why PAIOS?
PAIOS puts fast, private, **100% offline AI** in your pocket — with zero mandatory accounts or cloud lock-in. Run **Google's Gemini Nano** via Android AI Core by default, or switch in one tap to open-weight **Local GGUF models** on any ARM64 Android 13+ phone. Optional online features (HuggingFace downloads, Remote MCP, web search/weather extensions, LAN server, and opt-in telemetry/sync) stay strictly off unless you enable or trigger them.

### Key Features

- **Dual On-Device Engines — Local GGUF & Android AI Core (`v1.11.100`)**
  - **Local GGUF Engine (`llama.cpp`)**: Run **Qwen 2.5/3, Gemma 3/4, Llama 3.2, LFM2.5 MoE, and RWKV-6/7** locally on any ARM64 Android 13+ device via ARM64 CPU, opt-in **Vulkan GPU** (`GGML_VULKAN`, `25%–100%` layer offload), or experimental zero-root Pixel 11 **Tensor G6 NPU** (powered by [`pixel-tensor-npu`](https://github.com/xThr45hx-npu/pixel-tensor-npu)). Includes toggleable **Thinking Mode**, **KV cache quantization** (`F16`/`Q8_0`/`Q4_0`), up to **65,536-token context**, pinned instructions (`n_keep`), persistent KV/RWKV state caching, native GBNF grammar, screen-locked background inference, **HuggingFace GGUF Explorer** with split-GGUF & FIFO download queue, and local `.gguf` import. → [Local GGUF & Vulkan Guide](https://github.com/Puzzaks/PAIOS/wiki/Local-GGUF-and-Vulkan-Engine)
  - **Android AI Core (Gemini Nano)**: On supported Pixel/flagship devices, switch in one tap between Stable (`gemini-nano-v3`), Preview/Beta (`gemini-nano-v4`), and your Local GGUF models with live thoughts and TTFT / `tok/s` stats. → [AI Core Guide](https://github.com/Puzzaks/PAIOS/wiki/AI-Core)
- **Android System Assistant, Vision & Bubbles**
  - Set PAIOS as your system Digital Assistant with full **Local GGUF & AICore parity**, on-demand screen context, camera/gallery image attachments, live Stop button, and Play-Store-safe **Floating Chat Bubbles** over any app. → [System Assistant & Overlay Guide](https://github.com/Puzzaks/PAIOS/wiki/System-Assistant-Overlay)
- **Extensions, M3x Mesh & Remote MCP**
  - Chain tools across local apps via **M3x Mesh IPC** ([PTK](https://github.com/Puzzaks/PTK), Air Raid Alerts, Speech Services) plus bundled/opt-in modules (Docs, Device Info, Wikipedia, SearXNG, Open-Meteo). → [M3x Mesh & Extensions Guide](https://github.com/Puzzaks/PAIOS/wiki/M3x-Mesh-and-Extensions)
  - Connect **Remote MCP Servers** (Streamable HTTP with `@server` mentions, OAuth 2.0 PKCE, and presets) and use proactive cloud handoff whenever on-device models hit a knowledge cutoff. → [Remote MCP & Cloud Handoff Guide](https://github.com/Puzzaks/PAIOS/wiki/Remote-MCP-and-Cloud-Handoff)
- **Local AI Server, Offline Web UI & Eval Suite**
  - Turn your phone into a Bearer-protected **OpenAI-compatible LAN API** (`:11435`, `/v1/chat/completions`, `/v1/models`, `reasoning_content`) with a bundled offline Flutter Web UI (live Model Switcher & Thinking toggle), ambient OLED lockscreen dashboard, and local model evaluation suite. → [Local AI Server & Eval Suite Guide](https://github.com/Puzzaks/PAIOS/wiki/Local-AI-Server-and-Eval-Suite)
- **Material 3 Expressive & Multilingual**
  - Built on published [`m3x`](https://pub.dev/packages/m3x) packages with dedicated Storage Settings, 23-page offline GenAI Docs Explorer, transparent [System Prompt](assets/prompts/system_default.md), and **6 languages** (`EN`, `UK`, `ZH-Hant`, `ZH-Hans`, `DE`, `TR`).

### Requirements & Compatibility

| Backend | Minimum Requirements | Notes |
| :--- | :--- | :--- |
| **Local GGUF (`llama.cpp`)** | **Android 13+ (`minSdk 33`)**, ARM64 | No AICore or locked bootloader required. Supports CPU, opt-in **Vulkan GPU** (layer offload), and experimental Pixel 11 Tensor G6 NPU. Context up to **65,536** tokens with `F16`/`Q8_0`/`Q4_0` KV cache quant. |
| **Google AICore (Gemini Nano)** | **Android 14+**, 8 GB+ RAM, locked bootloader | Supported Pixel 8/9/10, Galaxy S24/Z6/S25, Dimensity 9300+, and other OEM-approved devices. |

Need help checking your device or troubleshooting an AICore error code? See [Supported Devices & AICore Errors](https://github.com/Puzzaks/PAIOS/wiki/Supported-Devices-and-AICore-Errors) and the [FAQ](https://github.com/Puzzaks/PAIOS/wiki/FAQ).

### Distribution & Testing Channels

> **Pre-Release Policy**: Pre-releases (`alpha` / `beta`) ship to the **Telegram Testing Group**, **GitHub Pre-Releases**, and **Google Play Internal Testing**. The self-hosted **F-Droid** repository (`Puzzaks/fdroid`) receives **stable releases only**.

- **Google Play (Production / Open Testing)**: [Google Play Store](https://play.google.com/store/apps/details?id=page.puzzak.paios)
- **Google Play Internal Testing (Pre-Releases)**: Join the [Google Group](https://groups.google.com/g/paios-nightlies), then opt in on [Play Store Testing](https://play.google.com/apps/testing/page.puzzak.paios)
- **GitHub Releases & Pre-Releases**: [Puzzaks/PAIOS Releases](https://github.com/Puzzaks/PAIOS/releases)
- **Self-Hosted F-Droid Repo (Stable Only)**: Add [`https://puzzaks.github.io/fdroid/`](https://puzzaks.github.io/fdroid/) in F-Droid, Droid-ify, or Neo Store
- **Obtainium**: [Add PAIOS directly in Obtainium](https://apps.obtainium.imranr.dev/redirect?r=obtainium://add/https://github.com/Puzzaks/PAIOS)
- **Telegram Testing Group**: Early `alpha`/`beta` APK drops and community feedback — join [here](https://forms.gle/jsnCGHUdtScygRh2A).

### Resources & Community
- **Knowledge Base**: [Wiki](https://github.com/Puzzaks/PAIOS/wiki) · [FAQ](https://github.com/Puzzaks/PAIOS/wiki/FAQ)
- **Roadmap**: [GitHub Project Board](https://github.com/orgs/Puzzaks/projects/4)
- **Support & Help**: [Support Guide](.github/SUPPORT.md) · [Discussions](https://github.com/Puzzaks/PAIOS/discussions)
- **Changelog**: [Full History](CHANGELOG.md)
- **Contributing & Translations**: [Contributing Guide](CONTRIBUTING.md)
- **Security & Conduct**: [Security Policy](SECURITY.md) · [Code of Conduct](CODE_OF_CONDUCT.md)

---

### Disclaimer
This is an independent, third-party app and is not officially affiliated with, endorsed by, or sponsored by Google. "Gemini" is a trademark of Google, LLC.

*Note: Versions prior to `1.1.2` used a legacy package ID and are no longer supported — see the [FAQ](https://github.com/Puzzaks/PAIOS/wiki/FAQ).*

### Credits
Huge thanks to `@kekko7072` for inspiring this project with [`flutter_local_ai`](https://github.com/kekko7072/flutter_local_ai)!<br>
[`ggml-org/llama.cpp`](https://github.com/ggml-org/llama.cpp) for powering PAIOS's universal offline Local GGUF CPU & Vulkan engine!<br>
`@xThr45hx` / [`xThr45hx-npu/pixel-tensor-npu`](https://github.com/xThr45hx-npu/pixel-tensor-npu) (and [`Tensor_G6-NPU-kernels`](https://huggingface.co/xThr45hx/Tensor_G6-NPU-kernels)) for zero-root Pixel 11 Tensor G6 NPU acceleration!<br>
[Google Antigravity](https://antigravity.google/) for AI reviews and suggestions during development!<br>
And to the Armed Forces of Ukraine for keeping me safe. [Stand with Ukraine](https://war.ukraine.ua/support-ukraine/)!
