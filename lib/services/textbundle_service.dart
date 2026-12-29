import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:quill_papyrus_ai/services/asset_resolver_service.dart';

/// Metadata for a single file or directory entry inside a `.zip` or `.textpack` archive.
class ArchiveEntryInfo {
  final String name;
  final int size;
  final bool isDirectory;

  const ArchiveEntryInfo({
    required this.name,
    required this.size,
    required this.isDirectory,
  });

  String get baseName => p.basename(name.endsWith('/') ? name.substring(0, name.length - 1) : name);

  bool get isMarkdown {
    final lower = name.toLowerCase();
    return lower.endsWith('.md') || lower.endsWith('.markdown') || lower.endsWith('.txt');
  }

  bool get isPrimaryText {
    final lower = name.toLowerCase();
    return isMarkdown ||
        lower.endsWith('.fountain') ||
        lower.endsWith('.org') ||
        lower.endsWith('.rst') ||
        lower.endsWith('.html') ||
        lower.endsWith('.htm') ||
        lower.endsWith('.rtf');
  }

  bool get isJson => name.toLowerCase().endsWith('.json');

  bool get isImage => AssetResolverService.isImage(name);

  bool get isPdf => name.toLowerCase().endsWith('.pdf');

  bool get isTextPreviewable => isMarkdown || isJson || name.toLowerCase().endsWith('.yaml') || name.toLowerCase().endsWith('.yml');
}

/// Manages TextBundle v2 (`.textbundle`), TextPack (`.textpack`), and `.zip` archives,
/// as well as copying/embedding images into documents.
class TextBundleService {
  static const String defaultInfoJson = '''{
  "version": 2,
  "type": "net.daringfireball.markdown",
  "transient": false,
  "creatorIdentifier": "com.quillpapyrus.ai"
}
''';

  static bool isTextBundlePath(String path) =>
      path.toLowerCase().endsWith('.textbundle');

  static bool isTextPackPath(String path) =>
      path.toLowerCase().endsWith('.textpack');

  static bool isZipPath(String path) =>
      path.toLowerCase().endsWith('.zip');

  static bool isArchivePath(String path) =>
      isTextPackPath(path) || isZipPath(path);

  /// If [filePath] is inside a `*.textbundle/` directory, returns that `.textbundle` directory path.
  static String? bundleRootForFile(String filePath) {
    var current = p.dirname(filePath);
    for (int i = 0; i < 6; i++) {
      if (isTextBundlePath(current)) return current;
      final parent = p.dirname(current);
      if (parent == current) break;
      current = parent;
    }
    return null;
  }

  static const Set<String> _alreadyCompressedExtensions = {
    '.jpg', '.jpeg', '.png', '.webp', '.gif', '.heic', '.heif', '.avif',
    '.mp3', '.m4a', '.aac', '.ogg', '.opus', '.flac',
    '.mp4', '.mov', '.m4v', '.webm', '.mkv', '.avi',
    '.zip', '.textpack', '.gz', '.bz2', '.xz', '.7z', '.rar',
    '.pdf', '.docx', '.xlsx', '.pptx', '.epub', '.woff2',
  };

  /// Returns true if [filePath] is already a compressed media, document, or archive format
  /// and should be stored uncompressed (ZIP STORE) to avoid wasted CPU and size bloat.
  static bool isAlreadyCompressed(String filePath) {
    return _alreadyCompressedExtensions.contains(p.extension(filePath).toLowerCase());
  }

  static const List<String> _primaryTextCandidates = [
    'text.markdown',
    'text.md',
    'text.txt',
    'text.fountain',
    'text.org',
    'text.rst',
    'text.html',
    'text.htm',
    'text.rtf',
  ];

  /// Finds the primary text file inside a `.textbundle` directory
  /// (`text.markdown`, `text.md`, `text.txt`, `text.fountain`, `text.html`, `text.rtf`, etc.).
  static Future<File?> findMarkdownFile(String bundleDirPath) async {
    final dir = Directory(bundleDirPath);
    if (!await dir.exists()) return null;

    for (final candidate in _primaryTextCandidates) {
      final file = File(p.join(bundleDirPath, candidate));
      if (await file.exists()) return file;
    }

    await for (final entity in dir.list(followLinks: false)) {
      if (entity is File) {
        final lower = p.basename(entity.path).toLowerCase();
        if (lower.endsWith('.markdown') ||
            lower.endsWith('.md') ||
            lower.endsWith('.txt') ||
            lower.endsWith('.fountain') ||
            lower.endsWith('.html') ||
            lower.endsWith('.htm') ||
            lower.endsWith('.rtf')) {
          return entity;
        }
      }
    }
    return null;
  }

  /// Synchronous variant of [findMarkdownFile] for quick UI lookups.
  static File? findMarkdownFileSync(String bundleDirPath) {
    final dir = Directory(bundleDirPath);
    if (!dir.existsSync()) return null;

    for (final candidate in _primaryTextCandidates) {
      final file = File(p.join(bundleDirPath, candidate));
      if (file.existsSync()) return file;
    }

    for (final entity in dir.listSync(followLinks: false)) {
      if (entity is File) {
        final lower = p.basename(entity.path).toLowerCase();
        if (lower.endsWith('.markdown') ||
            lower.endsWith('.md') ||
            lower.endsWith('.txt') ||
            lower.endsWith('.fountain') ||
            lower.endsWith('.html') ||
            lower.endsWith('.htm') ||
            lower.endsWith('.rtf')) {
          return entity;
        }
      }
    }
    return null;
  }

  /// Creates a new TextBundle v2 directory (`<title>.textbundle/`) with `info.json`, `assets/`, and `text.markdown`.
  /// Returns the created `text.markdown` file.
  static Future<File> createTextBundle({
    required String parentDir,
    required String title,
    String? initialContent,
  }) async {
    final safeBase = _sanitizeFileName(title.trim().isEmpty ? 'Untitled' : title.trim());
    final bundleBase = safeBase.toLowerCase().endsWith('.textbundle')
        ? safeBase
        : '$safeBase.textbundle';

    var bundleDir = Directory(p.join(parentDir, bundleBase));
    int counter = 2;
    while (await bundleDir.exists()) {
      final stem = bundleBase.substring(0, bundleBase.length - '.textbundle'.length);
      bundleDir = Directory(p.join(parentDir, '${stem}_$counter.textbundle'));
      counter++;
    }

    await bundleDir.create(recursive: true);
    await Directory(p.join(bundleDir.path, 'assets')).create(recursive: true);
    await File(p.join(bundleDir.path, 'info.json')).writeAsString(defaultInfoJson);

    final mdFile = File(p.join(bundleDir.path, 'text.markdown'));
    final headingTitle = title.trim().replaceAll(RegExp(r'\.textbundle$', caseSensitive: false), '');
    final body = initialContent ?? '# ${headingTitle.isEmpty ? 'Untitled' : headingTitle}\n\n';
    await mdFile.writeAsString(body);

    return mdFile;
  }

  /// Converts an existing `.md` note into a sibling `.textbundle` directory,
  /// moving the original `.md` file into the bundle as `text.markdown` (no leftover duplicate `.md`),
  /// copying any locally referenced images/media into `assets/`, and rewriting their Markdown links.
  static Future<File> convertMarkdownToTextBundle({
    required String mdFilePath,
    String? workspaceRoot,
  }) async {
    final sourceFile = File(mdFilePath);
    if (!await sourceFile.exists()) {
      throw FileSystemException('Markdown file not found', mdFilePath);
    }
    // Guard against nesting a .textbundle inside an existing .textbundle
    if (bundleRootForFile(mdFilePath) != null) {
      return sourceFile;
    }

    final parentDir = p.dirname(mdFilePath);
    final baseName = p.basenameWithoutExtension(mdFilePath);
    final rawContent = await sourceFile.readAsString();

    final safeBase = _sanitizeFileName(baseName.trim().isEmpty ? 'Untitled' : baseName.trim());
    final bundleBase = safeBase.toLowerCase().endsWith('.textbundle')
        ? safeBase
        : '$safeBase.textbundle';

    var bundleDirObj = Directory(p.join(parentDir, bundleBase));
    int counter = 2;
    while (await bundleDirObj.exists()) {
      final stem = bundleBase.substring(0, bundleBase.length - '.textbundle'.length);
      bundleDirObj = Directory(p.join(parentDir, '${stem}_$counter.textbundle'));
      counter++;
    }

    await bundleDirObj.create(recursive: true);
    final bundleDir = bundleDirObj.path;
    final assetsDir = p.join(bundleDir, 'assets');
    await Directory(assetsDir).create(recursive: true);
    await File(p.join(bundleDir, 'info.json')).writeAsString(defaultInfoJson);

    final copiedMap = <String, String>{};

    Future<String?> copyAsset(String rawTarget) async {
      final trimmed = rawTarget.trim();
      if (trimmed.isEmpty ||
          trimmed.startsWith('http://') ||
          trimmed.startsWith('https://') ||
          trimmed.startsWith('data:')) {
        return null;
      }
      if (copiedMap.containsKey(trimmed)) return copiedMap[trimmed];

      final resolved = AssetResolverService.resolvePath(
        rawPath: trimmed,
        currentDocUri: mdFilePath,
        workspaceRoot: workspaceRoot,
      );
      if (resolved == null) return null;
      final srcAsset = File(resolved);
      if (!await srcAsset.exists()) return null;

      final uniqueName = await _uniqueFileNameInDir(assetsDir, p.basename(srcAsset.path));
      await srcAsset.copy(p.join(assetsDir, uniqueName));
      final rel = 'assets/${uniqueName.replaceAll(' ', '%20')}';
      copiedMap[trimmed] = rel;
      return rel;
    }

    // Rewrite standard Markdown image embeds: ![alt](path)
    var updated = rawContent;
    final stdRegex = RegExp(r'!\[([^\]]*)\]\(([^)\n]+)\)');
    final stdMatches = stdRegex.allMatches(updated).toList();
    for (final m in stdMatches.reversed) {
      final alt = m.group(1) ?? '';
      final rawTarget = m.group(2) ?? '';
      final newRel = await copyAsset(rawTarget);
      if (newRel != null) {
        updated = updated.replaceRange(m.start, m.end, '![$alt]($newRel)');
      }
    }

    // Rewrite Obsidian-style media embeds: ![[filename.png]]
    final wikiRegex = RegExp(r'!\[\[([^\]\n]+)\]\]');
    final wikiMatches = wikiRegex.allMatches(updated).toList();
    for (final m in wikiMatches.reversed) {
      final rawTarget = (m.group(1) ?? '').split('|').first.trim();
      final newRel = await copyAsset(rawTarget);
      if (newRel != null) {
        final alt = p.basenameWithoutExtension(rawTarget);
        updated = updated.replaceRange(m.start, m.end, '![$alt]($newRel)');
      }
    }

    // Move the original .md file into the bundle as text.markdown so no duplicate remains
    final mdOutPath = p.join(bundleDir, 'text.markdown');
    File mdOutFile;
    try {
      mdOutFile = await sourceFile.rename(mdOutPath);
    } catch (_) {
      mdOutFile = File(mdOutPath);
      await mdOutFile.writeAsString(rawContent);
      if (await mdOutFile.exists() && await sourceFile.exists()) {
        await sourceFile.delete();
      }
    }

    if (updated != rawContent) {
      await mdOutFile.writeAsString(updated);
    }

    return mdOutFile;
  }

  /// Copies any file (image, audio, PDF, video, document, etc.) into the appropriate asset folder
  /// for [docUri] and returns its relative path, saved file path, and formatted Markdown link/embed.
  /// - Inside a `.textbundle`: saves into `<bundle>/assets/`.
  /// - Regular `.md` file: saves into `<workspaceRoot>/Assets/Images|VoiceNotes|Attachments/`.
  static Future<({String relativePath, String savedFilePath, String markdownEmbed})> importAttachmentForDocument({
    required String sourceFilePath,
    required String docUri,
    String? workspaceRoot,
    String? altText,
  }) async {
    final sourceFile = File(sourceFilePath);
    if (!await sourceFile.exists()) {
      throw FileSystemException('File not found', sourceFilePath);
    }

    final isImg = AssetResolverService.isImage(sourceFilePath) ||
        p.extension(sourceFilePath).toLowerCase() == '.svg';
    final isAud = AssetResolverService.isAudio(sourceFilePath);

    final bundleRoot = bundleRootForFile(docUri);
    final String targetDir;
    if (bundleRoot != null) {
      targetDir = p.join(bundleRoot, 'assets');
    } else if (workspaceRoot != null && workspaceRoot.isNotEmpty) {
      final sub = isImg ? 'Images' : (isAud ? 'VoiceNotes' : 'Attachments');
      targetDir = p.join(workspaceRoot, 'Assets', sub);
    } else {
      targetDir = p.join(p.dirname(docUri), 'assets');
    }

    await Directory(targetDir).create(recursive: true);
    final uniqueName = await _uniqueFileNameInDir(targetDir, p.basename(sourceFilePath));
    final savedPath = p.join(targetDir, uniqueName);
    await sourceFile.copy(savedPath);

    final relPath = bundleRoot != null
        ? 'assets/$uniqueName'
        : p.relative(savedPath, from: p.dirname(docUri)).replaceAll(r'\', '/');
    final encodedRelPath = relPath.replaceAll(' ', '%20');
    final cleanAlt = (altText != null && altText.trim().isNotEmpty)
        ? altText.trim()
        : (isImg || isAud ? p.basenameWithoutExtension(sourceFilePath) : uniqueName);

    final embed = (isImg || isAud)
        ? '![$cleanAlt]($encodedRelPath)'
        : '[$cleanAlt]($encodedRelPath)';

    return (
      relativePath: relPath,
      savedFilePath: savedPath,
      markdownEmbed: embed,
    );
  }

  /// Convenience wrapper for importing an image into [docUri].
  static Future<({String relativePath, String savedFilePath, String markdownEmbed})> importImageForDocument({
    required String sourceImagePath,
    required String docUri,
    String? workspaceRoot,
    String? altText,
  }) {
    return importAttachmentForDocument(
      sourceFilePath: sourceImagePath,
      docUri: docUri,
      workspaceRoot: workspaceRoot,
      altText: altText,
    );
  }

  /// Exports a `.textbundle` directory as a `.textpack` or `.zip` archive at [outputPath].
  /// Follows TextPack v2 conventions with `<bundleName>.textbundle/` as the archive root prefix.
  /// Already-compressed media/archives (JPG, PNG, MP4, M4A, PDF, ZIP, etc.) are stored with
  /// ZIP STORE (uncompressed) to avoid wasted CPU and size bloat; text/Markdown/JSON use DEFLATE.
  static Future<File> exportTextBundle({
    required String bundleDirPath,
    required String outputPath,
  }) async {
    final bundleDir = Directory(bundleDirPath);
    if (!await bundleDir.exists()) {
      throw FileSystemException('TextBundle directory not found', bundleDirPath);
    }

    final rawFolderName = p.basename(bundleDirPath);
    final bundleFolderName = rawFolderName.toLowerCase().endsWith('.textbundle')
        ? rawFolderName
        : '$rawFolderName.textbundle';
    final archive = Archive();

    await for (final entity in bundleDir.list(recursive: true, followLinks: false)) {
      if (entity is File) {
        final rel = p.relative(entity.path, from: bundleDirPath).replaceAll(r'\', '/');
        final bytes = await entity.readAsBytes();
        final entryName = '$bundleFolderName/$rel';
        final archiveFile = isAlreadyCompressed(rel)
            ? ArchiveFile.noCompress(entryName, bytes.length, bytes)
            : ArchiveFile(entryName, bytes.length, bytes);
        archive.addFile(archiveFile);
      }
    }

    // Ensure root info.json is present even if exporting a bare folder
    final expectedInfo = '$bundleFolderName/info.json'.toLowerCase();
    final hasInfo = archive.files.any((f) => f.name.toLowerCase() == expectedInfo);
    if (!hasInfo) {
      final infoBytes = utf8.encode(defaultInfoJson);
      archive.addFile(ArchiveFile('$bundleFolderName/info.json', infoBytes.length, infoBytes));
    }

    final encoded = ZipEncoder().encode(archive);
    final outFile = File(outputPath);
    await outFile.parent.create(recursive: true);
    await outFile.writeAsBytes(encoded, flush: true);
    return outFile;
  }

  /// Lightweight offline HTML-to-Markdown converter for importing `.html`/`.htm` files or bundles.
  static String htmlToMarkdown(String html) {
    var s = html;
    // Strip <script>, <style>, and <head> blocks
    s = s.replaceAll(RegExp(r'<(script|style|head)\b[^>]*>[\s\S]*?</\1>', caseSensitive: false), '');
    // Headings
    for (int level = 1; level <= 6; level++) {
      final hashes = '#' * level;
      s = s.replaceAllMapped(
        RegExp('<h$level\\b[^>]*>([\\s\\S]*?)</h$level>', caseSensitive: false),
        (m) => '\n\n$hashes ${_stripHtmlTags(m.group(1) ?? '').trim()}\n\n',
      );
    }
    // Images: <img src="..." alt="...">
    s = s.replaceAllMapped(
      RegExp(r'<img\b([^>]*)>', caseSensitive: false),
      (m) {
        final attrs = m.group(1) ?? '';
        final src = RegExp(r'''src\s*=\s*(?:"([^"]*)"|'([^']*)')''', caseSensitive: false).firstMatch(attrs);
        final alt = RegExp(r'''alt\s*=\s*(?:"([^"]*)"|'([^']*)')''', caseSensitive: false).firstMatch(attrs);
        final srcVal = (src?.group(1) ?? src?.group(2) ?? '').trim();
        final altVal = (alt?.group(1) ?? alt?.group(2) ?? '').trim();
        return srcVal.isEmpty ? '' : '![$altVal]($srcVal)';
      },
    );
    // Links: <a href="...">text</a>
    s = s.replaceAllMapped(
      RegExp(r'''<a\b[^>]*href\s*=\s*(?:"([^"]*)"|'([^']*)')[^>]*>([\s\S]*?)</a>''', caseSensitive: false),
      (m) {
        final href = (m.group(1) ?? m.group(2) ?? '').trim();
        final label = _stripHtmlTags(m.group(3) ?? '').trim();
        return href.isEmpty ? label : '[$label]($href)';
      },
    );
    // Bold, italic, inline code
    s = s.replaceAllMapped(
      RegExp(r'<(strong|b)\b[^>]*>([\s\S]*?)</\1>', caseSensitive: false),
      (m) => '**${_stripHtmlTags(m.group(2) ?? '').trim()}**',
    );
    s = s.replaceAllMapped(
      RegExp(r'<(em|i)\b[^>]*>([\s\S]*?)</\1>', caseSensitive: false),
      (m) => '*${_stripHtmlTags(m.group(2) ?? '').trim()}*',
    );
    s = s.replaceAllMapped(
      RegExp(r'<code\b[^>]*>([\s\S]*?)</code>', caseSensitive: false),
      (m) => '`${_stripHtmlTags(m.group(1) ?? '').trim()}`',
    );
    // Blockquotes & list items
    s = s.replaceAllMapped(
      RegExp(r'<blockquote\b[^>]*>([\s\S]*?)</blockquote>', caseSensitive: false),
      (m) => '\n> ${_stripHtmlTags(m.group(1) ?? '').trim().replaceAll('\n', '\n> ')}\n',
    );
    s = s.replaceAllMapped(
      RegExp(r'<li\b[^>]*>([\s\S]*?)</li>', caseSensitive: false),
      (m) => '\n- ${_stripHtmlTags(m.group(1) ?? '').trim()}',
    );
    // Line breaks and paragraphs
    s = s.replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n');
    s = s.replaceAll(RegExp(r'</(p|div|tr|section|article)>', caseSensitive: false), '\n\n');
    s = _stripHtmlTags(s);
    s = _unescapeHtmlEntities(s);
    s = s.replaceAll(RegExp(r'[ \t]+\n'), '\n');
    s = s.replaceAll(RegExp(r'\n{3,}'), '\n\n');
    return s.trim();
  }

  static String _stripHtmlTags(String input) => input.replaceAll(RegExp(r'<[^>]+>'), '');

  static String _unescapeHtmlEntities(String input) {
    return input
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&apos;', "'");
  }

  /// Lightweight offline RTF-to-plain-text converter for importing `.rtf` files or bundles.
  static String rtfToPlainText(String rtf) {
    if (!rtf.trimLeft().startsWith(r'{\rtf')) return rtf.trim();
    final out = StringBuffer();
    final len = rtf.length;
    int i = 0;
    int skipGroupDepth = 0;
    int depth = 0;
    const skippedDestinations = {
      'fonttbl', 'colortbl', 'stylesheet', 'info', 'pict', 'object', 'header', 'footer', 'listtable', 'listoverridetable',
    };

    while (i < len) {
      final ch = rtf[i];
      if (ch == r'\' && skipGroupDepth > 0) {
        // Consume escaped braces/backslashes inside skipped groups so depth stays accurate
        i += (i + 1 < len) ? 2 : 1;
      } else if (ch == '{') {
        depth++;
        if (skipGroupDepth == 0) {
          // Check if this group starts with \* or a skipped destination
          final ahead = rtf.substring(i + 1, (i + 25).clamp(0, len));
          if (ahead.startsWith(r'\*')) {
            skipGroupDepth = depth;
          } else {
            final destMatch = RegExp(r'^\\([a-zA-Z]+)').firstMatch(ahead);
            if (destMatch != null && skippedDestinations.contains(destMatch.group(1))) {
              skipGroupDepth = depth;
            }
          }
        }
        i++;
      } else if (ch == '}') {
        if (skipGroupDepth == depth) skipGroupDepth = 0;
        depth = (depth - 1).clamp(0, 1000);
        i++;
      } else if (skipGroupDepth > 0) {
        i++;
      } else if (ch == r'\') {
        if (i + 1 >= len) break;
        final next = rtf[i + 1];
        if (next == r'\' || next == '{' || next == '}') {
          out.write(next);
          i += 2;
        } else if (next == '~') {
          out.write(' ');
          i += 2;
        } else if (next == "'") {
          // Hex escape \'xx
          if (i + 3 < len) {
            final code = int.tryParse(rtf.substring(i + 2, i + 4), radix: 16);
            if (code != null) out.writeCharCode(code);
            i += 4;
          } else {
            i += 2;
          }
        } else if (next == '\r' || next == '\n') {
          out.writeln();
          i += 2;
        } else {
          final ctrlMatch = RegExp(r'^\\([a-zA-Z]+)(-?\d+)? ?').firstMatch(rtf.substring(i));
          if (ctrlMatch != null) {
            final word = ctrlMatch.group(1)!;
            final param = ctrlMatch.group(2);
            i += ctrlMatch.group(0)!.length;
            if (word == 'par' || word == 'line') {
              out.writeln();
            } else if (word == 'tab') {
              out.write('\t');
            } else if (word == 'u' && param != null) {
              var code = int.tryParse(param);
              if (code != null) {
                if (code < 0) code += 65536;
                out.writeCharCode(code);
              }
              // Skip mandatory RTF replacement fallback char (default \uc1)
              if (i < len) {
                if (rtf[i] == r'\' && i + 3 < len && rtf[i + 1] == "'") {
                  i += 4;
                } else if (rtf[i] != '{' && rtf[i] != '}' && rtf[i] != r'\') {
                  i += 1;
                }
              }
            }
          } else {
            i += 2;
          }
        }
      } else if (ch == '\r' || ch == '\n') {
        i++;
      } else {
        out.write(ch);
        i++;
      }
    }

    return out.toString().replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
  }

  /// Lists all entries inside a `.zip` or `.textpack` file without extracting to disk.
  static Future<List<ArchiveEntryInfo>> listArchiveEntries(String archivePath) async {
    final file = File(archivePath);
    if (!await file.exists()) return const [];
    final bytes = await file.readAsBytes();
    final archive = ZipDecoder().decodeBytes(bytes);

    final entries = <ArchiveEntryInfo>[];
    for (final entry in archive) {
      final normalizedName = entry.name.replaceAll(r'\', '/');
      if (normalizedName.startsWith('__MACOSX/') || p.basename(normalizedName) == '.DS_Store') {
        continue;
      }
      entries.add(ArchiveEntryInfo(
        name: normalizedName,
        size: entry.size,
        isDirectory: !entry.isFile,
      ));
    }

    entries.sort((a, b) {
      if (a.isDirectory != b.isDirectory) return a.isDirectory ? -1 : 1;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return entries;
  }

  /// Reads raw bytes for a single entry inside a `.zip` or `.textpack` archive.
  static Future<Uint8List?> readBytesEntryFromArchive(String archivePath, String entryName) async {
    final file = File(archivePath);
    if (!await file.exists()) return null;
    final bytes = await file.readAsBytes();
    final archive = ZipDecoder().decodeBytes(bytes);
    final target = entryName.replaceAll(r'\', '/');

    for (final entry in archive) {
      if (entry.isFile && entry.name.replaceAll(r'\', '/') == target) {
        return Uint8List.fromList(entry.content as List<int>);
      }
    }
    return null;
  }

  /// Reads a UTF-8 text entry inside a `.zip` or `.textpack` archive.
  static Future<String?> readTextEntryFromArchive(String archivePath, String entryName) async {
    final bytes = await readBytesEntryFromArchive(archivePath, entryName);
    if (bytes == null) return null;
    return utf8.decode(bytes, allowMalformed: true);
  }

  /// Checks whether a `.zip` or `.textpack` archive contains a TextBundle structure (`info.json` + primary text or `.textbundle/` root).
  static bool archiveContainsTextBundle(List<ArchiveEntryInfo> entries) {
    final hasInfo = entries.any((e) => !e.isDirectory && e.baseName.toLowerCase() == 'info.json');
    final hasBundleDir = entries.any((e) => e.name.toLowerCase().contains('.textbundle/'));
    final hasPrimaryText = entries.any((e) => !e.isDirectory && e.isPrimaryText);
    return (hasInfo && hasPrimaryText) || hasBundleDir;
  }

  /// Safely extracts a `.textpack` (or zipped `.textbundle`) into `<destinationDir>/<name>.textbundle/`.
  /// Protects against Zip Slip path traversal.
  static Future<Directory> extractTextPackToWorkspace({
    required String archivePath,
    required String destinationDir,
  }) async {
    final file = File(archivePath);
    if (!await file.exists()) {
      throw FileSystemException('Archive not found', archivePath);
    }

    final bytes = await file.readAsBytes();
    final archive = ZipDecoder().decodeBytes(bytes);

    final rawBase = p.basenameWithoutExtension(archivePath);
    final cleanBase = _sanitizeFileName(rawBase.replaceAll(RegExp(r'\.textbundle$', caseSensitive: false), ''));
    var bundleDir = Directory(p.join(destinationDir, '$cleanBase.textbundle'));
    int counter = 2;
    while (await bundleDir.exists()) {
      bundleDir = Directory(p.join(destinationDir, '${cleanBase}_$counter.textbundle'));
      counter++;
    }
    await bundleDir.create(recursive: true);

    // Detect if entries live inside a `<something>.textbundle/` prefix (even nested or with leading slash)
    String? stripPrefix;
    for (final entry in archive) {
      final norm = entry.name.replaceAll(r'\', '/').replaceFirst(RegExp(r'^/+'), '');
      if (norm.startsWith('__MACOSX/') || p.basename(norm) == '.DS_Store') continue;
      final segments = norm.split('/');
      final bundleIdx = segments.indexWhere((s) => s.toLowerCase().endsWith('.textbundle'));
      if (bundleIdx != -1) {
        stripPrefix = '${segments.sublist(0, bundleIdx + 1).join('/')}/';
        break;
      }
    }

    final canonicalRoot = p.canonicalize(bundleDir.path);
    for (final entry in archive) {
      var rel = entry.name.replaceAll(r'\', '/').replaceFirst(RegExp(r'^/+'), '');
      if (rel.startsWith('__MACOSX/') || p.basename(rel) == '.DS_Store') continue;
      if (stripPrefix != null && rel.startsWith(stripPrefix)) {
        rel = rel.substring(stripPrefix.length);
      }
      rel = rel.replaceFirst(RegExp(r'^/+'), '');
      if (rel.isEmpty) continue;

      final outPath = p.canonicalize(p.join(canonicalRoot, rel));
      if (entry.isFile) {
        if (!p.isWithin(canonicalRoot, outPath)) {
          continue; // Prevent Zip Slip and overwriting canonicalRoot directory
        }
        final outFile = File(outPath);
        await outFile.parent.create(recursive: true);
        await outFile.writeAsBytes(entry.content as List<int>, flush: true);
      } else {
        if (!p.isWithin(canonicalRoot, outPath) && outPath != canonicalRoot) {
          continue;
        }
        await Directory(outPath).create(recursive: true);
      }
    }

    // Ensure valid TextBundle v2 structure
    final infoFile = File(p.join(bundleDir.path, 'info.json'));
    if (!await infoFile.exists()) {
      await infoFile.writeAsString(defaultInfoJson);
    }
    final assetsDir = Directory(p.join(bundleDir.path, 'assets'));
    if (!await assetsDir.exists()) {
      await assetsDir.create(recursive: true);
    }

    return bundleDir;
  }

  /// Safely extracts any `.zip` archive into `<destinationDir>/<zipBaseName>/`.
  /// Protects against Zip Slip path traversal.
  static Future<Directory> extractZipToDirectory({
    required String zipPath,
    required String destinationDir,
  }) async {
    final file = File(zipPath);
    if (!await file.exists()) {
      throw FileSystemException('ZIP file not found', zipPath);
    }

    final bytes = await file.readAsBytes();
    final archive = ZipDecoder().decodeBytes(bytes);

    final cleanBase = _sanitizeFileName(p.basenameWithoutExtension(zipPath));
    var outDir = Directory(p.join(destinationDir, cleanBase));
    int counter = 2;
    while (await outDir.exists()) {
      outDir = Directory(p.join(destinationDir, '${cleanBase}_$counter'));
      counter++;
    }
    await outDir.create(recursive: true);

    final canonicalRoot = p.canonicalize(outDir.path);
    for (final entry in archive) {
      final rel = entry.name.replaceAll(r'\', '/').replaceFirst(RegExp(r'^/+'), '');
      if (rel.isEmpty || rel.startsWith('__MACOSX/') || p.basename(rel) == '.DS_Store') {
        continue;
      }

      final outPath = p.canonicalize(p.join(canonicalRoot, rel));
      if (entry.isFile) {
        if (!p.isWithin(canonicalRoot, outPath)) {
          continue; // Prevent Zip Slip and overwriting canonicalRoot directory
        }
        final outFile = File(outPath);
        await outFile.parent.create(recursive: true);
        await outFile.writeAsBytes(entry.content as List<int>, flush: true);
      } else {
        if (!p.isWithin(canonicalRoot, outPath) && outPath != canonicalRoot) {
          continue;
        }
        await Directory(outPath).create(recursive: true);
      }
    }

    return outDir;
  }

  static String _sanitizeFileName(String raw) {
    final cleaned = raw
        .replaceAll(RegExp(r'[<>:"/\\|?*]'), '_')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return cleaned.isEmpty ? 'Untitled' : cleaned;
  }

  static Future<String> _uniqueFileNameInDir(String dirPath, String fileName) async {
    final safeName = _sanitizeFileName(fileName);
    final ext = p.extension(safeName);
    final stem = p.basenameWithoutExtension(safeName);
    var candidate = safeName;
    int counter = 2;
    while (await File(p.join(dirPath, candidate)).exists()) {
      candidate = '${stem}_$counter$ext';
      counter++;
    }
    return candidate;
  }
}
