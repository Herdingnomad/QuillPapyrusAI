import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quill_papyrus_ai/models/editor_tab.dart';
import 'package:quill_papyrus_ai/providers/editor_provider.dart';
import 'package:quill_papyrus_ai/providers/layout_provider.dart';
import 'package:quill_papyrus_ai/theme/app_typography.dart';
import 'package:quill_papyrus_ai/theme/gruvbox_theme.dart';
import 'package:quill_papyrus_ai/widgets/editor/code_editor_widget.dart';
import 'package:quill_papyrus_ai/widgets/editor/editor_line_gutter.dart';
import 'package:quill_papyrus_ai/widgets/editor/editor_pane.dart';
import 'package:quill_papyrus_ai/widgets/editor/live_document_editor.dart';

/// Computes the exact global Y baseline of logical line starting at [charOffset]
/// inside [renderEditable].
double _globalLineBaselineY(RenderEditable renderEditable, int charOffset) {
  final double scrollPixels =
      renderEditable.offset.hasPixels ? renderEditable.offset.pixels : 0.0;
  final Rect line0Rect =
      renderEditable.getLocalRectForCaret(const TextPosition(offset: 0));
  final double halfFirstLine = line0Rect.center.dy + scrollPixels;
  final double baselineDist =
      renderEditable.computeDistanceToActualBaseline(TextBaseline.alphabetic);

  final Rect caretRect =
      renderEditable.getLocalRectForCaret(TextPosition(offset: charOffset));
  final double localLineTop = caretRect.center.dy - halfFirstLine;
  final double localBaseline = localLineTop + baselineDist;
  return renderEditable.localToGlobal(Offset(0.0, localBaseline)).dy;
}

/// Finds the active [EditorLineGutterPainter] and its [RenderBox] in the tree.
({EditorLineGutterPainter painter, RenderBox box}) _findSingleGutter(
  WidgetTester tester,
) {
  final customPaints = tester.widgetList<CustomPaint>(find.byType(CustomPaint));
  for (final cp in customPaints) {
    if (cp.painter is EditorLineGutterPainter) {
      final element = find.byWidget(cp).evaluate().single;
      return (
        painter: cp.painter as EditorLineGutterPainter,
        box: element.renderObject! as RenderBox,
      );
    }
  }
  fail('Expected an EditorLineGutterPainter in the widget tree');
}

/// Finds the active [LiveDocumentGutterPainter] and its [RenderBox] in the tree.
({LiveDocumentGutterPainter painter, RenderBox box}) _findLiveDocGutter(
  WidgetTester tester,
) {
  final customPaints = tester.widgetList<CustomPaint>(find.byType(CustomPaint));
  for (final cp in customPaints) {
    if (cp.painter is LiveDocumentGutterPainter) {
      final element = find.byWidget(cp).evaluate().single;
      return (
        painter: cp.painter as LiveDocumentGutterPainter,
        box: element.renderObject! as RenderBox,
      );
    }
  }
  fail('Expected a LiveDocumentGutterPainter in the widget tree');
}

Future<WidgetRef> _pumpEditorPane(
  WidgetTester tester, {
  required String content,
  required EditorViewMode viewMode,
  Size surfaceSize = const Size(1200, 760),
  TargetPlatform platform = TargetPlatform.windows,
  EditorFontFamily font = EditorFontFamily.literaryProse,
  TextScaler textScaler = TextScaler.noScaling,
  bool isZenMode = false,
}) async {
  tester.view.physicalSize = surfaceSize;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  late WidgetRef capturedRef;
  final themeData = GruvboxTheme.buildTheme(GruvboxColors.activeTheme).copyWith(
    platform: platform,
  );

  await tester.pumpWidget(
    ProviderScope(
      child: MediaQuery(
        data: MediaQueryData(
          size: surfaceSize,
          textScaler: textScaler,
        ),
        child: MaterialApp(
          theme: themeData,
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
    ),
  );

  capturedRef.read(editorProvider.notifier).state = EditorState(
    tabs: [
      EditorTab(
        uri: 'memory://test_doc.md',
        fileName: 'test_doc.md',
        content: content,
        savedContent: content,
      ),
    ],
    activeTabIndex: 0,
    viewMode: viewMode,
  );
  capturedRef.read(layoutProvider.notifier).setEditorFont(font);
  if (isZenMode) {
    capturedRef.read(layoutProvider.notifier).toggleZenMode();
  }

  await tester.pumpAndSettle();
  return capturedRef;
}

void main() {
  group('EditorLineGutter pure layout contracts', () {
    test('computeLineStartOffsets handles empty, LF, CRLF, blank, and trailing newline', () {
      expect(computeLineStartOffsets(''), equals([0]));
      expect(computeLineStartOffsets('hello'), equals([0]));
      expect(computeLineStartOffsets('a\nb\nc'), equals([0, 2, 4]));
      expect(computeLineStartOffsets('a\r\nb\r\nc'), equals([0, 3, 6]));
      expect(computeLineStartOffsets('\n\n'), equals([0, 1, 2]));
      expect(computeLineStartOffsets('hello\n'), equals([0, 6]));
    });

    test('lineNumberAtOffset maps character offsets to exact 1-based source lines', () {
      const doc = '---\ntitle: Hello\n---\n# Heading\nBody';
      expect(lineNumberAtOffset(doc, 0), equals(1));
      expect(lineNumberAtOffset(doc, 4), equals(2));
      expect(lineNumberAtOffset(doc, doc.indexOf('# Heading')), equals(4));
      expect(lineNumberAtOffset(doc, doc.indexOf('Body')), equals(5));
    });

    test('computeGutterWidth preserves 42px minimum and expands for large line counts / scaling', () {
      final wSmall = EditorLineGutterLayout.computeGutterWidth(
        lineCount: 25,
        textScaler: TextScaler.noScaling,
      );
      final wLarge = EditorLineGutterLayout.computeGutterWidth(
        lineCount: 120000,
        textScaler: const TextScaler.linear(1.4),
      );
      expect(wSmall, equals(42.0));
      expect(wLarge, greaterThan(42.0));
    });
  });

  group('Editor line-number gutter alignment', () {
    final richSourceSample = '${List<String>.generate(35, (i) {
      if (i == 0) return '# Chapter One: **The Inked Folio**';
      if (i == 1) return '';
      if (i == 2) {
        return 'This is a **boldly emphasized** paragraph with `inline_code_identifier()` and *italicized literary prose* designed to wrap across multiple visual lines in narrow viewports so line numbers after it must stay locked.';
      }
      if (i == 3) return '> A quoted epigraph with **bold emphasis** and `code_snippet`.';
      if (i == 4) return '';
      return 'Line ${i + 1}: **Bold section** followed by `const value = ${i * 7};` and trailing prose text.';
    }).join('\n')}\n';

    testWidgets('Source View aligns every visible line baseline on Windows Desktop (VisualDensity.compact)', (tester) async {
      await _pumpEditorPane(
        tester,
        content: richSourceSample,
        viewMode: EditorViewMode.source,
        platform: TargetPlatform.windows,
      );

      final gutter = _findSingleGutter(tester);
      final textFieldEl = find.byType(TextField).evaluate().single;
      final renderEditable = findDescendantRenderEditable(textFieldEl.renderObject)!;

      expect(gutter.painter.lastPaintedLines, isNotEmpty);
      expect(gutter.painter.lastPaintedLines.first.lineNumber, equals(1));

      for (final p in gutter.painter.lastPaintedLines) {
        final actualGlobalBaseline = _globalLineBaselineY(renderEditable, p.lineStartOffset);
        final paintedGlobalBaseline = gutter.box.localToGlobal(Offset(0.0, p.numberBaselineY)).dy;
        expect(
          (paintedGlobalBaseline - actualGlobalBaseline).abs(),
          lessThanOrEqualTo(0.5),
          reason: 'Source View Windows line ${p.lineNumber}: '
              'painted=$paintedGlobalBaseline vs actual=$actualGlobalBaseline',
        );
      }
    });

    testWidgets('Source View aligns every visible line baseline on Android', (tester) async {
      await _pumpEditorPane(
        tester,
        content: richSourceSample,
        viewMode: EditorViewMode.source,
        platform: TargetPlatform.android,
      );

      final gutter = _findSingleGutter(tester);
      final textFieldEl = find.byType(TextField).evaluate().single;
      final renderEditable = findDescendantRenderEditable(textFieldEl.renderObject)!;

      expect(gutter.painter.lastPaintedLines, isNotEmpty);
      for (final p in gutter.painter.lastPaintedLines) {
        final actualGlobalBaseline = _globalLineBaselineY(renderEditable, p.lineStartOffset);
        final paintedGlobalBaseline = gutter.box.localToGlobal(Offset(0.0, p.numberBaselineY)).dy;
        expect(
          (paintedGlobalBaseline - actualGlobalBaseline).abs(),
          lessThanOrEqualTo(0.5),
          reason: 'Source View Android line ${p.lineNumber}',
        );
      }
    });

    testWidgets('Split View keeps exact alignment across heavily soft-wrapped bold and inline-code lines', (tester) async {
      await _pumpEditorPane(
        tester,
        content: richSourceSample,
        viewMode: EditorViewMode.split,
        surfaceSize: const Size(900, 720),
        platform: TargetPlatform.windows,
      );

      final gutter = _findSingleGutter(tester);
      final textFieldEl = find.descendant(
        of: find.byType(CodeEditorWidget),
        matching: find.byType(TextField),
      ).evaluate().single;
      final renderEditable = findDescendantRenderEditable(textFieldEl.renderObject)!;

      // Ensure line 3 actually wrapped (occupying more than 1 visual line)
      final yLine3 = _globalLineBaselineY(
        renderEditable,
        computeLineStartOffsets(richSourceSample)[2],
      );
      final yLine4 = _globalLineBaselineY(
        renderEditable,
        computeLineStartOffsets(richSourceSample)[3],
      );
      expect(yLine4 - yLine3, greaterThan(renderEditable.preferredLineHeight * 1.5));

      expect(gutter.painter.lastPaintedLines, isNotEmpty);
      for (final p in gutter.painter.lastPaintedLines) {
        final actualGlobalBaseline = _globalLineBaselineY(renderEditable, p.lineStartOffset);
        final paintedGlobalBaseline = gutter.box.localToGlobal(Offset(0.0, p.numberBaselineY)).dy;
        expect(
          (paintedGlobalBaseline - actualGlobalBaseline).abs(),
          lessThanOrEqualTo(0.5),
          reason: 'Split View line ${p.lineNumber}',
        );
      }
    });

    testWidgets('Standard Live View shows aligned line numbers across headings, checkboxes, bullets, quotes, HRs, and code', (tester) async {
      const liveDoc = '''# Heading One
## Heading Two

A paragraph with **bold**, *italic*, and `inline_code` that is long enough to wrap when rendered inside the editor viewport.

- [ ] Unchecked task item
- [x] Completed task item
- Bullet point item
> A literary blockquote
---
```dart
final x = 42;
```
Final line.''';

      await _pumpEditorPane(
        tester,
        content: liveDoc,
        viewMode: EditorViewMode.live,
        surfaceSize: const Size(820, 760),
        platform: TargetPlatform.windows,
      );

      final gutter = _findSingleGutter(tester);
      final textFieldEl = find.byType(TextField).evaluate().single;
      final renderEditable = findDescendantRenderEditable(textFieldEl.renderObject)!;

      expect(gutter.painter.lastPaintedLines.length, equals(14));
      for (final p in gutter.painter.lastPaintedLines) {
        final actualGlobalBaseline = _globalLineBaselineY(renderEditable, p.lineStartOffset);
        final paintedGlobalBaseline = gutter.box.localToGlobal(Offset(0.0, p.numberBaselineY)).dy;
        expect(
          (paintedGlobalBaseline - actualGlobalBaseline).abs(),
          lessThanOrEqualTo(0.5),
          reason: 'Standard Live View line ${p.lineNumber}',
        );
      }
    });

    testWidgets('Interleaved Live View (YAML frontmatter + standalone asset) aligns cards and text segments to exact source lines', (tester) async {
      const interleavedDoc = '''---
title: Field Notes
status: Draft
---
# Opening Scene
First paragraph below frontmatter.
![[missing_sketch.png]]
Paragraph after embedded asset.
Final line.''';

      await _pumpEditorPane(
        tester,
        content: interleavedDoc,
        viewMode: EditorViewMode.live,
        surfaceSize: const Size(1000, 800),
        platform: TargetPlatform.windows,
      );

      expect(find.byType(LiveDocumentEditor), findsOneWidget);
      final gutter = _findLiveDocGutter(tester);
      final painted = gutter.painter.lastPaintedLines;

      // Line 1 (frontmatter card), Lines 5 & 6 (first text segment),
      // Line 7 (standalone asset), Lines 8 & 9 (second text segment).
      expect(
        painted.map((p) => p.lineNumber).toList(),
        equals([1, 5, 6, 7, 8, 9]),
      );

      // Verify every text segment line matches its own RenderEditable baseline
      final textFieldElements = find.descendant(
        of: find.byType(LiveDocumentEditor),
        matching: find.byType(TextField),
      ).evaluate().toList();
      expect(textFieldElements.length, equals(2));

      final seg0Editable = findDescendantRenderEditable(textFieldElements[0].renderObject)!;
      final seg1Editable = findDescendantRenderEditable(textFieldElements[1].renderObject)!;

      for (final p in painted.where((l) => l.lineNumber == 5 || l.lineNumber == 6)) {
        final actual = _globalLineBaselineY(seg0Editable, p.lineStartOffset);
        final paintedY = gutter.box.localToGlobal(Offset(0.0, p.numberBaselineY)).dy;
        expect((paintedY - actual).abs(), lessThanOrEqualTo(0.5),
            reason: 'Interleaved Live View seg0 line ${p.lineNumber}');
      }

      for (final p in painted.where((l) => l.lineNumber == 8 || l.lineNumber == 9)) {
        final actual = _globalLineBaselineY(seg1Editable, p.lineStartOffset);
        final paintedY = gutter.box.localToGlobal(Offset(0.0, p.numberBaselineY)).dy;
        expect((paintedY - actual).abs(), lessThanOrEqualTo(0.5),
            reason: 'Interleaved Live View seg1 line ${p.lineNumber}');
      }

      // Adding a newline inside segment 0 shifts asset & segment 1 line numbers immediately
      final seg0Field = tester.widget<TextField>(
        find.byKey(const ValueKey('live_text_seg_0')),
      );
      seg0Field.controller!.text = '${seg0Field.controller!.text}\nInserted extra line';
      await tester.pumpAndSettle();

      final updatedGutter = _findLiveDocGutter(tester);
      expect(
        updatedGutter.painter.lastPaintedLines.map((p) => p.lineNumber).toList(),
        equals([1, 5, 6, 7, 8, 9, 10]),
      );
    });

    testWidgets('Scrolled viewport keeps visible line numbers aligned and skips off-screen lines', (tester) async {
      final longDoc = List<String>.generate(
        80,
        (i) => 'Line ${i + 1}: **Chapter paragraph** with `token_${i + 1}` and prose.',
      ).join('\n');

      await _pumpEditorPane(
        tester,
        content: longDoc,
        viewMode: EditorViewMode.source,
        surfaceSize: const Size(1000, 500),
      );

      final textField = tester.widget<TextField>(find.byType(TextField));
      textField.scrollController!.jumpTo(450.0);
      await tester.pumpAndSettle();

      final gutter = _findSingleGutter(tester);
      final textFieldEl = find.byType(TextField).evaluate().single;
      final renderEditable = findDescendantRenderEditable(textFieldEl.renderObject)!;

      expect(gutter.painter.lastPaintedLines, isNotEmpty);
      expect(gutter.painter.lastPaintedLines.first.lineNumber, greaterThan(10));
      expect(gutter.painter.lastPaintedLines.length, lessThan(40));

      for (final p in gutter.painter.lastPaintedLines) {
        final actualGlobalBaseline = _globalLineBaselineY(renderEditable, p.lineStartOffset);
        final paintedGlobalBaseline = gutter.box.localToGlobal(Offset(0.0, p.numberBaselineY)).dy;
        expect(
          (paintedGlobalBaseline - actualGlobalBaseline).abs(),
          lessThanOrEqualTo(0.5),
          reason: 'Scrolled line ${p.lineNumber}',
        );
      }
    });

    testWidgets('All 5 EditorFontFamily options and 1.25x TextScaler stay aligned', (tester) async {
      for (final font in EditorFontFamily.values) {
        await _pumpEditorPane(
          tester,
          content: richSourceSample,
          viewMode: EditorViewMode.source,
          font: font,
          textScaler: const TextScaler.linear(1.25),
        );

        final gutter = _findSingleGutter(tester);
        final textFieldEl = find.byType(TextField).evaluate().single;
        final renderEditable = findDescendantRenderEditable(textFieldEl.renderObject)!;

        expect(gutter.painter.lastPaintedLines, isNotEmpty);
        for (final p in gutter.painter.lastPaintedLines) {
          final actualGlobalBaseline = _globalLineBaselineY(renderEditable, p.lineStartOffset);
          final paintedGlobalBaseline = gutter.box.localToGlobal(Offset(0.0, p.numberBaselineY)).dy;
          expect(
            (paintedGlobalBaseline - actualGlobalBaseline).abs(),
            lessThanOrEqualTo(0.5),
            reason: 'Font ${font.id} at 1.25x scale line ${p.lineNumber}',
          );
        }
      }
    });

    testWidgets('Zen Mode hides line numbers cleanly', (tester) async {
      await _pumpEditorPane(
        tester,
        content: 'Line 1\nLine 2\nLine 3',
        viewMode: EditorViewMode.source,
        isZenMode: true,
      );

      final hasGutter = tester
          .widgetList<CustomPaint>(find.byType(CustomPaint))
          .any((cp) => cp.painter is EditorLineGutterPainter);
      expect(hasGutter, isFalse);
    });
  });
}
