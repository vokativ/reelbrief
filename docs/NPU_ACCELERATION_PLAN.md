# Native NPU & Chipset Acceleration Guide

ReelBrief runs 100% locally. No cloud servers. No API keys. To feel instant on every laptop, it must use the dedicated silicon already inside the user's machine: the NPU, the GPU, and the hardware video encoder.

---

## 1. What Runs on This Mac Today (Verified)

We inspected Homebrew's `/opt/homebrew/bin/whisper-cli` (`whisper-cpp` **v1.9.6**) on Apple Silicon (M4, macOS 27.2.1):

```text
WHISPER : VITISAI = 0 | COREML = 0 | OPENVINO = 0
MTL     : EMBED_LIBRARY = 1 (Apple M4 GPU, Flash Attention ON)
CPU     : NEON = 1 | ARM_FMA = 1 | FP16_VA = 1 | MATMUL_INT8 = 1 | DOTPROD = 1 | SME = 1 | ACCELERATE = 1 | OPENMP = 1
```

- **Active today**: **Metal GPU** + **Apple Accelerate (BLAS)** + **ARM NEON/SME**. A 60-second recording transcribes in ~2 seconds with `ggml-base.en.bin`.
- **Not compiled into Homebrew's bottle**: **Apple Neural Engine (`COREML = 0`)**. Homebrew ships Metal-only bottles to keep dependencies small.
- **How to enable Apple Neural Engine (ANE)**: Build `whisper.cpp` with `-DWHISPER_COREML=1` (or enable the `coreml` feature in `whisper-rs`) and place `ggml-base.en-encoder.mlmodelc` next to `ggml-base.en.bin`. The encoder runs on the low-power ANE while the decoder runs on Metal/CPU.

---

## 2. Native NPU, GPU & Video Codec Matrix

| Platform & Chipset | Whisper Speech-to-Text (NPU / Primary) | Whisper Fallback (GPU / CPU) | Hardware Video Encode / Decode |
| :--- | :--- | :--- | :--- |
| **macOS · Apple Silicon (M1–M4+)** | **Apple Neural Engine** (`-DWHISPER_COREML=1` + `.mlmodelc` encoder) | **Metal GPU** (default today) → Accelerate / NEON | **VideoToolbox** (`ScreenCaptureKit` / `h264_videotoolbox`) |
| **Windows · Qualcomm Snapdragon X (ARM64)** | **Hexagon NPU (HTP)** via ONNX Runtime **QNN Execution Provider** (or QAIRT encoder) | **Vulkan GPU** (Adreno) → ARM64 NEON / i8mm CPU | **Media Foundation** (`h264_mf` hardware) |
| **Windows · Intel Core Ultra (x64)** | **Intel NPU** via **`-DWHISPER_OPENVINO=1`** + OpenVINO IR encoder (`.xml`/`.bin`) | **Vulkan GPU** (Intel Arc/iGPU) → AVX2 CPU | **Intel Quick Sync** (`h264_qsv` / `h264_mf`) |
| **Windows · AMD Ryzen AI (x64)** | **XDNA NPU** via **DirectML / ONNX Runtime** (or VitisAI) | **Vulkan GPU** (Radeon) → AVX2 CPU | **AMD AMF** (`h264_amf` / `h264_mf`) |
| **Windows · NVIDIA / AMD Discrete GPU** | **Vulkan GPU** (`-DGGML_VULKAN=1`, single universal binary) | **CUDA** (optional NVIDIA build) → AVX2 CPU | **NVENC** (`h264_nvenc`) / **AMF** (`h264_amf`) |
| **Linux · Intel / AMD / NVIDIA** | **Vulkan GPU** (`-DGGML_VULKAN=1`) · **Intel NPU/iGPU** (`-DWHISPER_OPENVINO=1`) | **ROCm** (AMD) / **CUDA** (NVIDIA) → AVX2 / NEON CPU | **VA-API** (`h264_vaapi`) / **NVENC** |

---

## 3. Practical Shipping Strategy (Zero User Config)

Users should never pick a compute backend. ReelBrief picks the fastest local path automatically at runtime.

### macOS
1. **Default**: Metal GPU (already fast, zero extra files).
2. **Optional ANE upgrade**: Bundle a `-DWHISPER_COREML=1` binary and auto-download `ggml-base.en-encoder.mlmodelc` (~40 MB) on Apple Silicon laptops to cut battery drain and keep the GPU completely free while coding.
3. **Video**: `ScreenCaptureKit` already encodes H.264 on **VideoToolbox** hardware silicon.

### Windows (x64 & ARM64)
1. **Universal GPU baseline**: Ship `whisper-rs` / `whisper-cli` compiled with **`-DGGML_VULKAN=1`**. One binary accelerates on NVIDIA, AMD, Intel Arc, and Qualcomm Adreno GPUs with zero CUDA toolkit downloads.
2. **NPU fast path (Phase 2)**:
   - Detect **Intel Core Ultra NPU** → run OpenVINO encoder (`-DWHISPER_OPENVINO=1`, device `NPU` → fallback `GPU`).
   - Detect **Qualcomm Snapdragon X** (Windows ARM64) → route encoder through ONNX Runtime **QNN Execution Provider** targeting the Hexagon NPU.
   - Detect **AMD Ryzen AI** → route through **DirectML** or Vulkan.
3. **Video**: Encode via **Windows Media Foundation (`h264_mf`)**, which automatically delegates to NVENC, Intel Quick Sync, AMD AMF, or Qualcomm hardware encoders.

### Linux
1. **Default**: Compile with **`-DGGML_VULKAN=1`** (works on Mesa RADV for AMD, Intel ANV, and NVIDIA Vulkan drivers).
2. **Intel NPU laptops**: Optional OpenVINO backend (`-DWHISPER_OPENVINO=1`) when `/dev/accel/accel0` (Intel NPU driver) is present.
3. **Fallback**: Multi-threaded AVX2 (x64) or NEON (ARM64) CPU.
4. **Video**: Hardware encode via **VA-API** (`vaapih264enc` / `h264_vaapi`), falling back to `libx264 -preset ultrafast`.

---

## 4. Implementation Rules

- **Detect, don't ask**: Probe hardware once at startup (`MTLDevice`, Vulkan ICD, `/dev/accel/accel0`, Windows DXGI/NPU) and log the chosen backend to `session.json`.
- **Fail soft**: If an NPU or GPU driver throws an error, drop immediately to CPU without losing the user's recording.
- **Keep models small**: `ggml-base.en.bin` (141 MB) is the sweet spot. It fits in unified memory, runs in seconds on any NPU/GPU, and stays fast even on CPU fallback.

## 5. On-device note sorting (Bug / Idea / Question / Works well) on Windows & Linux

**How it works on macOS (shipped):** when the review window opens, Apple's on-device model
(Foundation Models, Apple Intelligence) sorts every note **in the background**. Nothing is shown or saved
until the reviewer switches **Sort notes into types** on — then the types appear instantly, marked
*suggested*. With sorting off, the saved brief and the AI prompt contain **no types at all**. Measured on an
M-series Mac: ~0.4 s per note, so a 25-note session is ready ~10 s after the window opens — usually before
anyone reaches for the switch.

**Can Windows and Linux do the same? Yes — the task is tiny.** Each note is one or two sentences and the
answer is one of five labels. That needs no big model and no NPU; an NPU just makes it cheaper on battery.
Keep the same flow (background on open, applied only when switched on, marked *suggested*) on every platform.

| Platform | Best option | Fallback (any PC) |
|---|---|---|
| **Windows 11 Copilot+ PC (NPU)** | **Phi Silica** via the Windows AI APIs in the Windows App SDK (`LanguageModel.CreateAsync`), on the NPU. Prompt it for one label. ⚠️ Limited Access Feature, not available in China, some parts experimental (experimental features can't ship to the Microsoft Store) — check the current docs before building on it. Microsoft has previewed the same APIs on CPU/GPU for non-Copilot+ PCs. | Small classifier in **ONNX Runtime** (CPU, or DirectML GPU) |
| **Linux, AMD Ryzen AI (XDNA NPU)** | In-kernel `amdxdna` driver + XRT; LLMs on the NPU via FastFlowLM / Lemonade (native Linux support since 2026). Young stack, varies by distro/kernel. | ONNX Runtime on CPU |
| **Linux, Intel Core Ultra (NPU)** | OpenVINO with the NPU plugin (Intel's Linux NPU driver). Not verified on our CI yet. | ONNX Runtime / OpenVINO on CPU |
| **Linux/Windows without NPU** | — | ONNX Runtime on CPU with a small fine-tuned text classifier (tens of MB): milliseconds per note, no setup for the user |

**Decided (2026-12-07):**
1. **Baseline everywhere (Windows + Linux):** a small bundled text classifier on the regular processor
   (ONNX Runtime, CPU). Nothing to install. Ships first.
2. **Intel Core Ultra on Linux:** try **OpenVINO** with the NPU plugin — the owner has had good
   results with it on Linux. Fall back to the CPU classifier if the NPU driver isn't there.
3. **AMD Ryzen AI:** the NPU works on **both Windows and Linux** — Windows is actually AMD's main platform
   (Ryzen AI Software, Vitis AI). On Linux it's newer (`amdxdna` + XRT + FastFlowLM): ⏳ *to test on real
   hardware*.
4. **Windows — use Windows ML (GA since Sept 2025), not Phi Silica directly.** Windows ML runs our own small
   ONNX classifier and picks the NPU itself: it downloads and registers the vendor's execution provider —
   **OpenVINO** (Intel), **Vitis AI** (AMD), **QNN** (Qualcomm Snapdragon) — and falls back to GPU/CPU.
   One code path, no Limited Access approval, Windows 11 24H2+. Phi Silica stays an "if it gets easy" option.
5. **Linux — offer the driver when the hardware supports it:** `reelbrief doctor` / Setup detects an Intel
   Core Ultra or Ryzen AI NPU without its driver/runtime and shows the install command (Copy Command / Copy AI
   Prompt, like the other missing tools). Never required: the CPU classifier always works.

Whatever runs, store `kindSource = model` so the brief marks the type *suggested* — the AI must weigh it as a
hint, the same as on macOS.

## 6. Screen-recording video codec (measured)

**macOS (Apple silicon).** ScreenCaptureKit's file recorder offers exactly two codecs: **H.264** and
**HEVC (H.265)**, both on the Mac's hardware media engine. AV1: M3/M4 can *play* it in hardware but have no
AV1 *encoder*, so it isn't an option for live recording. ProRes is hardware too but ~10× bigger files.

Measured on an M4 MacBook Air, full Retina screen (2940×1912), 10 s recording, release build:

| Codec | File | Bitrate | ReelBrief CPU | System capture (`replayd`) | Encoder CPU |
|---|---|---|---|---|---|
| H.264 | 13.9 MB | 11.3 Mbit/s | 11–28 % of one core | ~10–13 % | 0 % (hardware) |
| HEVC  | 12.1 MB | 9.8 Mbit/s  | 14–29 % of one core | ~11–14 % | 0 % (hardware) |

The ReelBrief CPU is the live transcription and screen analysis, not the encoding — it's the same for both.
So **neither codec adds lag**. HEVC is only ~13 % smaller here (ScreenCaptureKit picks the bitrate itself and
doesn't let apps set it), and HEVC videos don't play everywhere (Windows needs a paid extension in some
players, Firefox is patchy) — a problem for "Brief + Video" and "Video" files people share in Jira/Slack.

**Decision (2026-12-07, owner):** most people keep these videos for themselves, and on a 20–30 minute
review the saving adds up, so the default is **the smallest format the hardware can record**: AV1 if a future
Mac offers an AV1 encoder to ScreenCaptureKit (checked at run time — none does today), otherwise **HEVC**.
Settings → **Most compatible video (H.264)** switches back to H.264 for people who share videos with older PCs.
Same rule for Windows/Linux below.

**Windows / Linux (to build).** Same rule: use the GPU's hardware encoder, never encode on the CPU, and
default to the smallest format it supports in hardware — **AV1 → HEVC → H.264** — with the same "Most
compatible video (H.264)" switch. Detect what the machine has at start-up:

| Platform | Capture | Hardware encoder (detect, then pick) |
|---|---|---|
| Windows | Windows.Graphics.Capture | Media Foundation H.264/HEVC encoder → NVIDIA NVENC, AMD AMF/VCN, Intel Quick Sync, Qualcomm Adreno (Snapdragon). AV1 encode exists on RTX 40+, Radeon RX 7000+, Intel Arc / Core Ultra 200+ |
| Linux | PipeWire screencast portal (Wayland) / X11 | VA-API (Intel, AMD) or NVENC (NVIDIA), e.g. via GStreamer `vah264enc` / `nvh264enc` |

Show the detected chip and encoder in `reelbrief-cli doctor` (e.g. "Intel Core Ultra 7 · Quick Sync H.264
(hardware)"), and warn if only a software encoder is available.

Sources: [Phi Silica in the Windows App SDK](https://learn.microsoft.com/en-us/windows/ai/apis/phi-silica) ·
[Phi Silica API reference](https://learn.microsoft.com/en-us/windows/ai/apis/phi-silica-api-ref) ·
[Windows AI APIs](https://learn.microsoft.com/windows/ai/apis/) ·
[amdxdna kernel docs](https://docs.kernel.org/7.0/accel/amdxdna/index.html) ·
[Phoronix: Ryzen AI NPUs run LLMs on Linux](https://phoronix.com/news/amd-ryzen-ai-npus-linux-llms) ·
[ArchWiki: NPU](https://wiki.archlinux.org/title/NPU)
