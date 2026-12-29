import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:quill_papyrus_ai/services/asset_resolver_service.dart';
import 'package:quill_papyrus_ai/services/frontmatter_service.dart';
import 'package:quill_papyrus_ai/services/indexer_service.dart';
import 'package:quill_papyrus_ai/services/pdf_service.dart';
import 'package:quill_papyrus_ai/services/scene_digest_service.dart';
import 'package:quill_papyrus_ai/services/textbundle_service.dart';

/// Parsed tool invocation emitted by the LLM inside `<tool_call>{...}</tool_call>`.
class ParsedToolCall {
  final String name;
  final Map<String, dynamic> arguments;
  final String rawMatch;

  const ParsedToolCall({
    required this.name,
    required this.arguments,
    required this.rawMatch,
  });
}

/// Surgical in-place edit proposed by `replace_in_note` for interactive Inline Diff review.
class ProposedNoteEdit {
  final String filePath;
  final String fileName;
  final String originalFullText;
  final int start;
  final int end;
  final String replacementText;
  final String actionTitle;

  const ProposedNoteEdit({
    required this.filePath,
    required this.fileName,
    required this.originalFullText,
    required this.start,
    required this.end,
    required this.replacementText,
    required this.actionTitle,
  });
}

/// Callback invoked when `replace_in_note` prepares an inline diff for user Accept/Reject review.
typedef OnProposedNoteEdit = Future<void> Function(ProposedNoteEdit edit);

/// Pending `create_note` or `append_to_note` write action awaiting user approval.
class PendingWriteToolAction {
  final String toolName;
  final String displayPath;
  final String content;

  const PendingWriteToolAction({
    required this.toolName,
    required this.displayPath,
    required this.content,
  });

  bool get isCreate => toolName == 'create_note';
  bool get isAppend => toolName == 'append_to_note';
}

/// Callback invoked before `create_note` or `append_to_note` writes to disk.
/// Returns `true` if the user approves the write, or `false` to cancel.
typedef OnConfirmWriteTool = Future<bool> Function(PendingWriteToolAction action);

/// Callback invoked when `transcribe_audio` or `read_file` transcribes a workspace audio file.
typedef AudioTranscriber = Future<String> Function(File audioFile);

/// Callback invoked when `read_file` encounters a scanned/image-only PDF and rasterizes its pages.
typedef ImageTranscriber = Future<String> Function(List<String> imagePaths, String fileName);

/// Executes the 7 local, air-gapped workspace tools on behalf of the on-device AI:
/// 1. `list_files`
/// 2. `search_notes`
/// 3. `read_file`
/// 4. `find_by_tag`
/// 5. `get_current_datetime`
/// 6. `create_note` (non-destructive: refuses to overwrite existing files)
/// 7. `append_to_note` (non-destructive: appends to existing files)
class WorkspaceToolExecutor {
  final IndexerService _indexer = IndexerService();
  final SceneDigestService _sceneDigestService = SceneDigestService();

  /// Concise tool protocol injected into the system prompt when Workspace Access is enabled.
  static String buildToolInstructions({
    String? scopedFolderName,
    String? activeDocRelPath,
  }) {
    final scopeHint = (scopedFolderName != null && scopedFolderName.isNotEmpty)
        ? 'Scope: "$scopedFolderName".'
        : 'Scope: entire workspace.';
    final activeDocHint = (activeDocRelPath != null && activeDocRelPath.isNotEmpty)
        ? ' Active doc: "$activeDocRelPath" (already in Active Document Context; use path="$activeDocRelPath" for "this note/file").'
        : '';
    return '''Local workspace tools ($scopeHint$activeDocHint Notes may be `.md` or `.textbundle`).
Policy: Default to answering directly in chat. Call read/search tools automatically whenever needed to answer questions about the workspace or date/time (check Active Document Context first). Do NOT call any write tool unless the user explicitly asks to create, save, append, or edit a file. When calling a tool, output ONLY the tool block with no prose before it.

Read/search format: <tool_call>{"name":"TOOL","arguments":{...}}</tool_call>
Example: <tool_call>{"name":"list_files","arguments":{}}</tool_call>
1. list_files: {"folder":"optional"} — list notes, PDFs, and audio files.
2. search_notes: {"query":"keywords","folder":"optional"} — search note text.
3. read_file: {"path":"rel/path"} — read `.md`/`.textbundle`, extract PDF text, or transcribe audio (`.wav`/`.m4a`/`.mp3`/`.aac`).
4. find_by_tag: {"tag":"name_without_hash"} — find notes by tag/topic.
5. get_current_datetime: {} — return current local date and time.
6. analyze_folder: {"folder":"optional","mode":"scenes|duplicates|overview"} — bulk-scan a folder (use mode="scenes" for continuity/similar events across chapters instead of reading files one by one).

Write tools (raw tags, no JSON escaping; only on explicit user request; format lists/tasks with Markdown headings, - bullets, or - [ ] checklists):
7. Create a new note: <create_note path="folder/note.md">Markdown content</create_note>
8. Append to an existing note: <append_to_note path="folder/note.md">Markdown content</append_to_note>
9. Edit an existing section in place: <replace_in_note path="folder/note.md"><find>exact snippet</find><replace>updated text</replace></replace_in_note>''';
  }

  static String _sanitizeToolBody(String raw) {
    return raw
        .replaceAll(
          RegExp(
            r'</?(?:create_note|append_to_note|replace_in_note|tool_call|find|replace)\b[^>]*>',
            caseSensitive: false,
          ),
          '',
        )
        .trim();
  }

  /// Extracts the first valid tool invocation from model output.
  /// Supports:
  /// 1. Non-JSON block tags: `<create_note path="...">...</create_note>` / `<append_to_note path="...">...</append_to_note>` (including unclosed trailing blocks)
  /// 2. Standard `<tool_call>{...}</tool_call>` JSON blocks
  /// 3. Resilient recovery for malformed/truncated `<tool_call>{...` emitted by small on-device models (e.g. missing `</tool_call>`, `"}]` instead of `"}}`, or raw newlines inside `"content"`).
  static ParsedToolCall? extractToolCall(String text) {
    // 0. Non-JSON block format for replace_in_note (<replace_in_note path="..."><find>...</find><replace>...</replace></replace_in_note>)
    final replaceBlockMatch = RegExp(
      r'''<replace_in_note\s+[^>]*path\s*=\s*(?:"([^"]+)"|'([^']+)')[^>]*>\s*<find>([\s\S]*?)(?:</find>\s*)?<replace>([\s\S]*?)(?:</replace>\s*(?:</replace_in_note>)?|$)''',
      caseSensitive: false,
    ).firstMatch(text);
    if (replaceBlockMatch != null) {
      final rawPath = (replaceBlockMatch.group(1) ?? replaceBlockMatch.group(2) ?? '').trim();
      final pathArg = normalizeNotePath(rawPath);
      final findText = replaceBlockMatch.group(3)!.trim();
      final replaceText = _sanitizeToolBody(replaceBlockMatch.group(4)!);
      if (pathArg.isNotEmpty && findText.isNotEmpty) {
        return ParsedToolCall(
          name: 'replace_in_note',
          arguments: {
            'path': pathArg,
            'find': findText,
            'replace': replaceText,
          },
          rawMatch: replaceBlockMatch.group(0)!,
        );
      }
    }

    // 1. Non-JSON block format for create_note / append_to_note (immune to JSON escaping errors)
    final blockMatch = RegExp(
      r'''<(create_note|append_to_note)\s+[^>]*path\s*=\s*(?:"([^"]+)"|'([^']+)')[^>]*>([\s\S]*?)(?:</(?:create_note|append_to_note|replace_in_note|tool_call)>|$)''',
      caseSensitive: false,
    ).firstMatch(text);
    if (blockMatch != null) {
      final toolName = blockMatch.group(1)!.toLowerCase();
      final rawPath = (blockMatch.group(2) ?? blockMatch.group(3) ?? '').trim();
      final pathArg = normalizeNotePath(rawPath);
      final body = _sanitizeToolBody(blockMatch.group(4)!);
      if (pathArg.isNotEmpty && body.isNotEmpty) {
        return ParsedToolCall(
          name: toolName,
          arguments: {'path': pathArg, 'content': body},
          rawMatch: blockMatch.group(0)!,
        );
      }
    }

    // 1b. XML attribute tag format for read/search tools (e.g. `<read_file path="Character Profiles. md">`)
    final simpleTagMatch = RegExp(
      r'<(read_file|list_files|search_notes|find_by_tag|get_current_datetime|analyze_folder)\b([^>]*)/?>(?:[\s\S]*?</\1>)?',
      caseSensitive: false,
    ).firstMatch(text);
    if (simpleTagMatch != null) {
      final toolName = simpleTagMatch.group(1)!.toLowerCase();
      final attrStr = simpleTagMatch.group(2) ?? '';
      final args = <String, dynamic>{};
      for (final attr in RegExp(r'''(\w+)\s*=\s*(?:"([^"]*)"|'([^']*)')''').allMatches(attrStr)) {
        final key = attr.group(1)!.toLowerCase();
        final rawVal = (attr.group(2) ?? attr.group(3) ?? '').trim();
        args[key] = key == 'path' ? normalizeNotePath(rawVal) : rawVal;
      }
      return ParsedToolCall(
        name: toolName,
        arguments: args,
        rawMatch: simpleTagMatch.group(0)!,
      );
    }

    // 2. Closed <tool_call>{...}</tool_call> or unclosed trailing <tool_call>{...
    final closedMatch = RegExp(
      r'<tool_call>\s*(\{[\s\S]*?\})\s*</tool_call>',
      multiLine: true,
    ).firstMatch(text);

    String? rawMatch;
    String? jsonCandidate;
    if (closedMatch != null) {
      rawMatch = closedMatch.group(0)!;
      jsonCandidate = closedMatch.group(1)!.trim();
    } else {
      final openMatch = RegExp(
        r'<tool_call>\s*(\{[\s\S]*)$',
      ).firstMatch(text);
      if (openMatch != null) {
        rawMatch = openMatch.group(0)!;
        jsonCandidate = openMatch.group(1)!.trim();
      }
    }

    if (jsonCandidate == null || rawMatch == null) return null;

    // 2a. Strict JSON decode
    final strict = _decodeToolCallJson(jsonCandidate, rawMatch);
    if (strict != null) return strict;

    // 2b. Attempt lightweight JSON structural repair (e.g. `"}]` -> `"}}`, missing closing braces, raw newlines)
    final repaired = _tryRepairToolCallJson(jsonCandidate);
    if (repaired != null) {
      final decoded = _decodeToolCallJson(repaired, rawMatch);
      if (decoded != null) return decoded;
    }

    // 2c. Targeted fallback extraction for create_note / append_to_note when content has unescaped quotes
    return _extractWriteToolFallback(jsonCandidate, rawMatch);
  }

  static ParsedToolCall? _decodeToolCallJson(String jsonStr, String rawMatch) {
    try {
      final decoded = jsonDecode(jsonStr);
      if (decoded is Map<String, dynamic>) {
        final name = decoded['name']?.toString().trim() ?? '';
        final rawArgs = decoded['arguments'];
        final args = rawArgs is Map
            ? Map<String, dynamic>.from(rawArgs)
            : <String, dynamic>{};
        if (name.isNotEmpty) {
          if (args['path'] is String) {
            args['path'] = normalizeNotePath(args['path'] as String);
          }
          return ParsedToolCall(
            name: name,
            arguments: args,
            rawMatch: rawMatch,
          );
        }
      }
    } catch (_) {}
    return null;
  }

  /// Repairs common small-LLM JSON slips at the end of a `<tool_call>` block.
  static String? _tryRepairToolCallJson(String raw) {
    var s = raw.trim();
    // Strip any accidental trailing closing tag fragment
    s = s.replaceFirst(RegExp(r'</tool_call\s*>?\s*$'), '').trim();
    if (!s.startsWith('{')) return null;

    // Escape literal newlines/tabs inside JSON string literals
    final escapedBuf = StringBuffer();
    bool inString = false;
    bool escaped = false;
    for (int i = 0; i < s.length; i++) {
      final ch = s[i];
      if (escaped) {
        escapedBuf.write(ch);
        escaped = false;
        continue;
      }
      if (ch == r'\') {
        escapedBuf.write(ch);
        if (inString) escaped = true;
        continue;
      }
      if (ch == '"') {
        inString = !inString;
        escapedBuf.write(ch);
        continue;
      }
      if (inString && ch == '\n') {
        escapedBuf.write(r'\n');
        continue;
      }
      if (inString && ch == '\r') {
        continue;
      }
      if (inString && ch == '\t') {
        escapedBuf.write(r'\t');
        continue;
      }
      escapedBuf.write(ch);
    }
    s = escapedBuf.toString();

    // Fix common mismatched closing brackets like `"}]` or `"]` instead of `"}}`,
    // only when there are no open array brackets `[`
    int openBrackets = 0;
    inString = false;
    escaped = false;
    for (int i = 0; i < s.length; i++) {
      final ch = s[i];
      if (escaped) {
        escaped = false;
        continue;
      }
      if (ch == r'\') {
        if (inString) escaped = true;
        continue;
      }
      if (ch == '"') {
        inString = !inString;
      } else if (!inString) {
        if (ch == '[') openBrackets++;
        if (ch == ']') openBrackets--;
      }
    }
    if (openBrackets < 0) {
      if (s.endsWith('"}]')) {
        s = '${s.substring(0, s.length - 1)}}';
      } else if (s.endsWith('"]')) {
        s = '${s.substring(0, s.length - 1)}}}';
      } else if (s.endsWith(']')) {
        s = '${s.substring(0, s.length - 1)}}';
      }
    }

    // Balance unclosed quotes and curly braces
    int openBraces = 0;
    inString = false;
    escaped = false;
    for (int i = 0; i < s.length; i++) {
      final ch = s[i];
      if (escaped) {
        escaped = false;
        continue;
      }
      if (ch == r'\') {
        if (inString) escaped = true;
        continue;
      }
      if (ch == '"') {
        inString = !inString;
      } else if (!inString) {
        if (ch == '{') openBraces++;
        if (ch == '}') openBraces--;
      }
    }
    if (inString) {
      s = '$s"';
    }
    if (openBraces > 0) {
      s = '$s${'}' * openBraces}';
    }
    return s;
  }

  /// Last-resort extractor for `create_note` / `append_to_note` when JSON fails due to
  /// unescaped quotes inside a long markdown `"content"` value.
  static ParsedToolCall? _extractWriteToolFallback(String jsonCandidate, String rawMatch) {
    final nameMatch = RegExp(r'"name"\s*:\s*"(create_note|append_to_note)"').firstMatch(jsonCandidate);
    final pathMatch = RegExp(r'"path"\s*:\s*"([^"]+)"').firstMatch(jsonCandidate);
    final contentKeyMatch = RegExp(r'"content"\s*:\s*"').firstMatch(jsonCandidate);
    if (nameMatch == null || pathMatch == null || contentKeyMatch == null) {
      return null;
    }

    final toolName = nameMatch.group(1)!;
    final pathArg = normalizeNotePath(pathMatch.group(1)!.trim());
    var contentRaw = jsonCandidate.substring(contentKeyMatch.end);
    // Strip common trailing JSON closers (`"}}`, `"}]`, `"}`, `"`)
    contentRaw = contentRaw
        .replaceFirst(RegExp(r'"\s*[\}\]]+\s*(?:</tool_call>)?\s*$'), '')
        .replaceFirst(RegExp(r'"\s*$'), '');

    final unescaped = contentRaw.replaceAllMapped(RegExp(r'\\(.)'), (m) {
      switch (m.group(1)!) {
        case 'n':
          return '\n';
        case 'r':
          return '';
        case 't':
          return '\t';
        case '"':
          return '"';
        case r'\':
          return r'\';
        default:
          return m.group(0)!;
      }
    }).trim();

    if (pathArg.isEmpty || unescaped.isEmpty) return null;
    return ParsedToolCall(
      name: toolName,
      arguments: {'path': pathArg, 'content': unescaped},
      rawMatch: rawMatch,
    );
  }

  /// Normalizes minor LLM filename typos like `"Chapter 1 Panel Outline. md"` -> `"Chapter 1 Panel Outline.md"`.
  static String normalizeNotePath(String pathArg) {
    var cleaned = pathArg.trim().replaceAll(r'\', '/');
    cleaned = cleaned.replaceAllMapped(
      RegExp(r'\.\s+(md|txt|markdown|textbundle)$', caseSensitive: false),
      (m) => '.${m.group(1)!.toLowerCase()}',
    );
    return cleaned;
  }

  /// Returns a clean user-facing relative path for [file] inside [workspaceRoot].
  /// For the primary text file inside a `.textbundle`, returns the `.textbundle` directory's relative path;
  /// for media/assets inside `<bundle>.textbundle/assets/`, preserves the full relative path so assets remain visible.
  static String _displayRelPath(File file, String workspaceRoot) {
    final bundleRoot = TextBundleService.bundleRootForFile(file.path);
    final isBundleAsset = bundleRoot != null &&
        !p.equals(p.dirname(file.path), bundleRoot);
    final targetPath = (bundleRoot != null && !isBundleAsset) ? bundleRoot : file.path;
    return p.relative(targetPath, from: workspaceRoot).replaceAll(r'\', '/');
  }

  /// Returns the user-facing name for [file] (the `.textbundle` folder name for primary text files inside a bundle).
  static String _displayFileName(File file) {
    final bundleRoot = TextBundleService.bundleRootForFile(file.path);
    final isBundleAsset = bundleRoot != null &&
        !p.equals(p.dirname(file.path), bundleRoot);
    return p.basename((bundleRoot != null && !isBundleAsset) ? bundleRoot : file.path);
  }

  /// Returns the parent folder name for indexing [file] (the bundle's parent folder when inside a bundle).
  static String _indexParentFolder(File file) {
    final bundleRoot = TextBundleService.bundleRootForFile(file.path);
    return p.basename(p.dirname(bundleRoot ?? file.path));
  }

  /// Removes any tool-call blocks (closed or unclosed/truncated) from text shown to the user.
  static String stripToolCallBlocks(String text) {
    return text
        .replaceAll(RegExp(r'<tool_call>[\s\S]*?</tool_call>'), '')
        .replaceAll(RegExp(r'<(create_note|append_to_note|replace_in_note)\b[^>]*>[\s\S]*?</\1>', caseSensitive: false), '')
        .replaceAll(
          RegExp(
            r'<(read_file|list_files|search_notes|find_by_tag|get_current_datetime|analyze_folder|transcribe_audio)\b[^>]*/?>(?:[\s\S]*?</\1>)?',
            caseSensitive: false,
          ),
          '',
        )
        .replaceAll(RegExp(r'<tool_call>[\s\S]*$'), '')
        .replaceAll(RegExp(r'<(create_note|append_to_note|replace_in_note)\b[^>]*>[\s\S]*$', caseSensitive: false), '')
        .trim();
  }

  /// Executes a parsed tool call strictly within [workspaceRoot] (and optional [scopedFolderPath]).
  /// Returns `(resultText, didModifyFiles)`.
  Future<({String result, bool didModifyFiles})> execute({
    required ParsedToolCall call,
    String? workspaceRoot,
    String? scopedFolderPath,
    String? activeDocPath,
    SceneSummarizer? sceneSummarizer,
    AudioTranscriber? audioTranscriber,
    ImageTranscriber? imageTranscriber,
    OnProposedNoteEdit? onProposedEdit,
    OnConfirmWriteTool? onConfirmWrite,
    void Function(String filePath, String fileName)? onFileCreated,
    int maxReadChars = 12000,
  }) async {
    switch (call.name) {
      case 'get_current_datetime':
        return (result: _getCurrentDateTime(), didModifyFiles: false);

      case 'list_files':
        final folderArg = call.arguments['folder']?.toString().trim();
        final res = await _listFiles(
          workspaceRoot: workspaceRoot,
          scopedFolderPath: scopedFolderPath,
          folderArg: folderArg,
        );
        return (result: res, didModifyFiles: false);

      case 'search_notes':
        final query = call.arguments['query']?.toString().trim() ?? '';
        final folderArg = call.arguments['folder']?.toString().trim();
        final res = await _searchNotes(
          query: query,
          workspaceRoot: workspaceRoot,
          scopedFolderPath: scopedFolderPath,
          folderArg: folderArg,
        );
        return (result: res, didModifyFiles: false);

      case 'read_file':
        final pathArg = call.arguments['path']?.toString().trim() ?? '';
        final res = await _readFile(
          pathArg: pathArg,
          workspaceRoot: workspaceRoot,
          scopedFolderPath: scopedFolderPath,
          activeDocPath: activeDocPath,
          audioTranscriber: audioTranscriber,
          imageTranscriber: imageTranscriber,
          maxChars: maxReadChars,
        );
        return (result: res, didModifyFiles: false);

      case 'transcribe_audio':
        final pathArg = call.arguments['path']?.toString().trim() ?? '';
        final res = await _transcribeAudio(
          pathArg: pathArg,
          workspaceRoot: workspaceRoot,
          scopedFolderPath: scopedFolderPath,
          audioTranscriber: audioTranscriber,
        );
        return (result: res, didModifyFiles: false);

      case 'find_by_tag':
        final tagArg = call.arguments['tag']?.toString().trim() ?? '';
        final res = await _findByTag(
          tagArg: tagArg,
          workspaceRoot: workspaceRoot,
          scopedFolderPath: scopedFolderPath,
        );
        return (result: res, didModifyFiles: false);

      case 'create_note':
        final pathArg = call.arguments['path']?.toString().trim() ?? '';
        final content = _sanitizeToolBody(call.arguments['content']?.toString() ?? '');
        return await _createNote(
          pathArg: pathArg,
          content: content,
          workspaceRoot: workspaceRoot,
          scopedFolderPath: scopedFolderPath,
          onConfirmWrite: onConfirmWrite,
          onFileCreated: onFileCreated,
        );

      case 'append_to_note':
        final pathArg = call.arguments['path']?.toString().trim() ?? '';
        final content = _sanitizeToolBody(call.arguments['content']?.toString() ?? '');
        return await _appendToNote(
          pathArg: pathArg,
          content: content,
          workspaceRoot: workspaceRoot,
          scopedFolderPath: scopedFolderPath,
          activeDocPath: activeDocPath,
          onConfirmWrite: onConfirmWrite,
        );

      case 'replace_in_note':
        final pathArg = call.arguments['path']?.toString().trim() ?? '';
        final findText = call.arguments['find']?.toString() ?? '';
        final replaceText = call.arguments['replace']?.toString() ?? '';
        return await _replaceInNote(
          pathArg: pathArg,
          findText: findText,
          replaceText: replaceText,
          workspaceRoot: workspaceRoot,
          scopedFolderPath: scopedFolderPath,
          activeDocPath: activeDocPath,
          onProposedEdit: onProposedEdit,
        );

      case 'analyze_folder':
        final folderArg = call.arguments['folder']?.toString().trim();
        final mode = (call.arguments['mode']?.toString().trim().toLowerCase() ?? 'overview');
        final res = await _analyzeFolder(
          workspaceRoot: workspaceRoot,
          scopedFolderPath: scopedFolderPath,
          folderArg: folderArg,
          mode: mode,
          sceneSummarizer: sceneSummarizer,
        );
        return (result: res, didModifyFiles: false);

      default:
        return (
          result: 'Error: Unknown tool "${call.name}".',
          didModifyFiles: false,
        );
    }
  }

  String _getCurrentDateTime() {
    final now = DateTime.now();
    const weekdays = [
      'Monday',
      'Tuesday',
      'Wednesday',
      'Thursday',
      'Friday',
      'Saturday',
      'Sunday',
    ];
    final dateStr =
        '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    final timeStr =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
    return 'Date: $dateStr (${weekdays[now.weekday - 1]}), Local Time: $timeStr';
  }

  Directory? _resolveSearchRoot({
    String? workspaceRoot,
    String? scopedFolderPath,
    String? folderArg,
  }) {
    if (workspaceRoot == null || workspaceRoot.isEmpty) return null;
    final rootDir = Directory(workspaceRoot);
    if (!rootDir.existsSync()) return null;

    if (folderArg != null && folderArg.isNotEmpty) {
      final candidate = _safeJoin(workspaceRoot, folderArg);
      if (candidate != null && Directory(candidate).existsSync()) {
        return Directory(candidate);
      }
      // Also try matching a subfolder by basename
      final found = _findSubdirectoryByName(rootDir, folderArg);
      if (found != null) return found;
    }

    if (scopedFolderPath != null &&
        scopedFolderPath.isNotEmpty &&
        Directory(scopedFolderPath).existsSync()) {
      return Directory(scopedFolderPath);
    }

    return rootDir;
  }

  Directory? _findSubdirectoryByName(Directory root, String folderName) {
    final targetLower = folderName.toLowerCase();
    try {
      for (final entity in root.listSync(recursive: true, followLinks: false)) {
        if (entity is Directory) {
          final base = p.basename(entity.path);
          if (base.startsWith('.') || base.toLowerCase() == 'models') continue;
          if (base.toLowerCase() == targetLower) return entity;
        }
      }
    } catch (_) {}
    return null;
  }

  List<File> _collectMarkdownFiles(
    Directory dir, {
    bool includePdf = false,
    bool includeAudio = false,
  }) {
    final files = <File>[];
    try {
      void walk(Directory current) {
        if (TextBundleService.isTextBundlePath(current.path)) {
          final mdFile = TextBundleService.findMarkdownFileSync(current.path);
          if (mdFile != null) {
            files.add(mdFile);
          }
          if (includeAudio) {
            final assetsDir = Directory(p.join(current.path, 'assets'));
            if (assetsDir.existsSync()) {
              for (final asset in assetsDir.listSync(followLinks: false)) {
                if (asset is File && AssetResolverService.isAudio(asset.path)) {
                  files.add(asset);
                }
              }
            }
          }
          return;
        }
        for (final entity in current.listSync(followLinks: false)) {
          final name = p.basename(entity.path);
          final lower = name.toLowerCase();
          if (name.startsWith('.') || lower == 'models') continue;
          if (entity is Directory) {
            if (TextBundleService.isTextBundlePath(entity.path)) {
              final mdFile = TextBundleService.findMarkdownFileSync(entity.path);
              if (mdFile != null) {
                files.add(mdFile);
              }
              if (includeAudio) {
                final assetsDir = Directory(p.join(entity.path, 'assets'));
                if (assetsDir.existsSync()) {
                  for (final asset in assetsDir.listSync(followLinks: false)) {
                    if (asset is File && AssetResolverService.isAudio(asset.path)) {
                      files.add(asset);
                    }
                  }
                }
              }
            } else {
              walk(entity);
            }
          } else if (entity is File &&
              (lower.endsWith('.md') ||
                  lower.endsWith('.markdown') ||
                  lower.endsWith('.txt') ||
                  (includePdf && lower.endsWith('.pdf')) ||
                  (includeAudio && AssetResolverService.isAudio(entity.path)))) {
            files.add(entity);
          }
        }
      }

      walk(dir);
    } catch (_) {}
    files.sort((a, b) => a.path.toLowerCase().compareTo(b.path.toLowerCase()));
    return files;
  }

  Future<String> _listFiles({
    String? workspaceRoot,
    String? scopedFolderPath,
    String? folderArg,
  }) async {
    final baseDir = _resolveSearchRoot(
      workspaceRoot: workspaceRoot,
      scopedFolderPath: scopedFolderPath,
      folderArg: folderArg,
    );
    if (baseDir == null || workspaceRoot == null) {
      return 'No workspace folder is currently open.';
    }

    final files = _collectMarkdownFiles(baseDir, includePdf: true, includeAudio: true);
    if (files.isEmpty) {
      return 'No markdown, text, PDF, or audio files found in ${p.basename(baseDir.path)}.';
    }

    final buf = StringBuffer();
    buf.writeln('Found ${files.length} file(s):');
    for (final f in files.take(200)) {
      final rel = _displayRelPath(f, workspaceRoot);
      buf.writeln('- $rel');
    }
    if (files.length > 200) {
      buf.writeln('...and ${files.length - 200} more files.');
    }
    return buf.toString().trim();
  }

  Future<String> _searchNotes({
    required String query,
    String? workspaceRoot,
    String? scopedFolderPath,
    String? folderArg,
  }) async {
    if (query.isEmpty) return 'Error: query parameter is required.';
    if (workspaceRoot == null || workspaceRoot.isEmpty) {
      return 'No workspace folder is currently open.';
    }

    final baseDir = _resolveSearchRoot(
      workspaceRoot: workspaceRoot,
      scopedFolderPath: scopedFolderPath,
      folderArg: folderArg,
    );
    if (baseDir == null) return 'Folder not found.';

    // 1. Try SQLite FTS5 index first
    final matches = <String>[];
    final seenFiles = <String>{};
    try {
      final parentFilter = baseDir.path == workspaceRoot
          ? null
          : p.relative(baseDir.path, from: workspaceRoot).replaceAll(r'\', '/');
      final cleanQuery = query.replaceAll(RegExp(r'[^\p{L}\p{N}\s]', unicode: true), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
      if (cleanQuery.isNotEmpty) {
        final indexed = await _indexer.search(cleanQuery, parentFolder: parentFilter);
        for (final item in indexed.take(10)) {
          final rel = p.isWithin(workspaceRoot, item.fileUri)
              ? _displayRelPath(File(item.fileUri), workspaceRoot)
              : item.fileName;
          seenFiles.add(rel.toLowerCase());
          final snippet = item.snippet.length > 350
              ? '${item.snippet.substring(0, 350)}...'
              : item.snippet;
          matches.add('[$rel — ${item.headingContext}]\n$snippet');
        }
      }
    } catch (_) {}

    // 2. Fallback / supplement with direct scan so newly created or unindexed files are always found
    if (matches.length < 8) {
      final terms = query
          .toLowerCase()
          .split(RegExp(r'\s+'))
          .where((t) => t.length >= 2)
          .toList();
      final files = _collectMarkdownFiles(baseDir);
      for (final file in files) {
        if (matches.length >= 10) break;
        final rel = _displayRelPath(file, workspaceRoot);
        if (seenFiles.contains(rel.toLowerCase())) continue;
        try {
          final content = await file.readAsString();
          final lowerContent = content.toLowerCase();
          final lowerName = rel.toLowerCase();
          final hit = terms.isEmpty
              ? lowerContent.contains(query.toLowerCase())
              : terms.any((t) => lowerContent.contains(t) || lowerName.contains(t));
          if (hit) {
            seenFiles.add(rel.toLowerCase());
            final idx = terms.isNotEmpty
                ? lowerContent.indexOf(terms.firstWhere((t) => lowerContent.contains(t), orElse: () => ''))
                : lowerContent.indexOf(query.toLowerCase());
            final start = idx > 80 ? idx - 80 : 0;
            final end = (start + 360).clamp(0, content.length);
            final snippet = content.substring(start, end).trim();
            matches.add('[$rel]\n$snippet');
          }
        } catch (_) {}
      }
    }

    if (matches.isEmpty) {
      return 'No notes matched "$query".';
    }
    return 'Search results for "$query" (${matches.length}):\n\n${matches.join('\n\n')}';
  }

  Future<String> _readFile({
    required String pathArg,
    String? workspaceRoot,
    String? scopedFolderPath,
    String? activeDocPath,
    AudioTranscriber? audioTranscriber,
    ImageTranscriber? imageTranscriber,
    int maxChars = 12000,
  }) async {
    if (pathArg.isEmpty) return 'Error: path parameter is required.';
    if (workspaceRoot == null || workspaceRoot.isEmpty) {
      return 'No workspace folder is currently open.';
    }

    final file = _resolveExistingFile(
      pathArg: pathArg,
      workspaceRoot: workspaceRoot,
      scopedFolderPath: scopedFolderPath,
      activeDocPath: activeDocPath,
      includePdf: true,
      includeAudio: true,
    );
    if (file == null) {
      return 'File not found: "$pathArg". Call list_files to see exact file paths.';
    }

    try {
      final rel = _displayRelPath(file, workspaceRoot);
      if (AssetResolverService.isAudio(file.path)) {
        return await _transcribeResolvedAudioFile(
          file: file,
          relPath: rel,
          audioTranscriber: audioTranscriber,
        );
      }

      if (file.path.toLowerCase().endsWith('.pdf')) {
        final pdfRes = await PdfService.instance.preparePdfForAi(
          file.path,
          maxChars: maxChars,
          maxVisionPages: 4,
        );
        try {
          if (!pdfRes.usedVisionFallback && pdfRes.text.trim().isNotEmpty) {
            return '=== $rel (PDF text) ===\n${pdfRes.text}';
          }
          if (pdfRes.usedVisionFallback &&
              pdfRes.fallbackImagePaths.isNotEmpty &&
              imageTranscriber != null) {
            final transcribed = (await imageTranscriber(pdfRes.fallbackImagePaths, rel)).trim();
            if (transcribed.isNotEmpty) {
              if (transcribed.length > maxChars) {
                return '=== $rel (Scanned PDF — Vision OCR, showing first $maxChars of ${transcribed.length} chars) ===\n'
                    '${transcribed.substring(0, maxChars)}\n...[truncated to fit context window]';
              }
              return '=== $rel (Scanned PDF — Vision OCR) ===\n$transcribed';
            }
          }
        } finally {
          for (final tmpPath in pdfRes.fallbackImagePaths) {
            try {
              final f = File(tmpPath);
              if (await f.exists()) await f.delete();
            } catch (_) {}
          }
        }
        return '=== $rel (PDF) ===\nNo selectable text layer was found in this PDF (it may be a scanned or image-only document). Ensure a vision-capable model (Gemma 4 E2B/E4B) is loaded or attach the PDF directly in AI Chat.';
      }

      final content = await file.readAsString();
      if (content.length > maxChars) {
        return '=== $rel (showing first $maxChars of ${content.length} chars) ===\n'
            '${content.substring(0, maxChars)}\n...[truncated to fit context window]';
      }
      return '=== $rel ===\n$content';
    } catch (e) {
      return 'Error reading "$pathArg": $e';
    }
  }

  Future<String> _transcribeAudio({
    required String pathArg,
    String? workspaceRoot,
    String? scopedFolderPath,
    AudioTranscriber? audioTranscriber,
  }) async {
    if (pathArg.isEmpty) return 'Error: path parameter is required.';
    if (workspaceRoot == null || workspaceRoot.isEmpty) {
      return 'No workspace folder is currently open.';
    }

    final file = _resolveExistingFile(
      pathArg: pathArg,
      workspaceRoot: workspaceRoot,
      scopedFolderPath: scopedFolderPath,
      includeAudio: true,
    );
    if (file == null) {
      return 'Audio file not found: "$pathArg". Call list_files to see available voice memos in Assets/VoiceNotes/.';
    }
    if (!AssetResolverService.isAudio(file.path)) {
      return 'File "$pathArg" is not a supported audio file.';
    }

    final rel = _displayRelPath(file, workspaceRoot);
    return await _transcribeResolvedAudioFile(
      file: file,
      relPath: rel,
      audioTranscriber: audioTranscriber,
    );
  }

  Future<String> _transcribeResolvedAudioFile({
    required File file,
    required String relPath,
    AudioTranscriber? audioTranscriber,
  }) async {
    if (audioTranscriber == null) {
      return '=== $relPath (Audio) ===\nAudio transcription is unavailable in this context. Tap Transcribe on the voice memo card or load a multimodal Gemma 4 model in AI Settings.';
    }
    try {
      final transcript = await audioTranscriber(file);
      return '=== $relPath (Audio Transcription) ===\n$transcript';
    } catch (e) {
      return 'Error transcribing "$relPath": $e';
    }
  }

  Future<String> _findByTag({
    required String tagArg,
    String? workspaceRoot,
    String? scopedFolderPath,
  }) async {
    final cleanTag = tagArg.replaceFirst(RegExp(r'^#'), '').trim().toLowerCase();
    if (cleanTag.isEmpty) return 'Error: tag parameter is required.';
    final baseDir = _resolveSearchRoot(
      workspaceRoot: workspaceRoot,
      scopedFolderPath: scopedFolderPath,
    );
    if (baseDir == null || workspaceRoot == null) {
      return 'No workspace folder is currently open.';
    }

    final files = _collectMarkdownFiles(baseDir);
    final results = <String>[];
    final inlineRegex = RegExp(r'(^|\s)#' + RegExp.escape(cleanTag) + r'\b', caseSensitive: false);

    for (final file in files) {
      if (results.length >= 25) break;
      try {
        final content = await file.readAsString();
        final fm = FrontMatterService.parse(content);
        final fmTags = [
          ...?fm?.tags.map((t) => t.toLowerCase()),
          ...?fm?.topics.map((t) => t.toLowerCase()),
        ];
        final hasTag = fmTags.contains(cleanTag) || inlineRegex.hasMatch(content);
        if (hasTag) {
          final rel = _displayRelPath(file, workspaceRoot);
          final title = fm?.title != null && fm!.title!.isNotEmpty ? ' (${fm.title})' : '';
          results.add('- $rel$title');
        }
      } catch (_) {}
    }

    if (results.isEmpty) {
      return 'No notes found with tag "#$cleanTag".';
    }
    return 'Notes tagged #$cleanTag (${results.length}):\n${results.join('\n')}';
  }

  Future<({String result, bool didModifyFiles})> _createNote({
    required String pathArg,
    required String content,
    String? workspaceRoot,
    String? scopedFolderPath,
    OnConfirmWriteTool? onConfirmWrite,
    void Function(String filePath, String fileName)? onFileCreated,
  }) async {
    if (pathArg.isEmpty) {
      return (result: 'Error: path parameter is required.', didModifyFiles: false);
    }
    if (content.trim().isEmpty) {
      return (result: 'Error: Cannot create an empty note — content is empty.', didModifyFiles: false);
    }
    if (workspaceRoot == null || workspaceRoot.isEmpty) {
      return (result: 'No workspace folder is currently open.', didModifyFiles: false);
    }

    var normalizedRel = normalizeNotePath(pathArg).replaceFirst(RegExp(r'^/+'), '');
    final lowerNorm = normalizedRel.toLowerCase();
    final isBundleTarget = lowerNorm.endsWith('.textbundle');
    if (!isBundleTarget &&
        !lowerNorm.endsWith('.md') &&
        !lowerNorm.endsWith('.markdown') &&
        !lowerNorm.endsWith('.txt')) {
      normalizedRel = '$normalizedRel.md';
    }

    // If a scoped folder is active and user gave a bare filename, create inside scoped folder
    final baseDir = (!normalizedRel.contains('/') &&
            scopedFolderPath != null &&
            scopedFolderPath.isNotEmpty)
        ? scopedFolderPath
        : workspaceRoot;

    final fullPath = _safeJoin(baseDir, normalizedRel, confineTo: workspaceRoot);
    if (fullPath == null) {
      return (result: 'Error: Invalid path outside workspace.', didModifyFiles: false);
    }

    if (isBundleTarget) {
      final bundleDir = Directory(fullPath);
      final targetRel = p.relative(bundleDir.path, from: workspaceRoot).replaceAll(r'\', '/');
      if (await bundleDir.exists()) {
        return (
          result: 'Error: "$targetRel" already exists. Use append_to_note or replace_in_note to update it without overwriting.',
          didModifyFiles: false,
        );
      }
      if (onConfirmWrite != null) {
        final approved = await onConfirmWrite(
          PendingWriteToolAction(
            toolName: 'create_note',
            displayPath: targetRel,
            content: content,
          ),
        );
        if (!approved) {
          return (
            result: 'User declined to create "$targetRel". Answer the user directly in chat without writing any file.',
            didModifyFiles: false,
          );
        }
      }
      try {
        await bundleDir.parent.create(recursive: true);
        final mdFile = await TextBundleService.createTextBundle(
          parentDir: bundleDir.parent.path,
          title: p.basename(bundleDir.path),
          initialContent: content,
        );
        final rel = _displayRelPath(mdFile, workspaceRoot);
        final displayName = _displayFileName(mdFile);
        try {
          await _indexer.indexFile(mdFile.path, displayName, _indexParentFolder(mdFile), content);
        } catch (_) {}
        onFileCreated?.call(mdFile.path, displayName);
        return (result: 'Created new TextBundle note: $rel (${content.length} chars).', didModifyFiles: true);
      } catch (e) {
        return (result: 'Error creating TextBundle note: $e', didModifyFiles: false);
      }
    }

    final file = File(fullPath);
    final targetRel = p.relative(file.path, from: workspaceRoot).replaceAll(r'\', '/');
    if (await file.exists()) {
      return (
        result: 'Error: "$targetRel" already exists. Use append_to_note to add to it without overwriting.',
        didModifyFiles: false,
      );
    }

    if (onConfirmWrite != null) {
      final approved = await onConfirmWrite(
        PendingWriteToolAction(
          toolName: 'create_note',
          displayPath: targetRel,
          content: content,
        ),
      );
      if (!approved) {
        return (
          result: 'User declined to create "$targetRel". Answer the user directly in chat without writing any file.',
          didModifyFiles: false,
        );
      }
    }

    try {
      await file.parent.create(recursive: true);
      await file.writeAsString(content);
      final rel = targetRel;
      try {
        final parentFolder = p.basename(file.parent.path);
        await _indexer.indexFile(file.path, p.basename(file.path), parentFolder, content);
      } catch (_) {}
      onFileCreated?.call(file.path, p.basename(file.path));
      return (result: 'Created new note: $rel (${content.length} chars).', didModifyFiles: true);
    } catch (e) {
      return (result: 'Error creating note: $e', didModifyFiles: false);
    }
  }

  Future<({String result, bool didModifyFiles})> _appendToNote({
    required String pathArg,
    required String content,
    String? workspaceRoot,
    String? scopedFolderPath,
    String? activeDocPath,
    OnConfirmWriteTool? onConfirmWrite,
  }) async {
    if (pathArg.isEmpty || content.trim().isEmpty) {
      return (
        result: 'Error: path and non-empty content parameters are required.',
        didModifyFiles: false,
      );
    }
    if (workspaceRoot == null || workspaceRoot.isEmpty) {
      return (result: 'No workspace folder is currently open.', didModifyFiles: false);
    }

    final file = _resolveExistingFile(
      pathArg: pathArg,
      workspaceRoot: workspaceRoot,
      scopedFolderPath: scopedFolderPath,
      activeDocPath: activeDocPath,
    );
    if (file == null) {
      return (
        result: 'Error: File "$pathArg" not found. Use create_note to create a new file.',
        didModifyFiles: false,
      );
    }

    final rel = _displayRelPath(file, workspaceRoot);
    if (onConfirmWrite != null) {
      final approved = await onConfirmWrite(
        PendingWriteToolAction(
          toolName: 'append_to_note',
          displayPath: rel,
          content: content.trim(),
        ),
      );
      if (!approved) {
        return (
          result: 'User declined to append to "$rel". Answer the user directly in chat without modifying any file.',
          didModifyFiles: false,
        );
      }
    }

    try {
      final existing = await file.readAsString();
      final separator = existing.isEmpty
          ? ''
          : (existing.endsWith('\n\n') ? '' : (existing.endsWith('\n') ? '\n' : '\n\n'));
      final updated = '$existing$separator${content.trim()}\n';
      await file.writeAsString(updated);
      try {
        await _indexer.indexFile(file.path, _displayFileName(file), _indexParentFolder(file), updated);
      } catch (_) {}
      return (result: 'Appended to $rel successfully.', didModifyFiles: true);
    } catch (e) {
      return (result: 'Error appending to note: $e', didModifyFiles: false);
    }
  }

  Future<({String result, bool didModifyFiles})> _replaceInNote({
    required String pathArg,
    required String findText,
    required String replaceText,
    String? workspaceRoot,
    String? scopedFolderPath,
    String? activeDocPath,
    OnProposedNoteEdit? onProposedEdit,
  }) async {
    if (pathArg.isEmpty || findText.trim().isEmpty) {
      return (
        result: 'Error: path and non-empty find text are required for replace_in_note.',
        didModifyFiles: false,
      );
    }
    if (workspaceRoot == null || workspaceRoot.isEmpty) {
      return (result: 'No workspace folder is currently open.', didModifyFiles: false);
    }

    var file = _resolveExistingFile(
      pathArg: pathArg,
      workspaceRoot: workspaceRoot,
      scopedFolderPath: scopedFolderPath,
      activeDocPath: activeDocPath,
    );
    if (file == null &&
        activeDocPath != null &&
        activeDocPath.isNotEmpty &&
        File(activeDocPath).existsSync()) {
      // If the LLM hallucinated a path while trying to edit the currently open note,
      // check whether the <find> snippet exists in the active document.
      try {
        final activeText = await File(activeDocPath).readAsString();
        if (_findTargetSpan(activeText, findText) != null) {
          file = File(activeDocPath);
        }
      } catch (_) {}
    }
    if (file == null) {
      return (
        result: 'Error: File "$pathArg" not found.',
        didModifyFiles: false,
      );
    }

    try {
      final existing = await file.readAsString();
      final span = _findTargetSpan(existing, findText);
      final displayName = _displayFileName(file);
      if (span == null) {
        return (
          result:
              'Error: Could not find the exact <find> snippet in "$displayName". Call read_file first and copy an exact line or paragraph.',
          didModifyFiles: false,
        );
      }

      final rel = _displayRelPath(file, workspaceRoot);
      if (onProposedEdit != null) {
        await onProposedEdit(
          ProposedNoteEdit(
            filePath: file.path,
            fileName: displayName,
            originalFullText: existing,
            start: span.start,
            end: span.end,
            replacementText: replaceText,
            actionTitle: 'AI Section Edit ($displayName)',
          ),
        );
        return (
          result:
              'Opened Inline Diff review for "$rel" so the user can inspect the highlighted changes and tap Accept or Reject.',
          didModifyFiles: false,
        );
      }

      // Headless fallback when no interactive diff UI is attached
      final updated = existing.replaceRange(span.start, span.end, replaceText);
      await file.writeAsString(updated);
      try {
        await _indexer.indexFile(file.path, displayName, _indexParentFolder(file), updated);
      } catch (_) {}
      return (result: 'Updated "$rel" successfully.', didModifyFiles: true);
    } catch (e) {
      return (result: 'Error editing note: $e', didModifyFiles: false);
    }
  }

  /// Finds [needle] inside [haystack], tolerating CRLF vs LF and non-breaking spaces (`\u00A0`).
  static ({int start, int end})? _findTargetSpan(String haystack, String needle) {
    final exactIdx = haystack.indexOf(needle);
    if (exactIdx != -1) {
      return (start: exactIdx, end: exactIdx + needle.length);
    }

    final trimmed = needle.trim();
    if (trimmed.isEmpty) return null;
    final trimmedIdx = haystack.indexOf(trimmed);
    if (trimmedIdx != -1) {
      return (start: trimmedIdx, end: trimmedIdx + trimmed.length);
    }

    // Flexible whitespace/NBSP match so `\u00A0` or `\r\n` differences don't break section edits
    final tokens = trimmed
        .split(RegExp(r'[\s\u00A0]+'))
        .where((t) => t.isNotEmpty)
        .map(RegExp.escape)
        .toList();
    if (tokens.isEmpty) return null;
    final pattern = RegExp(tokens.join(r'[\s\u00A0]+'));
    final match = pattern.firstMatch(haystack);
    if (match != null) {
      return (start: match.start, end: match.end);
    }
    return null;
  }

  static bool _isActiveDocPlaceholder(String normalizedPath) {
    final lower = normalizedPath.toLowerCase().trim();
    const placeholders = {
      'note.md',
      'folder/note.md',
      'text.md',
      'text.markdown',
      'current',
      'current.md',
      'current_note',
      'current_note.md',
      'current_document',
      'current_document.md',
      'current_file',
      'current_file.md',
      'active',
      'active.md',
      'active_note',
      'active_note.md',
      'active_document',
      'active_document.md',
      'this_note',
      'this_note.md',
      'this_document',
      'this_document.md',
      'this_file',
      'this_file.md',
      'document.md',
      'file.md',
    };
    return placeholders.contains(lower);
  }

  /// If [normalizedPath] points to a file inside a `.textbundle/` (e.g. `MyNote.textbundle/text.md`),
  /// returns the `.textbundle` relative path (`MyNote.textbundle`), otherwise `null`.
  static String? _stripInnerBundleFile(String normalizedPath) {
    final match = RegExp(
      r'^(.*?\.textbundle)/[^/]+$',
      caseSensitive: false,
    ).firstMatch(normalizedPath);
    return match?.group(1);
  }

  File? _resolveExistingFile({
    required String pathArg,
    required String workspaceRoot,
    String? scopedFolderPath,
    String? activeDocPath,
    bool includePdf = false,
    bool includeAudio = false,
  }) {
    var cleaned = normalizeNotePath(pathArg)
        .replaceFirst(RegExp(r'^/+'), '')
        .replaceFirst(RegExp(r'/+$'), '');

    // 0. Resolve generic active-document placeholders (including bare `text.markdown`/`text.md`)
    //    or direct matches against the active document's bundle/file name directly to activeDocPath.
    if (activeDocPath != null &&
        activeDocPath.isNotEmpty &&
        File(activeDocPath).existsSync()) {
      if (_isActiveDocPlaceholder(cleaned)) {
        return File(activeDocPath);
      }
      // Only shortcut by bare filename/stem when pathArg has no directory prefix,
      // so explicit paths like "Book2/Chapter 1.md" resolve to Book2 instead of hijacking Book1.
      final cleanedInnerBundle = _stripInnerBundleFile(cleaned);
      final effectiveCleaned = cleanedInnerBundle ?? cleaned;
      if (!effectiveCleaned.contains('/')) {
        final activeBundleRoot = TextBundleService.bundleRootForFile(activeDocPath);
        final activeDisplayName = p.basename(activeBundleRoot ?? activeDocPath).toLowerCase();
        final activeStem = activeDisplayName
            .replaceFirst(RegExp(r'\.(textbundle|md|markdown|txt)$'), '');
        final cleanedTargetName = p.basename(effectiveCleaned).toLowerCase();
        final cleanedStem = cleanedTargetName
            .replaceFirst(RegExp(r'\.(textbundle|md|markdown|txt)$'), '');
        if (cleanedTargetName == activeDisplayName ||
            (activeStem.isNotEmpty && cleanedStem == activeStem)) {
          return File(activeDocPath);
        }
      }
    }

    // 1. Direct relative path from scoped folder or workspace root
    final innerBundleRel = _stripInnerBundleFile(cleaned);
    final lowerCleaned = cleaned.toLowerCase();
    final withoutMdExt = (lowerCleaned.endsWith('.md') || lowerCleaned.endsWith('.markdown'))
        ? cleaned.replaceFirst(RegExp(r'\.(md|markdown)$', caseSensitive: false), '')
        : null;
    final candidates = <String?>[
      if (scopedFolderPath != null && scopedFolderPath.isNotEmpty) ...[
        _safeJoin(scopedFolderPath, cleaned, confineTo: workspaceRoot),
        if (innerBundleRel != null)
          _safeJoin(scopedFolderPath, innerBundleRel, confineTo: workspaceRoot),
        if (withoutMdExt != null)
          _safeJoin(scopedFolderPath, '$withoutMdExt.textbundle', confineTo: workspaceRoot),
        if (!lowerCleaned.endsWith('.textbundle') && !lowerCleaned.endsWith('.md') && !lowerCleaned.endsWith('.markdown') && !lowerCleaned.endsWith('.pdf')) ...[
          _safeJoin(scopedFolderPath, '$cleaned.textbundle', confineTo: workspaceRoot),
          _safeJoin(scopedFolderPath, '$cleaned.md', confineTo: workspaceRoot),
          _safeJoin(scopedFolderPath, '$cleaned.markdown', confineTo: workspaceRoot),
        ],
      ],
      _safeJoin(workspaceRoot, cleaned, confineTo: workspaceRoot),
      if (innerBundleRel != null)
        _safeJoin(workspaceRoot, innerBundleRel, confineTo: workspaceRoot),
      if (withoutMdExt != null)
        _safeJoin(workspaceRoot, '$withoutMdExt.textbundle', confineTo: workspaceRoot),
      if (includeAudio)
        _safeJoin(workspaceRoot, p.join('Assets', 'VoiceNotes', p.basename(cleaned)), confineTo: workspaceRoot),
      if (!lowerCleaned.endsWith('.textbundle') && !lowerCleaned.endsWith('.md') && !lowerCleaned.endsWith('.markdown') && !lowerCleaned.endsWith('.pdf')) ...[
        _safeJoin(workspaceRoot, '$cleaned.textbundle', confineTo: workspaceRoot),
        _safeJoin(workspaceRoot, '$cleaned.md', confineTo: workspaceRoot),
        _safeJoin(workspaceRoot, '$cleaned.markdown', confineTo: workspaceRoot),
      ],
      if (includePdf && !lowerCleaned.endsWith('.pdf') && !lowerCleaned.endsWith('.md') && !lowerCleaned.endsWith('.markdown') && !lowerCleaned.endsWith('.textbundle'))
        _safeJoin(workspaceRoot, '$cleaned.pdf', confineTo: workspaceRoot),
    ];
    for (final c in candidates) {
      if (c != null) {
        if (File(c).existsSync()) {
          return File(c);
        }
        if (TextBundleService.isTextBundlePath(c) && Directory(c).existsSync()) {
          final mdFile = TextBundleService.findMarkdownFileSync(c);
          if (mdFile != null) return mdFile;
        }
      }
    }

    // 2. Basename match inside scoped folder, then workspace root (handles .md, .textbundle, .pdf, and audio)
    final effectiveForBase = innerBundleRel ?? cleaned;
    final targetLower = p.basename(effectiveForBase).toLowerCase();
    final targetNoExt = targetLower.replaceFirst(RegExp(r'\.(md|markdown|txt|textbundle)$'), '');
    final targetWithMd = targetLower.endsWith('.md') ? targetLower : '$targetNoExt.md';
    final targetWithBundle = targetLower.endsWith('.textbundle') ? targetLower : '$targetNoExt.textbundle';
    final targetWithPdf = targetLower.endsWith('.pdf') ? targetLower : '$targetLower.pdf';
    final searchDirs = [
      if (scopedFolderPath != null && scopedFolderPath.isNotEmpty && Directory(scopedFolderPath).existsSync())
        Directory(scopedFolderPath),
      Directory(workspaceRoot),
    ];
    for (final dir in searchDirs) {
      for (final f in _collectMarkdownFiles(dir, includePdf: includePdf, includeAudio: includeAudio)) {
        final base = _displayFileName(f).toLowerCase();
        final rawBase = p.basename(f.path).toLowerCase();
        if (base == targetLower ||
            base == targetWithMd ||
            base == targetWithBundle ||
            rawBase == targetLower ||
            (includePdf && base == targetWithPdf)) {
          return f;
        }
      }
    }

    // 3. Singular/plural & punctuation-insensitive fallback (e.g. "Character Profile.md" -> "Character Profiles.md")
    String stem(String name) => name
        .toLowerCase()
        .replaceFirst(RegExp(r'\.(md|txt|markdown|textbundle|pdf|wav|m4a|mp3|aac|ogg|flac)$'), '')
        .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
        .trim();
    final targetStem = stem(targetLower);
    if (targetStem.length >= 3) {
      final fuzzyMatches = <File>[];
      for (final dir in searchDirs) {
        for (final f in _collectMarkdownFiles(dir, includePdf: includePdf, includeAudio: includeAudio)) {
          final fStem = stem(_displayFileName(f));
          if (fStem == targetStem ||
              fStem == '${targetStem}s' ||
              '${fStem}s' == targetStem) {
            if (!fuzzyMatches.any((m) => m.path == f.path)) {
              fuzzyMatches.add(f);
            }
          }
        }
        if (fuzzyMatches.length == 1) {
          return fuzzyMatches.first;
        }
      }
    }
    return null;
  }

  /// Scans ALL markdown files in a folder at once (pure Dart, zero KV-cache overhead)
  /// to produce either a complete folder overview or a cross-file duplicate scene/passage report.
  Future<String> _analyzeFolder({
    String? workspaceRoot,
    String? scopedFolderPath,
    String? folderArg,
    required String mode,
    SceneSummarizer? sceneSummarizer,
  }) async {
    final baseDir = _resolveSearchRoot(
      workspaceRoot: workspaceRoot,
      scopedFolderPath: scopedFolderPath,
      folderArg: folderArg,
    );
    if (baseDir == null || workspaceRoot == null) {
      return 'No workspace folder is currently open.';
    }

    final files = _collectMarkdownFiles(baseDir);
    if (files.isEmpty) {
      return 'No markdown files found in ${p.basename(baseDir.path)}.';
    }

    if (mode == 'scenes') {
      final digest = await _sceneDigestService.buildFolderSceneDigest(
        files: files,
        workspaceRoot: workspaceRoot,
        folderName: p.basename(baseDir.path),
        summarizer: sceneSummarizer,
      );
      return '${digest.report}\n\n[Scene digest: ${digest.cachedCount} cached, ${digest.generatedCount} freshly summarized. Compare the scenes above to identify any similar or repeated events across different files.]';
    }

    if (mode == 'duplicates') {
      return _findDuplicatePassages(files, workspaceRoot, p.basename(baseDir.path));
    }

    // Default: compact overview of every file in the folder
    final buf = StringBuffer();
    buf.writeln('Folder "${p.basename(baseDir.path)}" overview (${files.length} files):');
    for (final file in files) {
      try {
        final raw = await file.readAsString();
        final body = FrontMatterService.stripFrontMatter(raw).trim();
        final rel = _displayRelPath(file, workspaceRoot);
        final words = body.isEmpty ? 0 : body.split(RegExp(r'\s+')).length;
        final headings = RegExp(r'^#{1,3}\s+(.+)$', multiLine: true)
            .allMatches(body)
            .map((m) => m.group(1)!.trim())
            .take(3)
            .join(' | ');
        final firstLine = body
            .split('\n')
            .map((l) => l.trim())
            .firstWhere((l) => l.isNotEmpty && !l.startsWith('#'), orElse: () => '');
        final preview = firstLine.length > 90 ? '${firstLine.substring(0, 90)}...' : firstLine;
        buf.writeln(
          '- $rel ($words words)${headings.isNotEmpty ? " [$headings]" : ""}${preview.isNotEmpty ? " — $preview" : ""}',
        );
      } catch (_) {}
    }
    return buf.toString().trim();
  }

  /// Detects duplicate or heavily overlapping passages/scenes across all files in [files]
  /// using 4-word shingle Jaccard similarity on paragraph blocks.
  Future<String> _findDuplicatePassages(
    List<File> files,
    String workspaceRoot,
    String folderName,
  ) async {
    final List<({String relPath, String text, Set<String> shingles})> blocks = [];

    for (final file in files) {
      try {
        final raw = await file.readAsString();
        final body = FrontMatterService.stripFrontMatter(raw).trim();
        if (body.isEmpty) continue;
        final rel = _displayRelPath(file, workspaceRoot);

        // Split into paragraph/scene chunks of meaningful length (>= 20 words)
        final paragraphs = body
            .split(RegExp(r'\r?\n\s*\r?\n'))
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty)
            .toList();

        for (final para in paragraphs) {
          final words = para
              .toLowerCase()
              .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
              .split(RegExp(r'\s+'))
              .where((w) => w.length >= 2)
              .toList();
          if (words.length < 18) continue;

          final shingles = <String>{};
          for (int i = 0; i <= words.length - 4; i++) {
            shingles.add('${words[i]} ${words[i + 1]} ${words[i + 2]} ${words[i + 3]}');
          }
          if (shingles.isNotEmpty) {
            blocks.add((relPath: rel, text: para, shingles: shingles));
          }
        }
      } catch (_) {}
    }

    final List<({String fileA, String fileB, double score, String excerpt})> hits = [];
    final seenPairs = <String>{};

    for (int i = 0; i < blocks.length; i++) {
      for (int j = i + 1; j < blocks.length; j++) {
        final a = blocks[i];
        final b = blocks[j];
        if (a.relPath == b.relPath) continue;

        final inter = a.shingles.intersection(b.shingles).length;
        if (inter < 4) continue;
        final union = a.shingles.length + b.shingles.length - inter;
        if (union <= 0) continue;
        final jaccard = inter / union;

        if (jaccard >= 0.25) {
          final pairKey = '${a.relPath}|${b.relPath}|${a.text.substring(0, a.text.length < 40 ? a.text.length : 40)}';
          if (seenPairs.add(pairKey)) {
            final excerpt = a.text.length > 140 ? '${a.text.substring(0, 140)}...' : a.text;
            hits.add((fileA: a.relPath, fileB: b.relPath, score: jaccard, excerpt: excerpt));
          }
        }
      }
    }

    hits.sort((a, b) => b.score.compareTo(a.score));

    if (hits.isEmpty) {
      return 'Scanned all ${files.length} files in "$folderName" (${blocks.length} paragraphs). No duplicate or heavily overlapping passages were detected across different files.';
    }

    final buf = StringBuffer();
    buf.writeln(
      'Scanned all ${files.length} files in "$folderName". Found ${hits.length} overlapping/duplicate passage(s):',
    );
    for (final h in hits.take(15)) {
      final pct = (h.score * 100).round();
      buf.writeln('- ${h.fileA} <-> ${h.fileB} ($pct% overlap): "${h.excerpt}"');
    }
    if (hits.length > 15) {
      buf.writeln('...and ${hits.length - 15} more matches.');
    }
    return buf.toString().trim();
  }

  /// Safely joins [relative] onto [base], ensuring the canonical result stays inside [confineTo ?? base].
  String? _safeJoin(String base, String relative, {String? confineTo}) {
    try {
      final boundary = p.canonicalize(confineTo ?? base);
      final resolved = p.canonicalize(p.join(base, relative));
      if (resolved == boundary || p.isWithin(boundary, resolved)) {
        return resolved;
      }
    } catch (_) {}
    return null;
  }
}
