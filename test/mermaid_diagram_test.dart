import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mermaid_flutter/mermaid_flutter.dart';
import 'package:quill_papyrus_ai/models/app_theme_data.dart';
import 'package:quill_papyrus_ai/models/compiler_config.dart';
import 'package:quill_papyrus_ai/models/file_node.dart';
import 'package:quill_papyrus_ai/providers/editor_provider.dart';
import 'package:quill_papyrus_ai/providers/workspace_provider.dart';
import 'package:quill_papyrus_ai/services/compiler_service.dart';
import 'package:quill_papyrus_ai/services/mermaid_service.dart';
import 'package:quill_papyrus_ai/services/saf_storage_service.dart';
import 'package:quill_papyrus_ai/services/themed_export_service.dart';
import 'package:quill_papyrus_ai/theme/app_typography.dart';
import 'package:quill_papyrus_ai/widgets/editor/live_asset_parser.dart';
import 'package:quill_papyrus_ai/widgets/editor/live_document_editor.dart';
import 'package:quill_papyrus_ai/widgets/preview/markdown_preview.dart';
import 'package:quill_papyrus_ai/widgets/preview/mermaid_diagram_card.dart';

class _MemStorage extends SafStorageService {
  final Map<String, String> files;
  _MemStorage(this.files);

  @override
  Future<String> readFile(String uri) async => files[uri] ?? '';

  @override
  Future<void> writeFile(String uri, String content) async {
    files[uri] = content;
  }
}

void main() {
  group('MermaidService & Export Unit Tests', () {
    test('All curated Mermaid templates render cleanly offline to standalone SVG', () {
      for (final template in MermaidService.templates) {
        final svg = MermaidService.renderToSvg(template.source);
        expect(svg, isNotNull, reason: 'Template "${template.id}" failed to render SVG');
        expect(svg!, contains('<svg'));
        expect(svg, contains('</svg>'));
        // Verify fenced markdown stays 100% standard mermaid syntax
        expect(template.fencedMarkdown.startsWith('```mermaid\n'), isTrue);
        expect(template.fencedMarkdown.endsWith('\n```'), isTrue);
      }
    });

    test('Detects diagram type labels cleanly', () {
      expect(MermaidService.detectDiagramLabel('flowchart TD\nA --> B'), 'FLOWCHART');
      expect(MermaidService.detectDiagramLabel('sequenceDiagram\nA->>B: Hi'), 'SEQUENCE');
      expect(MermaidService.detectDiagramLabel('timeline\n  2026 : Launch'), 'TIMELINE');
      expect(MermaidService.detectDiagramLabel('mindmap\n  root((Idea))'), 'MINDMAP');
      expect(MermaidService.detectDiagramLabel('erDiagram\n  A ||--o{ B : has'), 'ER DIAGRAM');
      expect(MermaidService.detectDiagramLabel('gantt\n  title Plan'), 'GANTT');
    });

    test('Invalid Mermaid syntax returns null gracefully without throwing', () {
      final svg = MermaidService.renderToSvg('not_a_valid_diagram_type @@@ ###');
      expect(svg, isNull);
    });

    test('ThemedExportService embeds inline offline SVG for mermaid blocks and keeps non-mermaid code blocks', () {
      const mdDoc = '''# Architecture

```mermaid
flowchart TD
    A["Draft"] --> B["Publish"]
```

```dart
final x = 42;
```
''';
      final html = ThemedExportService.instance.generateThemedHtml(
        title: 'Test Doc',
        markdownContent: mdDoc,
        theme: AppThemeData.gruvboxDark,
      );

      expect(html, contains('<div class="mermaid-diagram"><svg'));
      expect(html, contains('final x = 42;'));
      expect(html, isNot(contains('cdn.jsdelivr.net')));
    });

    test('CompilerService embeds inline offline SVG in compiled Print/EPUB HTML', () async {
      final storage = _MemStorage({
        '/vault/ch1.md': '# Chapter 1\n\n```mermaid\nflowchart LR\n  A[Start] --> B[End]\n```\n',
      });
      final ch1Node = FileNode(
        uri: '/vault/ch1.md',
        name: 'ch1.md',
        path: '/vault/ch1.md',
        isDirectory: false,
      );

      final compiled = await CompilerService.instance.compileManuscript(
        files: [ch1Node],
        config: const CompilerConfig(
          bookTitle: 'Test Book',
          authorName: 'Author',
          outputFormat: CompilerOutputFormat.printPdfHtml,
        ),
        storage: storage,
      );

      expect(compiled.content, contains('<div class="mermaid-diagram"><svg'));
    });
  });

  group('LiveAssetParser Mermaid Block Tests', () {
    test('Parses complete fenced mermaid blocks into LiveMermaidBlock while keeping unclosed fences as text', () {
      const doc = '''# Notes

```mermaid
flowchart TD
    A --> B
```

After diagram.''';

      expect(LiveAssetParser.hasLiveBlocks(doc), isTrue);
      final blocks = LiveAssetParser.parse(doc);
      final mermaidBlocks = blocks.whereType<LiveMermaidBlock>().toList();
      expect(mermaidBlocks.length, 1);
      expect(mermaidBlocks.first.source, 'flowchart TD\n    A --> B');

      // Unclosed mermaid fence while typing remains editable text
      const unclosed = '```mermaid\nflowchart TD\n  A --> B';
      final unclosedBlocks = LiveAssetParser.parse(unclosed);
      expect(unclosedBlocks.whereType<LiveMermaidBlock>(), isEmpty);
    });
  });

  group('Mermaid Widget Rendering Tests', () {
    testWidgets('MarkdownPreview renders fenced mermaid blocks with MermaidDiagramCard while preserving inline code', (tester) async {
      final storage = _MemStorage({
        '/vault/diagrams.md': '''# Diagrams

Inline `codeSnippet` stays inline.

```mermaid
flowchart TD
    A["Start"] --> B["Done"]
```
''',
      });

      late WidgetRef ref;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            safStorageServiceProvider.overrideWithValue(storage),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Consumer(
                builder: (ctx, r, _) {
                  ref = r;
                  return const MarkdownPreview();
                },
              ),
            ),
          ),
        ),
      );

      await tester.runAsync(() async {
        await ref.read(editorProvider.notifier).openFile('/vault/diagrams.md', 'diagrams.md');
      });
      await tester.pumpAndSettle();

      expect(find.byType(MermaidDiagramCard), findsOneWidget);
      expect(find.byType(MermaidDiagram), findsOneWidget);
      expect(find.text('MERMAID • FLOWCHART'), findsOneWidget);
    });

    testWidgets('LiveDocumentEditor renders LiveMermaidBlock inline and supports toggling Source editing', (tester) async {
      String latestText = '''# Live Diagram

```mermaid
flowchart LR
    A["Draft"] --> B["Review"]
```''';

      final scrollCtrl = ScrollController();
      addTearDown(scrollCtrl.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LiveDocumentEditor(
              text: latestText,
              currentDocUri: '/vault/live.md',
              textStyle: const TextStyle(fontSize: 15),
              editorFont: EditorFontFamily.literaryProse,
              scrollController: scrollCtrl,
              horizontalPad: 16,
              verticalPad: 12,
              grammarIssues: const [],
              searchMatches: const [],
              currentSearchMatchIndex: -1,
              activeHighlightRange: null,
              activeHighlightColor: null,
              onDocumentChanged: (updated) => latestText = updated,
              onCursorChanged: (_, _) {},
              onActiveControllerChanged: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(MermaidDiagramCard), findsOneWidget);
      expect(find.byType(MermaidDiagram), findsOneWidget);

      // Toggle Source edit mode on the Mermaid card
      await tester.tap(find.text('Source'));
      await tester.pumpAndSettle();

      final srcField = find.byKey(const ValueKey('live_mermaid_source_1'));
      expect(srcField, findsOneWidget);

      // Edit source and verify markdown stays valid fenced mermaid syntax
      await tester.enterText(srcField, 'flowchart LR\n    A["Draft"] --> C["Published"]');
      await tester.pumpAndSettle();
      expect(latestText, contains('```mermaid\nflowchart LR\n    A["Draft"] --> C["Published"]\n```'));
    });
  });
}
