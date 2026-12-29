import 'package:quill_papyrus_ai/models/file_node.dart';
import 'package:quill_papyrus_ai/services/database_service.dart';
import 'package:quill_papyrus_ai/services/saf_storage_service.dart';
import 'package:quill_papyrus_ai/services/textbundle_service.dart';
import 'package:quill_papyrus_ai/services/frontmatter_service.dart';

class DocumentChunk {
  final String heading;
  final String content;
  final int level;

  DocumentChunk({
    required this.heading,
    required this.content,
    required this.level,
  });
}

class SearchResult {
  final String fileUri;
  final String fileName;
  final String parentFolder;
  final String headingContext;
  final String snippet;
  final String tags;
  final String topics;

  SearchResult({
    required this.fileUri,
    required this.fileName,
    required this.parentFolder,
    required this.headingContext,
    required this.snippet,
    required this.tags,
    this.topics = '',
  });
}

class IndexerService {
  final DatabaseService _dbService = DatabaseService.instance;

  Future<void> indexFile(String fileUri, String fileName, String parentFolder, String content) async {
    final frontMatter = FrontMatterService.parse(content);
    final tags = frontMatter?.tags.join(',') ?? '';
    final topics = frontMatter?.topics.join(',') ?? '';
    final plainContent = FrontMatterService.stripFrontMatter(content);
    final normalizedFolder = parentFolder.replaceAll(r'\', '/');

    final chunks = _chunkByHeadings(plainContent);
    final rows = chunks
        .map((chunk) => <String, Object?>{
              'file_uri': fileUri,
              'file_name': fileName,
              'parent_folder': normalizedFolder,
              'heading_context': chunk.heading,
              'content': chunk.content,
              'tags': tags,
              'topics': topics,
            })
        .toList();

    await _dbService.replaceFileInWorkspaceIndex(fileUri, rows);
  }

  Future<void> indexWorkspace(FileNode root, SafStorageService storage) async {
    await _dbService.clearWorkspaceIndex();

    Future<void> processNode(FileNode node, String currentParent) async {
      final nameLower = node.name.toLowerCase();
      if (nameLower == 'models' || (node.name.startsWith('.') && nameLower != '.skills')) {
        return; // Skip models folder and hidden folders (except .skills)
      }

      if (node.isTextBundle) {
        try {
          final mdFile = await TextBundleService.findMarkdownFile(node.uri);
          if (mdFile != null) {
            final content = await storage.readFile(mdFile.path);
            await indexFile(mdFile.path, node.name, currentParent, content);
          }
        } catch (_) {}
      } else if (node.isDirectory) {
        final folderName = node.path.isNotEmpty ? node.path.replaceAll(r'\', '/') : 'root';
        for (final child in node.children) {
          await processNode(child, folderName);
        }
      } else if (nameLower.endsWith('.md') || nameLower.endsWith('.markdown')) {
        try {
          final content = await storage.readFile(node.uri);
          await indexFile(node.uri, node.name, currentParent, content);
        } catch (_) {}
      }
    }

    await processNode(root, 'root');
  }

  Future<void> removeFile(String fileUri) async {
    await _dbService.deleteFromWorkspaceIndex(fileUri);
  }

  Future<List<SearchResult>> search(String query, {String? parentFolder}) async {
    final results = await _dbService.searchWorkspace(query, parentFolder: parentFolder);
    
    return results.map((row) {
      return SearchResult(
        fileUri: row['file_uri']?.toString() ?? '',
        fileName: row['file_name']?.toString() ?? '',
        parentFolder: row['parent_folder']?.toString() ?? '',
        headingContext: row['heading_context']?.toString() ?? '',
        snippet: row['content']?.toString() ?? '',
        tags: row['tags']?.toString() ?? '',
        topics: row['topics']?.toString() ?? '',
      );
    }).toList();
  }

  List<DocumentChunk> _chunkByHeadings(String content) {
    final chunks = <DocumentChunk>[];
    final normalized = content.replaceAll('\r\n', '\n');
    final lines = normalized.split('\n');

    String currentHeading = 'Document Start';
    int currentLevel = 0;
    bool hasHeading = false;
    final currentContent = StringBuffer();

    for (final line in lines) {
      final match = RegExp(r'^(#{1,6})\s+(.*)').firstMatch(line);

      if (match != null) {
        if (currentContent.isNotEmpty || hasHeading) {
          chunks.add(DocumentChunk(
            heading: currentHeading,
            content: currentContent.toString().trim(),
            level: currentLevel,
          ));
          currentContent.clear();
        }

        currentLevel = match.group(1)!.length;
        currentHeading = match.group(2)!.trim();
        hasHeading = true;
      } else {
        currentContent.writeln(line);
      }
    }

    if (currentContent.isNotEmpty || hasHeading) {
      chunks.add(DocumentChunk(
        heading: currentHeading,
        content: currentContent.toString().trim(),
        level: currentLevel,
      ));
    }

    return chunks.isNotEmpty ? chunks : [DocumentChunk(heading: 'Document Start', content: normalized, level: 0)];
  }
}
