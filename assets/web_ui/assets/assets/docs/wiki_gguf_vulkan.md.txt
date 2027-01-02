# Local GGUF & Vulkan Engine (`llama.cpp`)

While **Google AI Core (Gemini Nano)** remains PAIOS's #1 default backend on qualified devices, **`v1.11.0`** introduces a full-featured, opt-in **Local GGUF Engine** powered by **`llama.cpp`** (`libpaios_llama.so`). Switch between Gemini Nano and any local `.gguf` model with **1 tap** in the Model Selector popup—bringing 100% offline AI to any **ARM64 Android 13+ (`minSdk 33`)** device, including phones without AI Core or with unlocked bootloaders.

> [!NOTE]
> **100% Offline Inference**: Once a `.gguf` model is downloaded or imported, inference runs completely offline on your device. Requests to `huggingface.co` are strictly user-initiated when browsing the Explorer, downloading models, or fetching Pixel 11 NPU kernels—never during chat.

---

## Compute Backends & Hardware Acceleration

PAIOS exposes three hardware execution paths inside `libpaios_llama.so`:

| Backend | Hardware Target | Status | Notes |
| :--- | :--- | :--- | :--- |
| **ARM64 SIMD CPU (`+dotprod +i8mm +fp16`)** | All ARM64 Android 13+ devices | **Default** | Silky-smooth UI responsiveness, zero GPU contention, and broad compatibility across all quantizations (`Q4_K_S`, `Q4_K_M`, `Q8_0`, etc.). |
| **Vulkan GPU (`GGML_VULKAN`)** | Vulkan 1.3 Android GPUs (Adreno, Mali, PowerVR, Pixel 9/10, Snapdragon, Dimensity) | **Opt-In** | Accelerates prompt prefill and token generation on GPU. Includes configurable **GPU Layer Offload (`25%–100%`)** and an **`n_batch = 128` SurfaceFlinger yield guard** to keep Android UI compositing responsive during heavy GPU compute. |
| **Tensor G6 NPU (`GGML_G6NPU`)** | Google Pixel 11 (`pixel-tensor-npu`) | **Experimental / Opt-In** | Hardware NPU offload via on-demand **`Tensor_G6-NPU-kernels`** downloaded from HuggingFace. Requires **no root**. |

> [!TIP]
> **Preventing UI Jank on Vulkan**: If enabling Vulkan GPU offload at `100%` causes frame drops on your device's GPU driver, lower **GPU Layer Offload** (e.g., `50%` or `75%`) or keep the default **ARM64 `+dotprod +i8mm` CPU** mode. PAIOS's built-in **`n_batch = 128` SurfaceFlinger yield guard** automatically paces GPU batches to prevent compositor stalls.

---

## Supported Model Architectures & Tuning Controls

The Local GGUF Engine natively runs both standard transformer architectures and linear-attention models:

- **Transformers**: **Qwen**, **Gemma**, **Llama**, **LFM2.5 MoE**, and other standard `llama.cpp`-compatible `.gguf` checkpoints.
- **Linear-Attention / RNN**: **RWKV-6** and **RWKV-7** models natively.

### Runtime Parameters (`Settings -> Model`)
Fine-tune memory footprint, speed, and reasoning depth directly in PAIOS:

- **Context Window (`2K–65K`)**: Configurable from **`2,048` up to `65,536` tokens** (`2K`–`65K`), bypassing Android AI Core's `4K`/`8K` context limits and `256`-token per-turn output cap.
- **KV Cache Quantization (`F16`, `Q8_0`, `Q4_0`)**: Compress the key-value cache in RAM/VRAM to fit longer `16K–65K` context windows on 8 GB–12 GB phones with minimal quality loss.
- **CPU Threads**: Adjust the thread count used for ARM64 SIMD CPU inference and hybrid CPU/GPU offload.
- **GPU Layer Offload (`25%–100%`)**: Choose what percentage of transformer layers to offload when Vulkan GPU mode is enabled.
- **Live Telemetry**: Displays real-time token counts, **TTFT** (Time to First Token), and **`tok/s`** generation speed.

---

## HuggingFace GGUF Explorer & Local SAF Import

Acquire models without leaving PAIOS:

1. **Curated 1-Tap Presets**: Tested mobile-friendly GGUF models ready to download in a single tap.
2. **Built-in HuggingFace GGUF Explorer (`Search HuggingFace`)**:
   - Search and sort HuggingFace repositories directly from the Model Manager.
   - **Quantization Filters**: Filter files by quantization (including **`Q4_K_S`**, `Q4_K_M`, `Q5_K_M`, `Q6_K`, `Q8_0`, etc.) with exact file sizes.
   - **Live RAM-Fit Badges & Free-Space Pre-Check**: Automatically estimates memory requirements against your device's RAM and verifies available internal storage before starting a download.
   - **Optional Read-Only HF Token**: Access gated repositories (such as Meta Llama or Google Gemma) by supplying a read-only HuggingFace token. Tokens are stored in **encrypted local storage**, explicitly excluded from Android Cloud Backup, and sent only as `Authorization: Bearer` headers to `huggingface.co` on user-initiated requests.
3. **Local `.gguf` Import (SAF)**: Import existing `.gguf` files already on your device via Android's **Storage Access Framework (SAF)**.

---

## Parallel HTTP `Range` Downloader & Foreground Service

Large multi-gigabyte model downloads are handled by PAIOS's resilient download engine:

- **Parallel HTTP `Range` Connections**: Splits downloads into concurrent byte-range chunks for maximum throughput on fast Wi-Fi.
- **Pause & Resume**: Safely pause, cancel, or resume interrupted downloads without restarting from zero.
- **Android Foreground Service**: Runs active downloads inside a foreground service with a live progress notification so Android does not kill transfers when you switch apps or lock the screen.

---

## Storage Management (`Settings -> Storage`)

All downloaded GGUF models and on-demand NPU kernel packs are stored inside PAIOS's **app-private internal sandbox** (`/data/data/page.puzzak.paios/`), keeping them isolated from shared `/sdcard/` storage.

Open **Settings -> Storage** for a visual storage breakdown across:
- **GGUF Models**
- **NPU Kernels & Pack Cache**
- **Chat History**
- **Chat Photos**
- **Free Space**

Each category includes **1-tap cleanup actions** to reclaim space safely without disturbing your settings or other chats.

---

## Background Inference via Local AI Server (`:11435`)

When the embedded OpenAI-compatible **Local AI Server** (`:11435`) is enabled:
- `GET /v1/models` advertises your installed and active GGUF models with **`owned_by: paios-llama-cpp`** alongside Gemini Nano.
- `POST /v1/chat/completions` and `POST /v1/completions` route by the requested `model` ID and auto-load the target GGUF model on demand.
- **True Background Execution**: Unlike Android AI Core—which blocks inference when PAIOS is backgrounded (`ErrorCode 30`)—requests targeting a local GGUF model **bypass Android AI Core's foreground-only restriction**, allowing desktop IDEs and scripts to run completions while the screen is off or PAIOS is in the background.

---

**Related Pages:** [Architecture & Model Variants](Architecture-and-Model-Variants) · [Local AI Server & Eval Suite](Local-AI-Server-and-Eval-Suite) · [Supported Devices & AICore Error Taxonomy](Supported-Devices-and-AICore-Errors) · [FAQ](FAQ)
