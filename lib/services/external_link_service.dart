import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:quill_papyrus_ai/theme/app_typography.dart';
import 'package:quill_papyrus_ai/theme/gruvbox_theme.dart';
import 'package:url_launcher/url_launcher.dart';

/// Represents a web hyperlink detected at a cursor or selection offset in Markdown text.
class DetectedWebLink {
  final Uri uri;
  final String displayLabel;
  final int start;
  final int end;

  const DetectedWebLink({
    required this.uri,
    required this.displayLabel,
    required this.start,
    required this.end,
  });

  String get urlString => uri.toString();
  String get hostLabel => uri.host;
}

/// Validates, detects, confirms, and launches external `http://` / `https://` web URLs
/// in the device's default web browser (ADR-0003: user-initiated external action only).
class ExternalLinkService {
  ExternalLinkService._();

  /// Injectable launcher hook for automated unit and widget tests.
  @visibleForTesting
  static Future<bool> Function(Uri uri)? launcherOverride;

  static final RegExp _inlineLinkRegex = RegExp(r'\[([^\]]+)\]\(([^)\n]+)\)');
  static final RegExp _autoLinkRegex = RegExp(r'<((?:https?://|www\.)[^>\s]+)>', caseSensitive: false);
  static final RegExp _refLinkRegex = RegExp(r'\[([^\]]+)\]\[([^\]]*)\]');
  static final RegExp _refDefRegex = RegExp(
    r'^\s*\[([^\]]+)\]:\s*<?([^\s>]+)>?',
    multiLine: true,
  );
  static final RegExp _bareUrlRegex = RegExp(
    r'(?:https?://|www\.)[^\s<>\]"' "'" r']+',
    caseSensitive: false,
  );

  /// Parses [raw] into a validated `http` or `https` [Uri], or returns `null`
  /// for local paths, anchors, or disallowed schemes (`javascript:`, `file:`, `data:`, etc.).
  static Uri? parseWebUrl(String raw) {
    var candidate = raw.trim();
    if (candidate.isEmpty) return null;

    if (candidate.startsWith('<') && candidate.endsWith('>') && candidate.length > 2) {
      candidate = candidate.substring(1, candidate.length - 1).trim();
    }
    if (candidate.isEmpty || candidate.contains(RegExp(r'\s'))) {
      return null;
    }

    final lower = candidate.toLowerCase();
    if (lower.startsWith('www.')) {
      candidate = 'https://$candidate';
    } else if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
      return null;
    }

    final uri = Uri.tryParse(candidate);
    if (uri == null) return null;
    if (uri.scheme != 'http' && uri.scheme != 'https') return null;
    if (uri.host.isEmpty || uri.host.startsWith('.') || uri.host.endsWith('.')) {
      return null;
    }
    return uri;
  }

  /// Cleans optional `<...>` brackets and `"title"` / `'title'` suffixes from a
  /// Markdown link destination before validating as a web URL.
  static Uri? _parseMarkdownDestination(String rawDest) {
    var cleaned = rawDest.trim();
    if (cleaned.isEmpty) return null;

    if (cleaned.startsWith('<')) {
      final closeIdx = cleaned.indexOf('>');
      if (closeIdx > 1) {
        cleaned = cleaned.substring(1, closeIdx).trim();
      }
    } else {
      final spaceIdx = cleaned.indexOf(RegExp(r'\s'));
      if (spaceIdx > 0) {
        cleaned = cleaned.substring(0, spaceIdx);
      }
    }
    return parseWebUrl(cleaned);
  }

  /// Trims trailing sentence punctuation from a bare URL while preserving balanced
  /// parentheses (for example Wikipedia URLs like `.../Flutter_(software)`).
  static String _trimBareUrlTrailingPunctuation(String raw) {
    var url = raw;
    while (url.isNotEmpty) {
      final last = url[url.length - 1];
      if (last == '.' ||
          last == ',' ||
          last == ';' ||
          last == ':' ||
          last == '!' ||
          last == '?' ||
          last == '"' ||
          last == "'") {
        url = url.substring(0, url.length - 1);
        continue;
      }
      if (last == ')') {
        final opens = '('.allMatches(url).length;
        final closes = ')'.allMatches(url).length;
        if (closes > opens) {
          url = url.substring(0, url.length - 1);
          continue;
        }
      }
      break;
    }
    return url;
  }

  /// Finds an external web hyperlink at [offset] inside [text].
  ///
  /// Supports:
  /// - Inline Markdown links: `[label](https://example.com)`
  /// - Autolinks: `<https://example.com>`
  /// - Reference links: `[label][id]` paired with `[id]: https://example.com`
  /// - Bare web URLs: `https://example.com`, `http://...`, `www.example.com`
  static DetectedWebLink? findWebLinkAtOffset(String text, int offset) {
    if (text.isEmpty || offset < 0 || offset > text.length) return null;

    final clamped = offset.clamp(0, text.length);
    final lineStart = clamped == 0
        ? 0
        : (text.lastIndexOf('\n', clamped - 1) + 1);
    final nextNewline = text.indexOf('\n', clamped);
    final lineEnd = nextNewline == -1 ? text.length : nextNewline;
    final line = text.substring(lineStart, lineEnd);
    final localOffset = clamped - lineStart;

    // 1. Inline Markdown link: [label](url) (ignore image embeds ![alt](url))
    for (final m in _inlineLinkRegex.allMatches(line)) {
      if (localOffset < m.start || localOffset > m.end) continue;
      if (m.start > 0 && line[m.start - 1] == '!') continue;
      final label = m.group(1)!.trim();
      final uri = _parseMarkdownDestination(m.group(2)!);
      if (uri != null) {
        return DetectedWebLink(
          uri: uri,
          displayLabel: label.isNotEmpty ? label : uri.host,
          start: lineStart + m.start,
          end: lineStart + m.end,
        );
      }
    }

    // 2. Autolink: <https://...>
    for (final m in _autoLinkRegex.allMatches(line)) {
      if (localOffset < m.start || localOffset > m.end) continue;
      final uri = parseWebUrl(m.group(1)!);
      if (uri != null) {
        return DetectedWebLink(
          uri: uri,
          displayLabel: uri.host,
          start: lineStart + m.start,
          end: lineStart + m.end,
        );
      }
    }

    // 3. Reference-style link: [label][ref]
    for (final m in _refLinkRegex.allMatches(line)) {
      if (localOffset < m.start || localOffset > m.end) continue;
      if (m.start > 0 && line[m.start - 1] == '!') continue;
      final label = m.group(1)!.trim();
      final rawRef = m.group(2)!.trim();
      final refKey = (rawRef.isEmpty ? label : rawRef).toLowerCase();
      final resolvedUri = _resolveReferenceDefinition(text, refKey);
      if (resolvedUri != null) {
        return DetectedWebLink(
          uri: resolvedUri,
          displayLabel: label.isNotEmpty ? label : resolvedUri.host,
          start: lineStart + m.start,
          end: lineStart + m.end,
        );
      }
    }

    // 4. Bare web URL: https://..., http://..., www....
    for (final m in _bareUrlRegex.allMatches(line)) {
      final rawMatch = m.group(0)!;
      final trimmed = _trimBareUrlTrailingPunctuation(rawMatch);
      if (trimmed.isEmpty) continue;
      final matchEnd = m.start + trimmed.length;
      if (localOffset < m.start || localOffset > matchEnd) continue;
      final uri = parseWebUrl(trimmed);
      if (uri != null) {
        return DetectedWebLink(
          uri: uri,
          displayLabel: uri.host,
          start: lineStart + m.start,
          end: lineStart + matchEnd,
        );
      }
    }

    return null;
  }

  static Uri? _resolveReferenceDefinition(String fullText, String refKey) {
    for (final m in _refDefRegex.allMatches(fullText)) {
      final id = m.group(1)?.trim().toLowerCase();
      if (id == refKey) {
        final dest = m.group(2);
        if (dest != null) {
          return parseWebUrl(dest);
        }
      }
    }
    return null;
  }

  /// Displays a confirmation dialog showing the destination host and full URL,
  /// then launches the device's default web browser if the user confirms.
  ///
  /// Returns `true` if the URL was confirmed and launched, `false` otherwise.
  static Future<bool> confirmAndOpenUrl(
    BuildContext context,
    String rawUrl, {
    String? linkLabel,
  }) async {
    final uri = parseWebUrl(rawUrl);
    if (uri == null || !context.mounted) return false;

    final cleanLabel = linkLabel?.trim();
    final showDistinctLabel = cleanLabel != null &&
        cleanLabel.isNotEmpty &&
        cleanLabel != uri.toString() &&
        cleanLabel != uri.host;

    final shouldOpen = await showDialog<bool>(
      context: context,
      barrierColor: Colors.black54,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: GruvboxColors.bg1,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: GruvboxColors.bg3, width: 1.0),
        ),
        titlePadding: const EdgeInsets.fromLTRB(18, 16, 18, 8),
        contentPadding: const EdgeInsets.fromLTRB(18, 4, 18, 12),
        actionsPadding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
        title: Row(
          children: [
            Icon(Icons.open_in_new_rounded, color: GruvboxColors.aqua, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Open External Link?',
                style: AppTypography.sectionTitle(GruvboxColors.fg0, fontSize: 15.5),
              ),
            ),
          ],
        ),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'This will open the following website in your device\'s default web browser:',
                style: AppTypography.uiLabel(GruvboxColors.fgMuted, fontSize: 12),
              ),
              const SizedBox(height: 10),
              // Domain badge
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                decoration: BoxDecoration(
                  color: GruvboxColors.bgHard,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: GruvboxColors.aqua.withValues(alpha: 0.45),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      uri.scheme == 'https'
                          ? Icons.lock_outline_rounded
                          : Icons.public_rounded,
                      size: 14,
                      color: uri.scheme == 'https'
                          ? GruvboxColors.green
                          : GruvboxColors.orange,
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        uri.host,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.uiLabel(
                          GruvboxColors.fg0,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (showDistinctLabel) ...[
                const SizedBox(height: 8),
                Text(
                  'Link text: "$cleanLabel"',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.uiLabel(GruvboxColors.fgMuted, fontSize: 11.5),
                ),
              ],
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  color: GruvboxColors.bg,
                  borderRadius: BorderRadius.circular(7),
                  border: Border.all(color: GruvboxColors.subtleDivider),
                ),
                child: SelectableText(
                  uri.toString(),
                  style: AppTypography.codeMono(GruvboxColors.aqua, fontSize: 11.5),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(false),
            child: Text('Cancel', style: TextStyle(color: GruvboxColors.fgMuted)),
          ),
          TextButton.icon(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: uri.toString()));
              Navigator.of(dialogCtx).pop(false);
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    backgroundColor: GruvboxColors.bg1,
                    content: Text(
                      'Link URL copied to clipboard',
                      style: TextStyle(color: GruvboxColors.green),
                    ),
                    duration: const Duration(seconds: 2),
                  ),
                );
              }
            },
            icon: Icon(Icons.copy_rounded, size: 15, color: GruvboxColors.fg2),
            label: Text('Copy URL', style: TextStyle(color: GruvboxColors.fg2)),
          ),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: GruvboxColors.aqua,
              foregroundColor: GruvboxColors.bgHard,
            ),
            icon: const Icon(Icons.open_in_new_rounded, size: 15),
            label: const Text('Open in Browser'),
            onPressed: () => Navigator.of(dialogCtx).pop(true),
          ),
        ],
      ),
    );

    if (shouldOpen != true) return false;

    try {
      final launched = launcherOverride != null
          ? await launcherOverride!(uri)
          : await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!launched && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: GruvboxColors.bg1,
            content: Text(
              'Could not open default browser for ${uri.host}',
              style: TextStyle(color: GruvboxColors.red),
            ),
            duration: const Duration(seconds: 3),
          ),
        );
      }
      return launched;
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: GruvboxColors.bg1,
            content: Text(
              'Could not open link: $e',
              style: TextStyle(color: GruvboxColors.red),
            ),
            duration: const Duration(seconds: 3),
          ),
        );
      }
      return false;
    }
  }
}
