<div align="center">

# 🪶 Quill & Papyrus AI

### The Air-Gapped, On-Device AI Markdown IDE & Long-Form Writing Studio for Android, Windows & Linux

**100% Offline • Android LiteRT-LM (`.litertlm`) • Windows & Linux `llama-server` (`.gguf`) • Local RAG • Zero Telemetry**

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Platform](https://img.shields.io/badge/Platform-Android_8.0+_%7C_Windows_%7C_Linux-3DDC84.svg?logo=android&logoColor=white)](https://android.com)
[![Offline](https://img.shields.io/badge/Network-Air--Gapped_%280_Internet_Permissions%29-red.svg)](android/app/src/main/AndroidManifest.xml)
[![Android AI](https://img.shields.io/badge/Android_AI-LiteRT--LM_%28GPU%2FNPU%29-purple.svg)](docs/adr/0001-use-litert-lm-on-android.md)
[![Flutter](https://img.shields.io/badge/Built_With-Flutter_3.x-02569B.svg?logo=flutter&logoColor=white)](https://flutter.dev)

</div>

---

## 🌟 Why Quill & Papyrus AI?

Most modern "AI writing" apps are thin wrappers around cloud APIs: they require monthly subscriptions, log your keystrokes, and beam confidential notes, journals, and drafts to remote servers.

**Quill & Papyrus AI takes the opposite approach.** It is a dedicated, local-first Markdown IDE and long-form authoring studio engineered for on-device **Gemma 4 E2B** and **Gemma 4 E4B** inference executing **directly on your hardware**:

* **Android (Mobile, Foldables, Tablets & Samsung DeX):** Powered by **Google LiteRT-LM** (`flutter_litert_lm` + native `LiteRtLmBridge.kt`) running `.litertlm` / `.task` bundles with GPU (OpenCL) / NPU / CPU (XNNPACK) hardware acceleration, native Gemma 4 turn formatting, and multimodal (vision/audio) support. See [ADR 0001](docs/adr/0001-use-litert-lm-on-android.md).
* **Windows & Linux Desktop (Ubuntu / Linux Mint):** Powered by local `llama-server` (Vulkan / CUDA / AVX2) or an existing local LM Studio server (`http://127.0.0.1:1234`) running `.gguf` weights.
* 🚫 **No subscriptions or accounts:** Completely free and open-source.
* 🔒 **Zero network permissions on Android:** The release [`AndroidManifest.xml`](android/app/src/main/AndroidManifest.xml) omits `android.permission.INTERNET`. The OS physically forbids outbound network calls.
* ⚡ **Private Document Intelligence:** Your prose, notes, journals, and manuscripts never leave your silicon.

---

## 🚀 Key Features

* **⚡ On-Device AI Engine (`lib/services/ai_service.dart`):**
  * **Android LiteRT-LM:** Hardware-accelerated `.litertlm` / `.task` inference via `flutter_litert_lm` and `LiteRtLmBridge.kt`, configurable **4K–16K context windows**, multimodal image/audio/PDF chat attachments, in-app **AI Skills** (`.skills/` visible in the File Tree with create/edit/delete/reload in the Skills sheet and auto-refresh on save), and local **Workspace Tool Execution** (`lib/services/workspace_tool_executor.dart`).
  * **Windows Local GGUF:** Automatically connects to a managed local `llama-server.exe` or a running LM Studio server on port `1234`.
  * **Offline PDF Reading (`lib/services/pdf_service.dart`):** Extracts digital text from PDFs (including `ToUnicode` CMap hex-encoded fonts) for active PDF tabs, PDF chat attachments, and AI `list_files`/`read_file` workspace tools—with automatic page rasterization fallback for scanned/image-only PDFs.
  * Includes a deterministic offline chat fallback when no local model is loaded.
* **🧠 Heading-Aware Local RAG (`lib/services/rag_service.dart`):** Automatically chunks workspace Markdown files by `# Headings`, extracts YAML frontmatter metadata, and indexes them in an on-device SQLite database (`sqflite` / `sqflite_common_ffi`) for context-aware Q&A and drafting.
* **🗂️ Interactive Board / Corkboard (`lib/widgets/corkboard/corkboard_view.dart`, `lib/services/corkboard_service.dart`):**
  * Displays all Markdown documents in the active folder as archival index cards with status badge (`IDEA`, `DRAFT`, `REVISED`, `POLISHED`), POV, timeline, summary, and word-count target progress.
  * **Inline Summary Editing:** Click any card's summary (or edit icon) to update its YAML frontmatter `synopsis:` directly on the Board.
  * **AI Auto-Summarization:** Generate summaries for individual cards, missing cards, or all cards in a folder using the active local AI model (LiteRT-LM on Android or `llama-server`/LM Studio on Windows) with no rule-based fallback if no model is loaded.
  * **Live Sync & Persistent Ordering:** Reflects open-tab edits in real time and persists drag-and-drop card order to frontmatter `order:`.
* **📱 Adaptive Tri-Pane Layout (`lib/layout/`):** Responsive layout tailored for inner foldable screens (e.g., Samsung Galaxy Z Fold), Samsung DeX desktop mode, Windows desktop, and tablets:
  * **Left:** Workspace file explorer and frontmatter tag browser.
  * **Center:** Multi-mode Markdown editor (Source, Live Split View, and Rich Preview via `flutter_markdown_plus`), two-tier persistence engine (hot-exit SQLite drafts + debounced atomic write-back), and Pacing Quota tracker.
  * **Right Sidecar:** AI Co-Pilot drawer, Document Outline/Map, Grammar Check, Document Metadata (`Info`), and Corkboard (`Board`).
  * *Collapses automatically into a compact single-pane navigation flow (`SinglePaneNav`) on standard phone displays.*
* **🔍 Visual AI Diff Review (`lib/services/diff_service.dart`):** Compare AI-suggested completions, rewrites, and edits against existing buffer text with inline, color-coded diff gutters before choosing to Accept or Reject changes.
* **📚 Scrivenings, Snapshots & Long-Form Manuscript Compiler:**
  * **Scrivenings Mode (`lib/services/scrivenings_service.dart`):** Stitch multiple scenes or chapter files into one seamless editable buffer.
  * **Scene Snapshots (`lib/providers/snapshot_provider.dart`):** Save, compare, and rollback named versions of scenes without VCS overhead.
  * **Manuscript Compiler & PDF Engine (`lib/services/compiler_service.dart`, `pdf_service.dart`):** Combine folders or selected chapters into unified manuscripts with custom frontmatter stripping, chapter separators, title pages, and export or print directly via `pdf` and `printing`.
* **🎨 Atelier Themes & Bespoke Typography (`lib/theme/`):** Full dynamic theming (Atelier Sepia, Dark Obsidian, Parchment, Classic Ink) with 6 bundled variable and literary font families: Newsreader, Plus Jakarta Sans, JetBrains Mono, Courier Prime, Arimo, and Roboto.
* **📦 TextBundle v2 (`.textbundle`), `.textpack`, & `.zip` Archive Studio (`lib/services/textbundle_service.dart`, `lib/widgets/editor/archive_viewer_widget.dart`):**
  * **First-Class `.textbundle` Support:** Create new `.textbundle` packages (`info.json`, `text.markdown`, `assets/`) or convert existing `.md` notes into `.textbundle` with automatic local asset copying and link rewriting. Bundles appear as single clickable documents in the File Tree and are indexed for RAG and AI tools.
  * **One-Tap Media & File Insertion:** Insert images (`Insert Image...`) or any file (`Insert File / Attachment...`) directly from the editor toolbar into `<note>.textbundle/assets/` (or `Assets/` for plain `.md`), with interactive in-app preview links for bundled PDFs, images, audio, and archives.
  * **Smart `.textpack` & `.zip` Export:** Export any `.textbundle` as a `.textpack` or `.zip` using **ZIP STORE** (no recompression) for already-compressed media/archives (JPG, PNG, M4A, MP4, PDF, etc.) and **DEFLATE** for text and Markdown.
  * **In-App Archive Viewer:** Open `.zip` and `.textpack` files directly inside the app to browse entries, preview Markdown/text/JSON/images in memory, import `.textpack` bundles, or extract safely to your workspace (with Zip Slip protection).
* **🎙️ Universal File Import, Audio & Sketch Ingestion (`lib/services/ingest_service.dart`, `scripts/ingest.py`):**
  * Import **any file format** via the Import dialog or `/Inbox-Dropzone`: `.textpack` & `.zip` archives, Markdown/plain text/Fountain/Org/RST, offline **HTML → Markdown** and **RTF → plain text** conversion, audio clips, PDFs, images, and generic attachments wrapped cleanly into `.textbundle` notes.
  * Record voice memos directly into your notes via on-device audio recording and playback.
  * Ingest scans and photos using the document scanner and Windows camera dialogs.
  * Run the companion [`scripts/ingest.py`](scripts/ingest.py) pipeline with **Gemma 4 E2B** to detect and crop hand-drawn artwork bounding boxes (`[ymin, xmin, ymax, xmax]`) from Kindle Scribe or paper journal pages while transcribing handwritten notes into Markdown.
  * In-app PDF reading and side-by-side `SourceOcrCard` reference preview.
* **📁 Android Storage Access Framework (SAF) & Windows Filesystem:** Open and edit standard Markdown directories on device storage or SD cards without proprietary file silos or database lock-in.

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
| **Language & Framework** | Dart `^3.12.2` / Flutter 3.x | Cross-platform UI (Android, Windows Desktop) |
| **State Management** | `flutter_riverpod` (`^2.6.1`) | Reactive state, tab management, and streaming controllers |
| **Android AI Inference** | `flutter_litert_lm` (`^0.3.0`) + `LiteRtLmBridge.kt` | On-device LiteRT-LM (`.litertlm` / `.task`) GPU/NPU/CPU inference |
| **Windows AI Inference** | Local `llama-server.exe` / LM Studio | On-device `.gguf` inference over local loopback (`127.0.0.1`) |
| **Persistence & Indexing** | `sqflite` (`^2.4.6`) / `sqflite_common_ffi` (`^2.4.7`) | Local heading index, hot-exit drafts, metadata tags, chats, and RAG store |
| **Markdown & Formatting** | `flutter_markdown_plus` (`^1.0.12`), `markdown` (`^7.3.0`), `highlight`, `yaml` | Markdown parsing, live split preview, code highlighting, and YAML frontmatter |
| **Publishing & Documents** | `pdf` (`^3.13.1`), `printing` (`^5.15.1`) | Manuscript compiling, PDF rendering, and direct printing |
| **Media, Audio & Archives** | `record` (`^7.2.0`), `audioplayers` (`^6.8.1`), `image` (`^4.13.1`), `archive` (`^4.5.2`) | Voice recording, playback, image pre-processing, and `.textbundle`/`.textpack`/`.zip` archiving |
| **Testing** | `flutter_test`, `flutter_lints` (`^6.0.0`) | 30 unit, widget, and service integration test suites in `test/` |

---

## 🧠 Recommended Models & Hardware Matrix

Because the application is strictly air-gapped, you supply your own model weights. Prompt templates, tool calling, and context window presets (4K–16K) are optimized for Google's **Gemma 4** models:

| Model | Android Format | Windows Format | Minimum RAM | Best Suited For |
| :--- | :--- | :--- | :--- | :--- |
| **Gemma 4 E2B** | `.litertlm` / `.task` | `.gguf` (`Q4_K_M`, ~1.5 GB) | 4 GB | Fast drafting, Board summaries, proofreading, and low-thermal mobile writing |
| **Gemma 4 E4B** | `.litertlm` / `.task` | `.gguf` (`Q4_K_M`, ~2.7 GB) | 6 GB - 8 GB+ | Deep RAG reasoning, multi-turn workspace tools, and long-form outlining |

> 💡 **Performance Guidance:**
> * **Android Devices:** Use `.litertlm` bundles for hardware-accelerated GPU/NPU inference and native multimodal/chat template support (`.gguf` files are no longer used on Android — see [ADR 0001](docs/adr/0001-use-litert-lm-on-android.md)).
> * **Windows Desktop:** Use `.gguf` weights with a local `llama-server.exe` binary (auto-discovered from LM Studio backends or `PATH`) or run LM Studio's local server on port `1234`.
> * **Offline Chat Fallback:** If no model file is loaded, chat provides a deterministic offline rule-based assistant. Board AI auto-summarization requires a loaded local model and never overwrites summaries with heuristic placeholders.

---

## 📲 Setup & Model Sideloading

1. **Install the Application:**
   Download the latest release APK from [Releases](https://github.com/Herdingnomad/QuillPapyrusAI/releases) or build from source.
2. **Download a Compatible Model File:**
   * **Android:** Download a Gemma 4 E2B or E4B `.litertlm` (or `.task`) bundle from Hugging Face / Kaggle and transfer it to your device.
   * **Windows:** Download a Gemma 4 E2B or E4B `.gguf` model (or load one in LM Studio).
3. **Place or Select the Model:**
   On Android, save `.litertlm` files to:
   ```text
   /storage/emulated/0/Documents/QuillPapyrus/models/
   ```
   *(Alternatively, tap **Model Selection** in the AI drawer to pick a `.litertlm` / `.task` file on Android or `.gguf` file on Windows).*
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
  sudo apt install clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev libsqlite3-dev libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev zenity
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

Run the 30 automated test suites with Flutter:

```bash
# Static analysis and linting
flutter analyze

# Run all 30 unit, widget, and service test suites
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
│       ├── AndroidManifest.xml # Air-gapped manifest (0 internet permissions)
│       └── kotlin/.../LiteRtLmBridge.kt # Native LiteRT-LM MethodChannel bridge
├── assets/                     # App icons and 6 bundled variable/literary font families
│   ├── fonts/                  # Newsreader, PlusJakartaSans, JetBrainsMono, CourierPrime, Arimo, Roboto
│   └── icon/                   # App launcher icons
├── docs/
│   └── adr/                    # Architecture Decision Records (including ADR 0001: LiteRT-LM)
├── lib/
│   ├── app.dart                # MaterialApp shell and theme wrapper
│   ├── layout/                 # Adaptive shell (Tri-pane layout & single-pane navigation)
│   ├── main.dart               # Entrypoint, window setup, and database initialization
│   ├── models/                 # 17 domain entities (FileNode, EditorTab, ManuscriptMetadata, etc.)
│   ├── providers/              # 13 Riverpod state providers and controllers
│   ├── services/               # 31 core services (LiteRT-LM/AI, RAG, TextBundle, Corkboard, SAF, PDF, Diff, Tools)
│   ├── theme/                  # Atelier color schemes and typography definitions
│   └── widgets/                # UI components (AI panel, corkboard, dialogs, editor, archive viewer, preview, sidecar)
├── scripts/
│   └── ingest.py               # Python Gemma 4 E2B journal artwork cropper & handwriting OCR worker
├── test/                       # 30 unit, widget, and service integration test suites
├── linux/                      # Linux Desktop GTK3 runner and CMake configuration (Ubuntu / Mint)
├── windows/                    # Windows Desktop C++ runner and CMake configuration
├── design.md                   # System architecture and technical design specification
├── plan.md                     # Implementation roadmap and milestone tracking
├── pubspec.yaml                # Flutter dependencies and asset registrations
└── README.md                   # Project overview and documentation
```

---

## 📐 Specifications & Architecture Decisions

* [Architecture Decision Records Index](docs/adr/README.md)
* [ADR 0001: Use LiteRT-LM for On-Device AI Inference on Android](docs/adr/0001-use-litert-lm-on-android.md)
* [Design & Architecture Specification](design.md)
* [Implementation Plan & Milestone Status](plan.md)
* [Contribution Guidelines](CONTRIBUTING.md)

---

## ❓ Frequently Asked Questions (FAQ)

<details>
<summary><b>Why doesn't the app download models automatically inside the UI?</b></summary>
Quill & Papyrus AI enforces an absolute air-gap guarantee: the release <code>AndroidManifest.xml</code> contains <b>zero network permissions</b>. Requesting network access for model downloads would compromise verifiable privacy. Sideloading models gives you complete transparency and ownership of your files.
</details>

<details>
<summary><b>Why does Android use <code>.litertlm</code> while Windows uses <code>.gguf</code>?</b></summary>
Google's LiteRT-LM runtime provides hardware-accelerated GPU/NPU execution, native Gemma 4 chat templates, and multimodal support on Android using <code>.litertlm</code> bundles, whereas Windows desktop runs local <code>llama-server.exe</code> or LM Studio with standard <code>.gguf</code> weights. See <a href="docs/adr/0001-use-litert-lm-on-android.md">ADR 0001</a> for the full rationale.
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
