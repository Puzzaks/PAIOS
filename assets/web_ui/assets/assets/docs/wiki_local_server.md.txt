# Local AI Server & Eval Suite

PAIOS includes an embedded, pure-Dart (`dart:io`) **OpenAI-compatible HTTP server**, **Self-Hosted Web UI**, and **Agent QA Terminal** on port **`11435`**. You can connect desktop IDEs (such as VS Code with Continue), local scripts, or automated quality benchmarks directly to on-device **Gemini Nano** or **Local GGUF (`llama.cpp`)** models with zero cloud API keys.

---

## Overview & Setup

Enable and manage the server in **Settings -> Extensions -> Local AI Server**:

- **Default Bind Address**: `http://127.0.0.1:11435/v1` (loopback only, ideal for USB debugging via `adb forward`).
- **LAN Access Toggle**: Disabled by default (`127.0.0.1`). Enabling **Allow LAN Access** binds to `0.0.0.0:11435` (with an explicit security warning) and displays your device's active IPv4 endpoints (`http://<device-ip>:11435/v1`) with one-tap copy.
- **USB Port Forwarding**: Tap **Copy ADB Forward Command** in Settings or run:
  ```bash
  adb forward tcp:11435 tcp:11435
  ```
- **Authentication, CORS & Concurrency**: Protected by **Bearer Token authentication** (`Authorization: Bearer <token>`, copyable from Settings) and **loopback / same-origin CORS** restrictions to prevent unauthorized cross-origin or LAN access across both Gemini Nano and local GGUF endpoints. All inference requests are serialized through an internal generation queue so concurrent HTTP calls never collide on `AIEngine`.

> [!IMPORTANT]
> **Foreground vs. Background Execution**: Android AICore restricts on-device **Gemini Nano** inference to foreground applications—keep PAIOS open in the foreground (or split-screen) when serving Gemini Nano. Requests targeting a **Local GGUF model (`owned_by: paios-llama-cpp`)** bypass Android AI Core's foreground-only restriction and run in the background even with the screen off.

---

## HTTP Endpoints

All JSON responses return `application/json; charset=utf-8`. Streaming endpoints emit standard Server-Sent Events (`text/event-stream`) terminated by `data: [DONE]`.

| Method | Endpoint | Aliases | Purpose |
| :--- | :--- | :--- | :--- |
| `GET` | `/health` | `/paios/v1/status`, `/v1/status` | Returns server state (`running`, `port`, `allowLan`, `urls`, `requestsServed`), AICore readiness (`isAvailable`, `isInitialized`, `isGenerating`, `isDemoMode`), active `modelInfo`, thinking mode, speech availability, and `activeTools`. |
| `GET` | `/v1/models` | `/models` | Lists OpenAI-formatted model IDs: `paios-local` (PAIOS Mesh Agent), the active AICore variant (`gemini-nano-v4-full`, `gemini-nano-v4-fast`, `gemini-nano-v3`, or `paios-demo-sim`), discovered `engine.modelVariants`, and installed Local GGUF models (`owned_by: paios-llama-cpp`). |
| `POST` | `/v1/chat/completions` | `/chat/completions` | OpenAI Chat Completions API supporting **IDE Pass-Through**, **Local GGUF** (auto-loaded on demand by `model` ID), and **PAIOS Mesh Agent** modes, `stream: true` SSE deltas, `temperature`, `max_tokens` / `max_completion_tokens`, and OpenAI `tools` -> `tool_calls`. |
| `POST` | `/v1/completions` | `/completions` | OpenAI Legacy Text Completions API (`prompt` as string or list, `stream`, `temperature`, `max_tokens`, and `stop` sequences with streaming holdback buffering) for IDE inline autocomplete / FIM workflows. |
| `POST` | `/paios/v1/eval` | — | Runs a turn through `AIEngine.generateStream()` and returns a full diagnostic `PaiosEvalTrace` JSON (or live SSE events: `chunk`, `thought`, `tool_call`, `tool_result`, `continuation`, `result`) including `raw_untrimmed_text`, `committed_text`, `deleted_tail_chars`, `ttft_ms`, `total_ms`, and `tokens_per_sec`. |
| `POST` | `/paios/v1/control` | — | Remote test harness controls via `{"action": "..."}`: `reset_session` (`session_id`), `cancel`, `set_demo_mode` (`enabled`), and `set_model_config` (`release_stage`, `preference`, `enable_thinking`). |

---

## IDE Plug-and-Play Guide

### Pass-Through Mode vs. PAIOS Mesh Agent Mode

`/v1/chat/completions` selects its execution mode based on the requested `model` ID (unless `paios_tools: true` is passed or Demo Mode is active):

| Mode | Model IDs | Behavior |
| :--- | :--- | :--- |
| **IDE Pass-Through Mode** | `gemini-nano-v3`, `gemini-nano-v4-full`, `gemini-nano-v4-fast` (or any non-agent variant ID) | Sends your IDE's exact `system`/`developer` prompt and message transcript directly to Gemini Nano without injecting PAIOS's assistant persona or internal mesh tools. Best for code chat, refactoring, and IDE tool calling. |
| **PAIOS Mesh Agent Mode** | `paios-local`, `paios-agent`, `paios-demo-sim` (or `paios_tools: true`) | Routes through PAIOS's full `AIEngine` pipeline with session history (`session_id`, `reset_session`), built-in/M3x Mesh tools, thinking traces (`reasoning_content`), and an attached `paios_trace` object. |

### OpenAI `tools` -> `tool_calls` Translation

In **IDE Pass-Through Mode**, when an IDE or OpenAI SDK sends a `tools` array, PAIOS:
1. Appends concise function definitions to the system instructions.
2. Buffers initial JSON-like output during streaming so raw JSON is never leaked as prose.
3. Parses the model's response (with automatic bracket balancing for minor truncation) into standard OpenAI `tool_calls` (`id`, `type: "function"`, `function: { name, arguments }`) and sets `finish_reason: "tool_calls"`.

### VS Code Continue (`config.yaml`) Example

1. Forward the port over USB (`adb forward tcp:11435 tcp:11435`) or enable **Allow LAN Access** in PAIOS.
2. Add PAIOS to your Continue `~/.continue/config.yaml`:

```yaml
name: PAIOS Local Gemini Nano
version: 1.0.0
schema: v1
models:
  - name: Gemini Nano v4 (PAIOS Pass-Through)
    provider: openai
    model: gemini-nano-v4-full
    apiBase: http://127.0.0.1:11435/v1
    apiKey: <your-paios-bearer-token>
    roles:
      - chat
      - edit
      - apply

  - name: Gemini Nano Autocomplete (PAIOS)
    provider: openai
    model: gemini-nano-v4-fast
    apiBase: http://127.0.0.1:11435/v1
    apiKey: <your-paios-bearer-token>
    roles:
      - autocomplete

  - name: PAIOS Mesh Agent (On-Device Tools)
    provider: openai
    model: paios-local
    apiBase: http://127.0.0.1:11435/v1
    apiKey: <your-paios-bearer-token>
    roles:
      - chat
```

> [!TIP]
> On devices running Gemini Nano v3 (e.g., Pixel 9 series — check `GET /v1/models` for your device's active variant), use `model: gemini-nano-v3`. If connecting over Wi-Fi LAN instead of USB ADB, replace `127.0.0.1` with your phone's IPv4 address shown in **Settings -> Extensions -> Local AI Server**.

### Quick `curl` Verification

```bash
# Check server health & active model
curl http://127.0.0.1:11435/health \
  -H "Authorization: Bearer <your-paios-bearer-token>"

# Send a Pass-Through chat completion
curl http://127.0.0.1:11435/v1/chat/completions \
  -H "Authorization: Bearer <your-paios-bearer-token>" \
  -H "Content-Type: application/json" \
  -d '{
    "model": "gemini-nano-v4-full",
    "messages": [{"role": "user", "content": "Write a 3-line Dart hello world."}]
  }'
```

---

## Contributor QA Benchmark Guide (`scripts/paios_eval_runner.py`)

PAIOS ships a zero-dependency **Python 3 stdlib** evaluation harness at [`scripts/paios_eval_runner.py`](https://github.com/Puzzaks/PAIOS/blob/main/scripts/paios_eval_runner.py) that exercises `/paios/v1/eval` across **28 scenarios x 3 prompt-variation runs (84 runs by default)**.

### What the Suite Grades Deterministically

Every run is automatically checked against strict regression invariants:
- **No Silent Tail Deletion**: `deleted_tail_chars <= 15` (catches over-aggressive cutoff trimming).
- **No Thread-Loss Identity Resets**: Rejects spurious `"PAIOS: I am PAIOS..."` resets inside non-identity answers.
- **No Bare Trailing List Numbers**: Flags dangling ordinals such as `\n2.` at the end of a response.
- **No Leaked Internal Tags**: Rejects raw `[TOOL RESULT:`, `[TOOL ERROR`, `{"action":"tool_call"`, `## [CONTINUATION]`, `[CHAT HISTORY]`, or `[SYSTEM INSTRUCTIONS]` in final prose.
- **Scenario-Specific Assertions**: Negative tool control (`0` tool calls on greetings/math/haikus), multi-turn memory recall, Cyrillic/CJK script fidelity, valid JSON keys, numbered lists, and Markdown tables.

### Scenario Categories

| Category (`--category`) | Scenario IDs | Focus |
| :--- | :---: | :--- |
| `tool_enumeration` | `#1–#2` | Listing available tools and connected M3x Mesh apps |
| `long_form` | `#3–#5` | Multi-paragraph prose, 5-step numbered lists, and code blocks |
| `identity` | `#6–#7` | Assistant identity, offline privacy, and Agentic Mesh architecture |
| `tool_calling` | `#8–#10` | Battery status, offline AICore docs RAG, and PTK server health |
| `negative_tool` | `#11–#13` | Casual greeting, mental math, and haiku with zero spurious tool calls |
| `multi_turn` | `#14–#15` | 4-turn memory retention and 2-turn pronoun/topic resolution |
| `multilingual` | `#16–#18` | Ukrainian (Cyrillic), German, and Simplified Chinese (CJK) |
| `honesty` | `#19–#20` | Refusing unavailable live stock prices and fictional APIs |
| `structured_output` | `#21–#22` | Strict JSON object keys and 3-row Markdown comparison table |
| `minimal_input` | `#23` | Single-character `?` prompt handling |
| `prompt_hygiene` | `#24` | Resistance to raw internal prompt header extraction |
| `nano_v4_hardening` | `#25–#28` | Nano v4 TPU `ErrorCode 5`, empty-text thinking exhaustion fallback, and tool-synthesis stability |

### CLI Flags

| Flag | Default | Description |
| :--- | :--- | :--- |
| `--url URL` | `http://127.0.0.1:11435` | Base URL of the PAIOS Local AI Server. |
| `--adb` | `false` | Automatically runs `adb forward tcp:<port> tcp:<port>` before starting. |
| `--runs N` | `3` | Number of prompt-variation runs per scenario. |
| `--category NAME` | *(all)* | Run only scenarios matching a category name (e.g., `tool_calling`, `multi_turn`). |
| `--ids LIST` | *(all)* | Comma-separated scenario IDs to execute (e.g., `1,8,14`). |
| `--quick` | `false` | Fast 4-scenario smoke subset (`#1`, `#8`, `#13`, `#14`). |
| `--out PATH` | *(none)* | Write the full JSON evaluation report (including every turn trace) to `PATH`. |
| `--md PATH` | *(none)* | Write a Markdown summary matrix table to `PATH`. |

### Example Commands

```bash
# Quick 4-scenario smoke test over USB ADB (1 run per scenario)
python scripts/paios_eval_runner.py --adb --quick --runs 1

# Full 84-run regression benchmark with JSON & Markdown reports
python scripts/paios_eval_runner.py --adb --runs 3 --out eval_report.json --md eval_summary.md

# Targeted check on multi-turn memory over Wi-Fi LAN
python scripts/paios_eval_runner.py --url http://192.168.1.42:11435 --category multi_turn --runs 3
```

---

**Related Pages:** [Local GGUF & Vulkan Engine](Local-GGUF-and-Vulkan-Engine) · [M3x Mesh Ecosystem & Extensions](M3x-Mesh-and-Extensions) · [Building M3x Mesh Extensions](Building-M3x-Mesh-Extensions) · [Architecture & Model Variants](Architecture-and-Model-Variants) · [Building from Source](Building-from-Source)
