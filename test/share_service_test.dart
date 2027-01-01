import 'dart:io';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:quill_papyrus_ai/models/file_node.dart';
import 'package:quill_papyrus_ai/services/share_service.dart';
import 'package:quill_papyrus_ai/services/textbundle_service.dart';
import 'package:quill_papyrus_ai/widgets/file_tree/file_tree_item.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const shareChannel = MethodChannel('com.jessiejensen.quill_papyrus_ai/share');

  group('ShareService.resolveMimeType', () {
    test('maps native document and archive formats to broadly shareable MIME types', () {
      expect(ShareService.resolveMimeType('chapter1.md'), 'text/plain');
      expect(ShareService.resolveMimeType('notes.markdown'), 'text/plain');
      expect(ShareService.resolveMimeType('story.textpack'), 'application/zip');
      expect(ShareService.resolveMimeType('story.zip'), 'application/zip');
      expect(ShareService.resolveMimeType('draft.pdf'), 'application/pdf');
      expect(ShareService.resolveMimeType('cover.png'), 'image/png');
      expect(ShareService.resolveMimeType('custom.unknown'), '*/*');
    });
  });

  group('ShareService staging and Android channel invocation', () {
    late Directory tempDir;
    late Directory bundleDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('quill_share_test_');
      final mdFile = await TextBundleService.createTextBundle(
        parentDir: tempDir.path,
        title: 'Chapter One',
        initialContent: '# Chapter One\n\nHello from TextBundle!\n',
      );
      bundleDir = mdFile.parent;
      final assetFile = File(p.join(bundleDir.path, 'assets', 'sketch.png'));
      await assetFile.writeAsBytes([137, 80, 78, 71, 13, 10, 26, 10]);
    });

    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(shareChannel, null);
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('prepareTextBundleForShare packages .textpack with bundle structure', () async {
      final stagingRoot = Directory(p.join(tempDir.path, 'staging'));
      final outFile = await ShareService.prepareTextBundleForShare(
        bundleDirPath: bundleDir.path,
        format: TextBundleShareFormat.textpack,
        stagingRoot: stagingRoot,
      );

      expect(await outFile.exists(), isTrue);
      expect(p.basename(outFile.path), 'Chapter One.textpack');

      final entries = await TextBundleService.listArchiveEntries(outFile.path);
      expect(TextBundleService.archiveContainsTextBundle(entries), isTrue);
      expect(entries.any((e) => e.name.endsWith('assets/sketch.png')), isTrue);
    });

    test('prepareTextBundleForShare packages .zip with bundle structure', () async {
      final stagingRoot = Directory(p.join(tempDir.path, 'staging'));
      final outFile = await ShareService.prepareTextBundleForShare(
        bundleDirPath: bundleDir.path,
        format: TextBundleShareFormat.zip,
        stagingRoot: stagingRoot,
      );

      expect(await outFile.exists(), isTrue);
      expect(p.basename(outFile.path), 'Chapter One.zip');

      final entries = await TextBundleService.listArchiveEntries(outFile.path);
      expect(TextBundleService.archiveContainsTextBundle(entries), isTrue);
      expect(entries.any((e) => e.name.endsWith('text.markdown')), isTrue);
    });

    test('prepareTextBundleForShare extracts standalone .md named after the bundle', () async {
      final stagingRoot = Directory(p.join(tempDir.path, 'staging'));
      final outFile = await ShareService.prepareTextBundleForShare(
        bundleDirPath: bundleDir.path,
        format: TextBundleShareFormat.markdown,
        stagingRoot: stagingRoot,
      );

      expect(await outFile.exists(), isTrue);
      expect(p.basename(outFile.path), 'Chapter One.md');
      expect(await outFile.readAsString(), contains('Hello from TextBundle!'));
    });

    test('shareFile sends filePath, mimeType, and subject over Android share channel', () async {
      MethodCall? capturedCall;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(shareChannel, (call) async {
        capturedCall = call;
        return true;
      });

      final mdFile = File(p.join(tempDir.path, 'QuickNote.md'));
      await mdFile.writeAsString('# Quick Note\n');

      final result = await ShareService.shareFile(
        filePath: mdFile.path,
        forceAndroidChannel: true,
      );

      expect(result.success, isTrue);
      expect(capturedCall, isNotNull);
      expect(capturedCall!.method, 'shareFile');
      final args = Map<String, dynamic>.from(capturedCall!.arguments as Map);
      expect(args['filePath'], mdFile.path);
      expect(args['mimeType'], 'text/plain');
      expect(args['subject'], 'QuickNote.md');
    });

    test('shareTextBundle invokes Android share channel with application/zip for .zip', () async {
      MethodCall? capturedCall;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(shareChannel, (call) async {
        capturedCall = call;
        return true;
      });

      final stagingRoot = Directory(p.join(tempDir.path, 'staging'));
      final result = await ShareService.shareTextBundle(
        bundleDirPath: bundleDir.path,
        format: TextBundleShareFormat.zip,
        stagingRoot: stagingRoot,
        forceAndroidChannel: true,
      );

      expect(result.success, isTrue);
      expect(capturedCall, isNotNull);
      final args = Map<String, dynamic>.from(capturedCall!.arguments as Map);
      expect(args['mimeType'], 'application/zip');
      expect(args['subject'], 'Chapter One.zip');
      expect((args['filePath'] as String).endsWith('Chapter One.zip'), isTrue);
    });

    test('shareFile returns failure for missing file', () async {
      final result = await ShareService.shareFile(
        filePath: p.join(tempDir.path, 'does_not_exist.md'),
        forceAndroidChannel: true,
      );
      expect(result.success, isFalse);
      expect(result.message, contains('File not found'));
    });
  });

  group('FileTreeItem three-dot menu share actions', () {
    testWidgets('Markdown file menu shows Share File...', (tester) async {
      final mdNode = FileNode(
        name: 'Draft.md',
        path: 'Draft.md',
        uri: '/vault/Draft.md',
        isDirectory: false,
      );

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 800,
                child: FileTreeItem(node: mdNode, indentLevel: 0),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byTooltip('Actions'));
      await tester.pumpAndSettle();

      expect(find.text('SHARE'), findsOneWidget);
      expect(find.text('Share File...'), findsOneWidget);
    });

    testWidgets('TextBundle menu shows .textpack, .zip, and Markdown (.md) share actions',
        (tester) async {
      final bundleNode = FileNode(
        name: 'Journal.textbundle',
        path: 'Journal.textbundle',
        uri: '/vault/Journal.textbundle',
        isDirectory: true,
      );

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 800,
                child: FileTreeItem(node: bundleNode, indentLevel: 0),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byTooltip('Actions'));
      await tester.pumpAndSettle();

      expect(find.text('SHARE'), findsOneWidget);
      expect(find.text('Share as .textpack'), findsOneWidget);
      expect(find.text('Share as .zip'), findsOneWidget);
      expect(find.text('Share Markdown (.md)'), findsOneWidget);
    });

    testWidgets('Folder menu does not show file share actions', (tester) async {
      final folderNode = FileNode(
        name: 'Chapters',
        path: 'Chapters',
        uri: '/vault/Chapters',
        isDirectory: true,
      );

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 800,
                child: FileTreeItem(node: folderNode, indentLevel: 0),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byTooltip('Actions'));
      await tester.pumpAndSettle();

      expect(find.text('Share File...'), findsNothing);
      expect(find.text('Share as .textpack'), findsNothing);
    });
  });
}
