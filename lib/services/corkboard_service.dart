import 'package:quill_papyrus_ai/models/file_node.dart';
import 'package:quill_papyrus_ai/models/manuscript_metadata.dart';
import 'package:quill_papyrus_ai/services/frontmatter_service.dart';
import 'package:quill_papyrus_ai/services/textbundle_service.dart';

/// Immutable representation of a single card on the Corkboard.
class CorkboardCardData {
  final FileNode file;
  final ManuscriptMetadata metadata;
  final int wordCount;

  const CorkboardCardData({
    required this.file,
    required this.metadata,
    required this.wordCount,
  });

  CorkboardCardData copyWith({
    FileNode? file,
    ManuscriptMetadata? metadata,
    int? wordCount,
  }) {
    return CorkboardCardData(
      file: file ?? this.file,
      metadata: metadata ?? this.metadata,
      wordCount: wordCount ?? this.wordCount,
    );
  }
}

/// Result of a single-card AI summary generation attempt.
class CorkboardSummaryResult {
  final String? synopsis;
  final String? updatedContent;
  final bool aiUnavailable;

  const CorkboardSummaryResult({
    this.synopsis,
    this.updatedContent,
    required this.aiUnavailable,
  });
}

/// Result of a folder-wide AI summary generation batch.
class CorkboardBatchSummaryResult {
  final int updatedCount;
  final int skippedCount;
  final int failedCount;
  final bool aiUnavailable;
  final Map<String, String> updatedContents;

  const CorkboardBatchSummaryResult({
    required this.updatedCount,
    required this.skippedCount,
    required this.failedCount,
    required this.aiUnavailable,
    required this.updatedContents,
  });
}

/// Handles loading, ordering, inline synopsis editing, and AI summarization
/// for Corkboard document cards. Never falls back to rule-based beat summaries
/// when a local AI model is unavailable.
class CorkboardService {
  final Future<String> Function(String uri) readFile;
  final Future<void> Function(String uri, String content) writeFile;
  final Future<String> Function(String fileName, String plainContent)? generateAiSummary;

  const CorkboardService({
    required this.readFile,
    required this.writeFile,
    this.generateAiSummary,
  });

  static bool isMarkdownFile(FileNode node) {
    if (node.isTextBundle) return true;
    if (node.isDirectory) return false;
    final lower = node.name.toLowerCase();
    return lower.endsWith('.md') || lower.endsWith('.markdown');
  }

  static Future<String> resolveCardContentUri(String uri) async {
    if (TextBundleService.isTextBundlePath(uri)) {
      final mdFile = await TextBundleService.findMarkdownFile(uri);
      if (mdFile != null) return mdFile.path;
    }
    return uri;
  }

  /// Strips leading YAML frontmatter so AI summarization sees only the document body.
  static String stripFrontmatter(String content) {
    return FrontMatterService.stripFrontMatter(content).trim();
  }

  static int countWords(String content) {
    final trimmed = stripFrontmatter(content);
    if (trimmed.isEmpty) return 0;
    return trimmed.split(RegExp(r'\s+')).length;
  }

  /// Loads markdown and TextBundle cards in a folder, preferring live [openTabContents] over disk,
  /// and sorts by frontmatter `order` ascending (null orders last, preserving original order).
  Future<List<CorkboardCardData>> loadCards(
    List<FileNode> folderChildren, {
    Map<String, String> openTabContents = const {},
  }) async {
    final markdownFiles = folderChildren.where(isMarkdownFile).toList();
    final indexed = <({int originalIndex, CorkboardCardData card})>[];

    for (var i = 0; i < markdownFiles.length; i++) {
      final file = markdownFiles[i];
      try {
        final targetUri = await resolveCardContentUri(file.uri);
        final content = openTabContents[file.uri] ??
            openTabContents[targetUri] ??
            await readFile(targetUri);
        final meta = ManuscriptMetadata.extractFromMarkdown(
          content,
          fallbackTitle: file.name,
        );
        indexed.add((
          originalIndex: i,
          card: CorkboardCardData(
            file: file,
            metadata: meta,
            wordCount: countWords(content),
          ),
        ));
      } catch (_) {
        indexed.add((
          originalIndex: i,
          card: CorkboardCardData(
            file: file,
            metadata: ManuscriptMetadata(title: file.name),
            wordCount: 0,
          ),
        ));
      }
    }

    indexed.sort((a, b) {
      final orderA = a.card.metadata.order;
      final orderB = b.card.metadata.order;
      if (orderA != null && orderB != null) {
        final cmp = orderA.compareTo(orderB);
        if (cmp != 0) return cmp;
      } else if (orderA != null) {
        return -1;
      } else if (orderB != null) {
        return 1;
      }
      return a.originalIndex.compareTo(b.originalIndex);
    });

    return indexed.map((e) => e.card).toList();
  }

  /// Updates (or clears, if blank/null) a card's YAML frontmatter `synopsis` and writes it to disk.
  Future<String> updateCardSynopsis({
    required String uri,
    required String fallbackTitle,
    required String? synopsis,
    String? currentContentOverride,
  }) async {
    final targetUri = await resolveCardContentUri(uri);
    final currentContent = currentContentOverride ?? await readFile(targetUri);
    final existing = ManuscriptMetadata.extractFromMarkdown(
      currentContent,
      fallbackTitle: fallbackTitle,
    );

    final cleaned = synopsis?.replaceAll(RegExp(r'\r?\n+'), ' ').trim();
    final updatedMeta = (cleaned == null || cleaned.isEmpty)
        ? existing.copyWith(clearSynopsis: true)
        : existing.copyWith(synopsis: cleaned);

    final newContent = updatedMeta.applyToMarkdown(currentContent);
    await writeFile(targetUri, newContent);
    return newContent;
  }

  /// Persists 1-based `order` values into each reordered file's YAML frontmatter.
  /// Returns a map of `uri -> updatedContent` for files that actually changed.
  Future<Map<String, String>> persistCardOrder({
    required List<FileNode> orderedFiles,
    Map<String, String> openTabContents = const {},
  }) async {
    final updatedContents = <String, String>{};

    for (var i = 0; i < orderedFiles.length; i++) {
      final file = orderedFiles[i];
      final targetOrder = i + 1;
      try {
        final targetUri = await resolveCardContentUri(file.uri);
        final currentContent = openTabContents[file.uri] ??
            openTabContents[targetUri] ??
            await readFile(targetUri);
        final existing = ManuscriptMetadata.extractFromMarkdown(
          currentContent,
          fallbackTitle: file.name,
        );
        if (existing.order == targetOrder) continue;

        final updatedMeta = existing.copyWith(order: targetOrder);
        final newContent = updatedMeta.applyToMarkdown(currentContent);
        await writeFile(targetUri, newContent);
        updatedContents[targetUri] = newContent;
      } catch (_) {}
    }

    return updatedContents;
  }

  /// Generates a summary for a single card using the injected AI callback and saves it
  /// to frontmatter `synopsis`. Never falls back to a rule-based beat summarizer.
  Future<CorkboardSummaryResult> generateSummaryForCard({
    required FileNode file,
    String? currentContentOverride,
  }) async {
    if (generateAiSummary == null) {
      return const CorkboardSummaryResult(aiUnavailable: true);
    }

    String currentContent;
    try {
      final targetUri = await resolveCardContentUri(file.uri);
      currentContent = currentContentOverride ?? await readFile(targetUri);
    } catch (_) {
      return const CorkboardSummaryResult(aiUnavailable: false);
    }

    final plainBody = stripFrontmatter(currentContent);
    if (plainBody.isEmpty) {
      return const CorkboardSummaryResult(aiUnavailable: false);
    }

    String rawSummary;
    try {
      rawSummary = await generateAiSummary!(file.name, plainBody);
    } catch (_) {
      return const CorkboardSummaryResult(aiUnavailable: true);
    }

    final cleaned = rawSummary.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (cleaned.isEmpty) {
      return const CorkboardSummaryResult(aiUnavailable: true);
    }

    try {
      final newContent = await updateCardSynopsis(
        uri: file.uri,
        fallbackTitle: file.name,
        synopsis: cleaned,
        currentContentOverride: currentContent,
      );

      return CorkboardSummaryResult(
        synopsis: cleaned,
        updatedContent: newContent,
        aiUnavailable: false,
      );
    } catch (_) {
      return const CorkboardSummaryResult(aiUnavailable: false);
    }
  }

  /// Generates AI summaries across all cards in a folder (optionally skipping cards
  /// that already have a synopsis). Stops early if AI is unavailable.
  Future<CorkboardBatchSummaryResult> generateSummariesForFolder({
    required List<CorkboardCardData> cards,
    bool onlyMissing = true,
    Map<String, String> openTabContents = const {},
    void Function(int completed, int total, String fileName)? onProgress,
  }) async {
    final targets = <CorkboardCardData>[];
    var skipped = 0;

    for (final card in cards) {
      final hasSynopsis =
          card.metadata.synopsis != null && card.metadata.synopsis!.trim().isNotEmpty;
      if (onlyMissing && hasSynopsis) {
        skipped++;
      } else {
        targets.add(card);
      }
    }

    if (targets.isEmpty) {
      return CorkboardBatchSummaryResult(
        updatedCount: 0,
        skippedCount: skipped,
        failedCount: 0,
        aiUnavailable: false,
        updatedContents: const {},
      );
    }

    var updated = 0;
    var failed = 0;
    final updatedContents = <String, String>{};

    for (var i = 0; i < targets.length; i++) {
      final card = targets[i];
      onProgress?.call(i, targets.length, card.file.name);

      final result = await generateSummaryForCard(
        file: card.file,
        currentContentOverride: openTabContents[card.file.uri],
      );

      if (result.aiUnavailable) {
        return CorkboardBatchSummaryResult(
          updatedCount: updated,
          skippedCount: skipped,
          failedCount: failed + (targets.length - i),
          aiUnavailable: true,
          updatedContents: updatedContents,
        );
      }

      if (result.updatedContent != null) {
        updated++;
        updatedContents[card.file.uri] = result.updatedContent!;
      } else {
        skipped++;
      }
    }

    onProgress?.call(targets.length, targets.length, '');

    return CorkboardBatchSummaryResult(
      updatedCount: updated,
      skippedCount: skipped,
      failedCount: failed,
      aiUnavailable: false,
      updatedContents: updatedContents,
    );
  }
}
