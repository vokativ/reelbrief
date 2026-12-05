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
