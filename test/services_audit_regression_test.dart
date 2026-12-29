import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:quill_papyrus_ai/models/app_theme_data.dart';
import 'package:quill_papyrus_ai/models/compiler_config.dart';
import 'package:quill_papyrus_ai/models/diff_model.dart';
import 'package:quill_papyrus_ai/models/file_node.dart';
import 'package:quill_papyrus_ai/services/ai_service.dart';
import 'package:quill_papyrus_ai/services/asset_resolver_service.dart';
import 'package:quill_papyrus_ai/services/compiler_service.dart';
import 'package:quill_papyrus_ai/services/corkboard_service.dart';
import 'package:quill_papyrus_ai/services/diff_service.dart';
import 'package:quill_papyrus_ai/services/frontmatter_service.dart';
import 'package:quill_papyrus_ai/services/grammar_service.dart';
import 'package:quill_papyrus_ai/services/pdf_service.dart';
import 'package:quill_papyrus_ai/services/rag_service.dart';
import 'package:quill_papyrus_ai/services/saf_storage_service.dart';
import 'package:quill_papyrus_ai/services/scene_digest_service.dart';
import 'package:quill_papyrus_ai/services/scrivenings_service.dart';
import 'package:quill_papyrus_ai/services/skill_service.dart';
import 'package:quill_papyrus_ai/services/sync_service.dart';
import 'package:quill_papyrus_ai/services/textbundle_service.dart';
import 'package:quill_papyrus_ai/services/themed_export_service.dart';
import 'package:quill_papyrus_ai/services/typography_service.dart';
import 'package:quill_papyrus_ai/services/wikilink_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('Phase 1-4 Service Audit Regression Tests', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('quill_service_audit_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('SafStorageService blocks moving directory into its own descendant and normalizes SAF tree-doc URIs',
        () async {
      final storage = SafStorageService();
      final parent = Directory(p.join(tempDir.path, 'FolderA'));
      final child = Directory(p.join(parent.path, 'Sub'));
      await child.create(recursive: true);

      final res = await storage.moveNode(parent.path, child.path);
      expect(res, isNull);
      expect(await parent.exists(), isTrue);

      final normalized = storage.normalizePath(
        'content://com.android.externalstorage.documents/tree/primary%3AVault/document/primary%3AVault%2FNotes%2FDoc.md',
      );
      expect(normalized, equals('/storage/emulated/0/Vault/Notes/Doc.md'));
    });

    test('SyncService syncs binary assets cleanly and excludes .git/models without crashing', () async {
      final localDir = Directory(p.join(tempDir.path, 'local'))..createSync();
      final remoteDir = Directory(p.join(tempDir.path, 'remote'))..createSync();

      // Write a binary PNG header (invalid UTF-8) and a .git file
      await File(p.join(localDir.path, 'sketch.png')).writeAsBytes([0x89, 0x50, 0x4E, 0x47, 0xFF, 0xFE, 0x00]);
      final gitDir = Directory(p.join(localDir.path, '.git'))..createSync();
      await File(p.join(gitDir.path, 'HEAD')).writeAsString('ref: refs/heads/main\n');
      await File(p.join(localDir.path, 'note.md')).writeAsString('# Hello\n');

      final sync = SyncService.instance;
      sync.setCustomSyncPath(remoteDir.path);
      addTearDown(() => sync.setCustomSyncPath(null));

      final result = await sync.performSync(localWorkspacePath: localDir.path);
      expect(result.success, isTrue, reason: result.errorMessage);
      expect(await File(p.join(remoteDir.path, 'sketch.png')).exists(), isTrue);
      expect(await File(p.join(remoteDir.path, 'note.md')).exists(), isTrue);
      expect(await File(p.join(remoteDir.path, '.git', 'HEAD')).exists(), isFalse);
    });

    test('WikilinkService resolves .textbundle, .markdown, anchors, and ignores ![[media]] embeds', () {
      const root = FileNode(
        uri: '/vault',
        name: 'vault',
        path: '',
        isDirectory: true,
        children: [
          FileNode(
            uri: '/vault/Field Journal.textbundle',
            name: 'Field Journal.textbundle',
            path: 'Field Journal.textbundle',
            isDirectory: true,
            children: [],
          ),
          FileNode(
            uri: '/vault/Dr. Smith.markdown',
            name: 'Dr. Smith.markdown',
            path: 'Dr. Smith.markdown',
            isDirectory: false,
          ),
        ],
      );

      expect(WikilinkService.resolveWikilink('Field Journal#Summary', root), '/vault/Field Journal.textbundle');
      expect(WikilinkService.resolveWikilink('Dr. Smith', root), '/vault/Dr. Smith.markdown');

      const doc = 'See [[Field Journal]] and image ![[photo.png]].';
      final links = WikilinkService.findWikilinks(doc);
      expect(links.length, 1);
      expect(links.first.target, 'Field Journal');

      final rendered = WikilinkService.renderWikilinksToMarkdown(doc, root);
      expect(rendered, contains('![[photo.png]]'));
      expect(rendered, contains('[Field Journal](/vault/Field%20Journal.textbundle)'));
    });

    test('AssetResolverService ignores HTTP URLs, decodes %20, and checks Assets/Images', () async {
      expect(AssetResolverService.resolvePath(rawPath: 'https://example.com/a.png', workspaceRoot: tempDir.path), isNull);

      final imgDir = Directory(p.join(tempDir.path, 'Assets', 'Images'))..createSync(recursive: true);
      final imgFile = File(p.join(imgDir.path, 'my photo.png'))..writeAsBytesSync([1, 2, 3]);

      final resolved = AssetResolverService.resolvePath(
        rawPath: 'my%20photo.png',
        workspaceRoot: tempDir.path,
      );
      expect(resolved, equals(imgFile.path));
    });

    test('FrontMatterService preserves c#, does not duplicate capitalized Tags, and escapes quotes', () {
      const doc = '''---
title: "My: Note"
Tags: [c#, flutter]
---
Body
''';
      final parsed = FrontMatterService.parse(doc);
      expect(parsed, isNotNull);
      expect(parsed!.tags, equals(['c#', 'flutter']));

      final removed = FrontMatterService.removeTag(doc, 'flutter');
      final reparsed = FrontMatterService.parse(removed);
      expect(reparsed!.tags, equals(['c#']));
      expect(removed.contains('Tags:'), isFalse);
    });

    test('CompilerService compiles .textbundle chapters, preserves dialogue ???, and escapes HTML', () async {
      final tbMd = await TextBundleService.createTextBundle(
        parentDir: tempDir.path,
        title: 'Chapter One',
        initialContent: '---\ntitle: Chapter One\n---\n"What???" she asked.\n??? strip this\n',
      );
      final bundleNode = FileNode(
        uri: tbMd.parent.path,
        name: p.basename(tbMd.parent.path),
        path: p.basename(tbMd.parent.path),
        isDirectory: true,
      );

      final compiled = await CompilerService.instance.compileManuscript(
        files: [bundleNode],
        storage: SafStorageService(),
        config: const CompilerConfig(
          bookTitle: 'A & B <Book>',
          authorName: 'Jane "J" Doe',
          outputFormat: CompilerOutputFormat.printPdfHtml,
        ),
      );

      expect(compiled.chapterCount, equals(1));
      expect(compiled.content, contains('What???'));
      expect(compiled.content, isNot(contains('strip this')));
      expect(compiled.content, contains('A &amp; B &lt;Book&gt;'));
    });

    test('CorkboardService includes .textbundle notes and excludes frontmatter from word count', () async {
      final tbMd = await TextBundleService.createTextBundle(
        parentDir: tempDir.path,
        title: 'Scene One',
        initialContent: '---\ntitle: Scene One\nsynopsis: A short summary\n---\nOne two three four.\n',
      );
      final bundleNode = FileNode(
        uri: tbMd.parent.path,
        name: p.basename(tbMd.parent.path),
        path: p.basename(tbMd.parent.path),
        isDirectory: true,
      );

      final storage = SafStorageService();
      final service = CorkboardService(
        readFile: storage.readFile,
        writeFile: storage.writeFile,
      );
      final cards = await service.loadCards([bundleNode]);
      expect(cards.length, equals(1));
      expect(cards.first.wordCount, equals(4));
    });

    test('ScriveningsService stitches .textbundle notes and skips binary files without crashing', () async {
      final tbMd = await TextBundleService.createTextBundle(
        parentDir: tempDir.path,
        title: 'Part 1',
        initialContent: '# Part 1\nHello bundle.',
      );
      final png = File(p.join(tempDir.path, 'pic.png'))..writeAsBytesSync([0x89, 0x50, 0xFF, 0xFE]);

      final stitched = await ScriveningsService.instance.buildStitchedDocument(
        [
          FileNode(uri: tbMd.parent.path, name: 'Part 1.textbundle', path: 'Part 1.textbundle', isDirectory: true),
          FileNode(uri: png.path, name: 'pic.png', path: 'pic.png', isDirectory: false),
        ],
        SafStorageService(),
      );
      expect(stitched.segments.length, equals(1));
      expect(stitched.stitchedContent, contains('Hello bundle.'));
    });

    test('PdfService generates >20-page printable PDF without TooManyPagesException', () async {
      final longContent = List.generate(1200, (i) => 'Paragraph $i with enough prose to span many pages.').join('\n\n');
      final bytes = await PdfService.instance.generatePrintableDocument(
        title: 'Long Manuscript',
        content: longContent,
      );
      expect(bytes.length, greaterThan(1000));
    });

    test('ThemedExportService strips YAML frontmatter and escapes title', () {
      final html = ThemedExportService.instance.generateThemedHtml(
        title: 'Notes <1> & 2',
        markdownContent: '---\ntitle: Hidden\ntags: [a]\n---\n\n# Visible Heading\n',
        theme: AppThemeData.gruvboxDark,
      );
      expect(html, contains('<title>Notes &lt;1&gt; &amp; 2</title>'));
      expect(html, contains('Visible Heading'));
      expect(html, isNot(contains('tags: [a]')));
    });

    test('TypographyService preserves YAML frontmatter, horizontal rules, and URLs', () {
      const input = '''---
title: My -- Note
---

Hello -- world...

---

See https://example.com/a--b and *"quoted"*.
''';
      final output = TypographyService.instance.applySmartTypography(input);
      expect(output, contains('title: My -- Note'));
      expect(output, contains('\n---\n'));
      expect(output, contains('https://example.com/a--b'));
      expect(output, contains('Hello — world…'));
      expect(output, contains('*“quoted”*'));
    });

    test('GrammarService handles ellipsis, abbreviations, numbered lists, and overlapping fixes safely', () {
      final grammar = GrammarService.instance;
      const safeText = 'Wait... Dr. smith walked by. 1. first item in ../assets';
      final safeIssues = grammar.analyze(safeText);
      expect(safeIssues, isEmpty);

      const overlapText = 'End. in order to win.';
      final issues = grammar.analyze(overlapText);
      final fixed = grammar.applyAllFixes(overlapText, issues);
      expect(fixed, isNot(contains('Io')));
    });

    test('DiffService computeLineDiff has no phantom trailing newline and repairMissingSpaces preserves acronyms', () {
      final chunks = DiffService.computeLineDiff('line1\nline2', 'line1\nline3');
      final reconstructed = chunks.where((c) => c.type != DiffType.deletion).map((c) => c.text).join();
      expect(reconstructed, equals('line1\nline3'));

      expect(DiffService.repairMissingSpaces('See U.S.A. and README.MD and File.ReadAllText'),
          equals('See U.S.A. and README.MD and File.ReadAllText'));
      expect(DiffService.repairMissingSpaces('Hello!How are you?'), equals('Hello! How are you?'));
      expect(DiffService.hasRepetitionLoop('------------------------------'), isFalse);
    });

    test('RagService singleDocumentFocus does not leak workspace files when active doc is empty', () async {
      final ctx = await RagService().buildPromptContext(
        query: 'anything',
        singleDocumentFocus: true,
        currentDocContent: '   ',
        directoryFiles: ['SecretNote.md', 'Another.md'],
      );
      expect(ctx, isEmpty);
    });

    test('SceneDigestService does not cache fallback summaries when summarizer is null', () async {
      final note = File(p.join(tempDir.path, 'Ch1.md'))..writeAsStringSync('# Ch 1\nOpening scene.');
      final svc = SceneDigestService();
      final first = await svc.buildFolderSceneDigest(
        files: [note],
        workspaceRoot: tempDir.path,
        folderName: 'root',
        summarizer: null,
      );
      expect(first.cachedCount, equals(0));

      final second = await svc.buildFolderSceneDigest(
        files: [note],
        workspaceRoot: tempDir.path,
        folderName: 'root',
        summarizer: (_, _) async => 'AI generated beat summary',
      );
      expect(second.cachedCount, equals(0));
      expect(second.report, contains('AI generated beat summary'));
    });

    test('SkillService round-trips skill titles containing colons', () async {
      final svc = SkillService();
      await svc.createSkill(
        workspaceRoot: tempDir.path,
        name: 'Review: Quick Check',
        description: 'Checks: everything',
      );
      final loaded = await svc.loadSkills(workspaceRoot: tempDir.path);
      final custom = loaded.firstWhere((s) => s.id == 'review-quick-check');
      expect(custom.name, equals('Review: Quick Check'));
      expect(custom.description, equals('Checks: everything'));
    });

    test('AiService offline grammar fix deduplicates repeated words without literal \$1', () async {
      final ai = AiService();
      final res = await ai.generateQuickEdit(
        action: 'grammar',
        selectedText: 'the the cat sat',
      );
      expect(res, isNot(contains(r'$1')));
      expect(res.toLowerCase(), contains('the cat sat'));
    });
  });
}
