import 'dart:io';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:quill_papyrus_ai/services/textbundle_service.dart';

/// Export format used when sharing a `.textbundle` directory as a single file.
enum TextBundleShareFormat {
  /// Standard TextBundle v2 compressed package (`.textpack`).
  textpack,

  /// Universal `.zip` archive containing `<name>.textbundle/`.
  zip,

  /// Standalone Markdown file extracted from the TextBundle (`<name>.md`).
  markdown,
}

/// Outcome of a file share operation.
class ShareResult {
  final bool success;
  final String message;
  final String? sharedFilePath;

  const ShareResult({
    required this.success,
    required this.message,
    this.sharedFilePath,
  });
}

/// Shares native Markdown files, TextBundles (as `.textpack`, `.zip`, or `.md`),
/// and other workspace files via the OS share sheet (Android) or file manager (desktop).
class ShareService {
  ShareService._();
  static final ShareService instance = ShareService._();

  static const MethodChannel _channel =
      MethodChannel('com.jessiejensen.quill_papyrus_ai/share');

  /// Resolves a broadly compatible MIME type so email clients, SMS/MMS/RCS
  /// messaging apps, and file-sharing targets all appear in the OS share sheet
  /// while preserving the original file extension.
  static String resolveMimeType(String filePath) {
    final ext = p.extension(filePath).toLowerCase();
    return switch (ext) {
      '.md' || '.markdown' || '.txt' => 'text/plain',
      '.zip' || '.textpack' => 'application/zip',
      '.pdf' => 'application/pdf',
      '.html' || '.htm' => 'text/html',
      '.jpg' || '.jpeg' => 'image/jpeg',
      '.png' => 'image/png',
      '.webp' => 'image/webp',
      '.gif' => 'image/gif',
      '.mp3' => 'audio/mpeg',
      '.m4a' => 'audio/mp4',
      '.wav' => 'audio/wav',
      _ => '*/*',
    };
  }

  /// Prepares a single shareable file from a `.textbundle` directory in a
  /// temporary staging directory without cluttering the user's vault.
  static Future<File> prepareTextBundleForShare({
    required String bundleDirPath,
    required TextBundleShareFormat format,
    Directory? stagingRoot,
  }) async {
    final bundleDir = Directory(bundleDirPath);
    if (!await bundleDir.exists()) {
      throw FileSystemException('TextBundle directory not found', bundleDirPath);
    }

    final root = stagingRoot ?? await getTemporaryDirectory();
    final shareDir = Directory(p.join(root.path, 'quill_share'));
    if (!await shareDir.exists()) {
      await shareDir.create(recursive: true);
    } else {
      // Prune staged share files older than 24h so temp storage doesn't grow unbounded
      try {
        final cutoff = DateTime.now().subtract(const Duration(hours: 24));
        await for (final entity in shareDir.list(followLinks: false)) {
          if (entity is File) {
            final stat = await entity.stat();
            if (stat.modified.isBefore(cutoff)) {
              await entity.delete();
            }
          }
        }
      } catch (_) {}
    }

    final rawName = p.basename(bundleDirPath);
    final baseName = rawName.toLowerCase().endsWith('.textbundle')
        ? rawName.substring(0, rawName.length - '.textbundle'.length)
        : rawName;

    switch (format) {
      case TextBundleShareFormat.textpack:
        final outPath = p.join(shareDir.path, '$baseName.textpack');
        return TextBundleService.exportTextBundle(
          bundleDirPath: bundleDirPath,
          outputPath: outPath,
        );
      case TextBundleShareFormat.zip:
        final outPath = p.join(shareDir.path, '$baseName.zip');
        return TextBundleService.exportTextBundle(
          bundleDirPath: bundleDirPath,
          outputPath: outPath,
        );
      case TextBundleShareFormat.markdown:
        final mdFile = await TextBundleService.findMarkdownFile(bundleDirPath);
        if (mdFile == null || !await mdFile.exists()) {
          throw FileSystemException(
            'No Markdown file found inside TextBundle',
            bundleDirPath,
          );
        }
        final outPath = p.join(shareDir.path, '$baseName.md');
        final outFile = File(outPath);
        final lowerSrc = mdFile.path.toLowerCase();
        if (lowerSrc.endsWith('.html') || lowerSrc.endsWith('.htm')) {
          final converted = TextBundleService.htmlToMarkdown(await mdFile.readAsString());
          await outFile.writeAsString(converted, flush: true);
        } else if (lowerSrc.endsWith('.rtf')) {
          final converted = TextBundleService.rtfToPlainText(await mdFile.readAsString());
          await outFile.writeAsString(converted, flush: true);
        } else {
          await outFile.writeAsBytes(await mdFile.readAsBytes(), flush: true);
        }
        return outFile;
    }
  }

  /// Shares a single file via the native Android share sheet (email, text
  /// messages, messaging apps, Nearby Share, etc.), or reveals it in the
  /// desktop file manager on Windows/macOS/Linux.
  static Future<ShareResult> shareFile({
    required String filePath,
    String? subject,
    bool? forceAndroidChannel,
  }) async {
    final file = File(filePath);
    if (!await file.exists()) {
      return ShareResult(
        success: false,
        message: 'File not found: ${p.basename(filePath)}',
      );
    }

    final fileName = p.basename(filePath);
    final mimeType = resolveMimeType(filePath);

    if (forceAndroidChannel ?? Platform.isAndroid) {
      try {
        await _channel.invokeMethod<bool>('shareFile', {
          'filePath': file.path,
          'mimeType': mimeType,
          'subject': subject ?? fileName,
        });
        return ShareResult(
          success: true,
          message: 'Sharing $fileName',
          sharedFilePath: file.path,
        );
      } on PlatformException catch (e) {
        return ShareResult(
          success: false,
          message: 'Could not share $fileName: ${e.message ?? e.code}',
        );
      } on MissingPluginException {
        return ShareResult(
          success: false,
          message: 'Share channel is not available on this platform',
        );
      }
    }

    if (Platform.isWindows) {
      try {
        final winPath = file.absolute.path.replaceAll('/', r'\');
        await Process.start(
          'explorer.exe',
          ['/select,', winPath],
          mode: ProcessStartMode.detached,
        );
        return ShareResult(
          success: true,
          message: 'Opened $fileName in File Explorer for sharing',
          sharedFilePath: file.absolute.path,
        );
      } catch (e) {
        return ShareResult(
          success: false,
          message: 'Could not open File Explorer: $e',
        );
      }
    }

    if (Platform.isMacOS) {
      try {
        await Process.run('open', ['-R', file.path]);
        return ShareResult(
          success: true,
          message: 'Revealed $fileName in Finder for sharing',
          sharedFilePath: file.path,
        );
      } catch (e) {
        return ShareResult(
          success: false,
          message: 'Could not reveal file in Finder: $e',
        );
      }
    }

    return ShareResult(
      success: false,
      message: 'System share sheet is not available on this platform',
    );
  }

  /// Packages a `.textbundle` directory into the requested native format
  /// (`.textpack`, `.zip`, or `.md`) and launches the system share sheet.
  static Future<ShareResult> shareTextBundle({
    required String bundleDirPath,
    required TextBundleShareFormat format,
    Directory? stagingRoot,
    bool? forceAndroidChannel,
  }) async {
    try {
      final prepared = await prepareTextBundleForShare(
        bundleDirPath: bundleDirPath,
        format: format,
        stagingRoot: stagingRoot,
      );
      return await shareFile(
        filePath: prepared.path,
        subject: p.basename(prepared.path),
        forceAndroidChannel: forceAndroidChannel,
      );
    } catch (e) {
      return ShareResult(
        success: false,
        message: 'Failed to prepare TextBundle for sharing: $e',
      );
    }
  }
}
