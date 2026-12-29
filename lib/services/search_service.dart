import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:quill_papyrus_ai/models/search_models.dart';
import 'package:quill_papyrus_ai/services/textbundle_service.dart';

class SearchService {
  SearchService._();
  static final SearchService instance = SearchService._();

  /// Compiles a RegExp safely handling invalid patterns
  RegExp? compilePattern(SearchOptions options) {
    if (options.query.isEmpty) return null;

    try {
      String pattern = options.query;
      if (!options.useRegex) {
        pattern = RegExp.escape(pattern);
      }
      if (options.wholeWord) {
        final startsWord = RegExp(r'^\w').hasMatch(options.query);
        final endsWord = RegExp(r'\w$').hasMatch(options.query);
        final prefix = startsWord ? r'\b' : r'(?<!\w)';
        final suffix = endsWord ? r'\b' : r'(?!\w)';
        pattern = '$prefix$pattern$suffix';
      }

      return RegExp(
        pattern,
        caseSensitive: options.matchCase,
        multiLine: true,
      );
    } catch (_) {
      return null;
    }
  }

  /// Finds all matches in a given text content in O(N) time
  List<SearchMatch> findMatches(String content, SearchOptions options) {
    final regex = compilePattern(options);
    if (regex == null) return [];

    final matches = <SearchMatch>[];
    int idx = 0;
    int lastScanned = 0;
    int line = 1;
    int lastNewline = -1;

    for (final m in regex.allMatches(content)) {
      final start = m.start;
      final end = m.end;
      final matchedText = m.group(0) ?? '';

      for (int i = lastScanned; i < start; i++) {
        if (content.codeUnitAt(i) == 10) {
          line++;
          lastNewline = i;
        }
      }
      lastScanned = start;
      final col = start - (lastNewline == -1 ? 0 : lastNewline + 1) + 1;

      matches.add(SearchMatch(
        index: idx++,
        startOffset: start,
        endOffset: end,
        matchedText: matchedText,
        line: line,
        column: col,
      ));
    }

    return matches;
  }

  /// Replaces the currently selected match
  String replaceMatch({
    required String content,
    required SearchMatch match,
    required String replacement,
  }) {
    if (match.startOffset < 0 || match.endOffset > content.length) return content;
    return content.replaceRange(match.startOffset, match.endOffset, replacement);
  }

  /// Replaces all matches in the content
  String replaceAll({
    required String content,
    required SearchOptions options,
  }) {
    final regex = compilePattern(options);
    if (regex == null) return content;
    return content.replaceAll(regex, options.replaceWith);
  }

  /// Searches all markdown files in a workspace directory
  Future<List<WorkspaceSearchResult>> searchWorkspace({
    required String rootPath,
    required SearchOptions options,
  }) async {
    final rootDir = Directory(rootPath);
    if (!await rootDir.exists()) return [];

    final regex = compilePattern(options);
    if (regex == null) return [];

    final results = <WorkspaceSearchResult>[];

    await for (final entity in rootDir.list(recursive: true, followLinks: false)) {
      if (entity is File) {
        final rawRel = p.relative(entity.path, from: rootPath).replaceAll(r'\', '/');
        final segments = rawRel.split('/');
        final name = segments.last;
        final ext = p.extension(name).toLowerCase();
        final hasIgnoredDir = segments.any((seg) {
          final lower = seg.toLowerCase();
          return (seg.startsWith('.') && lower != '.skills') || lower == 'models';
        });
        if (hasIgnoredDir ||
            name.contains('.quill_tmp_') ||
            (ext != '.md' && ext != '.txt' && ext != '.markdown')) {
          continue;
        }

        try {
          final content = await entity.readAsString();
          final lines = content.replaceAll('\r\n', '\n').split('\n');
          final matchingLines = <WorkspaceMatchLine>[];

          for (int i = 0; i < lines.length; i++) {
            final line = lines[i];
            final matches = regex.allMatches(line);
            for (final m in matches) {
              matchingLines.add(WorkspaceMatchLine(
                lineNumber: i + 1,
                lineText: line,
                startOffsetInLine: m.start,
                matchLength: m.end - m.start,
              ));
            }
          }

          if (matchingLines.isNotEmpty) {
            final bundleRoot = TextBundleService.bundleRootForFile(entity.path);
            final displayName = bundleRoot != null ? p.basename(bundleRoot) : name;
            final displayRel = bundleRoot != null
                ? p.relative(bundleRoot, from: rootPath).replaceAll(r'\', '/')
                : rawRel;
            results.add(WorkspaceSearchResult(
              fileUri: entity.path,
              fileName: displayName,
              relativePath: displayRel,
              matchLines: matchingLines,
            ));
          }
        } catch (_) {}
      }
    }

    return results;
  }
}
