import 'dart:io';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:quill_papyrus_ai/models/workspace_state.dart';
import 'package:quill_papyrus_ai/providers/editor_provider.dart';
import 'package:quill_papyrus_ai/providers/workspace_provider.dart';
import 'package:quill_papyrus_ai/services/saf_storage_service.dart';
import 'package:quill_papyrus_ai/services/textbundle_service.dart';
import 'package:quill_papyrus_ai/services/widget_service.dart';

class QuickNoteService {
  final Ref _ref;
  final SafStorageService _storage;
  final WidgetService _widgetService;

  QuickNoteService(this._ref, this._storage, this._widgetService);

  /// Resolves the workspace root path, ensuring default workspace is loaded if not set
  Future<String> _ensureWorkspaceRoot() async {
    var wsState = _ref.read(workspaceProvider);
    if (wsState.rootUri == null || wsState.status == WorkspaceStatus.initial) {
      await _ref.read(workspaceProvider.notifier).loadDefaultWorkspace();
      wsState = _ref.read(workspaceProvider);
    }
    final root = wsState.rootUri ?? await _storage.getDefaultWorkspacePath();
    await _widgetService.updateWorkspaceRoot(root);
    return root;
  }

  static final Set<String> _reservedWindowsNames = {
    'CON', 'PRN', 'AUX', 'NUL',
    'COM1', 'COM2', 'COM3', 'COM4', 'COM5', 'COM6', 'COM7', 'COM8', 'COM9',
    'LPT1', 'LPT2', 'LPT3', 'LPT4', 'LPT5', 'LPT6', 'LPT7', 'LPT8', 'LPT9',
  };

  /// Sanitizes a user- or AI-provided note title into a cross-platform safe filename stem (no `.md`).
  static String sanitizeFileName(String title) {
    var safe = title
        .replaceAll(RegExp(r'\.(md|markdown|txt)$', caseSensitive: false), '')
        .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    // Windows forbids filenames ending with trailing dots or spaces
    safe = safe.replaceAll(RegExp(r'[\s.]+$'), '').trim();
    if (safe.length > 60) {
      final cut = safe.substring(0, 60);
      final lastSpace = cut.lastIndexOf(' ');
      safe = (lastSpace >= 20 ? cut.substring(0, lastSpace) : cut).trim();
    }
    if (safe.isEmpty) return '';
    if (_reservedWindowsNames.contains(safe.toUpperCase())) {
      safe = '${safe}_Note';
    }
    return safe;
  }

  static String _formatYamlScalar(String value) {
    if (RegExp(r'''[:#\[\]{},&*!?|>'"%@`]|^\s|\s$''').hasMatch(value)) {
      final escaped = value.replaceAll('\\', '\\\\').replaceAll('"', '\\"');
      return '"$escaped"';
    }
    return value;
  }

  /// Creates a quick note in the `QuickNotes/` folder.
  /// When [customTitle] is supplied (e.g., AI-generated from a voice transcription),
  /// the filename and YAML title are derived from it with automatic collision handling.
  Future<String?> createQuickNote({
    String? initialText,
    String? customTitle,
    List<String> tags = const ['quicknote', 'inbox'],
  }) async {
    try {
      final root = await _ensureWorkspaceRoot();
      final quickNotesDir = Directory(p.join(root, 'QuickNotes'));
      if (!await quickNotesDir.exists()) {
        await quickNotesDir.create(recursive: true);
      }

      final now = DateTime.now();
      final dateStr = '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
      final timeStr = '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
      final fileTimestamp = '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}_${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}${now.second.toString().padLeft(2, '0')}';

      final sanitizedTitle = customTitle != null ? sanitizeFileName(customTitle) : '';
      String baseName;
      String displayTitle;
      if (sanitizedTitle.isNotEmpty) {
        baseName = sanitizedTitle;
        displayTitle = sanitizedTitle;
      } else {
        baseName = 'Note_$fileTimestamp';
        displayTitle = 'Quick Note - $dateStr $timeStr';
      }

      String fileName = '$baseName.md';
      String filePath = p.join(quickNotesDir.path, fileName);
      int suffix = 2;
      while (await File(filePath).exists()) {
        fileName = '$baseName $suffix.md';
        filePath = p.join(quickNotesDir.path, fileName);
        suffix++;
      }

      final cleanTags = tags.isEmpty ? const ['quicknote', 'inbox'] : tags;
      final tagsList = cleanTags.join(', ');

      final frontmatter = '''---
title: ${_formatYamlScalar(displayTitle)}
tags: [$tagsList]
date: $dateStr $timeStr
---

${initialText ?? ''}''';

      await _storage.writeFile(filePath, frontmatter);
      await _ref.read(workspaceProvider.notifier).refreshWorkspace();
      await _ref.read(editorProvider.notifier).openFile(filePath, fileName);

      // Update Android Widget preview
      await _widgetService.updateWidgetData(
        title: sanitizedTitle.isNotEmpty ? sanitizedTitle : 'Quick Note ($timeStr)',
        snippet: initialText?.trim().isNotEmpty == true
            ? WidgetService.extractCleanSnippet(initialText!)
            : 'Draft created at $timeStr',
        filePath: filePath,
      );

      return filePath;
    } catch (_) {
      return null;
    }
  }

  /// Ensures standard Vault directories exist (/Daily-Logs, /Assets/Sketches, etc.)
  Future<Map<String, String>> ensureVaultDirectories() async {
    final root = await _ensureWorkspaceRoot();
    final dirs = {
      'dailyLogs': p.join(root, 'Daily-Logs'),
      'quickNotes': p.join(root, 'QuickNotes'),
      'sketches': p.join(root, 'Assets', 'Sketches'),
      'voiceNotes': p.join(root, 'Assets', 'VoiceNotes'),
      'rawExports': p.join(root, 'Assets', 'Raw-Exports'),
      'inboxDropzone': p.join(root, 'Inbox-Dropzone'),
    };

    for (final dirPath in dirs.values) {
      final dir = Directory(dirPath);
      if (!await dir.exists()) {
        try {
          await dir.create(recursive: true);
        } catch (_) {}
      }
    }

    return dirs;
  }

  /// Opens or creates today's Daily note in `Daily-Logs/MM-DD-YY.md` (or `Daily/` for backward compat)
  Future<String?> openOrCreateDailyNote({bool includeDefaultNativeSection = true}) async {
    try {
      final root = await _ensureWorkspaceRoot();

      // Check for an established legacy Daily/ folder before ensureVaultDirectories creates Daily-Logs/
      final legacyDailyDir = Directory(p.join(root, 'Daily'));
      final defaultDailyLogsDir = Directory(p.join(root, 'Daily-Logs'));
      final useLegacyDaily = !await defaultDailyLogsDir.exists() && await legacyDailyDir.exists();

      await ensureVaultDirectories();
      final String dailyFolder = useLegacyDaily ? legacyDailyDir.path : defaultDailyLogsDir.path;

      final now = DateTime.now();
      final monthStr = now.month.toString().padLeft(2, '0');
      final dayStr = now.day.toString().padLeft(2, '0');
      final yearShort = (now.year % 100).toString().padLeft(2, '0');
      final isoDate = '${now.year}-$monthStr-$dayStr';
      
      // Look for either MM-DD-YY.md or YYYY-MM-DD.md
      final mmddyyName = '$monthStr-$dayStr-$yearShort.md';
      final isoName = '$isoDate.md';
      
      String targetPath = p.join(dailyFolder, mmddyyName);
      String targetFileName = mmddyyName;

      if (await File(p.join(dailyFolder, isoName)).exists()) {
        targetPath = p.join(dailyFolder, isoName);
        targetFileName = isoName;
      }

      final file = File(targetPath);
      if (!await file.exists()) {
        const monthNames = [
          'January', 'February', 'March', 'April', 'May', 'June',
          'July', 'August', 'September', 'October', 'November', 'December'
        ];
        final readableDate = '${monthNames[now.month - 1]} ${now.day}, ${now.year}';
        final initialTime = _formatTime(now);

        final content = includeDefaultNativeSection
            ? '''---
date: $isoDate
sources: [native]
tags: [daily, journal]
---

# Daily Scratchpad — $readableDate

## $initialTime - Native Entry

'''
            : '''---
date: $isoDate
sources: [native]
tags: [daily, journal]
---

# Daily Log — $readableDate
''';
        await _storage.writeFile(targetPath, content);
      }

      await _ref.read(workspaceProvider.notifier).refreshWorkspace();
      await _ref.read(editorProvider.notifier).openFile(targetPath, targetFileName);

      await _widgetService.updateWidgetData(
        title: 'Daily Note ($isoDate)',
        snippet: 'Today\'s active daily log',
        filePath: targetPath,
      );

      return targetPath;
    } catch (_) {
      return null;
    }
  }

  /// Appends an entry block to today's daily log (or creates it if needed)
  Future<String?> appendEntryToDailyNote({
    required String sectionTitle,
    required String content,
    String? sourceTag,
  }) async {
    try {
      final dailyPath = await openOrCreateDailyNote(includeDefaultNativeSection: false);
      if (dailyPath == null) return null;

      final file = File(dailyPath);
      if (!await file.exists()) return null;

      // Preserve any unsaved edits if today's Daily Note is already open in the editor
      final editorState = _ref.read(editorProvider);
      final openTab = editorState.tabs.where((t) => p.equals(t.uri, dailyPath)).firstOrNull;
      var currentText = openTab != null ? openTab.content : await file.readAsString();

      // Update sources frontmatter if sourceTag provided
      if (sourceTag != null && sourceTag.isNotEmpty) {
        final escapedTag = RegExp.escape(sourceTag);
        if (!currentText.contains(RegExp('sources:.*\\b$escapedTag\\b', caseSensitive: false))) {
          currentText = currentText.replaceFirstMapped(
            RegExp(r'(sources:\s*\[(.*?)\])', multiLine: true),
            (m) {
              final existing = m.group(2)?.trim() ?? '';
              final updated = existing.isEmpty ? sourceTag : '$existing, $sourceTag';
              return 'sources: [$updated]';
            },
          );
        }
      }

      final now = DateTime.now();
      final timeStr = _formatTime(now);
      final blockHeader = '## $timeStr - $sectionTitle';

      final separator = currentText.endsWith('\n\n')
          ? ''
          : currentText.endsWith('\n')
              ? '\n'
              : '\n\n';

      final newBlock = '''$blockHeader
$content
''';

      final updatedContent = '$currentText$separator$newBlock';
      await _storage.writeFile(dailyPath, updatedContent);
      await _ref.read(editorProvider.notifier).reloadCurrentTab();
      await _ref.read(workspaceProvider.notifier).refreshWorkspace();

      return dailyPath;
    } catch (_) {
      return null;
    }
  }

  static String _formatTime(DateTime dt) {
    final hour = dt.hour == 0 ? 12 : (dt.hour > 12 ? dt.hour - 12 : dt.hour);
    final minute = dt.minute.toString().padLeft(2, '0');
    final ampm = dt.hour >= 12 ? 'PM' : 'AM';
    return '${hour.toString().padLeft(2, '0')}:$minute $ampm';
  }

  /// Opens a specific file or `.textbundle` path passed from the Android widget or QuickCaptureActivity
  Future<bool> openFileFromUriPath(String filePath) async {
    try {
      final trimmed = filePath.trim();
      if (trimmed.isEmpty) return false;
      await _ensureWorkspaceRoot();
      final isFile = await File(trimmed).exists();
      final isBundleDir =
          TextBundleService.isTextBundlePath(trimmed) && await Directory(trimmed).exists();
      if (!isFile && !isBundleDir) return false;

      await _ref.read(workspaceProvider.notifier).refreshWorkspace();
      await _ref.read(editorProvider.notifier).openFile(trimmed, p.basename(trimmed));
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Dispatches actions received from AppWidget or Android App Shortcuts
  Future<void> handleActionUri(String uriStr) async {
    final uri = Uri.tryParse(uriStr);
    if (uri == null) return;

    if (uri.scheme == 'quillpapyrus') {
      final host = uri.host.toLowerCase();
      final path = uri.path.toLowerCase();

      if (host == 'open-file' || path == '/open-file') {
        final targetPath = uri.queryParameters['path'];
        if (targetPath != null && targetPath.isNotEmpty) {
          await openFileFromUriPath(targetPath);
        }
      } else if (host == 'quick-note' || path == '/quick-note') {
        await createQuickNote();
      } else if (host == 'daily-note' || path == '/daily-note') {
        await openOrCreateDailyNote();
      } else if (host == 'voice-note' || path == '/voice-note') {
        await openOrCreateDailyNote(includeDefaultNativeSection: false);
      }
      // 'open' simply brings the app to the foreground without creating a new note
    }
  }
}

final quickNoteServiceProvider = Provider<QuickNoteService>((ref) {
  return QuickNoteService(
    ref,
    ref.read(safStorageServiceProvider),
    ref.read(widgetServiceProvider),
  );
});
