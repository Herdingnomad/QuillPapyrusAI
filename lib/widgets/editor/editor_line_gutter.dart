import 'dart:math' as math;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:quill_papyrus_ai/theme/app_typography.dart';

/// Computes the UTF-16 start offset of every logical line (`1..N`) in [text].
///
/// Always returns at least `[0]` (an empty document has 1 logical line).
/// Handles LF (`\n`), CRLF (`\r\n`), consecutive empty lines (`\n\n`), and
/// trailing newlines (`foo\n`).
List<int> computeLineStartOffsets(String text) {
  final offsets = <int>[0];
  for (int i = 0; i < text.length; i++) {
    if (text.codeUnitAt(i) == 0x0A) {
      offsets.add(i + 1);
    }
  }
  return offsets;
}

/// Returns the 1-based logical line number containing [offset] inside [text].
int lineNumberAtOffset(String text, int offset) {
  final safeEnd = offset.clamp(0, text.length);
  int line = 1;
  for (int i = 0; i < safeEnd; i++) {
    if (text.codeUnitAt(i) == 0x0A) {
      line++;
    }
  }
  return line;
}

/// Walks the [RenderObject] subtree rooted at [root] to locate the single
/// descendant [RenderEditable] owned by a [TextField] / [EditableText].
RenderEditable? findDescendantRenderEditable(RenderObject? root) {
  if (root == null) return null;
  if (root is RenderEditable) return root;
  RenderEditable? found;
  void visitor(RenderObject child) {
    if (found != null) return;
    if (child is RenderEditable) {
      found = child;
      return;
    }
    child.visitChildren(visitor);
  }

  root.visitChildren(visitor);
  return found;
}

/// Computed vertical placement of a single line number inside the gutter's
/// local coordinate space.
@immutable
class EditorLinePlacement {
  final int lineNumber;
  final int lineStartOffset;
  final double lineTopY;
  final double lineBaselineY;
  final double numberTopY;
  final double numberBaselineY;

  const EditorLinePlacement({
    required this.lineNumber,
    required this.lineStartOffset,
    required this.lineTopY,
    required this.lineBaselineY,
    required this.numberTopY,
    required this.numberBaselineY,
  });
}

/// Shared layout and baseline alignment engine for editor line-number gutters
/// across Source View, Split View, Standard Live View, and Interleaved Live View.
class EditorLineGutterLayout {
  EditorLineGutterLayout._();

  static const double defaultMinWidth = 42.0;
  static const double defaultRightPadding = 6.0;
  static const double defaultLeftPadding = 8.0;
  // Matches Flutter RenderEditable's internal `_kCaretGap` (1.0px).
  static const double _caretGap = 1.0;

  static TextStyle numberStyle({
    required Color color,
    required bool isCurrent,
  }) {
    return AppTypography.tabularMetric(
      color,
      fontSize: 11.0,
      fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w500,
    ).copyWith(height: 1.0);
  }

  /// Measures a tight [TextPainter] for a single digit sample so the gutter
  /// knows the exact height and alphabetic baseline of its line numbers.
  static ({double height, double baseline}) measureNumberMetrics({
    required TextStyle style,
    required TextScaler textScaler,
  }) {
    final tp = TextPainter(
      text: TextSpan(text: '0', style: style),
      textDirection: TextDirection.ltr,
      textScaler: textScaler,
    )..layout();
    final baseline = tp.computeDistanceToActualBaseline(TextBaseline.alphabetic);
    return (height: tp.height, baseline: baseline);
  }

  /// Computes a gutter width that stays at least [minWidth] (`42.0px`) and
  /// expands cleanly for 4–5+ digit manuscripts or larger [textScaler] values.
  static double computeGutterWidth({
    required int lineCount,
    required TextScaler textScaler,
    double minWidth = defaultMinWidth,
    double leftPadding = defaultLeftPadding,
    double rightPadding = defaultRightPadding,
  }) {
    final safeCount = lineCount < 1 ? 1 : lineCount;
    final digits = safeCount.toString().length;
    final sample = '8' * digits;
    final painter = TextPainter(
      text: TextSpan(
        text: sample,
        style: numberStyle(color: Colors.black, isCurrent: true),
      ),
      textDirection: TextDirection.ltr,
      textScaler: textScaler,
    )..layout();
    final needed = painter.width + leftPadding + rightPadding;
    return math.max(minWidth, needed.ceilToDouble());
  }

  /// Resolves exact visible line placements directly from the live [RenderEditable]
  /// after Flutter's layout pass has completed.
  ///
  /// Uses binary search over [lineStartOffsets] (`O(log N)`) so only lines inside
  /// the visible viewport are queried and painted.
  static ({
    List<EditorLinePlacement> placements,
    double clipTop,
    double clipBottom,
  }) resolveFromRenderEditable({
    required RenderEditable renderEditable,
    required RenderBox gutterBox,
    required List<int> lineStartOffsets,
    required double numberHeight,
    required double numberBaseline,
    int startingLineNumber = 1,
    double? visibleTop,
    double? visibleBottom,
  }) {
    final Matrix4 transform = renderEditable.getTransformTo(gutterBox);
    final double editableTopInGutter =
        MatrixUtils.transformPoint(transform, Offset.zero).dy;
    final double editableBottomInGutter =
        editableTopInGutter + renderEditable.size.height;

    if (lineStartOffsets.isEmpty) {
      return (
        placements: const [],
        clipTop: editableTopInGutter,
        clipBottom: editableBottomInGutter,
      );
    }

    final double scrollPixels =
        renderEditable.offset.hasPixels ? renderEditable.offset.pixels : 0.0;
    final Rect line0Rect =
        renderEditable.getLocalRectForCaret(const TextPosition(offset: 0));
    // At offset 0, caretOffset.dy == 0, so caretRect.center.dy == fullHeight/2 - scrollPixels.
    final double halfFirstLine = line0Rect.center.dy + scrollPixels;
    final double fullFirstLine = halfFirstLine * 2.0;

    final double rawBaseline =
        renderEditable.computeDistanceToActualBaseline(TextBaseline.alphabetic);
    final bool hasValidBaseline = rawBaseline.isFinite &&
        rawBaseline > 0.0 &&
        (fullFirstLine <= 0.0 || rawBaseline <= fullFirstLine + 2.0);

    final double clipTop = visibleTop ?? editableTopInGutter;
    final double clipBottom = visibleBottom ?? editableBottomInGutter;
    final double buffer = math.max(fullFirstLine, 24.0);

    // Binary search for the first logical line that may intersect [clipTop - buffer, clipBottom + buffer].
    int low = 0;
    int high = lineStartOffsets.length - 1;
    int firstVisible = lineStartOffsets.length;
    while (low <= high) {
      final int mid = (low + high) >> 1;
      final Rect rect = renderEditable.getLocalRectForCaret(
        TextPosition(offset: lineStartOffsets[mid]),
      );
      final double bottomInGutter = editableTopInGutter + rect.bottom;
      if (bottomInGutter >= clipTop - buffer) {
        firstVisible = mid;
        high = mid - 1;
      } else {
        low = mid + 1;
      }
    }

    final placements = <EditorLinePlacement>[];
    for (int i = firstVisible; i < lineStartOffsets.length; i++) {
      final int startOffset = lineStartOffsets[i];
      final Rect caretRect = renderEditable.getLocalRectForCaret(
        TextPosition(offset: startOffset),
      );
      final double lineTopY =
          editableTopInGutter + caretRect.center.dy - halfFirstLine;
      if (lineTopY > clipBottom + buffer) {
        break;
      }

      final double lineBaselineY = hasValidBaseline
          ? (lineTopY + rawBaseline)
          : (editableTopInGutter + caretRect.center.dy);
      final double numberTopY = hasValidBaseline
          ? (lineBaselineY - numberBaseline)
          : (editableTopInGutter + caretRect.center.dy - (numberHeight / 2.0));
      final double numberBaselineY = numberTopY + numberBaseline;

      placements.add(EditorLinePlacement(
        lineNumber: startingLineNumber + i,
        lineStartOffset: startOffset,
        lineTopY: lineTopY,
        lineBaselineY: lineBaselineY,
        numberTopY: numberTopY,
        numberBaselineY: numberBaselineY,
      ));
    }

    return (
      placements: placements,
      clipTop: editableTopInGutter,
      clipBottom: editableBottomInGutter,
    );
  }

  /// Exact-parity fallback resolver used only if [RenderEditable] is not yet
  /// attached (e.g., isolated painter unit tests).
  static List<EditorLinePlacement> resolveFallback({
    required String text,
    required List<int> lineStartOffsets,
    required TextStyle editorTextStyle,
    required TextScaler textScaler,
    required double editorWidth,
    required double scrollOffset,
    required double viewportHeight,
    required double numberHeight,
    required double numberBaseline,
    double cursorWidth = 1.75,
    int startingLineNumber = 1,
  }) {
    if (lineStartOffsets.isEmpty) return const [];
    final double availableWidth =
        math.max(1.0, editorWidth - (_caretGap + cursorWidth));
    final strut = StrutStyle.fromTextStyle(editorTextStyle, forceStrutHeight: true);

    final fullPainter = TextPainter(
      text: TextSpan(text: text.isEmpty ? ' ' : text, style: editorTextStyle),
      textDirection: TextDirection.ltr,
      textScaler: textScaler,
      strutStyle: strut,
    )..layout(maxWidth: availableWidth);

    final double editorBaseline =
        fullPainter.computeDistanceToActualBaseline(TextBaseline.alphabetic);
    final bool hasValidBaseline = editorBaseline.isFinite && editorBaseline > 0.0;
    final double fallbackLineHeight = fullPainter.preferredLineHeight;
    final double buffer = math.max(fallbackLineHeight, 24.0);

    final placements = <EditorLinePlacement>[];
    for (int i = 0; i < lineStartOffsets.length; i++) {
      final int startOffset = lineStartOffsets[i];
      final double lineTopY = text.isEmpty
          ? -scrollOffset
          : fullPainter
                  .getOffsetForCaret(
                    TextPosition(offset: startOffset),
                    Rect.fromLTWH(0, 0, cursorWidth, fallbackLineHeight),
                  )
                  .dy -
              scrollOffset;

      if (lineTopY + fallbackLineHeight < -buffer) continue;
      if (lineTopY > viewportHeight + buffer) break;

      final double lineBaselineY = hasValidBaseline
          ? (lineTopY + editorBaseline)
          : (lineTopY + fallbackLineHeight / 2.0);
      final double numberTopY = hasValidBaseline
          ? (lineBaselineY - numberBaseline)
          : (lineTopY + (fallbackLineHeight - numberHeight) / 2.0);

      placements.add(EditorLinePlacement(
        lineNumber: startingLineNumber + i,
        lineStartOffset: startOffset,
        lineTopY: lineTopY,
        lineBaselineY: lineBaselineY,
        numberTopY: numberTopY,
        numberBaselineY: numberTopY + numberBaseline,
      ));
    }
    return placements;
  }
}

/// Custom painter for single-[TextField] editor modes (Source View, Split View,
/// and Standard Live View).
class EditorLineGutterPainter extends CustomPainter {
  final GlobalKey textFieldKey;
  final GlobalKey gutterKey;
  final String text;
  final List<int> lineStartOffsets;
  final int currentLine;
  final double scrollOffset;
  final double editorWidth;
  final double viewportHeight;
  final TextStyle editorTextStyle;
  final TextScaler textScaler;
  final Color normalColor;
  final Color activeColor;
  final int overlaySignature;

  @visibleForTesting
  List<EditorLinePlacement> lastPaintedLines = const [];

  EditorLineGutterPainter({
    required this.textFieldKey,
    required this.gutterKey,
    required this.text,
    required this.lineStartOffsets,
    required this.currentLine,
    required this.scrollOffset,
    required this.editorWidth,
    required this.viewportHeight,
    required this.editorTextStyle,
    required this.textScaler,
    required this.normalColor,
    required this.activeColor,
    this.overlaySignature = 0,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final normalStyle = EditorLineGutterLayout.numberStyle(
      color: normalColor,
      isCurrent: false,
    );
    final activeStyle = EditorLineGutterLayout.numberStyle(
      color: activeColor,
      isCurrent: true,
    );
    final numMetrics = EditorLineGutterLayout.measureNumberMetrics(
      style: normalStyle,
      textScaler: textScaler,
    );

    final RenderEditable? renderEditable = findDescendantRenderEditable(
      textFieldKey.currentContext?.findRenderObject(),
    );
    final RenderObject? gutterRender = gutterKey.currentContext?.findRenderObject();
    final RenderBox? gutterBox = gutterRender is RenderBox ? gutterRender : null;

    final bool canUseLiveEditable = renderEditable != null &&
        renderEditable.attached &&
        renderEditable.hasSize &&
        !renderEditable.debugNeedsLayout &&
        gutterBox != null &&
        gutterBox.attached &&
        gutterBox.hasSize;

    final List<EditorLinePlacement> placements;
    double clipTop = 0.0;
    double clipBottom = size.height;

    if (canUseLiveEditable) {
      final resolved = EditorLineGutterLayout.resolveFromRenderEditable(
        renderEditable: renderEditable,
        gutterBox: gutterBox,
        lineStartOffsets: lineStartOffsets,
        numberHeight: numMetrics.height,
        numberBaseline: numMetrics.baseline,
      );
      placements = resolved.placements;
      clipTop = resolved.clipTop;
      clipBottom = resolved.clipBottom;
    } else {
      placements = EditorLineGutterLayout.resolveFallback(
        text: text,
        lineStartOffsets: lineStartOffsets,
        editorTextStyle: editorTextStyle,
        textScaler: textScaler,
        editorWidth: editorWidth,
        scrollOffset: scrollOffset,
        viewportHeight: size.height,
        numberHeight: numMetrics.height,
        numberBaseline: numMetrics.baseline,
      );
    }

    lastPaintedLines = placements;

    canvas.save();
    canvas.clipRect(Rect.fromLTRB(0.0, clipTop, size.width, clipBottom));

    const double rightPad = EditorLineGutterLayout.defaultRightPadding;
    final double maxNumWidth = math.max(1.0, size.width - rightPad);

    for (final placement in placements) {
      final bool isCurrent = placement.lineNumber == currentLine;
      final numPainter = TextPainter(
        text: TextSpan(
          text: placement.lineNumber.toString(),
          style: isCurrent ? activeStyle : normalStyle,
        ),
        textDirection: TextDirection.ltr,
        textAlign: TextAlign.right,
        textScaler: textScaler,
      )..layout(maxWidth: maxNumWidth);

      numPainter.paint(
        canvas,
        Offset(size.width - rightPad - numPainter.width, placement.numberTopY),
      );
    }

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant EditorLineGutterPainter oldDelegate) {
    return oldDelegate.text != text ||
        oldDelegate.currentLine != currentLine ||
        oldDelegate.scrollOffset != scrollOffset ||
        oldDelegate.editorWidth != editorWidth ||
        oldDelegate.viewportHeight != viewportHeight ||
        oldDelegate.editorTextStyle != editorTextStyle ||
        oldDelegate.textScaler != textScaler ||
        oldDelegate.normalColor != normalColor ||
        oldDelegate.activeColor != activeColor ||
        oldDelegate.overlaySignature != overlaySignature;
  }
}

/// Describes a single block inside [LiveDocumentEditor] that contributes one or
/// more line numbers to [LiveDocumentGutterPainter].
@immutable
class LiveGutterBlockEntry {
  final GlobalKey targetKey;
  final int startLine;
  final int endLine;
  final bool isTextSegment;
  final String text;
  final double cardTopInset;

  const LiveGutterBlockEntry.textSegment({
    required this.targetKey,
    required this.startLine,
    required this.text,
  })  : endLine = startLine,
        isTextSegment = true,
        cardTopInset = 0.0;

  const LiveGutterBlockEntry.card({
    required this.targetKey,
    required this.startLine,
    required this.endLine,
    this.cardTopInset = 10.0,
  })  : isTextSegment = false,
        text = '';
}

/// Custom painter for Interleaved Live View ([LiveDocumentEditor]), aligning
/// line numbers directly against each text segment's [RenderEditable] and each
/// frontmatter / standalone asset card's [RenderBox].
class LiveDocumentGutterPainter extends CustomPainter {
  final GlobalKey gutterKey;
  final List<LiveGutterBlockEntry> entries;
  final int currentLine;
  final TextScaler textScaler;
  final Color normalColor;
  final Color activeColor;
  final int revision;

  @visibleForTesting
  List<EditorLinePlacement> lastPaintedLines = const [];

  LiveDocumentGutterPainter({
    required this.gutterKey,
    required this.entries,
    required this.currentLine,
    required this.textScaler,
    required this.normalColor,
    required this.activeColor,
    required this.revision,
    super.repaint,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final RenderObject? gutterRender = gutterKey.currentContext?.findRenderObject();
    final RenderBox? gutterBox = gutterRender is RenderBox ? gutterRender : null;
    if (gutterBox == null || !gutterBox.attached || !gutterBox.hasSize) {
      lastPaintedLines = const [];
      return;
    }

    final normalStyle = EditorLineGutterLayout.numberStyle(
      color: normalColor,
      isCurrent: false,
    );
    final activeStyle = EditorLineGutterLayout.numberStyle(
      color: activeColor,
      isCurrent: true,
    );
    final numMetrics = EditorLineGutterLayout.measureNumberMetrics(
      style: normalStyle,
      textScaler: textScaler,
    );

    const double rightPad = EditorLineGutterLayout.defaultRightPadding;
    final double maxNumWidth = math.max(1.0, size.width - rightPad);
    final placements = <EditorLinePlacement>[];

    for (final entry in entries) {
      final RenderObject? targetRender =
          entry.targetKey.currentContext?.findRenderObject();
      if (targetRender == null || !targetRender.attached) continue;

      if (entry.isTextSegment) {
        final RenderEditable? renderEditable =
            findDescendantRenderEditable(targetRender);
        if (renderEditable == null ||
            !renderEditable.attached ||
            !renderEditable.hasSize ||
            renderEditable.debugNeedsLayout) {
          continue;
        }
        final lineStarts = computeLineStartOffsets(entry.text);
        final resolved = EditorLineGutterLayout.resolveFromRenderEditable(
          renderEditable: renderEditable,
          gutterBox: gutterBox,
          lineStartOffsets: lineStarts,
          numberHeight: numMetrics.height,
          numberBaseline: numMetrics.baseline,
          startingLineNumber: entry.startLine,
        );
        for (final placement in resolved.placements) {
          placements.add(placement);
          final bool isCurrent = placement.lineNumber == currentLine;
          final numPainter = TextPainter(
            text: TextSpan(
              text: placement.lineNumber.toString(),
              style: isCurrent ? activeStyle : normalStyle,
            ),
            textDirection: TextDirection.ltr,
            textAlign: TextAlign.right,
            textScaler: textScaler,
          )..layout(maxWidth: maxNumWidth);
          numPainter.paint(
            canvas,
            Offset(size.width - rightPad - numPainter.width, placement.numberTopY),
          );
        }
      } else {
        if (targetRender is! RenderBox || !targetRender.hasSize) continue;
        final Matrix4 transform = targetRender.getTransformTo(gutterBox);
        final double topInGutter =
            MatrixUtils.transformPoint(transform, Offset.zero).dy;
        final double numberTopY = topInGutter + entry.cardTopInset;
        final double numberBaselineY = numberTopY + numMetrics.baseline;
        final placement = EditorLinePlacement(
          lineNumber: entry.startLine,
          lineStartOffset: 0,
          lineTopY: topInGutter,
          lineBaselineY: numberBaselineY,
          numberTopY: numberTopY,
          numberBaselineY: numberBaselineY,
        );
        placements.add(placement);

        final bool isCurrent =
            currentLine >= entry.startLine && currentLine <= entry.endLine;
        final numPainter = TextPainter(
          text: TextSpan(
            text: entry.startLine.toString(),
            style: isCurrent ? activeStyle : normalStyle,
          ),
          textDirection: TextDirection.ltr,
          textAlign: TextAlign.right,
          textScaler: textScaler,
        )..layout(maxWidth: maxNumWidth);
        numPainter.paint(
          canvas,
          Offset(size.width - rightPad - numPainter.width, numberTopY),
        );
      }
    }

    lastPaintedLines = placements;
  }

  @override
  bool shouldRepaint(covariant LiveDocumentGutterPainter oldDelegate) {
    return oldDelegate.revision != revision ||
        oldDelegate.currentLine != currentLine ||
        oldDelegate.textScaler != textScaler ||
        oldDelegate.normalColor != normalColor ||
        oldDelegate.activeColor != activeColor ||
        oldDelegate.entries.length != entries.length;
  }
}
