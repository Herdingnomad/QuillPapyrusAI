import 'dart:io';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:quill_papyrus_ai/providers/editor_provider.dart';
import 'package:quill_papyrus_ai/providers/workspace_provider.dart';
import 'package:quill_papyrus_ai/widgets/editor/code_editor_widget.dart';
import 'package:quill_papyrus_ai/widgets/editor/live_asset_card.dart';
import 'package:quill_papyrus_ai/widgets/editor/live_frontmatter_card.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

final class _FakePlatformFile extends PlatformFile {
  final File _file;

  _FakePlatformFile(String filePath) : _file = File(filePath);

  @override
  String get name => p.basename(_file.path);

  @override
  Uri get uri => _file.uri;

  @override
  Never get xFile => throw UnimplementedError();

  @override
  int? lengthSync() => _file.existsSync() ? _file.lengthSync() : 0;

  @override
  Future<int> length() => _file.length();

  @override
  Future<Uint8List> readAsBytes() => _file.readAsBytes();

  @override
  Stream<Uint8List> readAsByteStream() =>
      _file.openRead().map((chunk) => Uint8List.fromList(chunk));
}

class _FakeFilePicker extends FilePickerPlatform {
  String? nextFilePath;
  int callCount = 0;

  @override
  Future<List<PlatformFile>> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    callCount++;
    final path = nextFilePath;
    if (path == null) return const [];
    return [_FakePlatformFile(path)];
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  testWidgets(
    'inserting attachments in Live View preserves frontmatter, body, and all attachments through autosave',
    (tester) async {
      final tempDir = Directory.systemTemp.createTempSync('quill_attach_test_');
      final originalPicker = FilePickerPlatform.instance;
      final fakePicker = _FakeFilePicker();
      FilePickerPlatform.instance = fakePicker;

      addTearDown(() {
        FilePickerPlatform.instance = originalPicker;
        try {
          if (tempDir.existsSync()) {
            tempDir.deleteSync(recursive: true);
          }
        } catch (_) {}
      });

      final vaultDir = Directory(p.join(tempDir.path, 'vault'))..createSync();
      final noteFile = File(p.join(vaultDir.path, 'journal.md'));
      const initialNote = '''---
title: Field Journal
tags: [notes]
---

Observed the pasture ridge at dawn.''';
      noteFile.writeAsStringSync(initialNote);

      // External source files to attach
      final srcImage = File(p.join(tempDir.path, 'sketch.png'));
      // Minimal valid 1x1 PNG bytes
      srcImage.writeAsBytesSync(const [
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
        0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
        0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
        0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
        0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
        0x42, 0x60, 0x82,
      ]);

      final srcPdf = File(p.join(tempDir.path, 'reference.pdf'));
      srcPdf.writeAsStringSync('%PDF-1.4\n%fake\n');

      final container = ProviderContainer();
      addTearDown(container.dispose);

      await tester.runAsync(() async {
        await container.read(workspaceProvider.notifier).loadWorkspace(vaultDir.path);
        await container.read(editorProvider.notifier).openFile(noteFile.path, 'journal.md');
      });

      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: Scaffold(
              body: CodeEditorWidget(),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // Confirm Live View with frontmatter card is active (interleaved segment controller)
      expect(find.byType(LiveFrontMatterCard), findsOneWidget);

      Future<void> flushRealIo() async {
        for (int i = 0; i < 8; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
          await tester.pump();
        }
      }

      // 1. Insert first image attachment via MarkdownToolbar -> Insert -> Insert Image...
      fakePicker.nextFilePath = srcImage.path;
      await tester.tap(find.text('Insert'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text('Insert Image...'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      if (find.text('Choose Image from Device').evaluate().isNotEmpty) {
        await tester.tap(find.text('Choose Image from Device'));
        await tester.pump();
      }
      await flushRealIo();

      Future<void> waitForFileExists(File target) async {
        for (int i = 0; i < 40; i++) {
          if (target.existsSync()) return;
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
          await tester.pump(const Duration(milliseconds: 50));
        }
      }

      expect(fakePicker.callCount, 1);
      final copiedSketch = File(p.join(vaultDir.path, 'Assets', 'Images', 'sketch.png'));
      await waitForFileExists(copiedSketch);
      expect(
        copiedSketch.existsSync(),
        isTrue,
        reason: 'Attachment should have been copied into Assets/Images',
      );

      Future<void> waitForDiskToContain(String expectedSubstring) async {
        for (int i = 0; i < 40; i++) {
          try {
            if (noteFile.readAsStringSync().contains(expectedSubstring)) return;
          } catch (_) {
            // File may be mid-write on Windows; retry on next poll
          }
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
          await tester.pump(const Duration(milliseconds: 50));
        }
      }

      // Let debounced autosave (1500ms) fire and persist to disk
      await tester.pump(EditorNotifier.writeBackDebounceDuration + const Duration(milliseconds: 300));
      await flushRealIo();
      await waitForDiskToContain('sketch.png');

      final contentAfterFirst = container.read(editorProvider).activeTab!.content;
      expect(contentAfterFirst, contains('title: Field Journal'));
      expect(contentAfterFirst, contains('Observed the pasture ridge at dawn.'));
      expect(contentAfterFirst, contains('sketch.png'));
      expect(find.byType(LiveAssetCard), findsOneWidget);

      final diskAfterFirst = noteFile.readAsStringSync();
      expect(diskAfterFirst, contains('title: Field Journal'));
      expect(diskAfterFirst, contains('sketch.png'));

      // 2. Insert a second attachment (PDF) while LiveDocumentEditor has both frontmatter + image
      fakePicker.nextFilePath = srcPdf.path;
      await tester.tap(find.text('Insert'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text('Insert File / Attachment...'));
      await tester.pump();
      await flushRealIo();

      await tester.pump(EditorNotifier.writeBackDebounceDuration + const Duration(milliseconds: 300));
      await flushRealIo();
      await waitForDiskToContain('reference.pdf');

      final contentAfterSecond = container.read(editorProvider).activeTab!.content;
      expect(contentAfterSecond, contains('title: Field Journal'));
      expect(contentAfterSecond, contains('Observed the pasture ridge at dawn.'));
      expect(contentAfterSecond, contains('sketch.png'));
      expect(contentAfterSecond, contains('reference.pdf'));
      expect(find.byType(LiveAssetCard), findsNWidgets(2));

      final diskAfterSecond = noteFile.readAsStringSync();
      expect(diskAfterSecond, contains('sketch.png'));
      expect(diskAfterSecond, contains('reference.pdf'));
    },
  );
}
