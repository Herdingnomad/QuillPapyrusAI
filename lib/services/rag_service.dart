import 'package:path/path.dart' as p;
import 'package:quill_papyrus_ai/services/indexer_service.dart';
import 'package:quill_papyrus_ai/services/textbundle_service.dart';

class RagContextBlock {
  final String fileName;
  final String headingContext;
  final String contentSnippet;
  final String parentFolder;

  const RagContextBlock({
    required this.fileName,
    required this.headingContext,
    required this.contentSnippet,
    required this.parentFolder,
  });
}

class RagService {
  final IndexerService _indexer = IndexerService();

  /// Retrieves relevant context blocks filtered by directory scope and formats them for the LLM system prompt.
  /// Dynamically scales budgets to the active model context window (2048 / 4096 / 8192+ tokens).
  Future<String> buildPromptContext({
    required String query,
    bool ragEnabled = true,
    bool singleDocumentFocus = false,
    String? currentDocUri,
    String? currentDocContent,
    String? parentFolder,
    List<String>? directoryFiles,
    int? maxBlocks,
    int contextSize = 4096,
  }) async {
    if (!ragEnabled) return '';
    final buffer = StringBuffer();

    // Scale document & RAG snippet budgets proportionally to contextSize.
    // When singleDocumentFocus is enabled, dedicate the full document budget
    // to the active document and omit workspace file lists / cross-note snippets.
    final int docCharBudget = singleDocumentFocus
        ? (contextSize >= 16384
            ? 26000
            : (contextSize >= 8192 ? 14000 : 6000))
        : (contextSize >= 16384
            ? 22000
            : (contextSize >= 8192
                ? 14000
                : (contextSize >= 4096 ? 6500 : 3000)));
    final int effectiveMaxBlocks = maxBlocks ??
        (contextSize >= 8192 ? 12 : (contextSize >= 4096 ? 8 : 4));
    final int snippetCharBudget = contextSize >= 8192
        ? 650
        : (contextSize >= 4096 ? 500 : 350);

    // 1. Document Context (active open document or scoped notes)
    final hasActiveDoc = currentDocContent != null && currentDocContent.trim().isNotEmpty;
    if (hasActiveDoc) {
      final bundleRoot = currentDocUri != null
          ? TextBundleService.bundleRootForFile(currentDocUri)
          : null;
      final docTitle = bundleRoot != null
          ? p.basename(bundleRoot)
          : (currentDocUri != null
              ? p.basename(currentDocUri)
              : (parentFolder != null ? 'Scoped Folder Notes: $parentFolder' : 'Workspace Notes'));
      final headerLabel = singleDocumentFocus
          ? '=== Focused Single Document Context ($docTitle) ==='
          : '=== Active Document Context ($docTitle) ===';
      buffer.writeln(headerLabel);
      final safeContent = currentDocContent.length > docCharBudget
          ? '${currentDocContent.substring(0, docCharBudget)}\n...[truncated]'
          : currentDocContent;
      buffer.writeln(safeContent);
      buffer.writeln('==========================================');
      buffer.writeln();
    }

    if (singleDocumentFocus) {
      return buffer.toString().trim();
    }

    // 2. Directory structure / files in workspace (exclude models & binary files, up to 150 files)
    if (directoryFiles != null && directoryFiles.isNotEmpty) {
      final filteredFiles = directoryFiles
          .where((f) {
            final lower = f.toLowerCase();
            final isModelDir = lower.contains('models/') ||
                lower.contains('models\\') ||
                lower == 'models';
            final isBinary = lower.endsWith('.gguf') ||
                lower.endsWith('.litertlm') ||
                lower.endsWith('.bin') ||
                lower.endsWith('.task') ||
                lower.endsWith('.apk') ||
                lower.endsWith('.zip') ||
                lower.endsWith('.tar') ||
                lower.endsWith('.db');
            return !isModelDir && !isBinary;
          })
          .take(150)
          .toList();

      if (filteredFiles.isNotEmpty) {
        final isScoped = parentFolder != null &&
            parentFolder.isNotEmpty &&
            parentFolder.toLowerCase() != 'all' &&
            parentFolder.toLowerCase() != 'root';
        final headerTitle = isScoped
            ? 'NOTES IN FOLDER "$parentFolder" (${filteredFiles.length} files)'
            : 'WORKSPACE NOTES LIST Across All Folders (${filteredFiles.length} files)';

        buffer.writeln('=== $headerTitle ===');
        for (final f in filteredFiles) {
          buffer.writeln('- $f');
        }
        buffer.writeln('============================');
        buffer.writeln();
      }
    }

    // 3. Perform search across workspace / directory (capped snippets)
    if (query.trim().isNotEmpty) {
      try {
        final cleanQuery = query
            .replaceAll(RegExp(r'[^\p{L}\p{N}\s]', unicode: true), ' ')
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim();
        if (cleanQuery.isNotEmpty) {
          final effectiveFolder = (parentFolder != null &&
                  parentFolder.isNotEmpty &&
                  parentFolder.toLowerCase() != 'all' &&
                  parentFolder.toLowerCase() != 'root')
              ? parentFolder
              : null;
          final results = await _indexer.search(cleanQuery, parentFolder: effectiveFolder);
          final crossNoteResults = results
              .where((item) => currentDocUri == null || item.fileUri != currentDocUri)
              .take(effectiveMaxBlocks)
              .toList();

          if (crossNoteResults.isNotEmpty) {
            buffer.writeln('=== RELEVANT NOTES IN WORKSPACE ===');
            for (final item in crossNoteResults) {
              final folderPrefix = (item.parentFolder.isNotEmpty && item.parentFolder != 'root')
                  ? '${item.parentFolder}/'
                  : '';
              buffer.writeln('Note: $folderPrefix${item.fileName} (${item.headingContext}):');
              final safeSnippet = item.snippet.length > snippetCharBudget
                  ? '${item.snippet.substring(0, snippetCharBudget)}...'
                  : item.snippet;
              buffer.writeln(safeSnippet);
              buffer.writeln();
            }
            buffer.writeln('===================================');
          }
        }
      } catch (_) {}
    }

    return buffer.toString().trim();
  }
}
