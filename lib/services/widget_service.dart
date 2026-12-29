import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:quill_papyrus_ai/models/app_theme_data.dart';

class WidgetService {
  static const MethodChannel _channel = MethodChannel('com.jessiejensen.quill_papyrus_ai/widget');

  final StreamController<String> _actionController = StreamController<String>.broadcast();
  Stream<String> get actionStream => _actionController.stream;

  WidgetService() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onActionReceived') {
        final action = call.arguments as String?;
        if (action != null && action.isNotEmpty) {
          _actionController.add(action);
        }
      }
    });
  }

  /// Strips YAML frontmatter and common Markdown syntax to produce a clean,
  /// glanceable plain-text snippet for the Android home screen widget.
  static String extractCleanSnippet(String content, {int maxLength = 120}) {
    var text = content.replaceAll('\r\n', '\n').trimLeft();

    // Strip leading YAML frontmatter block (--- ... ---)
    if (text.startsWith('---')) {
      final match = RegExp(r'^---[ \t]*\n[\s\S]*?\n---[ \t]*(?:\n|$)').firstMatch(text);
      if (match != null) {
        text = text.substring(match.end);
      }
    }

    final cleanedLines = <String>[];
    for (final rawLine in text.split('\n')) {
      var line = rawLine.trim();
      if (line.isEmpty) continue;
      // Skip horizontal rules
      if (RegExp(r'^[-*_]{3,}$').hasMatch(line)) continue;

      // Strip leading heading markers, blockquotes, checkboxes, and list bullets
      line = line.replaceFirst(RegExp(r'^#{1,6}\s+'), '');
      line = line.replaceFirst(RegExp(r'^>\s*'), '');
      line = line.replaceFirst(RegExp(r'^[-*+]\s+\[[ xX]\]\s*'), '');
      line = line.replaceFirst(RegExp(r'^[-*+]\s+'), '');
      line = line.replaceFirst(RegExp(r'^\d+\.\s+'), '');

      // Simplify markdown links [label](url) -> label and wikilinks [[target|alias]] -> alias/target
      line = line.replaceAllMapped(RegExp(r'!\[([^\]]*)\]\([^)]+\)'), (m) => m.group(1) ?? '');
      line = line.replaceAllMapped(RegExp(r'\[([^\]]+)\]\([^)]+\)'), (m) => m.group(1) ?? '');
      line = line.replaceAllMapped(RegExp(r'\[\[([^\]|]+)\|([^\]]+)\]\]'), (m) => m.group(2) ?? '');
      line = line.replaceAllMapped(RegExp(r'\[\[([^\]]+)\]\]'), (m) => m.group(1) ?? '');

      // Strip inline emphasis/code backticks
      line = line.replaceAll(RegExp(r'[*_`~]+'), '').trim();
      if (line.isNotEmpty) {
        cleanedLines.add(line);
        if (cleanedLines.length >= 2) break;
      }
    }

    if (cleanedLines.isEmpty) {
      return 'Empty note';
    }

    final joined = cleanedLines.join(' · ');
    if (joined.length <= maxLength) return joined;
    return '${joined.substring(0, maxLength - 3).trimRight()}...';
  }

  /// Checks if the app was launched via a widget action or deep-link
  Future<String?> getInitialAction() async {
    try {
      final String? action = await _channel.invokeMethod<String>('getInitialAction');
      return action;
    } catch (_) {
      return null;
    }
  }

  /// Updates the Android home screen widget with the latest note title, excerpt, and optional file path
  Future<void> updateWidgetData({
    required String title,
    required String snippet,
    String? filePath,
  }) async {
    try {
      await _channel.invokeMethod('updateWidgetData', {
        'title': title,
        'snippet': snippet,
        'filePath': ?filePath,
      });
    } catch (_) {
      // Ignore if platform not supported
    }
  }

  /// Syncs the active Atelier theme palette to the Android home screen widget and quick-capture dialog
  Future<void> updateWidgetTheme(AppThemeData theme) async {
    try {
      final onAccent = theme.accent.computeLuminance() > 0.45
          ? theme.bgHard
          : theme.fg;
      await _channel.invokeMethod('updateWidgetTheme', {
        'bg': theme.bgHard.toARGB32(),
        'surface': theme.bg1.toARGB32(),
        'fg': theme.fg.toARGB32(),
        'fgMuted': theme.fgMuted.toARGB32(),
        'accent': theme.accent.toARGB32(),
        'accentSecondary': theme.accentSecondary.toARGB32(),
        'onAccent': onAccent.toARGB32(),
      });
    } catch (_) {
      // Ignore if platform not supported
    }
  }

  /// Persists the active workspace root path so QuickCaptureActivity and notifications write to the same directory
  Future<void> updateWorkspaceRoot(String path) async {
    try {
      await _channel.invokeMethod('updateWorkspaceRoot', {'root': path});
    } catch (_) {}
  }

  /// Displays or refreshes the persistent quick note notification with inline RemoteInput field
  Future<void> showQuickNoteNotification() async {
    try {
      await _channel.invokeMethod('showQuickNoteNotification');
    } catch (_) {}
  }

  /// Dismisses the persistent quick note notification
  Future<void> cancelQuickNoteNotification() async {
    try {
      await _channel.invokeMethod('cancelQuickNoteNotification');
    } catch (_) {}
  }

  void dispose() {
    _channel.setMethodCallHandler(null);
    _actionController.close();
  }
}

final widgetServiceProvider = Provider<WidgetService>((ref) {
  final service = WidgetService();
  ref.onDispose(service.dispose);
  return service;
});
