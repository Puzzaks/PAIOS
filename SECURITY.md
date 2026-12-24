# Security Policy

## Supported Versions

Since PAIOS is a client for Google's on-device AI, security updates primarily concern the app's ability to interface safely with `AICore`.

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
- **App-Private Internal Storage**: Chats, personas, prompts, and preferences are stored in app-private Hive boxes and `SharedPreferences` under Android's internal app data sandbox (`/data/data/page.puzzak.paios/`), **not** on shared external storage (`/sdcard/`).
  - **Risk**: Reading internal app data requires **Root** access or a debuggable build over **ADB**.
  - **Mitigation**: Standard Android app sandboxing isolates PAIOS data from other apps; keep your device locked and bootloader secure.
- **Android Cloud Backup Controls**: Android Auto Backup / Cloud Backup is **disabled by default** and can be toggled by the user. Even when enabled, `PaiosBackupAgent` and `data_extraction_rules.xml` explicitly **exclude MCP secrets, OAuth tokens, and secure storage** from cloud backups and device-to-device transfers.

### Network, Local Server & Inter-App Security
- **Local AI Server (`:11435`)**:
  - Binds to loopback (`127.0.0.1`) by default; LAN binding (`0.0.0.0`) is strictly opt-in with an explicit security warning.
  - Protected by **Bearer Token authentication** (`Authorization: Bearer <token>`) and **loopback / same-origin CORS** restrictions to prevent unauthorized cross-origin or LAN access.
- **Remote MCP Servers**:
  - Remote MCP endpoints require **HTTPS** (plain HTTP is rejected for public hosts) and support **OAuth 2.0 PKCE (`S256`)** browser sign-in, Bearer tokens, or API keys stored in excluded secure storage.
  - No remote MCP server is contacted unless explicitly added and enabled by the user.
- **Inter-App Mesh & `MeshOverlayActivity`**:
  - `MeshOverlayActivity` verifies caller **signing certificates** before accepting privileged cross-app requests.
  - Third-party M3x Mesh extensions are disabled by default and must be explicitly enabled in `Settings` -> `Extensions`.
