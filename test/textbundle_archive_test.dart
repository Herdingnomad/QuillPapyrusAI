import 'dart:io';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:quill_papyrus_ai/providers/editor_provider.dart';
import 'package:quill_papyrus_ai/providers/workspace_provider.dart';
import 'package:quill_papyrus_ai/services/ai_service.dart';
import 'package:quill_papyrus_ai/services/saf_storage_service.dart';
import 'package:quill_papyrus_ai/services/textbundle_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  group('TextBundleService', () {
    test('creates a valid TextBundle v2 with info.json, assets/, and text.markdown', () async {
      final tempDir = await Directory.systemTemp.createTemp('quill_tb_create_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });

      final mdFile = await TextBundleService.createTextBundle(
        parentDir: tempDir.path,
        title: 'Field Journal',
      );

      expect(await mdFile.exists(), isTrue);
      expect(p.basename(mdFile.path), equals('text.markdown'));
      final bundleDir = mdFile.parent;
      expect(p.basename(bundleDir.path), equals('Field Journal.textbundle'));
      expect(await File(p.join(bundleDir.path, 'info.json')).exists(), isTrue);
      expect(await Directory(p.join(bundleDir.path, 'assets')).exists(), isTrue);
      expect(TextBundleService.bundleRootForFile(mdFile.path), equals(bundleDir.path));
    });

    test('imports images into .textbundle/assets/ and into workspace Assets/Images/ for plain .md', () async {
      final tempDir = await Directory.systemTemp.createTemp('quill_tb_img_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });

      final sourceImg = File(p.join(tempDir.path, 'pasture.png'));
      await sourceImg.writeAsBytes([137, 80, 78, 71, 13, 10, 26, 10]);

      // 1. Inside a .textbundle
      final tbMd = await TextBundleService.createTextBundle(
        parentDir: tempDir.path,
        title: 'Grazing Notes',
      );
      final tbRes = await TextBundleService.importImageForDocument(
        sourceImagePath: sourceImg.path,
        docUri: tbMd.path,
        workspaceRoot: tempDir.path,
      );
      expect(tbRes.relativePath, equals('assets/pasture.png'));
      expect(tbRes.markdownEmbed, equals('![pasture](assets/pasture.png)'));
      expect(await File(tbRes.savedFilePath).exists(), isTrue);

      // 2. Inside a plain .md note in a subfolder
      final subDir = await Directory(p.join(tempDir.path, 'Chapters')).create();
      final plainMd = File(p.join(subDir.path, 'ch1.md'));
      await plainMd.writeAsString('# Chapter 1');
      final mdRes = await TextBundleService.importImageForDocument(
        sourceImagePath: sourceImg.path,
        docUri: plainMd.path,
        workspaceRoot: tempDir.path,
      );
      expect(mdRes.relativePath, equals('../Assets/Images/pasture.png'));
      expect(mdRes.markdownEmbed, equals('![pasture](../Assets/Images/pasture.png)'));
      expect(await File(mdRes.savedFilePath).exists(), isTrue);
    });

    test('converts a plain .md file with local images into a .textbundle and removes original duplicate .md', () async {
      final tempDir = await Directory.systemTemp.createTemp('quill_tb_convert_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });

      final imgDir = await Directory(p.join(tempDir.path, 'Assets', 'Sketches')).create(recursive: true);
      await File(p.join(imgDir.path, 'barn.jpg')).writeAsBytes([0xFF, 0xD8, 0xFF, 0xD9]);

      final mdFile = File(p.join(tempDir.path, 'Barn Plan.md'));
      await mdFile.writeAsString('# Barn Plan\n\n![Barn](Assets/Sketches/barn.jpg)\n');

      final convertedMd = await TextBundleService.convertMarkdownToTextBundle(
        mdFilePath: mdFile.path,
        workspaceRoot: tempDir.path,
      );

      expect(p.basename(convertedMd.parent.path), equals('Barn Plan.textbundle'));
      final text = await convertedMd.readAsString();
      expect(text, contains('![Barn](assets/barn.jpg)'));
      expect(await File(p.join(convertedMd.parent.path, 'assets', 'barn.jpg')).exists(), isTrue);
      expect(await mdFile.exists(), isFalse, reason: 'Original .md should be moved into the .textbundle with no leftover duplicate');
    });

    test('exports .textbundle as .textpack and .zip, lists entries, and extracts safely', () async {
      final tempDir = await Directory.systemTemp.createTemp('quill_tb_pack_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });

      final tbMd = await TextBundleService.createTextBundle(
        parentDir: tempDir.path,
        title: 'Herd Report',
        initialContent: '# Herd Report\n\nAll goats healthy.\n\n![Herd](assets/herd.png)\n',
      );
      final bundleDir = tbMd.parent.path;
      await File(p.join(bundleDir, 'assets', 'herd.png')).writeAsBytes([1, 2, 3, 4]);

      // Export as .textpack
      final textPackPath = p.join(tempDir.path, 'Herd Report.textpack');
      await TextBundleService.exportTextBundle(bundleDirPath: bundleDir, outputPath: textPackPath);
      expect(await File(textPackPath).exists(), isTrue);

      // Export as .zip
      final zipPath = p.join(tempDir.path, 'Herd Report.zip');
      await TextBundleService.exportTextBundle(bundleDirPath: bundleDir, outputPath: zipPath);
      expect(await File(zipPath).exists(), isTrue);

      // Inspect entries without extracting
      final entries = await TextBundleService.listArchiveEntries(textPackPath);
      expect(TextBundleService.archiveContainsTextBundle(entries), isTrue);
      final mdEntry = entries.firstWhere((e) => e.isMarkdown);
      final previewText = await TextBundleService.readTextEntryFromArchive(textPackPath, mdEntry.name);
      expect(previewText, contains('All goats healthy.'));

      // Extract .textpack into a new folder
      final importDir = await Directory(p.join(tempDir.path, 'Imported')).create();
      final extractedBundle = await TextBundleService.extractTextPackToWorkspace(
        archivePath: textPackPath,
        destinationDir: importDir.path,
      );
      expect(p.basename(extractedBundle.path), equals('Herd Report.textbundle'));
      final extractedMd = await TextBundleService.findMarkdownFile(extractedBundle.path);
      expect(extractedMd, isNotNull);
      expect(await extractedMd!.readAsString(), contains('All goats healthy.'));
      expect(await File(p.join(extractedBundle.path, 'assets', 'herd.png')).exists(), isTrue);
    });

    test('extractZipToDirectory blocks Zip Slip path traversal entries', () async {
      final tempDir = await Directory.systemTemp.createTemp('quill_zip_slip_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });

      final archive = Archive()
        ..addFile(ArchiveFile('safe.md', 4, Uint8List.fromList('safe'.codeUnits)))
        ..addFile(ArchiveFile('../../evil.txt', 4, Uint8List.fromList('evil'.codeUnits)));
      final zipFile = File(p.join(tempDir.path, 'test.zip'));
      await zipFile.writeAsBytes(ZipEncoder().encode(archive));

      final extracted = await TextBundleService.extractZipToDirectory(
        zipPath: zipFile.path,
        destinationDir: tempDir.path,
      );
      expect(await File(p.join(extracted.path, 'safe.md')).exists(), isTrue);
      expect(await File(p.join(tempDir.path, 'evil.txt')).exists(), isFalse);
    });

    test('exportTextBundle uses STORE (no recompression) for already-compressed media and DEFLATE for text', () async {
      final tempDir = await Directory.systemTemp.createTemp('quill_tb_store_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });

      final tbMd = await TextBundleService.createTextBundle(
        parentDir: tempDir.path,
        title: 'Media Note',
        initialContent: '# Media Note\n\n${'Repeatable text for deflate compression. ' * 20}',
      );
      final bundleDir = tbMd.parent.path;
      // Write dummy already-compressed media files
      final jpgBytes = List<int>.generate(2048, (i) => (i * 37) % 256);
      await File(p.join(bundleDir, 'assets', 'photo.jpg')).writeAsBytes(jpgBytes);
      await File(p.join(bundleDir, 'assets', 'voice.m4a')).writeAsBytes(jpgBytes);

      final outPath = p.join(tempDir.path, 'Media Note.textpack');
      await TextBundleService.exportTextBundle(bundleDirPath: bundleDir, outputPath: outPath);

      final zipBytes = await File(outPath).readAsBytes();
      final decoded = ZipDecoder().decodeBytes(zipBytes);

      final jpgEntry = decoded.files.firstWhere((f) => f.name.endsWith('photo.jpg'));
      final m4aEntry = decoded.files.firstWhere((f) => f.name.endsWith('voice.m4a'));
      final mdEntry = decoded.files.firstWhere((f) => f.name.endsWith('text.markdown'));

      expect(jpgEntry.compression, equals(CompressionType.none));
      expect(m4aEntry.compression, equals(CompressionType.none));
      expect(mdEntry.compression, equals(CompressionType.deflate));
    });

    test('importAttachmentForDocument handles audio and PDF files with appropriate Markdown syntax', () async {
      final tempDir = await Directory.systemTemp.createTemp('quill_tb_attach_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });

      final tbMd = await TextBundleService.createTextBundle(
        parentDir: tempDir.path,
        title: 'Research',
      );
      final audioSrc = File(p.join(tempDir.path, 'interview.m4a'))..writeAsBytesSync([0, 1, 2]);
      final pdfSrc = File(p.join(tempDir.path, 'paper.pdf'))..writeAsBytesSync([37, 80, 68, 70]);

      final audRes = await TextBundleService.importAttachmentForDocument(
        sourceFilePath: audioSrc.path,
        docUri: tbMd.path,
        workspaceRoot: tempDir.path,
      );
      expect(audRes.markdownEmbed, equals('![interview](assets/interview.m4a)'));

      final pdfRes = await TextBundleService.importAttachmentForDocument(
        sourceFilePath: pdfSrc.path,
        docUri: tbMd.path,
        workspaceRoot: tempDir.path,
      );
      expect(pdfRes.markdownEmbed, equals('[paper.pdf](assets/paper.pdf)'));
    });

    test('htmlToMarkdown and rtfToPlainText convert non-Markdown formats offline', () {
      const html = '<html><body><h1>Field Notes</h1><p>Saw <strong>3 goats</strong> near <a href="assets/map.pdf">Map</a>.</p><ul><li>Check fence</li></ul></body></html>';
      final md = TextBundleService.htmlToMarkdown(html);
      expect(md, contains('# Field Notes'));
      expect(md, contains('**3 goats**'));
      expect(md, contains('[Map](assets/map.pdf)'));
      expect(md, contains('- Check fence'));

      const rtf = r'{\rtf1\ansi{\fonttbl\f0 Helvetica;}\f0\pard Hello \b World\b0\par Second line!}';
      final plain = TextBundleService.rtfToPlainText(rtf);
      expect(plain, contains('Hello World'));
      expect(plain, contains('Second line!'));
    });

    test('createDailyJournalTextBundle creates today entry as .textbundle with YAML frontmatter', () async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;

      final tempDir = await Directory.systemTemp.createTemp('quill_tb_daily_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });

      final notifier = WorkspaceNotifier(SafStorageService());
      await notifier.loadWorkspace(tempDir.path);
      final created = await notifier.createDailyJournalTextBundle();

      expect(created, isNotNull);
      expect(created!.bundleName, endsWith('.textbundle'));
      expect(created.bundleName, startsWith('Journal Entry - '));
      final mdFile = File(created.mdFilePath);
      expect(await mdFile.exists(), isTrue);
      final content = await mdFile.readAsString();
      expect(content, startsWith('---'));
      expect(content, contains('title: Journal Entry - '));
      expect(await File(p.join(mdFile.parent.path, 'info.json')).exists(), isTrue);
      expect(await Directory(p.join(mdFile.parent.path, 'assets')).exists(), isTrue);
    });

    test('EditorNotifier.openFile resolves .textbundle directory path safely without empty/crash', () async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;

      final tempDir = await Directory.systemTemp.createTemp('quill_tb_open_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });

      final tbMd = await TextBundleService.createTextBundle(
        parentDir: tempDir.path,
        title: 'Daily Log',
        initialContent: '# Daily Log\n\nChecked the north pasture.\n',
      );
      final bundleDirPath = tbMd.parent.path;

      final editor = EditorNotifier(SafStorageService());
      addTearDown(editor.dispose);

      // Passing the .textbundle directory path should automatically resolve to text.markdown
      await editor.openFile(bundleDirPath, 'Daily Log.textbundle');
      expect(editor.state.activeTab, isNotNull);
      expect(editor.state.activeTab!.uri, equals(tbMd.path));
      expect(editor.state.activeTab!.fileName, equals('Daily Log.textbundle'));
      expect(editor.state.activeTab!.content, contains('Checked the north pasture.'));

      // AI frontmatter generation strips .textbundle from fallbackTitle cleanly
      final fm = await AiService().generateFrontMatterForDocument(
        documentContent: '',
        fallbackTitle: 'Daily Log.textbundle',
      );
      expect(fm.title, equals('Daily Log'));
    });
  });
}
