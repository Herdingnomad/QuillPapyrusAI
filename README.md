<div align="center">

# 🪶 Quill & Papyrus AI

### The Local-First, Offline-Capable On-Device AI Markdown IDE & Long-Form Writing Studio for Android, Windows & Linux

**Offline-Capable • Android LiteRT-LM (`.litertlm`) • Windows & Linux `llama-server` (`.gguf`) • Optional LAN/Tailscale OpenAI API • Zero Telemetry**

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Platform](https://img.shields.io/badge/Platform-Android_8.0+_%7C_Windows_%7C_Linux-3DDC84.svg?logo=android&logoColor=white)](https://android.com)
[![Android AI](https://img.shields.io/badge/Android_AI-LiteRT--LM_0.21_%28GPU%2FCPU%29-purple.svg)](android/app/src/main/kotlin/com/jessiejensen/quill_papyrus_ai/LiteRtLmBridge.kt)
[![Flutter](https://img.shields.io/badge/Built_With-Flutter_3.x-02569B.svg?logo=flutter&logoColor=white)](https://flutter.dev)

</div>

---

## 🌟 Why Quill & Papyrus AI?

Most modern "AI writing" apps are thin wrappers around cloud APIs: they require monthly subscriptions, log your keystrokes, and beam confidential notes, journals, and drafts to remote servers.

**Quill & Papyrus AI takes the opposite approach.** It is a dedicated, local-first Markdown IDE and long-form authoring studio engineered for on-device **Gemma 4 E2B** and **Gemma 4 E4B** inference executing **directly on your hardware**:

* **Android (Mobile, Foldables, Tablets & Samsung DeX):** Powered directly by **Google LiteRT-LM** (`com.google.ai.edge.litertlm:litertlm-android:0.21.0` + native `LiteRtLmBridge.kt`) running `.litertlm` / `.task` bundles with **Auto GPU → CPU** backend switching, OpenCL GPU / XNNPACK CPU acceleration, native Gemma 4 turn formatting, and streaming multimodal (vision/audio) support.
* **Windows & Linux Desktop (Ubuntu / Linux Mint):** Powered by local `llama-server` (Vulkan / CUDA / AVX2) or any **OpenAI-compatible endpoint** (LM Studio, Ollama, `llama-server` over localhost, LAN, or Tailscale) running `.gguf` weights.
* 🚫 **No subscriptions or accounts:** Completely free and open-source.
* 🔒 **Local-first privacy:** Runs on-device with zero telemetry or cloud accounts. Core writing, search, and AI features work fully offline; optional OpenAI-compatible LAN/Tailscale endpoints are only contacted when you configure them.
* ⚡ **Private Document Intelligence:** Your prose, notes, journals, and manuscripts stay under your control.

---

## 🚀 Key Features

* **⚡ On-Device & LAN AI Engine (`lib/services/ai_service.dart`):**
  * **Android LiteRT-LM (`0.21.0`):** Direct native `LiteRtLmBridge.kt` integration with **4K–16K context windows**, **Auto GPU → CPU** backend switching (starts fast on GPU and automatically upgrades to XNNPACK CPU above ~1.75K tokens to avoid mobile GPU FP16 digit/typo drift, plus `Force GPU ≤2K` and `Force CPU` overrides), Gemma 4 sampling presets (**Precise `0.30` / Balanced `0.55` / Creative `1.00`** with `topK: 64`, `topP: 0.95`), explicit `ThinkingConfig`, live streaming image/audio multimodal chat, and in-app **AI Skills** (`.skills/`).
  * **Windows / Linux Local GGUF & OpenAI-Compatible Endpoints:** Connects to a managed local `llama-server` or saved OpenAI-compatible server profiles (LM Studio, Ollama, `llama-server` over localhost, LAN, or Tailscale) with Bearer API key support and automatic context-length detection.
  * **Decoupled Workspace Tools & Opt-In RAG (`lib/services/workspace_tool_executor.dart`):** RAG defaults to **Off** so casual chats stay compact and fast, while local workspace tools (`list_files`, `search_notes`, `read_file`, `find_by_tag`, `get_current_datetime`, `analyze_folder`, `create_note`, `append_to_note`, `replace_in_note`) remain available on demand—auto-opening newly created notes and formatting dictated lists/tasks in clean Markdown.
  * **Offline & Camera-Scanned PDF Reading (`lib/services/pdf_service.dart`):** Extracts selectable digital text (including `ToUnicode` CMap hex-encoded fonts) while skipping raw JPEG image streams, and automatically rasterizes camera-scanned / image-only PDFs for **Gemma 4 Vision OCR** (including multi-column scans) in chat attachments, active PDF tabs, and `read_file`.
  * Includes a deterministic offline chat fallback when no local model is loaded.
* **🧠 Heading-Aware Local RAG (`lib/services/rag_service.dart`):** Automatically chunks workspace Markdown files by `# Headings`, extracts YAML frontmatter metadata, and indexes them in an on-device SQLite database (`sqflite` / `sqflite_common_ffi`) for context-aware Q&A and drafting.
* **🗂️ Interactive Board / Corkboard (`lib/widgets/corkboard/corkboard_view.dart`, `lib/services/corkboard_service.dart`):**
  * Displays all Markdown documents in the active folder as archival index cards with status badge (`IDEA`, `DRAFT`, `REVISED`, `POLISHED`), POV, timeline, summary, and word-count target progress.
  * **Inline Summary Editing:** Click any card's summary (or edit icon) to update its YAML frontmatter `synopsis:` directly on the Board.
  * **AI Auto-Summarization:** Generate summaries for individual cards, missing cards, or all cards in a folder using the active local AI model (LiteRT-LM on Android or `llama-server`/LM Studio on Windows) with no rule-based fallback if no model is loaded.
  * **Live Sync & Persistent Ordering:** Reflects open-tab edits in real time and persists drag-and-drop card order to frontmatter `order:`.
* **📱 Adaptive Tri-Pane Layout (`lib/layout/`):** Responsive layout tailored for inner foldable screens (e.g., Samsung Galaxy Z Fold), Samsung DeX desktop mode, Windows/Linux desktop, and tablets:
  * **Left:** Workspace file explorer (with 400 ms haptic long-press drag-and-drop on Android/DeX and instant drag-and-drop on desktop) and frontmatter tag browser.
  * **Center:** Multi-mode Markdown editor (**Live View** with inline asset cards & editable frontmatter, Source, Split View, and Rich Preview via `flutter_markdown_plus`), built-in pinch-to-zoom **Image Viewer** and flicker-free **PDF Viewer** tabs, two-tier persistence engine (hot-exit SQLite drafts + debounced atomic write-back), and Pacing Quota tracker.
  * **Right Sidecar:** AI Co-Pilot drawer, Document Outline/Map, Grammar Check, Document Metadata (`Info`), and Corkboard (`Board`).
  * *Collapses automatically into a swipeable single-pane navigation flow (`SinglePaneNav`) on phone screens (with swipe locked during typing and Zen Mode).*
* **🔍 Visual AI Diff Review (`lib/services/diff_service.dart`):** Compare AI-suggested completions, rewrites, and edits against existing buffer text with inline, color-coded diff gutters before choosing to Accept or Reject changes.
* **📚 Scrivenings, Snapshots & Long-Form Manuscript Compiler:**
  * **Scrivenings Mode (`lib/services/scrivenings_service.dart`):** Stitch multiple scenes or chapter files into one seamless editable buffer.
  * **Scene Snapshots (`lib/providers/snapshot_provider.dart`):** Save, compare, and rollback named versions of scenes without VCS overhead.
  * **Manuscript Compiler & PDF Engine (`lib/services/compiler_service.dart`, `pdf_service.dart`):** Combine folders or selected chapters into unified manuscripts with custom frontmatter stripping, chapter separators, title pages, and export or print directly via `pdf` and `printing`.
* **🎨 Atelier Themes & Bespoke Typography (`lib/theme/`):** Full dynamic theming (Atelier Sepia, Dark Obsidian, Parchment, Classic Ink) with 6 bundled variable and literary font families: Newsreader, Plus Jakarta Sans, JetBrains Mono, Courier Prime, Arimo, and Roboto.
* **📦 TextBundle v2 (`.textbundle`), `.textpack`, & `.zip` Archive Studio (`lib/services/textbundle_service.dart`, `lib/widgets/editor/archive_viewer_widget.dart`):**
  * **First-Class `.textbundle` Support:** Create new `.md` or `.textbundle` packages (`info.json`, `text.markdown`, `assets/`) directly from the unified **New Document** dialog (with automatic extension handling) or convert existing `.md` notes into `.textbundle` with automatic local asset copying and link rewriting. Bundles appear as single clickable documents in the File Tree and are indexed for RAG and AI tools.
  * **One-Tap Media, Camera & File Insertion:** Snap a photo directly with your **phone or Windows camera** or pick an existing image/file from the editor toolbar (`Insert → Insert Image...` / `Insert File / Attachment...`) or AI Chat, saving directly into `<note>.textbundle/assets/` (or `Assets/Images/` for plain `.md`), with built-in zoomable image preview and interactive links for bundled PDFs, audio, and archives.
  * **Smart `.textpack` & `.zip` Export:** Export any `.textbundle` as a `.textpack` or `.zip` using **ZIP STORE** (no recompression) for already-compressed media/archives (JPG, PNG, M4A, MP4, PDF, etc.) and **DEFLATE** for text and Markdown.
  * **In-App Archive Viewer:** Open `.zip` and `.textpack` files directly inside the app to browse entries, preview Markdown/text/JSON/images in memory, import `.textpack` bundles, or extract safely to your workspace (with Zip Slip protection).
* **🎙️ Universal File Import, Audio & Sketch Ingestion (`lib/services/ingest_service.dart`, `scripts/ingest.py`):**
  * Import **any file format** via the Import dialog or `/Inbox-Dropzone`: `.textpack` & `.zip` archives, Markdown/plain text/Fountain/Org/RST, offline **HTML → Markdown** and **RTF → plain text** conversion, audio clips, PDFs, images, and generic attachments wrapped cleanly into `.textbundle` notes.
  * Record voice memos directly into your notes via on-device audio recording and playback.
  * Ingest scans and photos using the document scanner and Windows camera dialogs.
  * Run the companion [`scripts/ingest.py`](scripts/ingest.py) pipeline with **Gemma 4 E2B** to detect and crop hand-drawn artwork bounding boxes (`[ymin, xmin, ymax, xmax]`) from Kindle Scribe or paper journal pages while transcribing handwritten notes into Markdown.
  * In-app PDF reading and side-by-side `SourceOcrCard` reference preview.
* **📁 Android Storage Access Framework (SAF) & Windows Filesystem:** Open and edit standard Markdown directories on device storage or SD cards without proprietary file silos or database lock-in.
* **Offline Mermaid Diagrams & Side-by-Side Editor:** Fenced ```` ```mermaid ```` blocks render natively in Live, Split, and Preview modes with pure-Dart `mermaid_flutter` (no WebView, no network), and a dual-pane editor lets you work on two documents at once.
* **Sharing & Quick Capture:** Share `.md`, `.textpack`, and `.zip` files natively, and capture notes from the Android home-screen Quick Note widget, notification, or launcher shortcut.
* **Privacy & Network Policy:** No telemetry, no accounts, and no built-in cloud AI. The app declares the Android `INTERNET` permission and allows cleartext HTTP solely so you can reach your own LAN, localhost, or Tailscale model servers; nothing is sent anywhere you did not configure.

---

## 🏗️ Architecture

```mermaid
graph TD
    subgraph UI ["Adaptive Flutter UI (Phones / Foldables / Tablets / Windows)"]
        FileTree["📁 File Explorer & Tags"]
        Editor["📝 Markdown Editor & Live Preview"]
        Sidecar["🗂️ Sidecar (AI, Outline, Grammar, Info, Board)"]
        Diff["🔍 Visual Diff Reviewer"]
        Compiler["📖 Manuscript Compiler & PDF Viewer"]
    end

    subgraph State ["Riverpod State & Provider Layer (lib/providers/)"]
        WorkspaceProv["WorkspaceProvider"]
        EditorProv["EditorProvider (Two-Tier Persistence)"]
        AIProv["AiProvider (Streaming, Skills, Tools)"]
        DiffProv["DiffProvider"]
        PacingProv["PacingProvider"]
        SnapshotProv["SnapshotProvider"]
    end

    subgraph Engine ["Local Storage & On-Device Engine Core (lib/services/)"]
        SAF["SAF Storage / Native Filesystem"]
        SQLite["On-Device SQLite (RAG Chunks & Hot-Exit Drafts)"]
        RAG["Local RAG Context Builder"]
        CorkboardSvc["CorkboardService (Summaries & Order)"]
        CompilerSvc["Manuscript Compiler & PDF Service"]
        LiteRT["Android: LiteRT-LM (.litertlm / GPU-NPU)"]
        LlamaSrv["Windows: llama-server / LM Studio (.gguf)"]
    end

    UI --> State
    State --> Engine
    RAG --> SQLite
    AIProv --> RAG
    AIProv --> LiteRT
    AIProv --> LlamaSrv
    Sidecar --> CorkboardSvc
    CorkboardSvc --> LiteRT
    CorkboardSvc --> LlamaSrv
    EditorProv --> CompilerSvc
```

---

## 💻 Tech Stack

| Layer | Technology | Purpose |
| :--- | :--- | :--- |
| **Language & Framework** | Dart `^3.12.2` / Flutter 3.x | Cross-platform UI (Android, Windows Desktop, Linux Desktop) |
| **State Management** | `flutter_riverpod` (`^2.6.1`) | Reactive state, tab management, and streaming controllers |
| **Android AI Inference** | `litertlm-android:0.21.0` + `LiteRtLmBridge.kt` | Native LiteRT-LM (`.litertlm` / `.task`) GPU/CPU multimodal inference |
| **Desktop / LAN AI Inference** | Local `llama-server` / OpenAI-compatible API | On-device `.gguf` or LAN/Tailscale LM Studio & Ollama inference |
| **Persistence & Indexing** | `sqflite` (`^2.4.8`) / `sqflite_common_ffi` (`^2.4.7`) | Local heading index, hot-exit drafts, metadata tags, chats, and RAG store |
| **Markdown & Formatting** | `flutter_markdown_plus` (`^1.0.12`), `markdown` (`^7.3.0`), `highlight`, `yaml` | Markdown parsing, live split preview, code highlighting, and YAML frontmatter |
| **Publishing & Documents** | `pdf` (`^3.14.0`), `printing` (`^6.0.0`) | Manuscript compiling, PDF rendering, rasterization, and direct printing |
| **Media, Audio & Archives** | `record` (`^7.2.0`), `audioplayers` (`^6.8.1`), `image` (`^4.14.0`), `archive` (`^4.8.0`), `file_picker` (`^13.6.3`) | Voice recording, playback, camera capture, image pre-processing, and `.textbundle`/`.textpack`/`.zip` archiving |
| **Testing** | `flutter_test`, `flutter_lints` (`^6.0.0`) | Automated unit, widget, and service integration test suites in `test/` |

---

## 🧠 Recommended Models & Hardware Matrix

Because the application is local-first with zero cloud accounts or built-in model downloads, you supply your own model weights (or connect to your own LAN/Tailscale OpenAI-compatible server). Prompt templates, tool calling, and context window presets (4K–16K) are optimized for Google's **Gemma 4** models:

| Model | Android (`LiteRT-LM`) | Windows / Linux (`GGUF`) | Minimum RAM | Best Suited For |
| :--- | :--- | :--- | :--- | :--- |
| **Gemma 4 E2B** | [`.litertlm` (~2.58 GB)](https://huggingface.co/litert-community/gemma-4-E2B-it-litert-lm) | [`.gguf` (`Q4_K_M`)](https://huggingface.co/ggml-org/gemma-4-E2B-it-GGUF) | 4 GB | Fast drafting, Board summaries, proofreading, and low-thermal mobile writing |
| **Gemma 4 E4B** | [`.litertlm` (~3.65 GB)](https://huggingface.co/litert-community/gemma-4-E4B-it-litert-lm) | [`.gguf` (`Q4_K_M`)](https://huggingface.co/ggml-org/gemma-4-E4B-it-GGUF) | 6 GB – 8 GB+ | Deep RAG reasoning, multi-turn workspace tools, and long-form outlining |

> 💡 **Performance Guidance:**
> * **Android Devices:** Use the official [LiteRT-LM `.litertlm` bundles](https://huggingface.co/litert-community) for hardware-accelerated GPU/CPU inference, native Gemma 4 chat templates, and multimodal vision/audio support.
> * **Windows & Linux Desktop:** Use `.gguf` weights with a local `llama-server` binary (auto-discovered from LM Studio backends or `PATH`) or connect to an OpenAI-compatible server (LM Studio, Ollama, or `llama-server` over localhost, LAN, or Tailscale). Place a matching `mmproj-*.gguf` file in the same folder as your `.gguf` model to enable vision/audio input with local `llama-server`.
> * **Offline Chat Fallback:** If no model file is loaded, chat provides a deterministic offline rule-based assistant. Board AI auto-summarization requires a loaded local model and never overwrites summaries with heuristic placeholders.

---

## 📲 Setup & Model Sideloading

1. **Install the Application:**
   Download the latest release APK or desktop build from [Releases](https://github.com/Herdingnomad/QuillPapyrusAI/releases) or build from source.
2. **Download a Compatible Model File:**
   * **Android (`.litertlm`):** Download [Gemma 4 E2B (`litert-community/gemma-4-E2B-it-litert-lm`)](https://huggingface.co/litert-community/gemma-4-E2B-it-litert-lm) or [Gemma 4 E4B (`litert-community/gemma-4-E4B-it-litert-lm`)](https://huggingface.co/litert-community/gemma-4-E4B-it-litert-lm) from Hugging Face and transfer the `.litertlm` file to your device.
   * **Windows / Linux (`.gguf`):** Download [Gemma 4 E2B GGUF](https://huggingface.co/ggml-org/gemma-4-E2B-it-GGUF) or [Gemma 4 E4B GGUF](https://huggingface.co/ggml-org/gemma-4-E4B-it-GGUF) (or load a model in LM Studio / Ollama).
3. **Place or Select the Model:**
   * **Android (Recommended folder):** Save `.litertlm` files to `Documents/QuillPapyrus/models/` (full path: `/storage/emulated/0/Documents/QuillPapyrus/models/`). The app also auto-scans `Download/` and `Documents/` on internal storage.
   * **Windows / Linux (Recommended folder):** Save `.gguf` files to `~/Documents/QuillPapyrus/models/` (on Windows: `%USERPROFILE%\Documents\QuillPapyrus\models\`). The app also auto-scans `~/.lmstudio/models/`, `~/.ollama/models/`, and `~/Downloads/`.
   * *(Alternatively, tap **Model Selection** in the AI drawer to pick any `.litertlm` / `.task` file on Android or `.gguf` file on desktop manually.)*
4. **Open a Workspace Vault:**
   Select any local folder containing Markdown (`.md`) files. The application indexes headings for RAG and opens your workspace.

---

## 🛠️ Building & Running from Source

### Prerequisites
* [Flutter SDK](https://docs.flutter.dev/get-started/install) (`^3.12.2` / stable channel)
* [Android Studio & Android SDK](https://developer.android.com/studio) (API 34+) and Android NDK
* Java 17 (Temurin distribution recommended)
* Visual Studio with C++ Desktop Development tools (if building for Windows)
* Linux GTK3/SQLite/GStreamer dev packages (if building on Ubuntu / Linux Mint):
  ```bash
  sudo apt install clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev libsecret-1-dev libsqlite3-dev libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev zenity
  ```

### Quickstart

```bash
# 1. Clone repository
git clone https://github.com/Herdingnomad/QuillPapyrusAI.git
cd QuillPapyrusAI

# 2. Fetch dependencies
flutter pub get

# 3. Analyze codebase
flutter analyze

# 4. Run tests
flutter test --no-pub

# 5. Launch locally (Android emulator/device or Windows desktop)
flutter run

# 6. Build optimized Android Release APK
flutter build apk --release
```

The output APK will be placed at:
```text
build/app/outputs/flutter-apk/app-release.apk
```

---

## 🧪 Testing & Quality Checks

Run the 43 automated test suites with Flutter:

```bash
# Static analysis and linting
flutter analyze

# Run all 43 unit, widget, and service test suites
flutter test --no-pub

# Run specific targeted service tests
flutter test test/textbundle_archive_test.dart
flutter test test/pdf_ai_reading_test.dart
flutter test test/skills_multimodal_context_test.dart
flutter test test/corkboard_service_test.dart
flutter test test/compiler_and_pdf_test.dart
flutter test test/rag_service_test.dart
flutter test test/workspace_tool_executor_test.dart
```

---

## 📂 Project Structure

```text
.
├── android/                    # Android host project, manifest & native LiteRT-LM bridge
│   └── app/src/main/
│       ├── AndroidManifest.xml # OpenCL native libs, FileProvider camera capture, DeX metadata
│       └── kotlin/.../LiteRtLmBridge.kt # Native LiteRT-LM 0.21 MethodChannel bridge
├── assets/                     # App icons and 6 bundled variable/literary font families
│   ├── fonts/                  # Newsreader, PlusJakartaSans, JetBrainsMono, CourierPrime, Arimo, Roboto
│   └── icon/                   # App launcher icons
├── lib/
│   ├── app.dart                # MaterialApp shell and theme wrapper
│   ├── layout/                 # Adaptive shell (Tri-pane layout & single-pane navigation)
│   ├── main.dart               # Entrypoint, window setup, and database initialization
│   ├── models/                 # Domain entities (FileNode, EditorTab, AiModelConfig, etc.)
│   ├── providers/              # Riverpod state providers and controllers
│   ├── services/               # Core services (LiteRT-LM/AI, RAG, TextBundle, Corkboard, SAF, PDF, Diff, Tools)
│   ├── theme/                  # Atelier color schemes and typography definitions
│   └── widgets/                # UI components (AI panel, corkboard, dialogs, editor, archive viewer, preview, sidecar)
├── scripts/
│   └── ingest.py               # Python Gemma 4 E2B journal artwork cropper & handwriting OCR worker
├── test/                       # Unit, widget, and service integration test suites
├── linux/                      # Linux Desktop GTK3 runner and CMake configuration (Ubuntu / Mint)
├── windows/                    # Windows Desktop C++ runner and CMake configuration
├── pubspec.yaml                # Flutter dependencies and asset registrations
└── README.md                   # Project overview and documentation
```

---

## ❓ Frequently Asked Questions (FAQ)

<details>
<summary><b>Why doesn't the app download models automatically inside the UI?</b></summary>
Quill & Papyrus AI is built around local-first ownership and zero cloud accounts or telemetry. Sideloading your own `.litertlm` or `.gguf` weights (or pointing at your own LAN/Tailscale LM Studio/Ollama server) gives you complete transparency and control over your models and data.
</details>

<details>
<summary><b>Why does Android use <code>.litertlm</code> while Windows/Linux use <code>.gguf</code>?</b></summary>
Google's LiteRT-LM runtime provides hardware-accelerated GPU/CPU execution, native Gemma 4 chat templates, and multimodal vision/audio support on Android using <code>.litertlm</code> bundles, whereas Windows and Linux desktop run local <code>llama-server</code> or OpenAI-compatible servers with standard <code>.gguf</code> weights.
</details>

<details>
<summary><b>Does on-device inference drain battery or overheat mobile hardware?</b></summary>
Inference only runs when you explicitly submit a prompt, invoke a workspace tool, or trigger Board summarization. The application supports unloading the model from RAM on demand to minimize background power draw and thermal buildup.
</details>

<details>
<summary><b>Can I run Quill & Papyrus AI on desktop?</b></summary>
Yes. In addition to Android foldables, tablets, and phones (including Samsung DeX mode), the codebase supports Windows desktop via Flutter desktop embeddings, <code>sqflite_common_ffi</code>, and local <code>llama-server.exe</code> / LM Studio inference.
</details>

---

## 🤝 Contributing

Contributions, bug reports, and suggestions are welcome!

1. Check existing issues or open a new one on the [Issues page](https://github.com/Herdingnomad/QuillPapyrusAI/issues).
2. Review [`CONTRIBUTING.md`](CONTRIBUTING.md) for contribution guidelines, coding conventions, and pull request procedures.
3. Verify that all tests pass (`flutter analyze` and `flutter test --no-pub`) before submitting a pull request.

---

## 📄 License

Distributed under the [MIT License](LICENSE). See [`LICENSE`](LICENSE) for full details.
