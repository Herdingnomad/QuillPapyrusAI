import 'package:material_ui/material_ui.dart';
import 'package:quill_papyrus_ai/models/search_models.dart';
import 'package:quill_papyrus_ai/services/grammar_service.dart';
import 'package:quill_papyrus_ai/theme/app_typography.dart';
import 'package:quill_papyrus_ai/theme/gruvbox_theme.dart';

class _StyleSpan {
  final int start;
  final int end;
  final TextStyle style;
  final bool isHiddenSyntax;
  final WidgetSpan? widgetSpan;

  const _StyleSpan(
    this.start,
    this.end,
    this.style, {
    this.isHiddenSyntax = false,
    this.widgetSpan,
  });
}

class _GrammarInterval {
  final int start;
  final int end;
  final GrammarIssue issue;
  const _GrammarInterval(this.start, this.end, this.issue);
}

class _HighlightInterval {
  final int start;
  final int end;
  final Color color;
  const _HighlightInterval(this.start, this.end, this.color);
}

class _SearchMatchInterval {
  final int start;
  final int end;
  final bool isCurrent;
  const _SearchMatchInterval(this.start, this.end, this.isCurrent);
}

/// TextEditingController supporting both Obsidian-style **Live Preview**
/// (rendered markdown edited directly with cursor-aware syntax hiding)
/// and classic **Source** syntax-highlighted markdown editing.
///
/// Guarantees that the returned [TextSpan] preserves the exact UTF-16 character
/// sequence of [text] (`span.toPlainText() == text`) so native cursor, selection,
/// IME composition, undo/redo, Find & Replace, and grammar highlights remain exact.
class MarkdownTextEditingController extends TextEditingController {
  bool isLivePreview;
  EditorFontFamily editorFont;
  List<GrammarIssue> grammarIssues = [];
  List<SearchMatch> searchMatches = [];
  int currentSearchMatchIndex = -1;
  TextRange? activeHighlightRange;
  Color? activeHighlightColor;

  MarkdownTextEditingController({
    super.text,
    this.isLivePreview = true,
    this.editorFont = EditorFontFamily.literaryProse,
  });

  void setLivePreview(bool live) {
    if (isLivePreview != live) {
      isLivePreview = live;
      notifyListeners();
    }
  }

  void setEditorFont(EditorFontFamily font) {
    if (editorFont != font) {
      editorFont = font;
      notifyListeners();
    }
  }

  void updateActiveHighlight(TextRange? range, Color? color) {
    activeHighlightRange = range;
    activeHighlightColor = color;
    notifyListeners();
  }

  void updateSearchMatches({
    required List<SearchMatch> matches,
    required int currentIndex,
  }) {
    searchMatches = matches;
    currentSearchMatchIndex = currentIndex;
    notifyListeners();
  }

  /// Toggles a Markdown task checkbox (`- [ ] ` <-> `- [x] `) in place at [checkboxCharOffset].
  void toggleCheckboxAt(int checkboxCharOffset, bool currentlyChecked) {
    final current = text;
    if (checkboxCharOffset < 0 || checkboxCharOffset >= current.length) return;
    final replacement = currentlyChecked ? ' ' : 'x';
    final nextText = current.replaceRange(
      checkboxCharOffset,
      checkboxCharOffset + 1,
      replacement,
    );
    value = value.copyWith(
      text: nextText,
      composing: TextRange.empty,
    );
  }

  static const TextStyle _hiddenSyntaxStyle = TextStyle(
    fontSize: 0.01,
    color: Colors.transparent,
    letterSpacing: 0.0,
    decoration: TextDecoration.none,
  );

  // Source-mode quick syntax regex
  static final RegExp _sourceMarkdownRegex = RegExp(
    r'(^#{1,6}\s+.*$|\*\*.*?\*\*|\*.*?\*|`.*?`|\[\[.*?\]\]|^>.*$|^\s*-\s+.*$|\[.*?\]\(.*?\)|^-{3,}$)',
    multiLine: true,
  );

  // Line-level block patterns for Live Preview
  static final RegExp _headingRegex = RegExp(r'^(#{1,6})(\s+)(.*)$');
  static final RegExp _blockquoteRegex = RegExp(r'^(\s*(?:>\s*)+)(.*)$');
  static final RegExp _taskListRegex = RegExp(r'^(\s*)([-*+]\s+\[([ xX])\]\s+)(.*)$');
  static final RegExp _unorderedListRegex = RegExp(r'^(\s*)([-*+]\s+)(.*)$');
  static final RegExp _orderedListRegex = RegExp(r'^(\s*)(\d+\.\s+)(.*)$');
  static final RegExp _hrRegex = RegExp(r'^\s*(?:---+|\*\*\*+|___+)\s*$');
  static final RegExp _fenceRegex = RegExp(r'^\s*(?:```|~~~)');

  // Inline markdown pattern for Live Preview (ordered from highest precedence)
  static final RegExp _inlineRegex = RegExp(
    r'(`[^`\n]+`)' // 1: inline code
    r'|(!\[([^\]]*)\]\(([^)\n]+)\))' // 2: image ![alt](url), 3: alt, 4: url
    r'|(\[([^\]]+)\]\(([^)\n]+)\))' // 5: link [label](url), 6: label, 7: url
    r'|(!\[\[([^\]\n]+)\]\])' // 8: media wikilink ![[media]], 9: media
    r'|(\[\[([^\]\n|]+)(?:\|([^\]\n]+))?\]\])' // 10: wikilink, 11: target, 12: alias
    r'|(\*\*\*([^*\n]+)\*\*\*)' // 13: bold+italic, 14: inner
    r'|(\*\*([^*\n]+)\*\*)' // 15: bold **, 16: inner
    r'|(__(?!\s)([^_\n]+?)(?<!\s)__)' // 17: bold __, 18: inner
    r'|(\*(?!\s)([^*\n]+?)(?<!\s)\*)' // 19: italic *, 20: inner
    r'|((?<![A-Za-z0-9_])_(?!\s)([^_\n]+?)(?<!\s)_(?![A-Za-z0-9_]))' // 21: italic _, 22: inner
    r'|(~~([^~\n]+)~~)', // 23: strikethrough, 24: inner
  );

  bool _rangeIntersectsCursorOrFocus(int start, int end) {
    final sel = selection;
    if (sel.isValid && sel.start >= 0 && sel.end >= 0) {
      if (sel.end >= start && sel.start <= end) {
        return true;
      }
    }
    if (currentSearchMatchIndex >= 0 && currentSearchMatchIndex < searchMatches.length) {
      final m = searchMatches[currentSearchMatchIndex];
      if (m.endOffset >= start && m.startOffset <= end) {
        return true;
      }
    }
    if (activeHighlightRange != null && activeHighlightRange!.isValid) {
      final r = activeHighlightRange!;
      if (r.end >= start && r.start <= end) {
        return true;
      }
    }
    return false;
  }

  TextStyle _headingStyle(int level, TextStyle baseStyle) {
    final bool useBookHeadings =
        editorFont == EditorFontFamily.literaryProse || !editorFont.isMonospace;

    final double size;
    final Color color;
    switch (level) {
      case 1:
        size = 26.0;
        color = GruvboxColors.fg0;
        break;
      case 2:
        size = 20.5;
        color = GruvboxColors.fg0;
        break;
      case 3:
        size = 17.0;
        color = GruvboxColors.fg;
        break;
      case 4:
        size = 15.0;
        color = GruvboxColors.fg2;
        break;
      case 5:
        size = 14.0;
        color = GruvboxColors.fg2;
        break;
      default:
        size = 13.5;
        color = GruvboxColors.fgMuted;
        break;
    }

    if (useBookHeadings) {
      return TextStyle(
        fontFamily: AppTypography.serifFamily,
        fontFamilyFallback: const ['Georgia', 'serif'],
        color: color,
        fontSize: size,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.35,
        height: 1.3,
      );
    }
    return editorFont.editorStyle(
      color: color,
      fontSizeOverride: size * 0.92,
      heightOverride: 1.32,
      fontWeight: FontWeight.w600,
    );
  }

  TextStyle _syntaxRevealStyle(TextStyle baseStyle) {
    return baseStyle.copyWith(
      color: GruvboxColors.fgMuted.withValues(alpha: 0.55),
      fontWeight: FontWeight.w400,
      fontStyle: FontStyle.normal,
      decoration: TextDecoration.none,
    );
  }

  List<_StyleSpan> _buildLiveStyleSpans(String currentText, TextStyle baseStyle) {
    final List<_StyleSpan> spans = [];

    // 1. Detect YAML frontmatter range at the very start of the document
    int frontMatterEndLine = -1;
    final List<({int start, int end, String text})> lines = [];
    int offset = 0;
    while (offset <= currentText.length) {
      final nl = currentText.indexOf('\n', offset);
      if (nl == -1) {
        lines.add((start: offset, end: currentText.length, text: currentText.substring(offset)));
        break;
      } else {
        lines.add((start: offset, end: nl, text: currentText.substring(offset, nl)));
        offset = nl + 1;
      }
    }

    if (lines.length >= 3 && lines[0].text.trim() == '---') {
      for (int i = 1; i < lines.length; i++) {
        if (lines[i].text.trim() == '---') {
          frontMatterEndLine = i;
          break;
        }
      }
    }

    final bool cursorInFrontMatter = frontMatterEndLine >= 0 &&
        _rangeIntersectsCursorOrFocus(lines[0].start, lines[frontMatterEndLine].end);

    bool inFencedCodeBlock = false;

    for (int i = 0; i < lines.length; i++) {
      final line = lines[i];
      final lineText = line.text;
      final lineStart = line.start;
      final lineEnd = line.end;

      if (lineText.isEmpty) continue;

      final bool isActiveLine = _rangeIntersectsCursorOrFocus(lineStart, lineEnd);

      // YAML Frontmatter lines
      if (frontMatterEndLine >= 0 && i <= frontMatterEndLine) {
        final fmStyle = AppTypography.codeMono(
          cursorInFrontMatter
              ? GruvboxColors.fg2
              : GruvboxColors.fgMuted.withValues(alpha: 0.65),
          fontSize: cursorInFrontMatter ? 12.5 : 11.5,
          backgroundColor: GruvboxColors.bgHard.withValues(alpha: 0.45),
          height: 1.5,
        );
        if (lineText.trim() == '---') {
          spans.add(_StyleSpan(
            lineStart,
            lineEnd,
            fmStyle.copyWith(color: GruvboxColors.fgMuted.withValues(alpha: 0.55)),
          ));
        } else {
          final colonIdx = lineText.indexOf(':');
          if (colonIdx > 0) {
            spans.add(_StyleSpan(
              lineStart,
              lineStart + colonIdx + 1,
              fmStyle.copyWith(
                color: cursorInFrontMatter
                    ? GruvboxColors.accent
                    : GruvboxColors.accent.withValues(alpha: 0.65),
                fontWeight: FontWeight.w600,
              ),
            ));
            if (colonIdx + 1 < lineText.length) {
              spans.add(_StyleSpan(lineStart + colonIdx + 1, lineEnd, fmStyle));
            }
          } else {
            spans.add(_StyleSpan(lineStart, lineEnd, fmStyle));
          }
        }
        continue;
      }

      // Fenced Code Blocks (``` or ~~~)
      if (_fenceRegex.hasMatch(lineText)) {
        inFencedCodeBlock = !inFencedCodeBlock;
        final fenceStyle = AppTypography.codeMono(
          isActiveLine
              ? GruvboxColors.fgMuted
              : GruvboxColors.fgMuted.withValues(alpha: 0.4),
          fontSize: isActiveLine ? 12.5 : 10.5,
          backgroundColor: GruvboxColors.bgHard.withValues(alpha: 0.55),
          height: 1.4,
        );
        spans.add(_StyleSpan(lineStart, lineEnd, fenceStyle));
        continue;
      }

      if (inFencedCodeBlock) {
        spans.add(_StyleSpan(
          lineStart,
          lineEnd,
          AppTypography.codeMono(
            GruvboxColors.fg,
            fontSize: (baseStyle.fontSize ?? 15.0) * 0.85,
            backgroundColor: GruvboxColors.bgHard.withValues(alpha: 0.72),
            height: 1.55,
          ),
        ));
        continue;
      }

      // Horizontal Rules (---, ***, ___)
      if (_hrRegex.hasMatch(lineText)) {
        if (isActiveLine) {
          spans.add(_StyleSpan(lineStart, lineEnd, _syntaxRevealStyle(baseStyle)));
        } else {
          // 1-char WidgetSpan divider + hidden remaining chars preserves exact UTF-16 length
          spans.add(_StyleSpan(
            lineStart,
            lineStart + 1,
            baseStyle,
            widgetSpan: WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: Container(
                height: 1.25,
                width: 240,
                margin: const EdgeInsets.symmetric(vertical: 8.0),
                decoration: BoxDecoration(
                  color: GruvboxColors.subtleDivider,
                  borderRadius: BorderRadius.circular(1),
                ),
              ),
            ),
          ));
          if (lineStart + 1 < lineEnd) {
            spans.add(_StyleSpan(
              lineStart + 1,
              lineEnd,
              _hiddenSyntaxStyle,
              isHiddenSyntax: true,
            ));
          }
        }
        continue;
      }

      // Headings (# through ######)
      final headingMatch = _headingRegex.firstMatch(lineText);
      if (headingMatch != null) {
        final hashes = headingMatch.group(1)!;
        final spaces = headingMatch.group(2)!;
        final content = headingMatch.group(3)!;
        final prefixLen = hashes.length + spaces.length;
        final hStyle = _headingStyle(hashes.length, baseStyle);

        final hidePrefix = !isActiveLine && content.trim().isNotEmpty;
        spans.add(_StyleSpan(
          lineStart,
          lineStart + prefixLen,
          hidePrefix ? _hiddenSyntaxStyle : _syntaxRevealStyle(hStyle),
          isHiddenSyntax: hidePrefix,
        ));
        if (prefixLen < lineText.length) {
          _addInlineSpans(
            spans: spans,
            lineText: lineText,
            lineStart: lineStart,
            contentStartInLine: prefixLen,
            baseStyle: hStyle,
          );
        }
        continue;
      }

      // Blockquotes (> )
      final quoteMatch = _blockquoteRegex.firstMatch(lineText);
      if (quoteMatch != null) {
        final prefix = quoteMatch.group(1)!;
        final content = quoteMatch.group(2)!;
        final prefixEnd = lineStart + prefix.length;
        final quoteStyle = baseStyle.copyWith(
          color: GruvboxColors.fg2,
          fontStyle: FontStyle.italic,
          backgroundColor: GruvboxColors.bg1.withValues(alpha: 0.45),
        );

        final bool cursorInPrefix = _rangeIntersectsCursorOrFocus(lineStart, prefixEnd);
        final bool renderLiveBar = !cursorInPrefix && content.trim().isNotEmpty;
        if (renderLiveBar) {
          final quoteDepth = '>'.allMatches(prefix).length.clamp(1, 4);
          spans.add(_StyleSpan(
            lineStart,
            lineStart + 1,
            quoteStyle,
            widgetSpan: WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: Padding(
                padding: const EdgeInsets.only(right: 10.0),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (int d = 0; d < quoteDepth; d++)
                      Container(
                        width: 2.5,
                        height: (baseStyle.fontSize ?? 15.5) * 1.25,
                        margin: EdgeInsets.only(right: d < quoteDepth - 1 ? 4.0 : 0.0),
                        decoration: BoxDecoration(
                          color: GruvboxColors.accent,
                          borderRadius: BorderRadius.circular(1.5),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ));
          if (lineStart + 1 < prefixEnd) {
            spans.add(_StyleSpan(
              lineStart + 1,
              prefixEnd,
              _hiddenSyntaxStyle,
              isHiddenSyntax: true,
            ));
          }
        } else {
          spans.add(_StyleSpan(
            lineStart,
            prefixEnd,
            baseStyle.copyWith(
              color: GruvboxColors.accent,
              fontWeight: FontWeight.w700,
              backgroundColor: GruvboxColors.bg1.withValues(alpha: 0.45),
            ),
          ));
        }

        if (prefix.length < lineText.length) {
          _addInlineSpans(
            spans: spans,
            lineText: lineText,
            lineStart: lineStart,
            contentStartInLine: prefix.length,
            baseStyle: quoteStyle,
          );
        }
        continue;
      }

      // Task Lists (- [ ] / - [x]) with interactive clickable checkbox
      final taskMatch = _taskListRegex.firstMatch(lineText);
      if (taskMatch != null) {
        final indent = taskMatch.group(1)!;
        final marker = taskMatch.group(2)!;
        final stateChar = taskMatch.group(3)!;
        final isChecked = stateChar.toLowerCase() == 'x';
        final prefixLen = indent.length + marker.length;
        final markerStart = lineStart + indent.length;
        final prefixEnd = lineStart + prefixLen;
        final checkboxCharOffset = markerStart + marker.indexOf('[') + 1;

        final bool cursorInPrefix = _rangeIntersectsCursorOrFocus(lineStart, prefixEnd);

        if (indent.isNotEmpty) {
          spans.add(_StyleSpan(lineStart, markerStart, baseStyle));
        }

        if (!cursorInPrefix) {
          spans.add(_StyleSpan(
            markerStart,
            markerStart + 1,
            baseStyle,
            widgetSpan: WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => toggleCheckboxAt(checkboxCharOffset, isChecked),
                child: Padding(
                  padding: const EdgeInsets.only(right: 8.0, top: 1.0, bottom: 1.0),
                  child: Container(
                    width: 16.5,
                    height: 16.5,
                    decoration: BoxDecoration(
                      color: isChecked
                          ? GruvboxColors.accent.withValues(alpha: 0.9)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(4.0),
                      border: Border.all(
                        color: isChecked ? GruvboxColors.accent : GruvboxColors.fgMuted,
                        width: 1.5,
                      ),
                    ),
                    alignment: Alignment.center,
                    child: isChecked
                        ? Icon(
                            Icons.check_rounded,
                            size: 12.5,
                            color: GruvboxColors.bgHard,
                          )
                        : null,
                  ),
                ),
              ),
            ),
          ));
          if (markerStart + 1 < prefixEnd) {
            spans.add(_StyleSpan(
              markerStart + 1,
              prefixEnd,
              _hiddenSyntaxStyle,
              isHiddenSyntax: true,
            ));
          }
        } else {
          spans.add(_StyleSpan(
            markerStart,
            prefixEnd,
            AppTypography.codeMono(
              isChecked ? GruvboxColors.green : GruvboxColors.accent,
              fontSize: (baseStyle.fontSize ?? 15.0) * 0.85,
              fontWeight: FontWeight.w700,
              height: baseStyle.height ?? 1.65,
            ),
          ));
        }

        final taskBodyStyle = isChecked
            ? baseStyle.copyWith(
                color: GruvboxColors.fgMuted,
                decoration: TextDecoration.lineThrough,
                decorationColor: GruvboxColors.fgMuted,
              )
            : baseStyle;

        if (prefixLen < lineText.length) {
          _addInlineSpans(
            spans: spans,
            lineText: lineText,
            lineStart: lineStart,
            contentStartInLine: prefixLen,
            baseStyle: taskBodyStyle,
          );
        }
        continue;
      }

      // Unordered Lists (-, *, +) with rendered bullet dots by nesting depth
      final ulMatch = _unorderedListRegex.firstMatch(lineText);
      if (ulMatch != null) {
        final indent = ulMatch.group(1)!;
        final marker = ulMatch.group(2)!;
        final prefixLen = indent.length + marker.length;
        final markerStart = lineStart + indent.length;
        final prefixEnd = lineStart + prefixLen;
        final depth = indent.replaceAll('\t', '  ').length ~/ 2;

        final bool cursorInPrefix = _rangeIntersectsCursorOrFocus(lineStart, prefixEnd);

        if (indent.isNotEmpty) {
          spans.add(_StyleSpan(lineStart, markerStart, baseStyle));
        }

        if (!cursorInPrefix) {
          spans.add(_StyleSpan(
            markerStart,
            markerStart + 1,
            baseStyle,
            widgetSpan: WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: Padding(
                padding: const EdgeInsets.only(left: 4.0, right: 9.0),
                child: Container(
                  width: depth == 0 ? 5.5 : 5.0,
                  height: depth == 0 ? 5.5 : 5.0,
                  decoration: BoxDecoration(
                    color: depth % 3 == 1 ? Colors.transparent : GruvboxColors.accent,
                    shape: depth % 3 == 2 ? BoxShape.rectangle : BoxShape.circle,
                    borderRadius: depth % 3 == 2 ? BorderRadius.circular(1.0) : null,
                    border: depth % 3 == 1
                        ? Border.all(color: GruvboxColors.accent, width: 1.3)
                        : null,
                  ),
                ),
              ),
            ),
          ));
          if (markerStart + 1 < prefixEnd) {
            spans.add(_StyleSpan(
              markerStart + 1,
              prefixEnd,
              _hiddenSyntaxStyle,
              isHiddenSyntax: true,
            ));
          }
        } else {
          spans.add(_StyleSpan(
            markerStart,
            prefixEnd,
            baseStyle.copyWith(
              color: GruvboxColors.accent,
              fontWeight: FontWeight.w700,
            ),
          ));
        }

        if (prefixLen < lineText.length) {
          _addInlineSpans(
            spans: spans,
            lineText: lineText,
            lineStart: lineStart,
            contentStartInLine: prefixLen,
            baseStyle: baseStyle,
          );
        }
        continue;
      }

      // Ordered Lists (1., 2., ...)
      final olMatch = _orderedListRegex.firstMatch(lineText);
      if (olMatch != null) {
        final indent = olMatch.group(1)!;
        final marker = olMatch.group(2)!;
        final prefixLen = indent.length + marker.length;
        final markerStart = lineStart + indent.length;
        if (indent.isNotEmpty) {
          spans.add(_StyleSpan(lineStart, markerStart, baseStyle));
        }
        spans.add(_StyleSpan(
          markerStart,
          lineStart + prefixLen,
          AppTypography.tabularMetric(
            GruvboxColors.accent,
            fontSize: (baseStyle.fontSize ?? 15.0) * 0.92,
            fontWeight: FontWeight.w700,
          ).copyWith(height: baseStyle.height ?? 1.65),
        ));
        if (prefixLen < lineText.length) {
          _addInlineSpans(
            spans: spans,
            lineText: lineText,
            lineStart: lineStart,
            contentStartInLine: prefixLen,
            baseStyle: baseStyle,
          );
        }
        continue;
      }

      // Regular paragraph line — parse inline markdown
      _addInlineSpans(
        spans: spans,
        lineText: lineText,
        lineStart: lineStart,
        contentStartInLine: 0,
        baseStyle: baseStyle,
      );
    }

    return spans;
  }

  void _addInlineSpans({
    required List<_StyleSpan> spans,
    required String lineText,
    required int lineStart,
    required int contentStartInLine,
    required TextStyle baseStyle,
  }) {
    final sub = lineText.substring(contentStartInLine);
    int cursor = 0;

    for (final m in _inlineRegex.allMatches(sub)) {
      if (m.start > cursor) {
        spans.add(_StyleSpan(
          lineStart + contentStartInLine + cursor,
          lineStart + contentStartInLine + m.start,
          baseStyle,
        ));
      }

      final tokStart = lineStart + contentStartInLine + m.start;
      final tokEnd = lineStart + contentStartInLine + m.end;
      final bool revealSyntax = _rangeIntersectsCursorOrFocus(tokStart, tokEnd);
      final TextStyle delimStyle =
          revealSyntax ? _syntaxRevealStyle(baseStyle) : _hiddenSyntaxStyle;
      final bool isHidden = !revealSyntax;

      if (m.group(1) != null) {
        // Inline code: `code`
        final codeStyle = AppTypography.codeMono(
          GruvboxColors.accent,
          fontSize: (baseStyle.fontSize ?? 15.0) * 0.85,
          backgroundColor: GruvboxColors.bg1.withValues(alpha: 0.8),
          height: baseStyle.height ?? 1.65,
        );
        spans.add(_StyleSpan(tokStart, tokStart + 1, delimStyle, isHiddenSyntax: isHidden));
        spans.add(_StyleSpan(tokStart + 1, tokEnd - 1, codeStyle));
        spans.add(_StyleSpan(tokEnd - 1, tokEnd, delimStyle, isHiddenSyntax: isHidden));
      } else if (m.group(2) != null) {
        // Image: ![alt](url)
        final alt = m.group(3)!;
        final imgStyle = baseStyle.copyWith(
          color: GruvboxColors.aqua,
          backgroundColor: GruvboxColors.bg1.withValues(alpha: 0.65),
          fontWeight: FontWeight.w500,
        );
        if (alt.isNotEmpty) {
          spans.add(_StyleSpan(tokStart, tokStart + 2, delimStyle, isHiddenSyntax: isHidden));
          spans.add(_StyleSpan(tokStart + 2, tokStart + 2 + alt.length, imgStyle));
          spans.add(_StyleSpan(tokStart + 2 + alt.length, tokEnd, delimStyle, isHiddenSyntax: isHidden));
        } else {
          // No alt text: show the URL cleanly as label
          final url = m.group(4)!;
          final urlStart = tokEnd - 1 - url.length;
          spans.add(_StyleSpan(tokStart, urlStart, delimStyle, isHiddenSyntax: isHidden));
          spans.add(_StyleSpan(urlStart, tokEnd - 1, imgStyle));
          spans.add(_StyleSpan(tokEnd - 1, tokEnd, delimStyle, isHiddenSyntax: isHidden));
        }
      } else if (m.group(5) != null) {
        // Link: [label](url)
        final label = m.group(6)!;
        final linkStyle = baseStyle.copyWith(
          color: GruvboxColors.accent,
          decoration: TextDecoration.underline,
          decorationColor: GruvboxColors.accent.withValues(alpha: 0.55),
        );
        spans.add(_StyleSpan(tokStart, tokStart + 1, delimStyle, isHiddenSyntax: isHidden));
        spans.add(_StyleSpan(tokStart + 1, tokStart + 1 + label.length, linkStyle));
        spans.add(_StyleSpan(tokStart + 1 + label.length, tokEnd, delimStyle, isHiddenSyntax: isHidden));
      } else if (m.group(8) != null) {
        // Media wikilink: ![[media]]
        final mediaStyle = baseStyle.copyWith(
          color: GruvboxColors.aqua,
          backgroundColor: GruvboxColors.bg1.withValues(alpha: 0.65),
          fontWeight: FontWeight.w500,
        );
        spans.add(_StyleSpan(tokStart, tokStart + 3, delimStyle, isHiddenSyntax: isHidden));
        spans.add(_StyleSpan(tokStart + 3, tokEnd - 2, mediaStyle));
        spans.add(_StyleSpan(tokEnd - 2, tokEnd, delimStyle, isHiddenSyntax: isHidden));
      } else if (m.group(10) != null) {
        // Wikilink: [[target]] or [[target|alias]]
        final target = m.group(11)!;
        final alias = m.group(12);
        final wikiStyle = baseStyle.copyWith(
          color: GruvboxColors.accent,
          decoration: TextDecoration.underline,
          decorationColor: GruvboxColors.accent.withValues(alpha: 0.6),
        );
        if (alias != null) {
          final aliasStart = tokStart + 2 + target.length + 1; // after [[target|
          spans.add(_StyleSpan(tokStart, aliasStart, delimStyle, isHiddenSyntax: isHidden));
          spans.add(_StyleSpan(aliasStart, tokEnd - 2, wikiStyle));
          spans.add(_StyleSpan(tokEnd - 2, tokEnd, delimStyle, isHiddenSyntax: isHidden));
        } else {
          spans.add(_StyleSpan(tokStart, tokStart + 2, delimStyle, isHiddenSyntax: isHidden));
          spans.add(_StyleSpan(tokStart + 2, tokEnd - 2, wikiStyle));
          spans.add(_StyleSpan(tokEnd - 2, tokEnd, delimStyle, isHiddenSyntax: isHidden));
        }
      } else if (m.group(13) != null) {
        // Bold + Italic: ***text***
        final biStyle = baseStyle.copyWith(
          color: GruvboxColors.fg0,
          fontWeight: FontWeight.w700,
          fontStyle: FontStyle.italic,
        );
        spans.add(_StyleSpan(tokStart, tokStart + 3, delimStyle, isHiddenSyntax: isHidden));
        spans.add(_StyleSpan(tokStart + 3, tokEnd - 3, biStyle));
        spans.add(_StyleSpan(tokEnd - 3, tokEnd, delimStyle, isHiddenSyntax: isHidden));
      } else if (m.group(15) != null || m.group(17) != null) {
        // Bold: **text** or __text__
        final boldStyle = baseStyle.copyWith(
          color: GruvboxColors.fg0,
          fontWeight: FontWeight.w700,
        );
        spans.add(_StyleSpan(tokStart, tokStart + 2, delimStyle, isHiddenSyntax: isHidden));
        spans.add(_StyleSpan(tokStart + 2, tokEnd - 2, boldStyle));
        spans.add(_StyleSpan(tokEnd - 2, tokEnd, delimStyle, isHiddenSyntax: isHidden));
      } else if (m.group(19) != null || m.group(21) != null) {
        // Italic: *text* or _text_
        final italicStyle = baseStyle.copyWith(
          color: GruvboxColors.fg2,
          fontStyle: FontStyle.italic,
        );
        spans.add(_StyleSpan(tokStart, tokStart + 1, delimStyle, isHiddenSyntax: isHidden));
        spans.add(_StyleSpan(tokStart + 1, tokEnd - 1, italicStyle));
        spans.add(_StyleSpan(tokEnd - 1, tokEnd, delimStyle, isHiddenSyntax: isHidden));
      } else if (m.group(23) != null) {
        // Strikethrough: ~~text~~
        final strikeStyle = baseStyle.copyWith(
          color: GruvboxColors.fgMuted,
          decoration: TextDecoration.lineThrough,
          decorationColor: GruvboxColors.fgMuted,
        );
        spans.add(_StyleSpan(tokStart, tokStart + 2, delimStyle, isHiddenSyntax: isHidden));
        spans.add(_StyleSpan(tokStart + 2, tokEnd - 2, strikeStyle));
        spans.add(_StyleSpan(tokEnd - 2, tokEnd, delimStyle, isHiddenSyntax: isHidden));
      }

      cursor = m.end;
    }

    if (cursor < sub.length) {
      spans.add(_StyleSpan(
        lineStart + contentStartInLine + cursor,
        lineStart + contentStartInLine + sub.length,
        baseStyle,
      ));
    }
  }

  TextStyle _getSourceMarkdownStyle(String match, TextStyle baseStyle) {
    if (match.startsWith('#')) {
      return baseStyle.copyWith(
        color: GruvboxColors.fg0,
        fontWeight: FontWeight.w700,
      );
    } else if (match.startsWith('**') && match.endsWith('**')) {
      return baseStyle.copyWith(
        color: GruvboxColors.fg0,
        fontWeight: FontWeight.w700,
      );
    } else if (match.startsWith('*') && match.endsWith('*')) {
      return baseStyle.copyWith(
        color: GruvboxColors.fg2,
        fontStyle: FontStyle.italic,
      );
    } else if (match.startsWith('`') && match.endsWith('`')) {
      return AppTypography.codeMono(
        GruvboxColors.accent,
        fontSize: (baseStyle.fontSize ?? 15.0) * 0.88,
        backgroundColor: GruvboxColors.bg1.withValues(alpha: 0.78),
        height: baseStyle.height ?? 1.6,
      );
    } else if (match.startsWith('[[') && match.endsWith(']]')) {
      return baseStyle.copyWith(
        color: GruvboxColors.accent,
        decoration: TextDecoration.underline,
        decorationColor: GruvboxColors.accent.withValues(alpha: 0.6),
      );
    } else if (match.startsWith('>')) {
      return baseStyle.copyWith(
        color: GruvboxColors.fgMuted,
        fontStyle: FontStyle.italic,
      );
    } else if (match.trimLeft().startsWith('-') && !match.startsWith('---')) {
      return baseStyle.copyWith(color: GruvboxColors.fg2);
    } else if (match.startsWith('[') && match.contains('](')) {
      return baseStyle.copyWith(
        color: GruvboxColors.accent,
        decoration: TextDecoration.underline,
        decorationColor: GruvboxColors.accent.withValues(alpha: 0.55),
      );
    } else if (match.startsWith('---')) {
      return baseStyle.copyWith(color: GruvboxColors.fgMuted);
    }
    return baseStyle;
  }

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final String currentText = text;
    if (currentText.isEmpty) {
      return TextSpan(style: style, text: '');
    }

    final TextStyle baseStyle = style ?? TextStyle(color: GruvboxColors.fg);
    final Set<int> boundaries = {0, currentText.length};

    final List<_StyleSpan> mdSpans;
    if (isLivePreview) {
      mdSpans = _buildLiveStyleSpans(currentText, baseStyle);
      for (final sp in mdSpans) {
        boundaries.add(sp.start);
        boundaries.add(sp.end);
      }
    } else {
      mdSpans = [];
      for (final match in _sourceMarkdownRegex.allMatches(currentText)) {
        boundaries.add(match.start);
        boundaries.add(match.end);
        mdSpans.add(_StyleSpan(
          match.start,
          match.end,
          _getSourceMarkdownStyle(match[0]!, baseStyle),
        ));
      }
    }

    final List<_GrammarInterval> issueIntervals = [];
    for (final issue in grammarIssues) {
      final start = issue.offset.clamp(0, currentText.length);
      final end = (issue.offset + issue.length).clamp(0, currentText.length);
      if (start < end) {
        boundaries.add(start);
        boundaries.add(end);
        issueIntervals.add(_GrammarInterval(start, end, issue));
      }
    }

    final List<_SearchMatchInterval> searchIntervals = [];
    for (final sm in searchMatches) {
      final start = sm.startOffset.clamp(0, currentText.length);
      final end = sm.endOffset.clamp(0, currentText.length);
      if (start < end) {
        boundaries.add(start);
        boundaries.add(end);
        final isCurrent = sm.index == currentSearchMatchIndex;
        searchIntervals.add(_SearchMatchInterval(start, end, isCurrent));
      }
    }

    _HighlightInterval? highlightInterval;
    if (activeHighlightRange != null && activeHighlightRange!.isValid) {
      final hStart = activeHighlightRange!.start.clamp(0, currentText.length);
      final hEnd = activeHighlightRange!.end.clamp(0, currentText.length);
      if (hStart < hEnd) {
        boundaries.add(hStart);
        boundaries.add(hEnd);
        highlightInterval = _HighlightInterval(
          hStart,
          hEnd,
          activeHighlightColor ?? GruvboxColors.green,
        );
      }
    }

    final sortedPoints = boundaries.toList()..sort();
    final List<InlineSpan> children = [];

    int mdIdx = 0;
    for (int i = 0; i < sortedPoints.length - 1; i++) {
      final start = sortedPoints[i];
      final end = sortedPoints[i + 1];
      if (start >= end) continue;

      final chunk = currentText.substring(start, end);

      // Advance pointer since mdSpans are in ascending order
      while (mdIdx < mdSpans.length && mdSpans[mdIdx].end <= start) {
        mdIdx++;
      }

      TextStyle sliceStyle = baseStyle;
      bool isHidden = false;
      WidgetSpan? replacementWidget;
      if (mdIdx < mdSpans.length &&
          start >= mdSpans[mdIdx].start &&
          end <= mdSpans[mdIdx].end) {
        sliceStyle = mdSpans[mdIdx].style;
        isHidden = mdSpans[mdIdx].isHiddenSyntax;
        if (mdSpans[mdIdx].widgetSpan != null &&
            start == mdSpans[mdIdx].start &&
            end == mdSpans[mdIdx].end) {
          replacementWidget = mdSpans[mdIdx].widgetSpan;
        }
      }

      if (replacementWidget != null) {
        children.add(replacementWidget);
        continue;
      }

      // Skip overlays on hidden syntax tokens so invisible delimiters don't draw artifacts
      if (!isHidden) {
        // Grammar / spelling wavy underline
        GrammarIssue? matchedIssue;
        for (final gi in issueIntervals) {
          if (start >= gi.start && end <= gi.end) {
            matchedIssue = gi.issue;
            break;
          }
        }

        if (matchedIssue != null) {
          Color wavyColor;
          switch (matchedIssue.type) {
            case GrammarIssueType.spelling:
            case GrammarIssueType.repeatedWord:
            case GrammarIssueType.homophone:
              wavyColor = GruvboxColors.red;
              break;
            case GrammarIssueType.capitalization:
            case GrammarIssueType.doublePunctuation:
            case GrammarIssueType.punctuationSpacing:
              wavyColor = GruvboxColors.yellow;
              break;
            case GrammarIssueType.cliche:
            case GrammarIssueType.passiveVoice:
              wavyColor = GruvboxColors.aqua;
              break;
          }
          sliceStyle = sliceStyle.copyWith(
            decoration: TextDecoration.underline,
            decorationStyle: TextDecorationStyle.wavy,
            decorationColor: wavyColor,
          );
        }

        // Find & Replace highlight
        _SearchMatchInterval? matchedSearch;
        for (final smi in searchIntervals) {
          if (start >= smi.start && end <= smi.end) {
            matchedSearch = smi;
            break;
          }
        }

        if (matchedSearch != null) {
          if (matchedSearch.isCurrent) {
            sliceStyle = sliceStyle.copyWith(
              backgroundColor: GruvboxColors.yellow.withValues(alpha: 0.75),
              color: GruvboxColors.bgHard,
              fontWeight: FontWeight.bold,
            );
          } else {
            sliceStyle = sliceStyle.copyWith(
              backgroundColor: GruvboxColors.yellow.withValues(alpha: 0.28),
            );
          }
        }

        // Active AI / replacement highlight
        if (highlightInterval != null &&
            start >= highlightInterval.start &&
            end <= highlightInterval.end) {
          sliceStyle = sliceStyle.copyWith(
            backgroundColor: highlightInterval.color.withValues(alpha: 0.38),
            color: GruvboxColors.fg0,
            fontWeight: FontWeight.bold,
          );
        }
      }

      children.add(TextSpan(text: chunk, style: sliceStyle));
    }

    return TextSpan(style: style, children: children);
  }
}
