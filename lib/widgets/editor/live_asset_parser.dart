import 'package:path/path.dart' as p;
import 'package:quill_papyrus_ai/services/frontmatter_service.dart';

/// Represents a single linked or embedded local asset found in Markdown.
class LinkedAssetRef {
  final String rawSyntax;
  final String rawPath;
  final String label;
  final double? customWidth;
  final bool isEmbed;

  const LinkedAssetRef({
    required this.rawSyntax,
    required this.rawPath,
    required this.label,
    this.customWidth,
    required this.isEmbed,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LinkedAssetRef &&
          rawSyntax == other.rawSyntax &&
          rawPath == other.rawPath &&
          label == other.label &&
          customWidth == other.customWidth &&
          isEmbed == other.isEmbed;

  @override
  int get hashCode => Object.hash(rawSyntax, rawPath, label, customWidth, isEmbed);
}

/// Base class for blocks produced by [LiveAssetParser].
sealed class LiveDocBlock {
  final int startOffset;
  final int endOffset;

  const LiveDocBlock({
    required this.startOffset,
    required this.endOffset,
  });
}

/// An editable Markdown text segment spanning `[startOffset, endOffset]`.
class LiveTextBlock extends LiveDocBlock {
  final String text;
  final bool isVirtualTrailing;

  const LiveTextBlock({
    required super.startOffset,
    required super.endOffset,
    required this.text,
    this.isVirtualTrailing = false,
  });
}

/// A parsed YAML frontmatter block (`---\n...\n---`) at the top of the document,
/// rendered as an interactive, editable card in Live View.
class LiveFrontMatterBlock extends LiveDocBlock {
  final String rawBlock;
  final FrontMatterData data;

  const LiveFrontMatterBlock({
    required super.startOffset,
    required super.endOffset,
    required this.rawBlock,
    required this.data,
  });
}

/// A rendered media/asset block (photos, voice recordings, PDFs, linked files).
///
/// When [isStandaloneLine] is `true`, `[startOffset, endOffset]` covers the
/// standalone Markdown line (e.g. `![[voice_note.wav]]` or `![Photo](pic.jpg)`).
/// When [isStandaloneLine] is `false`, it is an inline attachment shelf rendered
/// directly below the prose line that referenced those assets (`startOffset == endOffset`).
class LiveAssetBlock extends LiveDocBlock {
  final String rawLine;
  final List<LinkedAssetRef> assets;
  final bool isStandaloneLine;

  const LiveAssetBlock({
    required super.startOffset,
    required super.endOffset,
    required this.rawLine,
    required this.assets,
    required this.isStandaloneLine,
  });
}

/// A fenced Mermaid diagram block (` ```mermaid ... ``` `) rendered inline
/// in Live View while keeping the underlying file 100% standard Markdown.
class LiveMermaidBlock extends LiveDocBlock {
  final String rawBlock;
  final String source;
  final String fence;

  const LiveMermaidBlock({
    required super.startOffset,
    required super.endOffset,
    required this.rawBlock,
    required this.source,
    this.fence = '```',
  });
}

/// Splits a Markdown document into alternating editable text blocks and live
/// embedded/linked asset blocks while respecting YAML frontmatter and fenced code blocks.
class LiveAssetParser {
  LiveAssetParser._();

  static final RegExp _fenceRegex = RegExp(r'^\s*(```|~~~)(.*)$');
  static final RegExp _mermaidFenceQuickRegex = RegExp(
    r'^\s*(?:```|~~~)\s*mermaid\b',
    caseSensitive: false,
    multiLine: true,
  );

  // Matches:
  // 1-2: Media wikilink embed `![[target]]` or `![[target|param]]`
  // 3-5: Standard markdown image/media embed `![alt](path)`
  // 6-8: Standard markdown link `[label](path)`
  static final RegExp _assetTokenRegex = RegExp(
    r'(!\[\[([^\]\n]+)\]\])'
    r'|(!\[([^\]]*)\]\(([^)\n]+)\))'
    r'|((?<!\!)\[([^\]]+)\]\(([^)\n]+)\))',
  );

  /// Fast check for whether [markdown] contains any local asset embeds or links.
  static bool hasLinkedAssets(String markdown) {
    if (!markdown.contains('![') && !markdown.contains('](')) {
      return false;
    }
    return parse(markdown).any((b) => b is LiveAssetBlock);
  }

  /// Returns `true` when [markdown] has any rich Live View blocks (YAML frontmatter,
  /// Mermaid diagrams, or linked local assets) that should be rendered via [LiveDocumentEditor].
  static bool hasLiveBlocks(String markdown) {
    final trimmedStart = markdown.startsWith('---\n') || markdown.startsWith('---\r\n');
    if (trimmedStart && FrontMatterService.parse(markdown) != null) {
      return true;
    }
    if (_mermaidFenceQuickRegex.hasMatch(markdown)) {
      return true;
    }
    return hasLinkedAssets(markdown);
  }

  /// Extracts all local asset references from a single non-code line.
  static List<LinkedAssetRef> extractAssetsFromLine(String line) {
    final List<LinkedAssetRef> refs = [];

    for (final m in _assetTokenRegex.allMatches(line)) {
      if (m.group(1) != null) {
        // ![[target]] or ![[target|widthOrLabel]]
        final inner = m.group(2)!.trim();
        if (inner.isEmpty) continue;
        String target = inner;
        double? customWidth;
        String? alias;
        if (inner.contains('|')) {
          final parts = inner.split('|');
          target = parts[0].trim();
          final second = parts.length > 1 ? parts[1].trim() : '';
          final parsedWidth = double.tryParse(second);
          if (parsedWidth != null && parsedWidth > 0) {
            customWidth = parsedWidth;
          } else if (second.isNotEmpty) {
            alias = second;
          }
        }
        if (target.isEmpty) continue;
        refs.add(LinkedAssetRef(
          rawSyntax: m.group(1)!,
          rawPath: target,
          label: alias ?? p.basename(target),
          customWidth: customWidth,
          isEmbed: true,
        ));
      } else if (m.group(3) != null) {
        // ![alt](path)
        final alt = m.group(4)!.trim();
        final rawPath = _cleanMarkdownLinkTarget(m.group(5)!);
        if (rawPath.isEmpty) continue;
        refs.add(LinkedAssetRef(
          rawSyntax: m.group(3)!,
          rawPath: rawPath,
          label: alt.isNotEmpty ? alt : p.basename(rawPath),
          isEmbed: true,
        ));
      } else if (m.group(6) != null) {
        // [label](path) — include local file links (skip web URLs, mailto, anchors)
        final label = m.group(7)!.trim();
        final rawPath = _cleanMarkdownLinkTarget(m.group(8)!);
        if (rawPath.isEmpty || _isExternalOrAnchorLink(rawPath)) continue;
        refs.add(LinkedAssetRef(
          rawSyntax: m.group(6)!,
          rawPath: rawPath,
          label: label.isNotEmpty ? label : p.basename(rawPath),
          isEmbed: false,
        ));
      }
    }

    return refs;
  }

  static String _cleanMarkdownLinkTarget(String raw) {
    var cleaned = raw.trim();
    // Strip optional angle brackets `<path with spaces.png>`
    if (cleaned.startsWith('<') && cleaned.endsWith('>') && cleaned.length >= 2) {
      cleaned = cleaned.substring(1, cleaned.length - 1).trim();
    }
    // Strip optional title suffix: `path.png "My Title"`
    final titleMatch = RegExp(r'''^(.+?)\s+["'].*["']$''').firstMatch(cleaned);
    if (titleMatch != null) {
      cleaned = titleMatch.group(1)!.trim();
    }
    return Uri.decodeFull(cleaned);
  }

  static bool _isExternalOrAnchorLink(String path) {
    final lower = path.toLowerCase();
    return lower.startsWith('http://') ||
        lower.startsWith('https://') ||
        lower.startsWith('mailto:') ||
        lower.startsWith('tel:') ||
        lower.startsWith('#');
  }

  /// Checks whether [line] consists solely of asset tokens (and whitespace).
  static bool _isStandaloneAssetLine(String line, List<LinkedAssetRef> assets) {
    if (assets.isEmpty) return false;
    // Only treat standalone lines as replaced asset blocks when all tokens are
    // embeds or standalone local links with no surrounding prose.
    final stripped = line.replaceAll(_assetTokenRegex, '').trim();
    return stripped.isEmpty;
  }

  /// Parses [markdown] into ordered [LiveDocBlock]s.
  static List<LiveDocBlock> parse(String markdown) {
    if (markdown.isEmpty) {
      return const [LiveTextBlock(startOffset: 0, endOffset: 0, text: '')];
    }

    // Split into lines with exact UTF-16 [start, end] offsets (excluding `\n`)
    final List<({int start, int end, String text})> lines = [];
    int offset = 0;
    while (offset <= markdown.length) {
      final nl = markdown.indexOf('\n', offset);
      if (nl == -1) {
        lines.add((start: offset, end: markdown.length, text: markdown.substring(offset)));
        break;
      } else {
        lines.add((start: offset, end: nl, text: markdown.substring(offset, nl)));
        offset = nl + 1;
      }
    }

    // Detect YAML frontmatter range at top of document
    int frontMatterEndLine = -1;
    FrontMatterData? parsedFrontMatter;
    if (lines.length >= 3 && lines[0].text.trim() == '---') {
      for (int i = 1; i < lines.length; i++) {
        if (lines[i].text.trim() == '---') {
          frontMatterEndLine = i;
          break;
        }
      }
      if (frontMatterEndLine >= 0) {
        final rawFm = markdown.substring(lines[0].start, lines[frontMatterEndLine].end);
        parsedFrontMatter = FrontMatterService.parse('$rawFm\n');
      }
    }

    final List<LiveDocBlock> blocks = [];
    int? pendingTextStart;
    int pendingTextEnd = 0;
    bool inFencedCode = false;

    void flushPendingText() {
      if (pendingTextStart != null) {
        blocks.add(LiveTextBlock(
          startOffset: pendingTextStart!,
          endOffset: pendingTextEnd,
          text: markdown.substring(pendingTextStart!, pendingTextEnd),
        ));
        pendingTextStart = null;
      }
    }

    if (frontMatterEndLine >= 0 && parsedFrontMatter != null) {
      final fmStart = lines[0].start;
      final fmEnd = lines[frontMatterEndLine].end;
      blocks.add(LiveFrontMatterBlock(
        startOffset: fmStart,
        endOffset: fmEnd,
        rawBlock: markdown.substring(fmStart, fmEnd),
        data: parsedFrontMatter,
      ));
    }

    final int startLineIdx = (frontMatterEndLine >= 0 && parsedFrontMatter != null)
        ? frontMatterEndLine + 1
        : 0;

    for (int i = startLineIdx; i < lines.length; i++) {
      final line = lines[i];

      // Skip unparsed frontmatter-like block if YAML parsing failed
      if (frontMatterEndLine >= 0 && parsedFrontMatter == null && i <= frontMatterEndLine) {
        pendingTextStart ??= line.start;
        pendingTextEnd = line.end;
        continue;
      }

      final fenceMatch = _fenceRegex.firstMatch(line.text);
      if (fenceMatch != null) {
        final fenceToken = fenceMatch.group(1)!;
        final fenceInfo = (fenceMatch.group(2) ?? '').trim().toLowerCase();

        // Capture complete fenced ```mermaid ... ``` blocks as interactive LiveMermaidBlocks
        if (!inFencedCode &&
            (fenceInfo == 'mermaid' || fenceInfo.startsWith('mermaid '))) {
          int closingLineIdx = -1;
          for (int j = i + 1; j < lines.length; j++) {
            final closeTrimmed = lines[j].text.trim();
            if (closeTrimmed == fenceToken || closeTrimmed.startsWith(fenceToken) && closeTrimmed.replaceAll(fenceToken[0], '').trim().isEmpty) {
              closingLineIdx = j;
              break;
            }
          }
          if (closingLineIdx != -1) {
            flushPendingText();
            final blockStart = line.start;
            final blockEnd = lines[closingLineIdx].end;
            final innerLines = [
              for (int k = i + 1; k < closingLineIdx; k++) lines[k].text,
            ];
            blocks.add(LiveMermaidBlock(
              startOffset: blockStart,
              endOffset: blockEnd,
              rawBlock: markdown.substring(blockStart, blockEnd),
              source: innerLines.join('\n'),
              fence: fenceToken,
            ));
            i = closingLineIdx;
            continue;
          }
        }

        inFencedCode = !inFencedCode;
        pendingTextStart ??= line.start;
        pendingTextEnd = line.end;
        continue;
      }

      if (inFencedCode) {
        pendingTextStart ??= line.start;
        pendingTextEnd = line.end;
        continue;
      }

      final assets = extractAssetsFromLine(line.text);
      if (assets.isEmpty) {
        pendingTextStart ??= line.start;
        pendingTextEnd = line.end;
        continue;
      }

      if (_isStandaloneAssetLine(line.text, assets)) {
        flushPendingText();
        blocks.add(LiveAssetBlock(
          startOffset: line.start,
          endOffset: line.end,
          rawLine: line.text,
          assets: assets,
          isStandaloneLine: true,
        ));
      } else {
        // Inline asset(s) inside a prose line: keep the prose line in the editable
        // text block, flush it, and immediately render the linked asset preview(s) below it.
        pendingTextStart ??= line.start;
        pendingTextEnd = line.end;
        flushPendingText();
        blocks.add(LiveAssetBlock(
          startOffset: line.end,
          endOffset: line.end,
          rawLine: '',
          assets: assets,
          isStandaloneLine: false,
        ));
      }
    }

    flushPendingText();

    // Ensure the user can always tap and type below a trailing asset or frontmatter block
    if (blocks.isNotEmpty && blocks.last is! LiveTextBlock) {
      blocks.add(LiveTextBlock(
        startOffset: markdown.length,
        endOffset: markdown.length,
        text: '',
        isVirtualTrailing: true,
      ));
    }

    return blocks;
  }
}
