import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quill_papyrus_ai/models/chat.dart';
import 'package:quill_papyrus_ai/models/editor_tab.dart';
import 'package:quill_papyrus_ai/providers/ai_provider.dart';
import 'package:quill_papyrus_ai/providers/editor_provider.dart';
import 'package:quill_papyrus_ai/services/external_link_service.dart';
import 'package:quill_papyrus_ai/theme/gruvbox_theme.dart';
import 'package:quill_papyrus_ai/widgets/ai/ai_panel.dart';
import 'package:quill_papyrus_ai/widgets/editor/code_editor_widget.dart';
import 'package:quill_papyrus_ai/widgets/editor/editor_pane.dart';
import 'package:quill_papyrus_ai/widgets/preview/markdown_preview.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  tearDown(() {
    ExternalLinkService.launcherOverride = null;
  });

  group('ExternalLinkService.parseWebUrl', () {
    test('accepts valid http, https, www, and autolink-bracketed URLs', () {
      expect(
        ExternalLinkService.parseWebUrl('https://flutter.dev/docs')?.toString(),
        equals('https://flutter.dev/docs'),
      );
      expect(
        ExternalLinkService.parseWebUrl('http://example.com:8080/path?q=1')?.toString(),
        equals('http://example.com:8080/path?q=1'),
      );
      expect(
        ExternalLinkService.parseWebUrl('www.dart.dev/guides')?.toString(),
        equals('https://www.dart.dev/guides'),
      );
      expect(
        ExternalLinkService.parseWebUrl('<https://github.com/flutter/flutter>')?.toString(),
        equals('https://github.com/flutter/flutter'),
      );
    });

    test('rejects local paths, anchors, and non-web schemes', () {
      expect(ExternalLinkService.parseWebUrl('javascript:alert(1)'), isNull);
      expect(ExternalLinkService.parseWebUrl('file:///etc/passwd'), isNull);
      expect(ExternalLinkService.parseWebUrl('data:text/html,<h1>x</h1>'), isNull);
      expect(ExternalLinkService.parseWebUrl('mailto:user@example.com'), isNull);
      expect(ExternalLinkService.parseWebUrl('#section-heading'), isNull);
      expect(ExternalLinkService.parseWebUrl('notes/chapter1.md'), isNull);
      expect(ExternalLinkService.parseWebUrl('https://'), isNull);
      expect(ExternalLinkService.parseWebUrl('https://exa mple.com'), isNull);
    });
  });

  group('ExternalLinkService.findWebLinkAtOffset', () {
    test('detects inline Markdown links with and without titles', () {
      const text = 'Check out [Flutter Docs](https://docs.flutter.dev "Docs") today.';
      final linkOffset = text.indexOf('Flutter');
      final found = ExternalLinkService.findWebLinkAtOffset(text, linkOffset);
      expect(found, isNotNull);
      expect(found!.urlString, equals('https://docs.flutter.dev'));
      expect(found.displayLabel, equals('Flutter Docs'));

      // Outside link returns null
      expect(ExternalLinkService.findWebLinkAtOffset(text, 2), isNull);
      expect(ExternalLinkService.findWebLinkAtOffset(text, text.length - 1), isNull);
    });

    test('ignores Markdown image embeds ![alt](https://...)', () {
      const text = 'Here is ![logo](https://example.com/logo.png).';
      final found = ExternalLinkService.findWebLinkAtOffset(text, text.indexOf('logo'));
      expect(found, isNull);
    });

    test('detects autolinks and reference-style links', () {
      const autoText = 'Visit <https://pub.dev/packages> now.';
      final autoFound = ExternalLinkService.findWebLinkAtOffset(
        autoText,
        autoText.indexOf('pub.dev'),
      );
      expect(autoFound?.urlString, equals('https://pub.dev/packages'));

      const refText = 'Read [the spec][spec-1] carefully.\n\n[spec-1]: https://spec.commonmark.org';
      final refFound = ExternalLinkService.findWebLinkAtOffset(
        refText,
        refText.indexOf('spec'),
      );
      expect(refFound?.urlString, equals('https://spec.commonmark.org'));
      expect(refFound?.displayLabel, equals('the spec'));
    });

    test('detects bare URLs and trims trailing punctuation while keeping balanced parens', () {
      const text = 'See (https://en.wikipedia.org/wiki/Flutter_(software)), and www.example.org.';
      final wikiFound = ExternalLinkService.findWebLinkAtOffset(
        text,
        text.indexOf('wikipedia'),
      );
      expect(
        wikiFound?.urlString,
        equals('https://en.wikipedia.org/wiki/Flutter_(software)'),
      );

      final wwwFound = ExternalLinkService.findWebLinkAtOffset(
        text,
        text.indexOf('example.org'),
      );
      expect(wwwFound?.urlString, equals('https://www.example.org'));
    });
  });

  group('External web link UI flows', () {
    testWidgets('MarkdownPreview prompts for confirmation before opening a web link', (tester) async {
      final launched = <Uri>[];
      ExternalLinkService.launcherOverride = (uri) async {
        launched.add(uri);
        return true;
      };

      late WidgetRef capturedRef;
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: GruvboxTheme.darkTheme(),
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) {
                  capturedRef = ref;
                  return const MarkdownPreview();
                },
              ),
            ),
          ),
        ),
      );

      capturedRef.read(editorProvider.notifier).state = const EditorState(
        tabs: [
          EditorTab(
            uri: 'memory://links.md',
            fileName: 'links.md',
            content: 'Read [Flutter Site](https://flutter.dev/docs).',
            savedContent: 'Read [Flutter Site](https://flutter.dev/docs).',
          ),
        ],
        activeTabIndex: 0,
      );
      await tester.pumpAndSettle();

      // Tap the link inside MarkdownPreview
      final linkFinder = find.textContaining('Flutter Site', findRichText: true);
      expect(linkFinder, findsOneWidget);
      await tester.tap(linkFinder);
      await tester.pumpAndSettle();

      // Confirmation dialog shows domain and full URL; nothing launched yet
      expect(find.text('Open External Link?'), findsOneWidget);
      expect(find.text('flutter.dev'), findsOneWidget);
      expect(find.text('https://flutter.dev/docs'), findsOneWidget);
      expect(launched, isEmpty);

      // Cancel should NOT launch
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(launched, isEmpty);

      // Tap link again and confirm
      await tester.tap(linkFinder);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open in Browser'));
      await tester.pumpAndSettle();

      expect(launched, equals([Uri.parse('https://flutter.dev/docs')]));
    });

    testWidgets('AiPanel chat message web link prompts before opening default browser', (tester) async {
      tester.view.physicalSize = const Size(500, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final launched = <Uri>[];
      ExternalLinkService.launcherOverride = (uri) async {
        launched.add(uri);
        return true;
      };

      late WidgetRef capturedRef;
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: GruvboxTheme.darkTheme(),
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) {
                  capturedRef = ref;
                  return const AiPanel();
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final now = DateTime(2026, 12, 30, 12, 0);
      capturedRef.read(aiProvider.notifier).state = capturedRef.read(aiProvider).copyWith(
        activeChatId: () => 'chat-link-test',
        messages: [
          ChatMessage(
            id: 'm1',
            chatId: 'chat-link-test',
            sender: MessageSender.assistant,
            content: '[Dart Language](https://dart.dev)',
            timestamp: now,
          ),
        ],
      );
      await tester.pumpAndSettle();

      final linkFinder = find.textContaining('Dart Language', findRichText: true);
      expect(linkFinder, findsOneWidget);
      await tester.tap(linkFinder);
      await tester.pumpAndSettle();

      expect(find.text('Open External Link?'), findsOneWidget);
      expect(find.text('dart.dev'), findsOneWidget);

      await tester.tap(find.text('Open in Browser'));
      await tester.pumpAndSettle();
      expect(launched, equals([Uri.parse('https://dart.dev')]));
    });

    testWidgets('CodeEditorWidget shows Open URL pill when cursor is inside a web link', (tester) async {
      tester.view.physicalSize = const Size(900, 700);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final launched = <Uri>[];
      ExternalLinkService.launcherOverride = (uri) async {
        launched.add(uri);
        return true;
      };

      const docText = 'Visit [OpenAI Spec](https://example.com/spec) for notes.';

      late WidgetRef capturedRef;
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: GruvboxTheme.darkTheme(),
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) {
                  capturedRef = ref;
                  return const CodeEditorWidget(showToolbar: false);
                },
              ),
            ),
          ),
        ),
      );

      capturedRef.read(editorProvider.notifier).state = const EditorState(
        tabs: [
          EditorTab(
            uri: 'memory://editor_link.md',
            fileName: 'editor_link.md',
            content: docText,
            savedContent: docText,
          ),
        ],
        activeTabIndex: 0,
      );
      await tester.pumpAndSettle();

      // Move cursor inside the Markdown link
      final textField = tester.widget<TextField>(find.byType(TextField).first);
      textField.controller!.selection = TextSelection.collapsed(
        offset: docText.indexOf('OpenAI'),
      );
      await tester.pumpAndSettle();

      // Open URL pill appears
      expect(find.byKey(const ValueKey('editor_open_url_pill')), findsOneWidget);
      expect(find.text('https://example.com/spec'), findsOneWidget);

      // Tapping Open launches confirmation dialog -> Open in Browser invokes launcher
      await tester.tap(find.byKey(const ValueKey('editor_open_url_action')));
      await tester.pumpAndSettle();
      expect(find.text('Open External Link?'), findsOneWidget);

      await tester.tap(find.text('Open in Browser'));
      await tester.pumpAndSettle();
      expect(launched, equals([Uri.parse('https://example.com/spec')]));

      // Dismissing hides the pill for this link
      await tester.tap(find.byTooltip('Dismiss Link Bar'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('editor_open_url_pill')), findsNothing);
    });
  });

  group('EditorPane status bar mojibake regression', () {
    testWidgets('renders clean Unicode bullet and ellipsis without mojibake', (tester) async {
      tester.view.physicalSize = const Size(1000, 700);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      late WidgetRef capturedRef;
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: GruvboxTheme.darkTheme(),
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) {
                  capturedRef = ref;
                  return const EditorPane();
                },
              ),
            ),
          ),
        ),
      );

      capturedRef.read(editorProvider.notifier).state = const EditorState(
        tabs: [
          EditorTab(
            uri: 'memory://status.md',
            fileName: 'status.md',
            content: 'Hello world',
            savedContent: 'Hello world',
          ),
        ],
        activeTabIndex: 0,
      );
      await tester.pumpAndSettle();

      expect(find.text('Saved  •  2 words'), findsOneWidget);
      expect(find.textContaining('â€'), findsNothing);

      // Mark dirty and verify clean ellipsis
      capturedRef.read(editorProvider.notifier).state = const EditorState(
        tabs: [
          EditorTab(
            uri: 'memory://status.md',
            fileName: 'status.md',
            content: 'Hello world again',
            savedContent: 'Hello world',
          ),
        ],
        activeTabIndex: 0,
      );
      await tester.pumpAndSettle();

      expect(find.text('Saving…  •  3 words'), findsOneWidget);
      expect(find.textContaining('â€'), findsNothing);
    });
  });
}
