import 'dart:io';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:quill_papyrus_ai/providers/ai_provider.dart';
import 'package:quill_papyrus_ai/providers/workspace_provider.dart';
import 'package:quill_papyrus_ai/services/ai_service.dart';
import 'package:quill_papyrus_ai/services/asset_resolver_service.dart';
import 'package:quill_papyrus_ai/services/image_preprocess_service.dart';
import 'package:quill_papyrus_ai/services/pdf_service.dart';
import 'package:quill_papyrus_ai/services/quick_note_service.dart';
import 'package:quill_papyrus_ai/services/textbundle_service.dart';

class IngestResult {
  final String sourcePath;
  final String archivedPath;
  final List<String> croppedArtworkPaths;
  final String transcribedText;
  final String? targetDailyLogPath;

  IngestResult({
    required this.sourcePath,
    required this.archivedPath,
    required this.croppedArtworkPaths,
    required this.transcribedText,
    this.targetDailyLogPath,
  });
}

class IngestService {
  final Ref _ref;
  final QuickNoteService _quickNoteService;
  final AiService _aiService;

  IngestService(this._ref, this._quickNoteService, this._aiService);

  /// Ingests an incoming journal page image or PDF export into the vault
  Future<IngestResult?> ingestFile({
    required String filePath,
    String? sourceMedium, // 'Kindle Scribe', 'Paper Journal', 'OneNote'
    Function(String stage)? onProgress,
  }) async {
    try {
      final file = File(filePath);
      if (!await file.exists()) return null;

      onProgress?.call('Ensuring vault folders...');
      final dirs = await _quickNoteService.ensureVaultDirectories();
      final sketchesDir = dirs['sketches']!;
      final rawExportsDir = dirs['rawExports']!;

      // 1. Archive original raw file
      onProgress?.call('Archiving raw export...');
      final originalFileName = p.basename(filePath);
      final baseNameNoExt = p.basenameWithoutExtension(filePath);
      final now = DateTime.now();
      final timestamp = '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}_${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}${now.second.toString().padLeft(2, '0')}';
      final archivedFileName = '${timestamp}_$originalFileName';
      final archivedPath = p.join(rawExportsDir, archivedFileName);
      await file.copy(archivedPath);

      final ext = p.extension(filePath).toLowerCase();
      // rawExportsDir is <root>/Assets/Raw-Exports, so vault root is two levels up
      final workspaceRoot = _ref.read(workspaceProvider).rootUri ?? p.dirname(p.dirname(rawExportsDir));

      // Route TextPack / ZIP / text / HTML / RTF / audio / generic attachments directly into .textbundle
      final bool isVisionImage =
          ext == '.png' || ext == '.jpg' || ext == '.jpeg' || ext == '.webp' || ext == '.gif' || ext == '.bmp';
      if (ext != '.pdf' && !isVisionImage) {
        return await _ingestStructuredOrBundleFile(
          file: file,
          ext: ext,
          baseNameNoExt: baseNameNoExt,
          archivedPath: archivedPath,
          workspaceRoot: workspaceRoot,
          onProgress: onProgress,
        );
      }

      final List<String> renderedImagePaths = [];
      String? extractedPdfText;
      String workingImagePath = '';

      if (ext == '.pdf') {
        onProgress?.call('Reading PDF document & extracting text...');
        final pdfBytes = await file.readAsBytes();

        // 2a. Extract digital text from PDF streams
        extractedPdfText = PdfService.instance.extractTextFromPdf(pdfBytes);

        // 2b. Rasterize PDF page(s) into JPG image(s) for the daily log
        onProgress?.call('Rasterizing PDF page to JPG for daily log...');
        final jpgPages = await PdfService.instance.rasterizePdfPages(
          pdfBytes: pdfBytes,
          maxPages: 3,
          dpi: 150.0,
        );

        if (jpgPages.isNotEmpty) {
          for (int i = 0; i < jpgPages.length; i++) {
            final pageNum = i + 1;
            final jpgFileName = '${timestamp}_${baseNameNoExt}_page$pageNum.jpg';
            final jpgPath = p.join(sketchesDir, jpgFileName);
            await File(jpgPath).writeAsBytes(jpgPages[i]);
            renderedImagePaths.add(jpgPath);
          }
          workingImagePath = renderedImagePaths.first;
        } else {
          // Fallback: copy PDF file into sketches if rasterization had no pages
          final fallbackSketchName = '${timestamp}_$originalFileName';
          final fallbackSketchPath = p.join(sketchesDir, fallbackSketchName);
          await file.copy(fallbackSketchPath);
          workingImagePath = fallbackSketchPath;
          renderedImagePaths.add(fallbackSketchPath);
        }
      } else {
        // Standard image file (JPG, PNG, WEBP)
        final sketchFileName = '${timestamp}_$originalFileName';
        final sketchPath = p.join(sketchesDir, sketchFileName);
        await file.copy(sketchPath);
        workingImagePath = sketchPath;

        if (sourceMedium == 'Paper Journal' || ext == '.jpg' || ext == '.jpeg') {
          onProgress?.call('Enhancing contrast for paper/ink...');
          final enhancedPath = p.join(sketchesDir, '${timestamp}_enhanced$ext');
          final enhanced = await ImagePreprocessService.enhancePaperContrast(
            inputImagePath: workingImagePath,
            outputImagePath: enhancedPath,
          );
          if (enhanced != null) {
            // Remove unenhanced duplicate in Sketches/ (original is safely archived in Raw-Exports/)
            try {
              if (workingImagePath != enhanced && await File(workingImagePath).exists()) {
                await File(workingImagePath).delete();
              }
            } catch (_) {}
            workingImagePath = enhanced;
          }
        }
        renderedImagePaths.add(workingImagePath);
      }

      // 3. AI Vision & Text analysis (Gemma 4 E2B) for transcription
      onProgress?.call('Gemma 4 E2B: Transcribing notes & thoughts...');
      final analysis = await _aiService.analyzeJournalPageWithGemmaVision(
        File(workingImagePath),
        extractedText: extractedPdfText,
      );

      // 4. Build Markdown entry block
      onProgress?.call('Appending to Daily Log...');
      final buffer = StringBuffer();

      // Render the image(s) created from the PDF / photo
      for (final imgPath in renderedImagePaths) {
        final imgExt = p.extension(imgPath).toLowerCase();
        if (imgExt == '.jpg' ||
            imgExt == '.jpeg' ||
            imgExt == '.png' ||
            imgExt == '.webp' ||
            imgExt == '.gif' ||
            imgExt == '.bmp') {
          final imgName = p.basename(imgPath);
          final relPath = '../Assets/Sketches/$imgName';
          buffer.writeln('![Journal Capture]($relPath)\n');
        }
      }

      // Append transcribed notes
      final textToInclude = analysis.transcribedText.trim().isNotEmpty
          ? analysis.transcribedText.trim()
          : (extractedPdfText != null && extractedPdfText.trim().isNotEmpty ? extractedPdfText.trim() : '');

      if (textToInclude.isNotEmpty) {
        buffer.writeln('### Transcribed Notes');
        buffer.writeln(textToInclude);
      }

      final mediumTitle = sourceMedium != null && sourceMedium.isNotEmpty
          ? '$sourceMedium Import'
          : 'Journal Import';
      final sourceTag = sourceMedium?.toLowerCase().contains('scribe') == true
          ? 'scribe'
          : sourceMedium?.toLowerCase().contains('onenote') == true
              ? 'onenote'
              : 'paper';

      final dailyPath = await _quickNoteService.appendEntryToDailyNote(
        sectionTitle: mediumTitle,
        content: buffer.toString().trim(),
        sourceTag: sourceTag,
      );

      await _ref.read(workspaceProvider.notifier).refreshWorkspace();
      onProgress?.call('Ingestion complete!');

      return IngestResult(
        sourcePath: filePath,
        archivedPath: archivedPath,
        croppedArtworkPaths: renderedImagePaths,
        transcribedText: textToInclude,
        targetDailyLogPath: dailyPath,
      );
    } catch (_) {
      return null;
    }
  }

  Future<IngestResult?> _ingestStructuredOrBundleFile({
    required File file,
    required String ext,
    required String baseNameNoExt,
    required String archivedPath,
    required String workspaceRoot,
    Function(String stage)? onProgress,
  }) async {
    // 1. .textpack or .zip archive
    if (ext == '.textpack' || ext == '.zip') {
      onProgress?.call('Inspecting ${ext.toUpperCase()} archive...');
      final entries = await TextBundleService.listArchiveEntries(file.path);
      final isBundle = ext == '.textpack' || TextBundleService.archiveContainsTextBundle(entries);

      if (isBundle) {
        onProgress?.call('Extracting .textbundle into workspace...');
        final bundleDir = await TextBundleService.extractTextPackToWorkspace(
          archivePath: file.path,
          destinationDir: workspaceRoot,
        );
        final primaryText = await TextBundleService.findMarkdownFile(bundleDir.path);
        String previewText = 'Imported ${p.basename(bundleDir.path)}';
        if (primaryText != null) {
          final raw = await primaryText.readAsString();
          final lower = primaryText.path.toLowerCase();
          if (lower.endsWith('.html') || lower.endsWith('.htm')) {
            final converted = TextBundleService.htmlToMarkdown(raw);
            final mdFile = File(p.join(bundleDir.path, 'text.markdown'));
            await mdFile.writeAsString(converted);
            await File(p.join(bundleDir.path, 'info.json')).writeAsString(TextBundleService.defaultInfoJson);
            previewText = converted;
            await _ref.read(workspaceProvider.notifier).refreshWorkspace();
            onProgress?.call('Imported HTML TextBundle!');
            return IngestResult(
              sourcePath: file.path,
              archivedPath: archivedPath,
              croppedArtworkPaths: const [],
              transcribedText: previewText,
              targetDailyLogPath: mdFile.path,
            );
          } else if (lower.endsWith('.rtf')) {
            final converted = TextBundleService.rtfToPlainText(raw);
            final mdFile = File(p.join(bundleDir.path, 'text.markdown'));
            await mdFile.writeAsString(converted);
            await File(p.join(bundleDir.path, 'info.json')).writeAsString(TextBundleService.defaultInfoJson);
            previewText = converted;
            await _ref.read(workspaceProvider.notifier).refreshWorkspace();
            onProgress?.call('Imported RTF TextBundle!');
            return IngestResult(
              sourcePath: file.path,
              archivedPath: archivedPath,
              croppedArtworkPaths: const [],
              transcribedText: previewText,
              targetDailyLogPath: mdFile.path,
            );
          }
          previewText = raw;
        }
        await _ref.read(workspaceProvider.notifier).refreshWorkspace();
        onProgress?.call('Imported .textbundle!');
        return IngestResult(
          sourcePath: file.path,
          archivedPath: archivedPath,
          croppedArtworkPaths: const [],
          transcribedText: previewText,
          targetDailyLogPath: primaryText?.path,
        );
      } else {
        onProgress?.call('Extracting ZIP archive into workspace...');
        final extractedDir = await TextBundleService.extractZipToDirectory(
          zipPath: file.path,
          destinationDir: workspaceRoot,
        );
        await _ref.read(workspaceProvider.notifier).refreshWorkspace();
        onProgress?.call('Extracted ZIP to ${p.basename(extractedDir.path)}/');
        return IngestResult(
          sourcePath: file.path,
          archivedPath: archivedPath,
          croppedArtworkPaths: const [],
          transcribedText: 'Extracted ${entries.where((e) => !e.isDirectory).length} file(s) to ${p.basename(extractedDir.path)}/.',
          targetDailyLogPath: archivedPath,
        );
      }
    }

    // 2. Markdown, plain text, Fountain, Org, RST, HTML, RTF -> create a .textbundle note
    const textExts = {'.md', '.markdown', '.txt', '.fountain', '.org', '.rst', '.html', '.htm', '.rtf', '.csv', '.json', '.xml'};
    if (textExts.contains(ext)) {
      onProgress?.call('Importing $ext document into .textbundle...');
      final raw = await file.readAsString();
      final String mdBody;
      if (ext == '.html' || ext == '.htm') {
        mdBody = TextBundleService.htmlToMarkdown(raw);
      } else if (ext == '.rtf') {
        mdBody = TextBundleService.rtfToPlainText(raw);
      } else if (ext == '.json' || ext == '.csv' || ext == '.xml') {
        final lang = ext.replaceFirst('.', '');
        mdBody = '# $baseNameNoExt\n\n```$lang\n${raw.trim()}\n```\n';
      } else {
        mdBody = raw;
      }

      final mdFile = await TextBundleService.createTextBundle(
        parentDir: workspaceRoot,
        title: baseNameNoExt,
        initialContent: mdBody,
      );
      await _ref.read(workspaceProvider.notifier).refreshWorkspace();
      onProgress?.call('Imported ${p.basename(mdFile.parent.path)}!');
      return IngestResult(
        sourcePath: file.path,
        archivedPath: archivedPath,
        croppedArtworkPaths: const [],
        transcribedText: mdBody,
        targetDailyLogPath: mdFile.path,
      );
    }

    // 3. Audio or any other binary attachment (video, Office doc, etc.) -> wrap in a .textbundle with asset
    onProgress?.call('Bundling ${p.basename(file.path)} into .textbundle...');
    final mdFile = await TextBundleService.createTextBundle(
      parentDir: workspaceRoot,
      title: baseNameNoExt,
      initialContent: '# $baseNameNoExt\n\n',
    );
    final imported = await TextBundleService.importAttachmentForDocument(
      sourceFilePath: file.path,
      docUri: mdFile.path,
      workspaceRoot: workspaceRoot,
    );
    final isAud = AssetResolverService.isAudio(file.path);
    final noteContent = '# $baseNameNoExt\n\n${imported.markdownEmbed}\n'
        '${isAud ? '\n*Imported audio attachment.*\n' : '\n*Imported file attachment (`${p.basename(file.path)}`).*\n'}';
    await mdFile.writeAsString(noteContent);
    await _ref.read(workspaceProvider.notifier).refreshWorkspace();
    onProgress?.call('Bundled into ${p.basename(mdFile.parent.path)}!');

    return IngestResult(
      sourcePath: file.path,
      archivedPath: archivedPath,
      croppedArtworkPaths: [imported.savedFilePath],
      transcribedText: noteContent,
      targetDailyLogPath: mdFile.path,
    );
  }

  /// Scans /Inbox-Dropzone for pending files and ingests them
  Future<List<IngestResult>> scanAndIngestDropzone({
    Function(String stage)? onProgress,
  }) async {
    final results = <IngestResult>[];
    try {
      final dirs = await _quickNoteService.ensureVaultDirectories();
      final dropzone = Directory(dirs['inboxDropzone']!);

      if (!await dropzone.exists()) return results;

      final files = dropzone.listSync();
      for (final entity in files) {
        if (entity is File) {
          final name = p.basename(entity.path);
          if (name.startsWith('.')) continue;
          final ext = p.extension(entity.path).toLowerCase();
          onProgress?.call('Ingesting $name...');
          final res = await ingestFile(
            filePath: entity.path,
            sourceMedium: ext == '.pdf'
                ? 'Kindle Scribe'
                : (ext == '.jpg' || ext == '.jpeg' ? 'Paper Journal' : 'Digital Import'),
            onProgress: onProgress,
          );
          if (res != null) {
            results.add(res);
            // Clean up original from dropzone after archiving and ingestion
            try {
              await entity.delete();
            } catch (_) {}
          }
        }
      }
    } catch (_) {}
    return results;
  }
}

final ingestServiceProvider = Provider<IngestService>((ref) {
  return IngestService(
    ref,
    ref.read(quickNoteServiceProvider),
    ref.read(aiServiceProvider),
  );
});
