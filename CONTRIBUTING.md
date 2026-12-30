# Contributing to Quill & Papyrus AI

Thank you for your interest in contributing to **Quill & Papyrus AI**! We welcome contributions ranging from bug fixes and documentation to new editor tools and AI model runtimes.

---

## Core Guiding Principles

1. **Local-First & Privacy-Respecting (ADR-0003):**
   Quill & Papyrus AI sends no telemetry and requires no accounts. Core features must work fully offline. Network access is allowed only for features the user configures or starts (for example a LAN, localhost or Tailscale OpenAI-compatible model server). Never send document content, prompts or API keys anywhere the user did not choose.
2. **Local AI Independence:**
   Inference runs on hardware you control: LiteRT-LM (`.litertlm` / `.task`) on Android, and a local `llama-server` (`.gguf`) or a user-supplied OpenAI-compatible endpoint (LM Studio, Ollama, LAN, Tailscale) on Windows and Linux. A deterministic offline fallback must keep working when no model is loaded.
3. **Respect System Resources:**
   Mobile hardware has strict RAM, thermals, and battery constraints. AI pipelines should properly manage controller lifecycles and avoid memory leaks.

---

## Getting Started

### Prerequisites
* [Flutter SDK](https://docs.flutter.dev/get-started/install) (3.12+ / stable channel)
* [Android SDK](https://developer.android.com/studio) (API level 34+) and NDK
* Java 17

### Development Setup

1. **Clone the repository:**
   ```bash
   git clone https://github.com/Herdingnomad/QuillPapyrusAI.git
   cd QuillPapyrusAI
   ```

2. **Install dependencies:**
   ```bash
   flutter pub get
   ```

3. **Verify analyzer passes:**
   ```bash
   flutter analyze
   ```

4. **Run on an Android device or emulator:**
   ```bash
   flutter run
   ```
   > **Note:** For testing on-device LLM inference with GPU acceleration (LiteRT-LM), a physical Android device with at least 6 GB RAM is recommended.

---

## Architecture Overview

```
lib/
├── models/         # Data structures (Chat, Message, DocumentNode, AiModelConfig)
├── providers/      # Riverpod state notifiers (Workspace, Editor, AI)
├── services/       # Core business & native services
│   ├── ai_service.dart          # LiteRT-LM (Android) / llama-server & OpenAI-compatible (desktop) inference
│   ├── rag_service.dart         # Heading-aware document context extraction
│   ├── indexer_service.dart     # SQLite full-text search & workspace indexing
│   ├── saf_storage_service.dart # Android Storage Access Framework bridge
│   ├── diff_service.dart        # Diff calculation for AI suggestions
│   └── frontmatter_service.dart # YAML frontmatter parser
└── widgets/        # UI layer
    ├── ai/         # AI Co-pilot drawer, chat bubbles, model selector
    ├── editor/     # Markdown source editor & preview widgets
    └── file_tree/  # Workspace sidebar tree & folder browser
```

---

## Submitting Pull Requests

1. **Fork the repository** and create your branch from `main`:
   ```bash
   git checkout -b feature/your-feature-name
   ```
2. **Ensure clean formatting and analysis:**
   ```bash
   dart format .
   flutter analyze
   ```
3. **Commit your changes** using clear, conventional commit messages:
   ```bash
   git commit -m "feat: add table formatting shortcut to markdown toolbar"
   ```
4. **Push to your fork** and submit a Pull Request to `main`.

---

## License

By contributing to Quill & Papyrus AI, you agree that your contributions will be licensed under the project's [MIT License](LICENSE).
