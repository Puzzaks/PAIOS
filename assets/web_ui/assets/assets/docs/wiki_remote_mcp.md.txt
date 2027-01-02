# Remote MCP Servers, Self-Hosted Search & Cloud Handoff

PAIOS remains **100% offline-by-default** for local Gemini Nano inference, chats, and screen inspection. Starting in **`v1.10.0`**, PAIOS adds three strictly opt-in / user-triggered online capabilities for tasks that need live external tools, private web search, or cloud-scale reasoning:

1. **Remote MCP Servers (Streamable HTTP `2025-03-26`)** with an on-device 3-stage sub-agent pipeline.
2. **Self-Hosted SearXNG Web Search** with live connection testing and Wikipedia fallback.
3. **Proactive `"I know a guy…"` Google Gemini Cloud Handoff** (`ACTION_SEND`).

> [!NOTE]
> **Privacy First**: No remote MCP server, SearXNG instance, or cloud handoff is active by default. Remote MCP servers and SearXNG only run when explicitly configured and enabled in **Settings -> Extensions**, and Google Gemini Cloud Handoff only sends context when you tap the handoff pill or sparkle icon.

---

## Remote MCP Servers (Streamable HTTP `2025-03-26`)

PAIOS implements a native **Model Context Protocol (MCP)** client supporting the **Streamable HTTP (`2025-03-26`)** specification (both JSON and Server-Sent Events responses), allowing on-device Gemini Nano to call remote MCP tool servers directly from Android or the self-hosted Web UI.

### Adding a Remote MCP Server
1. Open **Settings -> Extensions** and tap **Add MCP Server** to launch the PTK-style full-screen **Add MCP Server** page.
2. Either enter a custom Streamable HTTP MCP server URL (with optional headers/authentication) or pick from the built-in **Quick Presets**:
   - **`You.com`** — Live web search and research tools.
   - **`PromptQuorum`** — Local/cloud model comparison, hardware compatibility, and app recommendations.
   - **`DeepWiki`** — Repository documentation and architecture Q&A.
3. Presets you have already added are **automatically hidden** from the quick-preset list so the setup screen stays uncluttered.
4. Once saved, PAIOS discovers the server's tool catalog and makes it available to the sub-agent pipeline and `@server` mention picker.

### 3-Stage On-Device Sub-Agent Pipeline
Because Gemini Nano has a compact on-device context window compared to cloud frontier models, raw remote MCP responses (large JSON payloads, multi-page docs, search results) cannot be dumped directly into a single prompt. PAIOS routes MCP turns through a dedicated **3-stage on-device sub-agent pipeline**:

1. **Stage 1 — Orchestrator**: Evaluates the user's message, active `@server` mentions, and lexical matches to decide whether to answer locally or dispatch to a remote MCP server.
2. **Stage 2 — Tool Router**: Selects the best-matching tool from the target MCP server's schema and synthesizes validated JSON arguments.
3. **Stage 3 — 2-Chunk Map-Reduce Distiller**: Splits large remote tool outputs into **two bounded chunks**, distills each chunk on-device, and merges the key facts into a compact synthesis context for Nano's final response.

While the pipeline runs, live Material 3 status pills keep you informed at each step:

| Status Pill | Pipeline Stage |
| :--- | :--- |
| **`Routing…`** | Orchestrator / Tool Router selecting the server, tool, and arguments |
| **`Calling…`** | Executing the Streamable HTTP MCP tool request |
| **`Retrying…`** | Running a 1-shot self-healing argument repair after a server validation error |
| **`Distilling…`** | Running the 2-chunk on-device Map-Reduce distiller on the tool payload |

### Lexical Auto-Routing, `@server` Mentions & Self-Healing Retry
- **0ms Lexical Auto-Routing**: Matches incoming queries against connected MCP server names and tool metadata immediately with zero extra LLM overhead before falling back to model routing.
- **Material 3 `@server` Mention Autocomplete**: Type `@` in the chat composer (available on both **Android** and the **Self-Hosted Web UI**) to open an inline Material 3 autocomplete popup listing your connected MCP servers (e.g., `@You.com`, `@DeepWiki`, `@PromptQuorum`). Selecting a mention pins that turn directly to the chosen server.
- **1-Shot Self-Healing MCP Argument Retry**: If a remote MCP server rejects a call with an actionable validation or argument-format error, the pipeline feeds the error back to the Tool Router for a single automatic corrective retry (`Retrying…`) before surfacing a failure.

---

## Self-Hosted SearXNG Web Search & Wikipedia Fallback

In `v1.10.0`, the built-in `paios.search` extension replaces legacy DuckDuckGo scraping with configurable **self-hosted SearXNG** (`web_search`, while preserving `duckduckgo_search` tool alias compatibility).

### Setup & Requirements
1. Open **Settings -> Extensions -> Web Search (SearXNG)**.
2. Enter your self-hosted SearXNG base URL (e.g., `https://search.example.com`).
3. Ensure your SearXNG instance has both **`html` and `json` formats enabled** in its `settings.yml`:
   ```yaml
   search:
     formats:
       - html
       - json
   ```
4. Tap **Test Connection** to run the live connection tester and verify that your instance responds with valid JSON results.

### Guardrails & Fallback Behavior
- **Toggle Guard**: The `paios.search` extension toggle requires a configured SearXNG URL before it can be enabled.
- **Instant Wikipedia Fallback**: If your SearXNG instance is temporarily unreachable or returns no results, PAIOS automatically falls back to **Wikipedia** summaries when available so informational queries still succeed cleanly.

---

## Proactive `"I know a guy…"` Google Gemini Cloud Handoff (`ACTION_SEND`)

When a prompt exceeds what an on-device small language model can reliably answer (e.g., complex multi-step coding, broad world knowledge, or an AICore compute/safety refusal), PAIOS lets you escalate the conversation to **Google Gemini** in one tap—without ever sending data automatically.

### When It Appears
- **Proactive Suggestion Pill**: Deterministic refusal, cutoff, and AICore error detection automatically surfaces a compact Material 3 **`"I know a guy… Ask Google Gemini"`** suggestion pill directly beneath AI bubbles and error banners.
- **On-Demand Sparkle Icon**: Every AI response also includes a subtle **sparkle icon** next to **Read Aloud** so you can hand off any turn to Google Gemini whenever you want a second opinion.

### What Gets Packaged & Delivery Fallbacks
When you tap the handoff pill or sparkle icon, PAIOS packages:
- Your **current prompt**,
- Up to **4 prior conversation turns** for context, and
- An **excerpt of Gemini Nano's reply** (when present).

Delivery adapts automatically to your platform:
- **Android (Google Gemini Installed)**: Launches an `ACTION_SEND` intent targeting the **Google Gemini** app directly with the packaged context.
- **Android (Fallback)**: If Google Gemini is not installed, falls back cleanly to the standard **Android Share Sheet** so you can share the prompt with any installed assistant or browser.
- **Self-Hosted Web UI**: Copies the formatted handoff context to your clipboard and opens **`https://gemini.google.com/app`** in a new tab.

---

**Related Pages:** [M3x Mesh Ecosystem & Extensions](M3x-Mesh-and-Extensions) · [System Assistant Overlay & Screen Inspection](System-Assistant-Overlay) · [Local AI Server & Eval Suite](Local-AI-Server-and-Eval-Suite) · [Offline Tooling & Built-in Documentation](Offline-Tooling-and-Documentation) · [Roadmap & Changelog](Roadmap-and-Changelog)
