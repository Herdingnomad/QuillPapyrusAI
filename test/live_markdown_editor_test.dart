import 'dart:io';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:quill_papyrus_ai/app.dart';
import 'package:quill_papyrus_ai/models/editor_tab.dart';
import 'package:quill_papyrus_ai/providers/editor_provider.dart';
import 'package:quill_papyrus_ai/providers/workspace_provider.dart';
import 'package:quill_papyrus_ai/services/diff_service.dart';
import 'package:quill_papyrus_ai/theme/app_typography.dart';
import 'package:quill_papyrus_ai/widgets/editor/code_editor_widget.dart';
import 'package:quill_papyrus_ai/widgets/editor/live_asset_card.dart';
import 'package:quill_papyrus_ai/widgets/editor/live_asset_parser.dart';
import 'package:quill_papyrus_ai/widgets/editor/live_document_editor.dart';
import 'package:quill_papyrus_ai/widgets/editor/live_frontmatter_card.dart';
import 'package:quill_papyrus_ai/widgets/editor/markdown_formatting_helper.dart';
import 'package:quill_papyrus_ai/widgets/preview/audio_player_card.dart';
import 'package:quill_papyrus_ai/widgets/preview/markdown_preview.dart';

void main() {
  group('MarkdownTextEditingController Live Preview', () {
    TextSpan? findChildWithText(TextSpan root, String target) {
      for (final child in root.children ?? const <InlineSpan>[]) {
        if (child is TextSpan && child.text == target) {
          return child;
        }
      }
      return null;
    }

    testWidgets('preserves exact UTF-16 text length across all markdown constructs', (tester) async {
      const sample = '''---
title: My Novel
tags: [draft, chapter]
---

# Chapter One

This has **bold**, *italic*, ***both***, ~~struck~~, and `inline code`.
Visit [Quill Docs](docs/intro.md) or [[World Bible|Lore]] and ![[sketch.png]] or ![Cover](cover.png).

> A quiet literary quote with **emphasis**.

- Bullet item
1. Numbered item
- [ ] Unchecked task
- [x] Completed task

---

```dart
final x = 42;
```''';

      final controller = MarkdownTextEditingController(
        text: sample,
        isLivePreview: true,
      );
      controller.selection = const TextSelection.collapsed(offset: 0);

      late TextSpan built;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              built = controller.buildTextSpan(
                context: context,
                style: const TextStyle(fontSize: 15.5, color: Colors.black),
                withComposing: false,
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      // WidgetSpans (checkboxes, bullets, quote bars, dividers) each occupy 1 UTF-16
      // placeholder code unit (\uFFFC), keeping exact 1-to-1 cursor/selection length.
      expect(built.toPlainText().length, equals(sample.length));
      expect(built.children!.whereType<WidgetSpan>().length, greaterThanOrEqualTo(5));
      controller.dispose();
    });

    testWidgets('renders interactive checkboxes, bullets, quotes, and dividers in a live TextField', (tester) async {
      const doc = '- [ ] Milk goats\n- [x] Check fences\n- Bullet item\n  - Nested bullet\n> A quote\n---';
      final controller = MarkdownTextEditingController(
        text: doc,
        isLivePreview: true,
      );
      addTearDown(controller.dispose);

      // Put cursor at the end of 'Milk goats' (outside the '- [ ] ' prefix)
      controller.selection = const TextSelection.collapsed(offset: 16);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: TextField(
                controller: controller,
                maxLines: null,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // Should render a checkmark icon for the checked task
      expect(find.byIcon(Icons.check_rounded), findsOneWidget);

      // Tap the checked checkbox to toggle '- [x] Check fences' -> '- [ ] Check fences'
      await tester.tap(find.byIcon(Icons.check_rounded));
      await tester.pump();
      expect(controller.text.contains('- [ ] Check fences'), isTrue);
      expect(find.byIcon(Icons.check_rounded), findsNothing);
    });

    testWidgets('hides heading and inline syntax when cursor is away and reveals when cursor enters', (tester) async {
      const doc = '# Chapter Title\nSome **bold** and [link](page.md) and [[Note|Alias]]';
      final controller = MarkdownTextEditingController(
        text: doc,
        isLivePreview: true,
      );

      late BuildContext capturedContext;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              capturedContext = context;
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      const baseStyle = TextStyle(fontSize: 15.5, color: Colors.black);

      // 1. Place cursor at the end of line 2 (away from heading & bold)
      controller.selection = TextSelection.collapsed(offset: doc.indexOf('Some'));
      final spanAway = controller.buildTextSpan(
        context: capturedContext,
        style: baseStyle,
        withComposing: false,
      );

      // Heading prefix '# ' should be hidden, 'Chapter Title' should be rendered large (26pt)
      final hiddenHash = findChildWithText(spanAway, '# ');
      final headingText = findChildWithText(spanAway, 'Chapter Title');
      expect(hiddenHash, isNotNull);
      expect(hiddenHash!.style?.color, equals(Colors.transparent));
      expect(hiddenHash.style?.fontSize, lessThan(1.0));
      expect(headingText, isNotNull);
      expect(headingText!.style?.fontSize, equals(26.0));
      expect(headingText.style?.fontWeight, equals(FontWeight.w600));

      // Bold delimiters '**' should be hidden while 'bold' is bold
      final boldWord = findChildWithText(spanAway, 'bold');
      expect(boldWord, isNotNull);
      expect(boldWord!.style?.fontWeight, equals(FontWeight.w700));

      // Link URL '](page.md)' should be hidden while 'link' is underlined
      final hiddenUrl = findChildWithText(spanAway, '](page.md)');
      final linkLabel = findChildWithText(spanAway, 'link');
      expect(hiddenUrl, isNotNull);
      expect(hiddenUrl!.style?.color, equals(Colors.transparent));
      expect(linkLabel, isNotNull);
      expect(linkLabel!.style?.decoration, equals(TextDecoration.underline));

      // Aliased wikilink hides '[[Note|' and ']]' and shows 'Alias'
      final hiddenWikiPrefix = findChildWithText(spanAway, '[[Note|');
      final aliasSpan = findChildWithText(spanAway, 'Alias');
      expect(hiddenWikiPrefix, isNotNull);
      expect(hiddenWikiPrefix!.style?.color, equals(Colors.transparent));
      expect(aliasSpan, isNotNull);
      expect(aliasSpan!.style?.decoration, equals(TextDecoration.underline));

      // 2. Move cursor onto line 1 (heading) -> '# ' should reveal!
      controller.selection = const TextSelection.collapsed(offset: 4);
      final spanOnHeading = controller.buildTextSpan(
        context: capturedContext,
        style: baseStyle,
        withComposing: false,
      );
      final revealedHash = findChildWithText(spanOnHeading, '# ');
      expect(revealedHash, isNotNull);
      expect(revealedHash!.style?.color, isNot(equals(Colors.transparent)));
      expect(revealedHash.style?.fontSize, equals(26.0));

      // 3. Move cursor inside '**bold**' -> '**' should reveal!
      final boldOffset = doc.indexOf('bold') + 2;
      controller.selection = TextSelection.collapsed(offset: boldOffset);
      final spanOnBold = controller.buildTextSpan(
        context: capturedContext,
        style: baseStyle,
        withComposing: false,
      );
      final revealedAsterisks = findChildWithText(spanOnBold, '**');
      expect(revealedAsterisks, isNotNull);
      expect(revealedAsterisks!.style?.color, isNot(equals(Colors.transparent)));
      expect(revealedAsterisks.style?.fontSize, equals(15.5));

      controller.dispose();
    });

    testWidgets('Source mode never hides markdown syntax delimiters', (tester) async {
      const doc = '# Heading\n**bold**';
      final controller = MarkdownTextEditingController(
        text: doc,
        isLivePreview: false,
      );
      controller.selection = TextSelection.collapsed(offset: doc.length);

      late TextSpan built;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              built = controller.buildTextSpan(
                context: context,
                style: const TextStyle(fontSize: 15.0, color: Colors.black),
                withComposing: false,
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      for (final child in built.children ?? const <InlineSpan>[]) {
        if (child is TextSpan) {
          expect(child.style?.color, isNot(equals(Colors.transparent)));
        }
      }
      controller.dispose();
    });

    testWidgets('Editor defaults to Live View and allows switching to Source, Split, and Preview', (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      late WidgetRef refContainer;

      await tester.pumpWidget(
        ProviderScope(
          child: Consumer(
            builder: (context, ref, child) {
              refContainer = ref;
              return const QuillPapyrusApp();
            },
          ),
        ),
      );
      await tester.pump();

      await tester.runAsync(() async {
        await refContainer.read(workspaceProvider.notifier).pickAndLoadWorkspace();
      });
      await tester.pump();

      final welcomeNode = refContainer.read(workspaceProvider).fileTree?.findByName('Welcome.md');
      expect(welcomeNode, isNotNull);

      await tester.runAsync(() async {
        await refContainer.read(editorProvider.notifier).openFile(welcomeNode!.uri, welcomeNode.name);
      });
      await tester.pump();

      // Defaults to Live View (direct rendered markdown editing via CodeEditorWidget)
      expect(refContainer.read(editorProvider).viewMode, equals(EditorViewMode.live));
      expect(find.byTooltip('Live View'), findsOneWidget);
      expect(find.byType(CodeEditorWidget), findsOneWidget);

      // Switch to Source View
      await tester.tap(find.byTooltip('Source View'));
      await tester.pump();
      expect(refContainer.read(editorProvider).viewMode, equals(EditorViewMode.source));
      expect(find.byType(CodeEditorWidget), findsOneWidget);

      // Switch to Preview View
      await tester.tap(find.byTooltip('Preview View'));
      await tester.pump();
      expect(refContainer.read(editorProvider).viewMode, equals(EditorViewMode.preview));
      expect(find.byType(MarkdownPreview), findsOneWidget);

      // Switch back to Live View
      await tester.tap(find.byTooltip('Live View'));
      await tester.pump();
      expect(refContainer.read(editorProvider).viewMode, equals(EditorViewMode.live));
      expect(find.byType(CodeEditorWidget), findsOneWidget);
    });
  });

  group('LiveAssetParser and Inline Asset Rendering', () {
    test('splits standalone and inline assets while ignoring fenced code and external URLs', () {
      const md = '''---
title: Field Journal
---

# Morning Walk

![Sunrise](Assets/Sketches/sunrise.png)

Check out [Voice Memo](Assets/VoiceNotes/memo.wav) and [Web](https://example.com).

```markdown
![Not an asset](code/example.png)
```

![[Assets/VoiceNotes/pasture.m4a]]''';

      expect(LiveAssetParser.hasLinkedAssets(md), isTrue);
      final blocks = LiveAssetParser.parse(md);

      final assetBlocks = blocks.whereType<LiveAssetBlock>().toList();
      expect(assetBlocks.length, equals(3));

      // 1. Standalone image embed
      expect(assetBlocks[0].isStandaloneLine, isTrue);
      expect(assetBlocks[0].assets.single.rawPath, equals('Assets/Sketches/sunrise.png'));
      expect(assetBlocks[0].assets.single.label, equals('Sunrise'));

      // 2. Inline audio link (external https link ignored)
      expect(assetBlocks[1].isStandaloneLine, isFalse);
      expect(assetBlocks[1].assets.length, equals(1));
      expect(assetBlocks[1].assets.single.rawPath, equals('Assets/VoiceNotes/memo.wav'));
      expect(assetBlocks[1].assets.single.label, equals('Voice Memo'));

      // 3. Standalone media wikilink embed
      expect(assetBlocks[2].isStandaloneLine, isTrue);
      expect(assetBlocks[2].assets.single.rawPath, equals('Assets/VoiceNotes/pasture.m4a'));

      // Trailing virtual text block is added so the user can always type after the last asset
      expect(blocks.last, isA<LiveTextBlock>());
      expect((blocks.last as LiveTextBlock).isVirtualTrailing, isTrue);
    });

    testWidgets('renders live photo, audio player, and linked PDF card inline while editing', (tester) async {
      final tempDir = Directory.systemTemp.createTempSync('quill_live_assets_test_');
      addTearDown(() {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      // Create a tiny valid 1x1 transparent PNG, a dummy WAV, and a dummy PDF
      final imgPath = p.join(tempDir.path, 'photo.png');
      final audioPath = p.join(tempDir.path, 'voice.wav');
      final pdfPath = p.join(tempDir.path, 'notes.pdf');
      final docPath = p.join(tempDir.path, 'journal.md');

      final tinyPngBytes = <int>[
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
        0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
        0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
        0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
        0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
      ];
      File(imgPath).writeAsBytesSync(tinyPngBytes);
      File(audioPath).writeAsBytesSync(const <int>[0, 1, 2, 3]);
      File(pdfPath).writeAsBytesSync(const <int>[0x25, 0x50, 0x44, 0x46]);

      String docText = '# Journal\n\n![Field Photo](photo.png)\n\n![[voice.wav]]\n\n[Reference PDF](notes.pdf)\n\nClosing thoughts.';
      final scrollController = ScrollController();
      addTearDown(scrollController.dispose);

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 800,
                height: 700,
                child: StatefulBuilder(
                  builder: (context, setState) {
                    return LiveDocumentEditor(
                      text: docText,
                      currentDocUri: docPath,
                      textStyle: const TextStyle(fontSize: 15.5, color: Colors.black),
                      editorFont: EditorFontFamily.literaryProse,
                      scrollController: scrollController,
                      horizontalPad: 24,
                      verticalPad: 20,
                      grammarIssues: const [],
                      searchMatches: const [],
                      currentSearchMatchIndex: -1,
                      activeHighlightRange: null,
                      activeHighlightColor: null,
                      onDocumentChanged: (updated) {
                        setState(() {
                          docText = updated;
                        });
                      },
                      onCursorChanged: (_, _) {},
                      onActiveControllerChanged: (_) {},
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // Verify all 3 linked assets render inline as live cards/widgets
      expect(find.byType(LiveAssetCard), findsNWidgets(3));
      expect(find.byType(Image), findsOneWidget);
      expect(find.byType(AudioPlayerCard), findsOneWidget);
      expect(find.text('Reference PDF'), findsOneWidget);
      expect(find.text('PDF'), findsOneWidget);

      // Verify text around assets is directly editable
      final firstTextField = find.byKey(const ValueKey('live_text_seg_0'));
      expect(firstTextField, findsOneWidget);
      await tester.enterText(firstTextField, '# Updated Journal\n');
      await tester.pump();
      expect(docText.startsWith('# Updated Journal'), isTrue);
      expect(docText.contains('![Field Photo](photo.png)'), isTrue);
      expect(docText.contains('![[voice.wav]]'), isTrue);
    });

    testWidgets('renders YAML frontmatter as preview card and supports in-place editing', (tester) async {
      String docText = '''---
title: Morning Field Log
date: 2026-12-17
day_of_week: Thursday
mood: Focused
tags: [journal, pasture]
topics: [notes]
status: in_progress
---

# Entry Body

Writing directly below the frontmatter card.''';

      expect(LiveAssetParser.hasLiveBlocks(docText), isTrue);
      final blocks = LiveAssetParser.parse(docText);
      expect(blocks.first, isA<LiveFrontMatterBlock>());

      final scrollController = ScrollController();
      addTearDown(scrollController.dispose);

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 800,
                height: 700,
                child: StatefulBuilder(
                  builder: (context, setState) {
                    return LiveDocumentEditor(
                      text: docText,
                      currentDocUri: '/tmp/log.md',
                      textStyle: const TextStyle(fontSize: 15.5, color: Colors.black),
                      editorFont: EditorFontFamily.literaryProse,
                      scrollController: scrollController,
                      horizontalPad: 24,
                      verticalPad: 20,
                      grammarIssues: const [],
                      searchMatches: const [],
                      currentSearchMatchIndex: -1,
                      activeHighlightRange: null,
                      activeHighlightColor: null,
                      onDocumentChanged: (updated) {
                        setState(() {
                          docText = updated;
                        });
                      },
                      onCursorChanged: (_, _) {},
                      onActiveControllerChanged: (_) {},
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // Preview-style frontmatter card renders title, mood, status, and chips
      expect(find.byType(LiveFrontMatterCard), findsOneWidget);
      expect(find.text('Morning Field Log'), findsOneWidget);
      expect(find.text('Focused'), findsOneWidget);
      expect(find.text('IN_PROGRESS'), findsOneWidget);
      expect(find.text('#journal'), findsOneWidget);
      expect(find.text('@notes'), findsOneWidget);

      // Tap Edit Metadata button to enter structured edit mode
      await tester.tap(find.byTooltip('Edit Metadata'));
      await tester.pump();

      // Update title inline and verify underlying YAML frontmatter updates
      final titleField = find.byKey(const ValueKey('fm_title_field'));
      expect(titleField, findsOneWidget);
      await tester.enterText(titleField, 'Evening Field Log');
      await tester.pump();
      expect(docText.contains('Evening Field Log'), isTrue);

      // Click Done to return to preview card view with updated title
      await tester.tap(find.text('Done'));
      await tester.pump();
      expect(find.text('Evening Field Log'), findsOneWidget);
    });
  });

  group('Chat YAML Frontmatter Extraction & Line-1 Update', () {
    test('extracts fenced yaml frontmatter and replaces existing frontmatter at line 1', () {
      const chatReply = '''### Generated YAML Frontmatter

Here is the updated frontmatter for your note:

```yaml
---
title: Updated Pasture Log
date: 2026-12-17
mood: Energized
tags: [pasture, goats]
status: complete
---
```

*Tap Inline Diff or Insert to apply.*''';

      const existingDoc = '''---
title: Old Title
tags: [draft]
---

# Field Notes

The goats moved to paddock 3.''';

      final extracted = DiffService.extractFrontMatterBlock(chatReply);
      expect(extracted, isNotNull);
      expect(extracted!.startsWith('---\n'), isTrue);
      expect(extracted.endsWith('\n---'), isTrue);
      expect(extracted.contains('Updated Pasture Log'), isTrue);

      final updated = DiffService.applyFrontMatterToDocument(
        documentContent: existingDoc,
        frontMatterBlock: extracted,
      );
      expect(updated.startsWith('---\ntitle: Updated Pasture Log'), isTrue);
      expect(updated.contains('Old Title'), isFalse);
      expect(updated.contains('# Field Notes\n\nThe goats moved to paddock 3.'), isTrue);

      // findTargetRange also targets line 1 replacement instead of appending at EOF
      final target = DiffService.findTargetRange(
        documentContent: existingDoc,
        replacementText: DiffService.extractCleanAiContent(chatReply),
      );
      expect(target.start, equals(0));
      expect(target.end, greaterThan(0));
      expect(target.title, equals('Update YAML Frontmatter'));
    });

    test('normalizes bare yaml fence without --- delimiters and skips full templates', () {
      const bareYamlReply = '''Sure! Here is your frontmatter:
```yaml
title: Quick Note
tags: [ideas]
```''';

      final extracted = DiffService.extractFrontMatterBlock(bareYamlReply);
      expect(extracted, equals('---\ntitle: Quick Note\ntags: [ideas]\n---'));

      const fullTemplateReply = '''```markdown
---
title: Full Template
---

# Overview

Section body here.
```''';
      expect(DiffService.extractFrontMatterBlock(fullTemplateReply), isNull);
    });

    testWidgets('tapping empty lower canvas in LiveDocumentEditor focuses end of text and shows keyboard', (tester) async {
      final scrollController = ScrollController();
      addTearDown(scrollController.dispose);
      MarkdownTextEditingController? activeCtrl;
      int? lastCursorLine;
      int? lastCursorCol;

      const shortDoc = '---\ntitle: Grocery List\n---\n\n- [ ] Soda\n- [ ] Milk';

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 800,
              child: LiveDocumentEditor(
                text: shortDoc,
                currentDocUri: '/tmp/grocery.md',
                textStyle: const TextStyle(fontSize: 15, height: 1.5),
                editorFont: EditorFontFamily.values.first,
                scrollController: scrollController,
                horizontalPad: 16,
                verticalPad: 16,
                showLineNumbers: true,
                currentLine: 1,
                grammarIssues: const [],
                searchMatches: const [],
                currentSearchMatchIndex: -1,
                activeHighlightRange: null,
                activeHighlightColor: null,
                onDocumentChanged: (_) {},
                onCursorChanged: (line, col) {
                  lastCursorLine = line;
                  lastCursorCol = col;
                },
                onActiveControllerChanged: (ctrl) {
                  activeCtrl = ctrl;
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Tap far below the last line of text (in the empty lower canvas area)
      await tester.tapAt(const Offset(200, 700));
      await tester.pump();
      await tester.pump();

      expect(activeCtrl, isNotNull);
      final textField = tester.widget<TextField>(find.byKey(const ValueKey('live_text_seg_0')));
      expect(textField.focusNode?.hasFocus, isTrue);
      expect(activeCtrl!.selection.isCollapsed, isTrue);
      expect(activeCtrl!.selection.baseOffset, equals(activeCtrl!.text.length));
      expect(tester.testTextInput.isVisible, isTrue);
      expect(lastCursorLine, isNotNull);
      expect(lastCursorCol, isNotNull);

      // Simulate user dismissing the Android keyboard while the FocusNode stays focused,
      // then tapping the empty lower space again (after double-tap window) to bring the keyboard back up.
      tester.testTextInput.hide();
      expect(tester.testTextInput.isVisible, isFalse);
      await tester.pump(const Duration(seconds: 1));

      await tester.tapAt(const Offset(200, 700));
      await tester.pump();
      await tester.pump();
      expect(tester.testTextInput.isVisible, isTrue);
      expect(activeCtrl!.selection.baseOffset, equals(activeCtrl!.text.length));
    });

    testWidgets('tapping empty lower canvas in plain CodeEditorWidget focuses end of text and shows keyboard', (tester) async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final editorNotifier = container.read(editorProvider.notifier);
      editorNotifier.state = editorNotifier.state.copyWith(
        tabs: const [
          EditorTab(
            uri: '/tmp/plain.md',
            fileName: 'plain.md',
            content: 'Line one\nLine two',
            savedContent: 'Line one\nLine two',
          ),
        ],
        activeTabIndex: 0,
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 400,
                height: 800,
                child: CodeEditorWidget(),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // Tap far below line 2 in the empty lower half of the plain editor
      await tester.tapAt(const Offset(200, 680));
      await tester.pump();
      await tester.pump();

      final textField = tester.widget<TextField>(find.byType(TextField).first);
      expect(textField.focusNode?.hasFocus, isTrue);
      expect(textField.controller!.selection.isCollapsed, isTrue);
      expect(textField.controller!.selection.baseOffset, equals('Line one\nLine two'.length));
      expect(tester.testTextInput.isVisible, isTrue);

      // Dismiss keyboard and tap lower space again after double-tap timeout
      tester.testTextInput.hide();
      expect(tester.testTextInput.isVisible, isFalse);
      await tester.pump(const Duration(seconds: 1));

      await tester.tapAt(const Offset(200, 680));
      await tester.pump();
      await tester.pump();
      expect(tester.testTextInput.isVisible, isTrue);
    });
  });

  group('Samsung DeX / Android hardware keyboard Enter handling', () {
    test('inserts newline on Android KeyDownEvent and consumes matching KeyUpEvent', () {
      final ctrl = TextEditingController(text: 'Hello world');
      addTearDown(ctrl.dispose);
      ctrl.selection = const TextSelection.collapsed(offset: 5);

      const downEvent = KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.enter,
        logicalKey: LogicalKeyboardKey.enter,
        timeStamp: Duration.zero,
      );
      final downResult = MarkdownFormattingHelper.handleAndroidHardwareEnter(
        ctrl,
        downEvent,
        isAndroidOverride: true,
      );
      expect(downResult, KeyEventResult.handled);
      expect(ctrl.text, 'Hello\n world');
      expect(ctrl.selection, const TextSelection.collapsed(offset: 6));

      const upEvent = KeyUpEvent(
        physicalKey: PhysicalKeyboardKey.enter,
        logicalKey: LogicalKeyboardKey.enter,
        timeStamp: Duration(milliseconds: 50),
      );
      final upResult = MarkdownFormattingHelper.handleAndroidHardwareEnter(
        ctrl,
        upEvent,
        isAndroidOverride: true,
      );
      expect(upResult, KeyEventResult.handled);
      expect(ctrl.text, 'Hello\n world');
    });

    test('replaces selected text with newline and supports numpadEnter', () {
      final ctrl = TextEditingController(text: 'Hello brave world');
      addTearDown(ctrl.dispose);
      ctrl.selection = const TextSelection(baseOffset: 5, extentOffset: 11);

      const numpadDown = KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.numpadEnter,
        logicalKey: LogicalKeyboardKey.numpadEnter,
        timeStamp: Duration.zero,
      );
      final result = MarkdownFormattingHelper.handleAndroidHardwareEnter(
        ctrl,
        numpadDown,
        isAndroidOverride: true,
      );
      expect(result, KeyEventResult.handled);
      expect(ctrl.text, 'Hello\n world');
      expect(ctrl.selection, const TextSelection.collapsed(offset: 6));
    });

    test('ignores Enter during active IME composition or on non-Android platforms', () {
      final ctrl = TextEditingController();
      addTearDown(ctrl.dispose);
      ctrl.value = const TextEditingValue(
        text: 'nihon',
        selection: TextSelection.collapsed(offset: 5),
        composing: TextRange(start: 0, end: 5),
      );

      const downEvent = KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.enter,
        logicalKey: LogicalKeyboardKey.enter,
        timeStamp: Duration.zero,
      );

      expect(
        MarkdownFormattingHelper.handleAndroidHardwareEnter(
          ctrl,
          downEvent,
          isAndroidOverride: true,
        ),
        KeyEventResult.ignored,
      );
      expect(ctrl.text, 'nihon');

      ctrl.value = const TextEditingValue(
        text: 'Desktop',
        selection: TextSelection.collapsed(offset: 7),
      );
      expect(
        MarkdownFormattingHelper.handleAndroidHardwareEnter(
          ctrl,
          downEvent,
          isAndroidOverride: false,
        ),
        KeyEventResult.ignored,
      );
      expect(ctrl.text, 'Desktop');
    });
  });
}
