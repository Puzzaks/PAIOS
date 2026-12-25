# Support & Help

Need help with **PAIOS**? Check the documentation below before opening a new issue—most questions about Assistant Mode, on-device AI Core compatibility, optional local GGUF models (`llama.cpp`), storage management, M3x Mesh & Remote MCP tools, Local AI Server, Floating Chat Bubbles, and vision behavior are already answered in the FAQ.

## Quick Links to the FAQ

- [Assistant Mode and Screen Context](../docs/FAQ.md#assistant-mode-and-screen-context) — Default digital assistant setup, silent screenshot/`AssistStructure` context, and how to turn it off.
- [Privacy and On-Device Gemini Nano](../docs/FAQ.md#privacy-and-on-device-gemini-nano) — 100% offline core inference, opt-in network features & HuggingFace downloads, why shell commands are refused, and local app-private storage.
- [Mesh Tools and Cross-App Integration](../docs/FAQ.md#mesh-tools-and-cross-app-integration) — Using M3x Mesh extensions (such as PTK, Alerts, and Speech Services) and managing permissions in `Settings` -> `Extensions`.
- [Camera and Image Attachments](../docs/FAQ.md#camera-and-image-attachments) — Overlay Camera/Gallery capture, vision budget priority, and multi-turn image memory.
- [Troubleshooting and Known Limits](../docs/FAQ.md#troubleshooting-and-known-limits) — Supported devices, AI Core / locked bootloader requirements, `256`-token output limits, and legacy `< 1.1.2` deprecation.
- [Local GGUF Models, Storage & Local Server](../docs/FAQ.md#local-gguf-models-storage--local-server) — Optional `llama.cpp` GGUF engine (CPU & Pixel 11 Tensor G6 NPU), HuggingFace Explorer, `Settings -> Storage`, and background Local AI Server routing.

## Where to Get Help

- **Questions & General Discussion**: Start or search a thread in [GitHub Discussions](https://github.com/Puzzaks/PAIOS/discussions).
- **Bug Reports**: Open a ticket in [GitHub Issues](https://github.com/Puzzaks/PAIOS/issues). Please include:
  - **Device model** and **Android version**
  - **PAIOS version** (see `Settings`) and **active backend/model** (Gemini Nano via AI Core vs. Local GGUF model)
  - **Google AI Core status** and whether your bootloader is locked (for Gemini Nano issues; see Google's [supported devices list](https://developers.google.com/ml-kit/genai#prompt-device))
  - Steps to reproduce the issue
- **Feature Requests**: Check the [Roadmap](../ROADMAP.md) first to see if it is already planned, then open an issue or discussion.
- **Contributing & Translations**: See the [Contributing Guide](../CONTRIBUTING.md).
- **Downloads & Update Channels**: [Google Play](https://play.google.com/store/apps/details?id=page.puzzak.paios) · [GitHub Releases](https://github.com/Puzzaks/PAIOS/releases) · [Puzzak F-Droid Repo (Stable Only)](https://puzzaks.github.io/fdroid/) · [Obtainium](https://apps.obtainium.imranr.dev/redirect?r=obtainium://add/https://github.com/Puzzaks/PAIOS) *(Pre-releases ship to Telegram Testing Group, GitHub Pre-Releases, and Google Play Internal Testing.)*
- **Security Vulnerabilities**: **Do not** open a public issue. Follow the [Security Policy](../SECURITY.md) and email `support@puzzak.page`.
