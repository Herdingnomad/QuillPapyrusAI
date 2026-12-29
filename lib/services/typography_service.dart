class TypographyService {
  TypographyService._();
  static final TypographyService instance = TypographyService._();

  /// Standard fiction scene break dividers
  static const List<String> sceneDividers = [
    '* * *',
    '#',
    '— ❖ —',
    '❦',
    '✦ ✦ ✦',
    '~ ~ ~',
  ];

  /// Converts plain text smart punctuation (curly quotes, em-dashes, ellipses)
  /// while preserving YAML frontmatter, code blocks, inline code, HTML comments,
  /// Markdown horizontal rules, table dividers, and URLs.
  String applySmartTypography(String input) {
    if (input.isEmpty) return input;

    var text = input;

    // Temporarily extract protected regions (frontmatter, code, HTML comments, URLs, HR/table dividers)
    final protectedRegions = <String>[];
    String protect(RegExp pattern, String source) {
      return source.replaceAllMapped(pattern, (m) {
        protectedRegions.add(m.group(0)!);
        return '__TYPO_PROT_${protectedRegions.length - 1}__';
      });
    }

    text = protect(RegExp(r'^\uFEFF?---[ \t]*\r?\n(?:[\s\S]*?\r?\n)?---[ \t]*(?:\r?\n|$)'), text);
    text = protect(RegExp(r'```[\s\S]*?```'), text);
    text = protect(RegExp(r'`[^`\n]+`'), text);
    text = protect(RegExp(r'<!--[\s\S]*?-->'), text);
    text = protect(RegExp(r'https?://[^\s)>\]]+'), text);
    text = protect(RegExp(r'^[ \t]*-{3,}[ \t]*$', multiLine: true), text);
    text = protect(RegExp(r'^[ \t]*\|?(?:[ \t]*:?-{2,}:?[ \t]*\|)+[ \t]*$', multiLine: true), text);

    // Convert em-dashes: '---' and '--' -> '—'
    text = text.replaceAll('---', '—');
    text = text.replaceAll('--', '—');

    // Convert ellipses: '...' -> '…'
    text = text.replaceAll('...', '…');

    // Smart double quotes: "text" -> “text” (including nested quotes & emphasis markers)
    final doubleQuoteRegex = RegExp(r'''(^|[\s\(\[\{—‘*_~])"([^\s"])''');
    while (doubleQuoteRegex.hasMatch(text)) {
      text = text.replaceFirstMapped(doubleQuoteRegex, (m) => '${m[1]}“${m[2]}');
    }
    text = text.replaceAll('"', '”');

    // Smart single quotes & apostrophes: 'word' -> ‘word’, don't -> don’t
    final singleQuoteOpen = RegExp(r'''(^|[\s\(\[\{—“*_~])'([^\s'])''');
    while (singleQuoteOpen.hasMatch(text)) {
      text = text.replaceFirstMapped(singleQuoteOpen, (m) => '${m[1]}‘${m[2]}');
    }
    text = text.replaceAll("'", '’');

    // Restore protected regions in reverse order
    for (int i = protectedRegions.length - 1; i >= 0; i--) {
      text = text.replaceAll('__TYPO_PROT_${i}__', protectedRegions[i]);
    }

    return text;
  }

  /// Checks if a line is a scene break divider
  bool isSceneDivider(String line) {
    final trimmed = line.trim();
    return sceneDividers.contains(trimmed) ||
        trimmed == '***' ||
        trimmed == '* * * * *' ||
        trimmed == '---';
  }

  /// Calculates indentation metrics for manuscript book paragraphs
  /// Rules:
  /// 1. Suppress indent on first paragraph after heading
  /// 2. Suppress indent immediately following a scene divider (* * *, #)
  /// 3. Indent all subsequent body prose paragraphs by 2.5em (approx 3 spaces)
  bool shouldIndentParagraph({
    required int paragraphIndex,
    required String currentParagraph,
    String? previousParagraph,
  }) {
    if (currentParagraph.trim().startsWith('#') ||
        currentParagraph.trim().startsWith('>') ||
        currentParagraph.trim().startsWith('-') ||
        isSceneDivider(currentParagraph)) {
      return false;
    }

    if (previousParagraph == null) return false;

    final prev = previousParagraph.trim();
    if (prev.startsWith('#') || isSceneDivider(prev) || prev.startsWith('---')) {
      return false; // Suppress indent on chapter opening or scene break
    }

    return true;
  }
}
