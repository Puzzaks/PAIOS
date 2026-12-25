# Security Policy

## Supported Versions

Since PAIOS is an on-device AI client for Google's `AICore` (default) with an optional local `llama.cpp` GGUF engine, security updates primarily concern safe local inference, storage isolation, and optional network/server surfaces.

| Version | Supported          |
| ------- | ------------------ |
| Latest  | :white_check_mark: |
| < 1.1.2 | :x:                |

> **Note**: Older versions (< 1.1.2) are deprecated due to the package name change and Play Store listing issues.

## Reporting a Vulnerability

I take security seriously. If you discover a vulnerability, please follow these steps:

1.  **Do not** open a public issue on GitHub.
2.  **Email** your report to `support@puzzak.page`.
3.  Include:
    *   Description of the vulnerability.
    *   Steps to reproduce.
    *   Potential impact.

I will acknowledge your report and do my best to patch valid vulnerabilities as soon as possible.

### Data Storage & Backup Security
- **App-Private Internal Storage**: Chats, personas, prompts, downloaded GGUF models, on-demand NPU kernel packs, and preferences are stored in app-private Hive boxes, `SharedPreferences`, and internal app directories under Android's app data sandbox (`/data/data/page.puzzak.paios/`), **not** on shared external storage (`/sdcard/`). Storage usage can be inspected and cleared via `Settings` -> `Storage`.
  - **Risk**: Reading internal app data requires **Root** access or a debuggable build over **ADB**.
  - **Mitigation**: Standard Android app sandboxing isolates PAIOS data from other apps; keep your device locked and bootloader secure.
- **Android Cloud Backup & Encrypted Credential Storage**: Android Auto Backup / Cloud Backup is **disabled by default** and can be toggled by the user. Sensitive credentials — including **optional HuggingFace read-only tokens** (for gated GGUF repos), **MCP secrets**, and **OAuth tokens** — are stored in **encrypted local storage** and explicitly excluded from Android Cloud Backups and device-to-device transfers via `PaiosBackupAgent` and `data_extraction_rules.xml`.

### Network, Local Server & Inter-App Security
- **HuggingFace API & Model/Kernel Downloads (`huggingface.co`)**:
  - All HTTPS requests to `huggingface.co` are strictly **user-initiated** when searching/browsing in the built-in HuggingFace GGUF Explorer, downloading curated or custom `.gguf` models, or downloading on-demand `Tensor_G6-NPU-kernels` on Pixel 11.
  - No prompts, chats, or user telemetry are transmitted to HuggingFace.
  - Optional HuggingFace read-only tokens for gated repositories are stored in encrypted local storage (excluded from Android Cloud Backup) and sent only as `Authorization: Bearer` headers to `huggingface.co` on user-initiated requests.
- **Local AI Server (`:11435`)**:
  - Binds to loopback (`127.0.0.1`) by default; LAN binding (`0.0.0.0`) is strictly opt-in with an explicit security warning.
  - Protected by **Bearer Token authentication** (`Authorization: Bearer <token>`) and **loopback / same-origin CORS** restrictions to prevent unauthorized cross-origin or LAN access across both Gemini Nano (`AICore`) and local GGUF (`owned_by: paios-llama-cpp`) endpoints.
- **Remote MCP Servers**:
  - Remote MCP endpoints require **HTTPS** (plain HTTP is rejected for public hosts) and support **OAuth 2.0 PKCE (`S256`)** browser sign-in, Bearer tokens, or API keys stored in excluded secure storage.
  - No remote MCP server is contacted unless explicitly added and enabled by the user.
- **Inter-App Mesh & `MeshOverlayActivity`**:
  - `MeshOverlayActivity` verifies caller **signing certificates** before accepting privileged cross-app requests.
  - Third-party M3x Mesh extensions are disabled by default and must be explicitly enabled in `Settings` -> `Extensions`.
