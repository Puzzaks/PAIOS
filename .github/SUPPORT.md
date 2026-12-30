# Support & Help

Need help with **PAIOS**? Check the [Knowledge Base (GitHub Wiki)](https://github.com/Puzzaks/PAIOS/wiki) and [FAQ](https://github.com/Puzzaks/PAIOS/wiki/FAQ) before opening a new issue — most questions about Assistant Mode, on-device AI Core compatibility, Local GGUF models (`llama.cpp` CPU / Vulkan GPU / Tensor G6 NPU), storage management, M3x Mesh & Remote MCP tools, Local AI Server, Floating Chat Bubbles, and vision behavior are already answered there.

## Quick Links to the Wiki & FAQ

- [Frequently Asked Questions (FAQ)](https://github.com/Puzzaks/PAIOS/wiki/FAQ) — Privacy, offline behavior, storage, vision, troubleshooting, and legacy `< 1.1.2` deprecation.
- [AI Core & Gemini Nano](https://github.com/Puzzaks/PAIOS/wiki/AI-Core) — Stable vs. Preview channels, Thinking mode, and on-device Gemini Nano setup.
- [Local GGUF & Vulkan Engine](https://github.com/Puzzaks/PAIOS/wiki/Local-GGUF-and-Vulkan-Engine) — `llama.cpp` CPU, opt-in Vulkan GPU layer offload, KV cache quantization (`F16`/`Q8_0`/`Q4_0`), up to 64K context, and HuggingFace Explorer.
- [System Assistant & Overlay](https://github.com/Puzzaks/PAIOS/wiki/System-Assistant-Overlay) — Default digital assistant setup, screen context, camera/gallery attachments, and Floating Chat Bubbles.
- [M3x Mesh & Extensions](https://github.com/Puzzaks/PAIOS/wiki/M3x-Mesh-and-Extensions) — Cross-app extensions (PTK, Alerts, Speech Services) and permissions in `Settings -> Extensions`.
- [Remote MCP & Cloud Handoff](https://github.com/Puzzaks/PAIOS/wiki/Remote-MCP-and-Cloud-Handoff) — Streamable HTTP MCP servers and proactive Google Gemini handoff.
- [Local AI Server & Eval Suite](https://github.com/Puzzaks/PAIOS/wiki/Local-AI-Server-and-Eval-Suite) — OpenAI-compatible LAN API (`:11435`), offline Web UI, and local benchmarking.
- [Supported Devices & AICore Errors](https://github.com/Puzzaks/PAIOS/wiki/Supported-Devices-and-AICore-Errors) — Compatible devices, locked bootloader requirements, and error code troubleshooting.

## Where to Get Help

- **Questions & General Discussion**: Start or search a thread in [GitHub Discussions](https://github.com/Puzzaks/PAIOS/discussions).
- **Bug Reports**: Open a ticket in [GitHub Issues](https://github.com/Puzzaks/PAIOS/issues). Please include:
  - **Device model** and **Android version**
  - **PAIOS version** (see `Settings`) and **active backend/model** (Google AICore Gemini Nano vs. Local GGUF CPU / Vulkan GPU / Tensor G6 NPU)
  - **Google AI Core status** and whether your bootloader is locked (for Gemini Nano issues; see [Supported Devices & AICore Errors](https://github.com/Puzzaks/PAIOS/wiki/Supported-Devices-and-AICore-Errors))
  - Steps to reproduce the issue
- **Feature Requests**: Check the [Roadmap](https://github.com/orgs/Puzzaks/projects/4) first to see if it is already planned, then open an issue or discussion.
- **Contributing & Translations**: See the [Contributing Guide](../CONTRIBUTING.md).
- **Downloads & Update Channels**: [Google Play](https://play.google.com/store/apps/details?id=page.puzzak.paios) · [GitHub Releases](https://github.com/Puzzaks/PAIOS/releases) · [Puzzak F-Droid Repo (Stable Only)](https://puzzaks.github.io/fdroid/) · [Obtainium](https://apps.obtainium.imranr.dev/redirect?r=obtainium://add/https://github.com/Puzzaks/PAIOS) *(Pre-releases ship to Telegram Testing Group, GitHub Pre-Releases, and Google Play Internal Testing.)*
- **Security Vulnerabilities**: **Do not** open a public issue. Follow the [Security Policy](../SECURITY.md) and email `support@puzzak.page`.
