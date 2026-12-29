import 'dart:math';
import 'package:quill_papyrus_ai/models/diff_model.dart';
import 'package:quill_papyrus_ai/services/frontmatter_service.dart';

class DiffService {
  /// Computes a word/token-level diff between original and proposed text.
  static List<DiffChunk> computeWordDiff(String original, String proposed) {
    if (original == proposed) {
      return [DiffChunk(type: DiffType.equal, text: original)];
    }

    if (original.isEmpty) {
      return [DiffChunk(type: DiffType.addition, text: proposed)];
    }

    if (proposed.isEmpty) {
      return [DiffChunk(type: DiffType.deletion, text: original)];
    }

    final origTokens = _tokenize(original);
    final propTokens = _tokenize(proposed);

    // Guard against massive matrices that cause OOM or ANR on mobile devices
    if (origTokens.length * propTokens.length > 250000) {
      return computeLineDiff(original, proposed);
    }

    final lcsMatrix = _computeLcsMatrix(origTokens, propTokens);
    final rawChunks = _backtrackLcs(lcsMatrix, origTokens, propTokens, origTokens.length, propTokens.length);

    return _coalesceChunks(rawChunks);
  }

  static List<String> _splitLinesPreservingNewlines(String text) {
    if (text.isEmpty) return const [];
    final lines = <String>[];
    int start = 0;
    for (int i = 0; i < text.length; i++) {
      if (text.codeUnitAt(i) == 10) {
        lines.add(text.substring(start, i + 1));
        start = i + 1;
      }
    }
    if (start < text.length) {
      lines.add(text.substring(start));
    }
    return lines;
  }

  /// Computes a line-level diff between original and proposed text without adding phantom trailing newlines.
  static List<DiffChunk> computeLineDiff(String original, String proposed) {
    final origLines = _splitLinesPreservingNewlines(original);
    final propLines = _splitLinesPreservingNewlines(proposed);

    // Guard against massive matrix sizes
    if (origLines.length * propLines.length > 500000) {
      return [
        DiffChunk(type: DiffType.deletion, text: original),
        DiffChunk(type: DiffType.addition, text: proposed),
      ];
    }

    final lcsMatrix = _computeLcsMatrix(origLines, propLines);
    final rawChunks = _backtrackLcs(lcsMatrix, origLines, propLines, origLines.length, propLines.length);

    return _coalesceChunks(rawChunks);
  }

  /// Removes special model control tokens (e.g. `<end_of_turn>`, `<start_of_turn>`, `<eos>`, `<bos>`, `<|im_end|>`)
  /// Preserves word spacing and token-level leading/trailing spaces.
  static String cleanSpecialTokens(String text) {
    if (!text.contains('<') && !text.contains('model\n')) {
      return text;
    }

    var cleaned = text;

    // Strip turn markers and common LLM control / stop tokens (with optional role designations like <start_of_turn>model)
    final patterns = [
      RegExp(r'<start_of_turn>\s*(?:user|model)?\s*', caseSensitive: false),
      RegExp(r'<\|?(?:end_of_turn|start_of_turn|im_end|im_start|endoftext|end|eos|bos|pad|unk)\|?>\s*', caseSensitive: false),
      RegExp(r'<\/?(?:end_of_turn|start_of_turn|eos|bos)>\s*', caseSensitive: false),
      RegExp(r'<end_of_turn\b[^>]*>\s*', caseSensitive: false),
      RegExp(r'<start_of_turn\b[^>]*>\s*', caseSensitive: false),
    ];

    for (final pattern in patterns) {
      cleaned = cleaned.replaceAll(pattern, '');
    }

    cleaned = cleaned
        .replaceAll('<end_of_turn>', '')
        .replaceAll('<start_of_turn>', '')
        .replaceAll('<eos>', '')
        .replaceAll('<bos>', '');

    // Strip trailing incomplete tag fragments like '<' or '<<'
    if (cleaned.endsWith('<')) {
      cleaned = cleaned.replaceAll(RegExp(r'<+$'), '');
    }

    return cleaned;
  }

  /// Repairs corrupted tokens where spaces were stripped or missing between words
  /// (e.g. from previous trims or missing subword space tokens).
  static String repairMissingSpaces(String text) {
    if (text.isEmpty) return text;

    var s = text;

    // 1. Remove trailing unclosed tag fragments like '<' or '<<' or '<end...'
    s = s.replaceAll(RegExp(r'<+\s*$'), '');
    s = s.replaceAll(RegExp(r'<\/?(?:end|start)[^>]*$', caseSensitive: false), '');

    // 2. Fix known stuck phrases from corrupted histories
    s = s.replaceAll('Iamfunctioningwell.HowmayIassistyou', 'I am functioning well. How may I assist you?');
    s = s.replaceAll('Hello!HowcanIhelpyoutoday?<<', 'Hello! How can I help you today?');
    s = s.replaceAll('Hello!HowcanIhelpyoutoday?', 'Hello! How can I help you today?');
    s = s.replaceAll('Hello!HowcanIhelpyoutoday', 'Hello! How can I help you today?');

    // 3. Insert space after sentence punctuation ONLY when preceded by lowercase word chars
    // and followed by a capitalized prose word (avoids breaking U.S.A., README.MD, File.ReadAllText).
    s = s.replaceAllMapped(
      RegExp(r'([a-z]{2,}[.!?])([A-Z][a-z]+)\b(?![A-Z(])'),
      (m) => '${m[1]} ${m[2]}',
    );

    // 4. Common stuck English words / pronouns where spaces were missing
    final wordBoundaryFixes = {
      RegExp(r'\bIam\b'): 'I am',
      RegExp(r'\bIwill\b'): 'I will',
      RegExp(r'\bIhave\b'): 'I have',
      RegExp(r'\bIdo\b'): 'I do',
      RegExp(r'\bIm\b'): "I'm",
      RegExp(r'\bmayI\b'): 'may I',
      RegExp(r'\bcanI\b'): 'can I',
      RegExp(r'\bhoware\b', caseSensitive: false): 'how are',
      RegExp(r'\bareyou\b', caseSensitive: false): 'are you',
      RegExp(r'\bhelpyou\b', caseSensitive: false): 'help you',
      RegExp(r'\byoutoday\b', caseSensitive: false): 'you today',
      RegExp(r'\bassistyou\b', caseSensitive: false): 'assist you',
      RegExp(r'\bfunctioningwell\b', caseSensitive: false): 'functioning well',
    };

    for (final entry in wordBoundaryFixes.entries) {
      s = s.replaceAll(entry.key, entry.value);
    }

    return s;
  }

  /// Detects degenerate token repetition loops (e.g. `1, 1, 1, 1, 1, 1` or `,1,1,1,1,1,1`)
  /// common in quantized small on-device LLMs, without falsely flagging Markdown dividers (`------`, `======`).
  static bool hasRepetitionLoop(String text) {
    if (text.length < 24) return false;
    final tail = text.length > 140 ? text.substring(text.length - 140) : text;
    final match = RegExp(r'(.{1,16}?)\1{5,}$', dotAll: true).firstMatch(tail);
    if (match == null) return false;
    final unit = match.group(1) ?? '';
    return RegExp(r'[A-Za-z0-9]').hasMatch(unit);
  }

  /// Trims any trailing degenerate repetition loop from a finished response.
  static String trimRepetitionLoop(String text) {
    if (text.length < 24) return text;
    final match = RegExp(r'(.{1,16}?)\1{4,}$', dotAll: true).firstMatch(text);
    if (match == null) return text;
    final unit = match.group(1) ?? '';
    if (!RegExp(r'[A-Za-z0-9]').hasMatch(unit)) return text;
    return text.substring(0, match.start).trimRight();
  }

  /// Creates a full InlineDiffProposal comparing a section of document text
  static InlineDiffProposal createProposal({
    required String originalFullText,
    required String proposedReplacement,
    required int selectionStart,
    required int selectionEnd,
    String actionTitle = 'AI Proposed Edit',
    String? targetDocUri,
  }) {
    final cleanProposed = cleanSpecialTokens(proposedReplacement);
    final safeStart = selectionStart.clamp(0, originalFullText.length);
    final safeEnd = selectionEnd.clamp(safeStart, originalFullText.length);
    final originalSub = originalFullText.substring(safeStart, safeEnd);
    final chunks = computeWordDiff(originalSub, cleanProposed);

    return InlineDiffProposal(
      originalText: originalSub,
      proposedText: cleanProposed,
      chunks: chunks,
      selectionStart: safeStart,
      selectionEnd: safeEnd,
      actionTitle: actionTitle,
      targetDocUri: targetDocUri,
    );
  }

  /// Extracts a standalone YAML frontmatter block (`---\n...\n---`) from an AI
  /// response when the response is generating/updating frontmatter rather than
  /// a full multi-section document. Returns `null` if no pure frontmatter block
  /// is detected.
  static String? extractFrontMatterBlock(String rawAiResponse) {
    final cleaned = cleanSpecialTokens(rawAiResponse).trim();
    if (cleaned.isEmpty) return null;

    // 1. Check explicit ```yaml / ```yml / ``` code fences first
    final yamlFenceRegex = RegExp(
      r'```(?:yaml|yml)?\s*\n([\s\S]*?)\n```',
      caseSensitive: false,
      multiLine: true,
    );
    for (final match in yamlFenceRegex.allMatches(cleaned)) {
      final body = match.group(1)?.trim() ?? '';
      if (body.isEmpty) continue;

      // Reject if the fence contains a full markdown document after closing ---
      final normalized = _normalizePureFrontMatter(body);
      if (normalized != null) {
        return normalized;
      }
    }

    // 2. Check unfenced --- ... --- block (possibly surrounded by conversational prose)
    final fmBlockRegex = RegExp(r'^---\r?\n([\s\S]*?)\r?\n---(?:\r?\n|$)', multiLine: true);
    final fmMatch = fmBlockRegex.firstMatch(cleaned);
    if (fmMatch != null) {
      final candidate = '---\n${fmMatch.group(1)!.trim()}\n---';
      final afterBlock = cleaned.substring(fmMatch.end).trim();
      // If there are markdown headings (# ...) after the frontmatter, it's a full
      // document template rather than a frontmatter-only update.
      final hasMarkdownBodyAfter = RegExp(r'^#{1,6}\s+', multiLine: true).hasMatch(afterBlock);
      if (!hasMarkdownBodyAfter && FrontMatterService.parse('$candidate\n') != null) {
        return candidate;
      }
    }

    return null;
  }

  /// Normalizes a YAML block into `---\n...\n---` if it parses as valid
  /// frontmatter and has no trailing markdown document body after closing `---`.
  static String? _normalizePureFrontMatter(String block) {
    final trimmed = block.trim();
    if (trimmed.isEmpty) return null;

    if (trimmed.startsWith('---')) {
      final fmMatch = RegExp(r'^---\r?\n([\s\S]*?)\r?\n---([\s\S]*)$').firstMatch(trimmed);
      if (fmMatch == null) return null;
      final trailing = fmMatch.group(2)!.trim();
      if (trailing.isNotEmpty) return null; // Full document with body after ---
      final candidate = '---\n${fmMatch.group(1)!.trim()}\n---';
      return FrontMatterService.parse('$candidate\n') != null ? candidate : null;
    }

    // Bare YAML key/value lines inside a ```yaml fence (without --- delimiters)
    if (!RegExp(r'^#{1,6}\s+', multiLine: true).hasMatch(trimmed)) {
      final candidate = '---\n$trimmed\n---';
      final parsed = FrontMatterService.parse('$candidate\n');
      if (parsed != null && parsed.customFields.isNotEmpty) {
        return candidate;
      }
    }
    return null;
  }

  /// Replaces existing YAML frontmatter at line 1 of [documentContent], or
  /// prepends [frontMatterBlock] at line 1 if no frontmatter exists yet.
  static String applyFrontMatterToDocument({
    required String documentContent,
    required String frontMatterBlock,
  }) {
    final normalizedFm = frontMatterBlock.trim();
    final strippedBody = FrontMatterService.stripFrontMatter(documentContent);
    final trimmedLeadingBody = strippedBody.replaceFirst(RegExp(r'^\r?\n+'), '');
    if (trimmedLeadingBody.isEmpty) {
      return '$normalizedFm\n';
    }
    return '$normalizedFm\n\n$trimmedLeadingBody';
  }

  /// Extracts clean markdown content from an AI assistant response,
  /// stripping out conversational greetings, model badges, and markdown code fences.
  static String extractCleanAiContent(String rawAiResponse) {
    final extractedFm = extractFrontMatterBlock(rawAiResponse);
    if (extractedFm != null) {
      return extractedFm;
    }

    var text = cleanSpecialTokens(rawAiResponse);

    // 1. If wrapped in a code fence (```markdown ... ``` or ```yaml ... ``` or ``` ... ```), extract just the block
    final codeBlockRegex = RegExp(
      r'```(?:markdown|md|yaml|yml)?\s*\n([\s\S]*?)\n```',
      caseSensitive: false,
      multiLine: true,
    );
    final match = codeBlockRegex.firstMatch(text);
    if (match != null && match.group(1) != null) {
      return cleanSpecialTokens(match.group(1)!.trim());
    }

    // 2. Strip leading model badge if present
    text = text.replaceAll(RegExp(r'^>\s*\*\*Local Engine Active\*\*:[^\n]*\n*', multiLine: true), '').trim();

    // 3. Strip conversational headers like "### Assistant Response\n\nHere is what you need..."
    text = text.replaceAll(RegExp(r'^###\s*Assistant Response\s*\n*', multiLine: true), '').trim();
    text = text.replaceAll(RegExp(r'^Here is (?:what you need regarding|a dedicated structure|a structured markdown draft)[^\n]*:\s*\n*', multiLine: true), '').trim();

    // 4. Strip trailing helper notices
    text = text.replaceAll(RegExp(r'\*Tap \*\*Inline Diff\*\* or \*\*Insert\*\*[^\n]*\*', multiLine: true), '').trim();
    text = text.replaceAll(RegExp(r'### Active Note Context[\s\S]*$', multiLine: true), '').trim();
    text = text.replaceAll(RegExp(r'### Active Note Content Reviewed:[\s\S]*$', multiLine: true), '').trim();

    return cleanSpecialTokens(text);
  }

  /// Locates where the proposed content should be placed in the document:
  /// - Matching section heading replacement
  /// - Selected text replacement
  /// - Or clean append at the end
  static ({int start, int end, String title}) findTargetRange({
    required String documentContent,
    required String replacementText,
    int? activeSelectionStart,
    int? activeSelectionEnd,
  }) {
    // 1. If user has an explicit active selection in editor
    if (activeSelectionStart != null &&
        activeSelectionEnd != null &&
        activeSelectionStart < activeSelectionEnd &&
        activeSelectionEnd <= documentContent.length) {
      return (
        start: activeSelectionStart,
        end: activeSelectionEnd,
        title: 'Selected Text Revision',
      );
    }

    // 2. If replacement is valid YAML frontmatter (not a bare --- horizontal rule)
    final trimmedReplacement = replacementText.trimLeft();
    if (trimmedReplacement.startsWith('---') && FrontMatterService.parse('$trimmedReplacement\n') != null) {
      final existingFrontMatterMatch = RegExp(r'^---\r?\n[\s\S]*?\r?\n---(?:\r?\n)?').firstMatch(documentContent);
      if (existingFrontMatterMatch != null) {
        return (
          start: 0,
          end: existingFrontMatterMatch.end,
          title: 'Update YAML Frontmatter',
        );
      } else {
        return (
          start: 0,
          end: 0,
          title: 'Insert YAML Frontmatter',
        );
      }
    }

    // 3. Check if replacement starts with a heading that exists as a full line in the document
    final headingMatch = RegExp(r'^(#{1,4}\s+[^\n]+)', multiLine: true).firstMatch(replacementText);
    if (headingMatch != null) {
      final heading = headingMatch.group(1)!.trim();
      final exactHeadingRegex = RegExp('^${RegExp.escape(heading)}[ \\t]*\$', multiLine: true);
      final docHeadingMatch = exactHeadingRegex.firstMatch(documentContent);
      if (docHeadingMatch != null) {
        final index = docHeadingMatch.start;
        final headingLevel = RegExp(r'^#+').firstMatch(heading)!.group(0)!.length;
        final nextHeadingPattern = RegExp('^#{1,$headingLevel}\\s+', multiLine: true);
        final restOfDoc = documentContent.substring(docHeadingMatch.end);
        final nextMatch = nextHeadingPattern.firstMatch(restOfDoc);

        final sectionEnd = nextMatch != null ? docHeadingMatch.end + nextMatch.start : documentContent.length;
        return (
          start: index,
          end: sectionEnd,
          title: 'Section Revision ($heading)',
        );
      }
    }

    // 4. Fallback: Append at the end of the document
    return (
      start: documentContent.length,
      end: documentContent.length,
      title: 'Append to Document',
    );
  }

  static List<String> _tokenize(String text) {
    final RegExp tokenRegex = RegExp(r'(\s+|[^\s\w]+|\w+)');
    final matches = tokenRegex.allMatches(text);
    return matches.map((m) => m.group(0)!).toList();
  }

  static List<List<int>> _computeLcsMatrix(List<String> a, List<String> b) {
    final matrix = List.generate(
      a.length + 1,
      (_) => List<int>.filled(b.length + 1, 0),
    );

    for (int i = 1; i <= a.length; i++) {
      for (int j = 1; j <= b.length; j++) {
        if (a[i - 1] == b[j - 1]) {
          matrix[i][j] = matrix[i - 1][j - 1] + 1;
        } else {
          matrix[i][j] = max(matrix[i - 1][j], matrix[i][j - 1]);
        }
      }
    }

    return matrix;
  }

  static List<DiffChunk> _backtrackLcs(
    List<List<int>> matrix,
    List<String> a,
    List<String> b,
    int i,
    int j, {
    bool isLine = false,
  }) {
    final chunks = <DiffChunk>[];

    int currI = i;
    int currJ = j;

    while (currI > 0 || currJ > 0) {
      if (currI > 0 && currJ > 0 && a[currI - 1] == b[currJ - 1]) {
        final text = isLine ? '${a[currI - 1]}\n' : a[currI - 1];
        chunks.add(DiffChunk(type: DiffType.equal, text: text));
        currI--;
        currJ--;
      } else if (currJ > 0 && (currI == 0 || matrix[currI][currJ - 1] >= matrix[currI - 1][currJ])) {
        final text = isLine ? '${b[currJ - 1]}\n' : b[currJ - 1];
        chunks.add(DiffChunk(type: DiffType.addition, text: text));
        currJ--;
      } else if (currI > 0 && (currJ == 0 || matrix[currI][currJ - 1] < matrix[currI - 1][currJ])) {
        final text = isLine ? '${a[currI - 1]}\n' : a[currI - 1];
        chunks.add(DiffChunk(type: DiffType.deletion, text: text));
        currI--;
      }
    }

    return chunks.reversed.toList();
  }

  static List<DiffChunk> _coalesceChunks(List<DiffChunk> chunks) {
    if (chunks.isEmpty) return [];

    final merged = <DiffChunk>[];
    DiffChunk current = chunks.first;

    for (int i = 1; i < chunks.length; i++) {
      final next = chunks[i];
      if (current.type == next.type) {
        current = DiffChunk(
          type: current.type,
          text: current.text + next.text,
        );
      } else {
        merged.add(current);
        current = next;
      }
    }
    merged.add(current);

    return merged;
  }
}
