import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:quill_papyrus_ai/models/search_models.dart';
import 'package:quill_papyrus_ai/services/external_link_service.dart';
import 'package:quill_papyrus_ai/services/frontmatter_service.dart';
import 'package:quill_papyrus_ai/services/grammar_service.dart';
import 'package:quill_papyrus_ai/theme/app_typography.dart';
import 'package:quill_papyrus_ai/theme/gruvbox_theme.dart';
import 'package:quill_papyrus_ai/widgets/editor/editor_line_gutter.dart';
import 'package:quill_papyrus_ai/widgets/editor/live_asset_card.dart';
import 'package:quill_papyrus_ai/widgets/editor/live_asset_parser.dart';
import 'package:quill_papyrus_ai/widgets/editor/live_frontmatter_card.dart';
import 'package:quill_papyrus_ai/widgets/editor/live_markdown_controller.dart';
import 'package:quill_papyrus_ai/widgets/editor/markdown_formatting_helper.dart';
import 'package:quill_papyrus_ai/widgets/preview/mermaid_diagram_card.dart';

/// Interleaved Live View document editor that renders editable Markdown text
/// segments seamlessly alongside live inline photos, playable voice recordings,
/// and clickable linked file cards.
class LiveDocumentEditor extends StatefulWidget {
  final String text;
  final String? currentDocUri;
  final TextStyle textStyle;
  final EditorFontFamily editorFont;
  final ScrollController scrollController;
  final double horizontalPad;
  final double verticalPad;
  final bool showLineNumbers;
  final double gutterWidth;
  final int currentLine;
  final List<GrammarIssue> grammarIssues;
  final List<SearchMatch> searchMatches;
  final int currentSearchMatchIndex;
  final TextRange? activeHighlightRange;
  final Color? activeHighlightColor;
  final ValueChanged<String> onDocumentChanged;
  final void Function(int line, int column) onCursorChanged;
  final ValueChanged<MarkdownTextEditingController> onActiveControllerChanged;
  final ValueChanged<DetectedWebLink?>? onCursorWebLinkChanged;
  final ValueChanged<DetectedWebLink>? onCtrlClickWebLink;
  final EditableTextContextMenuBuilder? contextMenuBuilder;

  const LiveDocumentEditor({
    super.key,
    required this.text,
    required this.currentDocUri,
    required this.textStyle,
    required this.editorFont,
    required this.scrollController,
    required this.horizontalPad,
    required this.verticalPad,
    this.showLineNumbers = false,
    this.gutterWidth = EditorLineGutterLayout.defaultMinWidth,
    this.currentLine = 1,
    required this.grammarIssues,
    required this.searchMatches,
    required this.currentSearchMatchIndex,
    required this.activeHighlightRange,
    required this.activeHighlightColor,
    required this.onDocumentChanged,
    required this.onCursorChanged,
    required this.onActiveControllerChanged,
    this.onCursorWebLinkChanged,
    this.onCtrlClickWebLink,
    this.contextMenuBuilder,
  });

  @override
  State<LiveDocumentEditor> createState() => _LiveDocumentEditorState();
}

class _LiveDocumentEditorState extends State<LiveDocumentEditor> {
  List<LiveDocBlock> _blocks = const [];
  final List<MarkdownTextEditingController> _textControllers = [];
  final List<FocusNode> _textFocusNodes = [];
  final List<GlobalKey> _textSegmentKeys = [];
  final Map<int, GlobalKey> _cardBlockKeys = {};
  final GlobalKey _gutterKey = GlobalKey();
  final ValueNotifier<int> _layoutRevision = ValueNotifier<int>(0);
  final Map<int, TextEditingController> _assetSourceControllers = {};
  final Set<int> _editingAssetIndices = {};
  final Map<int, TextEditingController> _mermaidSourceControllers = {};
  final Set<int> _editingMermaidIndices = {};

  String _currentFullText = '';
  bool _isSyncing = false;
  int _activeTextSegIndex = 0;

  @override
  void initState() {
    super.initState();
    _currentFullText = widget.text;
    _rebuildBlocksAndSyncControllers(notifyActive: true);
  }

  @override
  void didUpdateWidget(covariant LiveDocumentEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    final bool textChanged = widget.text != _currentFullText;
    final bool overlaysChanged = widget.editorFont != oldWidget.editorFont ||
        widget.grammarIssues != oldWidget.grammarIssues ||
        widget.searchMatches != oldWidget.searchMatches ||
        widget.currentSearchMatchIndex != oldWidget.currentSearchMatchIndex ||
        widget.activeHighlightRange != oldWidget.activeHighlightRange ||
        widget.activeHighlightColor != oldWidget.activeHighlightColor;

    if (textChanged) {
      _currentFullText = widget.text;
      _rebuildBlocksAndSyncControllers(notifyActive: false);
    } else if (overlaysChanged) {
      _syncOverlaysToControllers();
    }
  }

  @override
  void dispose() {
    for (final c in _textControllers) {
      c.dispose();
    }
    for (final f in _textFocusNodes) {
      f.dispose();
    }
    for (final c in _assetSourceControllers.values) {
      c.dispose();
    }
    for (final c in _mermaidSourceControllers.values) {
      c.dispose();
    }
    _layoutRevision.dispose();
    super.dispose();
  }

  void _rebuildBlocksAndSyncControllers({required bool notifyActive}) {
    _isSyncing = true;
    _blocks = LiveAssetParser.parse(_currentFullText);

    final textBlocks = _blocks.whereType<LiveTextBlock>().toList();

    // Grow controllers/focus nodes if needed
    while (_textControllers.length < textBlocks.length) {
      final idx = _textControllers.length;
      final ctrl = MarkdownTextEditingController(
        isLivePreview: true,
        editorFont: widget.editorFont,
      );
      final focus = FocusNode(
        onKeyEvent: (node, event) =>
            MarkdownFormattingHelper.handleAndroidHardwareEnter(ctrl, event),
      );
      focus.addListener(() {
        if (focus.hasFocus && mounted) {
          _activeTextSegIndex = idx;
          widget.onActiveControllerChanged(ctrl);
        }
      });
      ctrl.addListener(() => _onTextSegmentChanged(idx));
      _textControllers.add(ctrl);
      _textFocusNodes.add(focus);
      _textSegmentKeys.add(GlobalKey());
    }

    // Shrink surplus controllers/focus nodes
    bool activeDisposed = false;
    while (_textControllers.length > textBlocks.length) {
      if (_textControllers.length - 1 == _activeTextSegIndex) {
        activeDisposed = true;
      }
      _textControllers.removeLast().dispose();
      _textFocusNodes.removeLast().dispose();
      _textSegmentKeys.removeLast();
    }

    _cardBlockKeys.removeWhere(
      (idx, _) => idx < 0 || idx >= _blocks.length || _blocks[idx] is LiveTextBlock,
    );

    // Sync each text controller's text preserving valid cursor selection
    for (int i = 0; i < textBlocks.length; i++) {
      final block = textBlocks[i];
      final ctrl = _textControllers[i];
      if (ctrl.text != block.text) {
        final prevSel = ctrl.selection;
        final clampedOffset = prevSel.isValid
            ? prevSel.baseOffset.clamp(0, block.text.length)
            : block.text.length;
        ctrl.value = TextEditingValue(
          text: block.text,
          selection: TextSelection.collapsed(offset: clampedOffset),
        );
      }
    }

    // Prune any asset source editing indices that no longer point to a standalone asset block
    _editingAssetIndices.removeWhere(
      (idx) => idx < 0 || idx >= _blocks.length || _blocks[idx] is! LiveAssetBlock,
    );
    final staleKeys = _assetSourceControllers.keys
        .where((k) => !_editingAssetIndices.contains(k))
        .toList();
    for (final k in staleKeys) {
      _assetSourceControllers.remove(k)?.dispose();
    }
    for (final idx in _editingAssetIndices) {
      final block = _blocks[idx] as LiveAssetBlock;
      final ctrl = _assetSourceControllers[idx];
      if (ctrl != null && ctrl.text != block.rawLine) {
        ctrl.text = block.rawLine;
      }
    }

    // Prune and sync Mermaid source controllers
    _editingMermaidIndices.removeWhere(
      (idx) => idx < 0 || idx >= _blocks.length || _blocks[idx] is! LiveMermaidBlock,
    );
    final staleMermaidKeys = _mermaidSourceControllers.keys
        .where((k) => !_editingMermaidIndices.contains(k))
        .toList();
    for (final k in staleMermaidKeys) {
      _mermaidSourceControllers.remove(k)?.dispose();
    }
    for (final idx in _editingMermaidIndices) {
      final block = _blocks[idx] as LiveMermaidBlock;
      final ctrl = _mermaidSourceControllers[idx];
      if (ctrl != null && ctrl.text != block.source) {
        ctrl.text = block.source;
      }
    }

    _syncOverlaysToControllers();
    _isSyncing = false;

    if ((notifyActive || activeDisposed) && _textControllers.isNotEmpty) {
      _activeTextSegIndex = _activeTextSegIndex.clamp(0, _textControllers.length - 1);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _textControllers.isNotEmpty) {
          widget.onActiveControllerChanged(
            _textControllers[_activeTextSegIndex.clamp(0, _textControllers.length - 1)],
          );
        }
      });
    }
  }

  void _syncOverlaysToControllers() {
    final textBlocks = _blocks.whereType<LiveTextBlock>().toList();
    for (int i = 0; i < textBlocks.length && i < _textControllers.length; i++) {
      final block = textBlocks[i];
      final ctrl = _textControllers[i];
      ctrl.editorFont = widget.editorFont;
      ctrl.isLivePreview = true;

      // Slice grammar issues into this segment's local coordinates
      final segIssues = <GrammarIssue>[];
      for (final issue in widget.grammarIssues) {
        final iEnd = issue.offset + issue.length;
        if (issue.offset >= block.startOffset && iEnd <= block.endOffset) {
          segIssues.add(GrammarIssue(
            id: issue.id,
            offset: issue.offset - block.startOffset,
            length: issue.length,
            line: issue.line,
            column: issue.column,
            type: issue.type,
            message: issue.message,
            matchedText: issue.matchedText,
            replacements: issue.replacements,
            severity: issue.severity,
          ));
        }
      }
      ctrl.grammarIssues = segIssues;

      // Slice search matches
      final segMatches = <SearchMatch>[];
      int segCurrentIdx = -1;
      for (final sm in widget.searchMatches) {
        if (sm.startOffset >= block.startOffset && sm.endOffset <= block.endOffset) {
          if (sm.index == widget.currentSearchMatchIndex) {
            segCurrentIdx = sm.index;
          }
          segMatches.add(SearchMatch(
            index: sm.index,
            startOffset: sm.startOffset - block.startOffset,
            endOffset: sm.endOffset - block.startOffset,
            matchedText: sm.matchedText,
            line: sm.line,
            column: sm.column,
          ));
        }
      }
      ctrl.searchMatches = segMatches;
      ctrl.currentSearchMatchIndex = segCurrentIdx;

      // Slice active highlight range
      final h = widget.activeHighlightRange;
      if (h != null && h.isValid && h.start >= block.startOffset && h.end <= block.endOffset) {
        ctrl.activeHighlightRange = TextRange(
          start: h.start - block.startOffset,
          end: h.end - block.startOffset,
        );
        ctrl.activeHighlightColor = widget.activeHighlightColor;
      } else {
        ctrl.activeHighlightRange = null;
        ctrl.activeHighlightColor = null;
      }
    }
  }

  void _onTextSegmentChanged(int segIdx) {
    if (_isSyncing) return;
    final textBlocks = _blocks.whereType<LiveTextBlock>().toList();
    if (segIdx < 0 || segIdx >= textBlocks.length || segIdx >= _textControllers.length) return;

    final block = textBlocks[segIdx];
    final ctrl = _textControllers[segIdx];
    final newSegText = ctrl.text;

    if (newSegText == block.text) {
      // Only cursor moved — update line/col status bar
      _reportCursor(block.startOffset + (ctrl.selection.isValid ? ctrl.selection.baseOffset : 0));
      return;
    }

    late final String updatedFull;
    if (block.isVirtualTrailing) {
      if (newSegText.isEmpty) return;
      final prefix = _currentFullText.endsWith('\n') ? _currentFullText : '$_currentFullText\n';
      updatedFull = '$prefix$newSegText';
    } else {
      updatedFull = _currentFullText.replaceRange(block.startOffset, block.endOffset, newSegText);
    }

    final prevLineCount = '\n'.allMatches(_currentFullText).length;
    _currentFullText = updatedFull;
    final nextLineCount = '\n'.allMatches(updatedFull).length;
    final globalCursor = block.startOffset +
        (ctrl.selection.isValid ? ctrl.selection.baseOffset.clamp(0, newSegText.length) : 0);

    // Re-parse blocks so newly typed asset embeds appear live immediately
    final hadSameBlockCount = LiveAssetParser.parse(updatedFull).length == _blocks.length;
    if (hadSameBlockCount && prevLineCount == nextLineCount) {
      // Fast path: update block offsets cleanly without losing focus
      _rebuildBlocksAndSyncControllers(notifyActive: false);
    } else {
      setState(() {
        _rebuildBlocksAndSyncControllers(notifyActive: false);
      });
    }
    _layoutRevision.value++;

    widget.onDocumentChanged(updatedFull);
    _reportCursor(globalCursor);
  }

  void _onFrontMatterStructuredChanged(FrontMatterData updatedData) {
    if (_isSyncing) return;
    final updatedFull = FrontMatterService.addOrUpdateFrontMatter(_currentFullText, updatedData);
    if (updatedFull == _currentFullText) return;
    _currentFullText = updatedFull;
    setState(() {
      _rebuildBlocksAndSyncControllers(notifyActive: false);
    });
    widget.onDocumentChanged(updatedFull);
  }

  void _onFrontMatterRawChanged(int blockIdx, String newRawBlock) {
    if (_isSyncing) return;
    if (blockIdx < 0 || blockIdx >= _blocks.length) return;
    final block = _blocks[blockIdx];
    if (block is! LiveFrontMatterBlock) return;
    if (newRawBlock == block.rawBlock) return;

    final updatedFull =
        _currentFullText.replaceRange(block.startOffset, block.endOffset, newRawBlock);
    _currentFullText = updatedFull;
    setState(() {
      _rebuildBlocksAndSyncControllers(notifyActive: false);
    });
    widget.onDocumentChanged(updatedFull);
  }

  void _onAssetSourceEdited(int blockIdx, String newLine) {
    if (_isSyncing) return;
    if (blockIdx < 0 || blockIdx >= _blocks.length) return;
    final block = _blocks[blockIdx];
    if (block is! LiveAssetBlock || !block.isStandaloneLine) return;
    if (newLine == block.rawLine) return;

    final updatedFull = _currentFullText.replaceRange(block.startOffset, block.endOffset, newLine);
    _currentFullText = updatedFull;
    setState(() {
      _rebuildBlocksAndSyncControllers(notifyActive: false);
    });
    widget.onDocumentChanged(updatedFull);
  }

  void _removeStandaloneAssetBlock(int blockIdx) {
    if (blockIdx < 0 || blockIdx >= _blocks.length) return;
    final block = _blocks[blockIdx];
    if (block is! LiveAssetBlock || !block.isStandaloneLine) return;

    int delStart = block.startOffset;
    int delEnd = block.endOffset;
    // Also consume one adjacent newline so removing an asset doesn't leave stray blank lines
    if (delEnd < _currentFullText.length && _currentFullText[delEnd] == '\n') {
      delEnd += 1;
    } else if (delStart > 0 && _currentFullText[delStart - 1] == '\n') {
      delStart -= 1;
    }

    final updatedFull = _currentFullText.replaceRange(delStart, delEnd, '');
    _editingAssetIndices.remove(blockIdx);
    _assetSourceControllers.remove(blockIdx)?.dispose();
    _currentFullText = updatedFull;
    setState(() {
      _rebuildBlocksAndSyncControllers(notifyActive: true);
    });
    widget.onDocumentChanged(updatedFull);
  }

  void _toggleAssetSourceEdit(int blockIdx) {
    if (blockIdx < 0 || blockIdx >= _blocks.length) return;
    final block = _blocks[blockIdx];
    if (block is! LiveAssetBlock || !block.isStandaloneLine) return;

    setState(() {
      if (_editingAssetIndices.contains(blockIdx)) {
        _editingAssetIndices.remove(blockIdx);
        _assetSourceControllers.remove(blockIdx)?.dispose();
      } else {
        _editingAssetIndices.add(blockIdx);
        _assetSourceControllers[blockIdx] = TextEditingController(text: block.rawLine);
      }
    });
  }

  void _toggleMermaidSourceEdit(int blockIdx) {
    if (blockIdx < 0 || blockIdx >= _blocks.length) return;
    final block = _blocks[blockIdx];
    if (block is! LiveMermaidBlock) return;

    setState(() {
      if (_editingMermaidIndices.contains(blockIdx)) {
        _editingMermaidIndices.remove(blockIdx);
        _mermaidSourceControllers.remove(blockIdx)?.dispose();
      } else {
        _editingMermaidIndices.add(blockIdx);
        _mermaidSourceControllers[blockIdx] = TextEditingController(text: block.source);
      }
    });
    _layoutRevision.value++;
  }

  void _onMermaidSourceEdited(int blockIdx, String newInnerSource) {
    if (_isSyncing) return;
    if (blockIdx < 0 || blockIdx >= _blocks.length) return;
    final block = _blocks[blockIdx];
    if (block is! LiveMermaidBlock) return;
    if (newInnerSource == block.source) return;

    final rebuiltBlock = '${block.fence}mermaid\n$newInnerSource\n${block.fence}';
    final updatedFull =
        _currentFullText.replaceRange(block.startOffset, block.endOffset, rebuiltBlock);
    _currentFullText = updatedFull;
    setState(() {
      _rebuildBlocksAndSyncControllers(notifyActive: false);
    });
    _layoutRevision.value++;
    widget.onDocumentChanged(updatedFull);
  }

  void _removeMermaidBlock(int blockIdx) {
    if (blockIdx < 0 || blockIdx >= _blocks.length) return;
    final block = _blocks[blockIdx];
    if (block is! LiveMermaidBlock) return;

    int delStart = block.startOffset;
    int delEnd = block.endOffset;
    if (delEnd < _currentFullText.length && _currentFullText[delEnd] == '\n') {
      delEnd += 1;
    } else if (delStart > 0 && _currentFullText[delStart - 1] == '\n') {
      delStart -= 1;
    }

    final updatedFull = _currentFullText.replaceRange(delStart, delEnd, '');
    _editingMermaidIndices.remove(blockIdx);
    _mermaidSourceControllers.remove(blockIdx)?.dispose();
    _currentFullText = updatedFull;
    setState(() {
      _rebuildBlocksAndSyncControllers(notifyActive: true);
    });
    _layoutRevision.value++;
    widget.onDocumentChanged(updatedFull);
  }

  void _reportCursor(int globalOffset) {
    final safeOffset = globalOffset.clamp(0, _currentFullText.length);
    final before = _currentFullText.substring(0, safeOffset);
    final line = '\n'.allMatches(before).length + 1;
    final lastNl = before.lastIndexOf('\n');
    final col = safeOffset - (lastNl == -1 ? 0 : lastNl + 1) + 1;
    widget.onCursorChanged(line, col);
    widget.onCursorWebLinkChanged?.call(
      ExternalLinkService.findWebLinkAtOffset(_currentFullText, safeOffset),
    );
  }

  void _handleSegmentTap(int segIdx, LiveTextBlock block) {
    _requestKeyboardForSegment(segIdx);
    final isModifierHeld = HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    if (!isModifierHeld || widget.onCtrlClickWebLink == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || segIdx < 0 || segIdx >= _textControllers.length) return;
      final sel = _textControllers[segIdx].selection;
      if (!sel.isValid || sel.baseOffset < 0) return;
      final globalOffset = (block.startOffset + sel.baseOffset)
          .clamp(0, _currentFullText.length);
      final link = ExternalLinkService.findWebLinkAtOffset(
        _currentFullText,
        globalOffset,
      );
      if (link != null) {
        widget.onCtrlClickWebLink?.call(link);
      }
    });
  }

  void _requestKeyboardForSegment(int segIdx) {
    void trigger() {
      if (!mounted || segIdx < 0 || segIdx >= _textSegmentKeys.length) return;
      final segCtx = _textSegmentKeys[segIdx].currentContext;
      EditableTextState? editableState;
      if (segCtx != null) {
        void visitor(Element element) {
          if (editableState != null) return;
          if (element is StatefulElement && element.state is EditableTextState) {
            editableState = element.state as EditableTextState;
            return;
          }
          element.visitChildren(visitor);
        }

        segCtx.visitChildElements(visitor);
      }
      if (editableState != null) {
        editableState!.requestKeyboard();
      } else {
        SystemChannels.textInput.invokeMethod<void>('TextInput.show');
      }
    }

    trigger();
    WidgetsBinding.instance.addPostFrameCallback((_) => trigger());
  }

  void _focusTrailingSegment() {
    if (_textFocusNodes.isEmpty || _textControllers.isEmpty) return;
    final lastIdx = _textFocusNodes.length - 1;
    final focusNode = _textFocusNodes[lastIdx];
    final ctrl = _textControllers[lastIdx];
    final endOffset = ctrl.text.length;

    if (!focusNode.hasFocus) {
      focusNode.requestFocus();
    }
    ctrl.selection = TextSelection.collapsed(offset: endOffset);
    _activeTextSegIndex = lastIdx;
    widget.onActiveControllerChanged(ctrl);

    // Report cursor at the end of the trailing text block
    int segCounter = 0;
    for (final block in _blocks) {
      if (block is LiveTextBlock) {
        if (segCounter == lastIdx) {
          _reportCursor(block.startOffset + endOffset);
          break;
        }
        segCounter++;
      }
    }

    // Explicitly request the onscreen keyboard even if the FocusNode already held focus
    // (e.g. after dismissing the Android IME with the back or hide-keyboard button).
    _requestKeyboardForSegment(lastIdx);
  }

  List<LiveGutterBlockEntry> _buildGutterEntries() {
    final entries = <LiveGutterBlockEntry>[];
    int textSegCounter = 0;

    for (int blockIdx = 0; blockIdx < _blocks.length; blockIdx++) {
      final block = _blocks[blockIdx];
      if (block is LiveFrontMatterBlock) {
        final key = _cardBlockKeys.putIfAbsent(blockIdx, () => GlobalKey());
        entries.add(
          LiveGutterBlockEntry.card(
            targetKey: key,
            startLine: lineNumberAtOffset(_currentFullText, block.startOffset),
            endLine: lineNumberAtOffset(_currentFullText, block.endOffset),
            cardTopInset: 12.0,
          ),
        );
      } else if (block is LiveTextBlock) {
        final segIdx = textSegCounter++;
        if (segIdx >= _textControllers.length || segIdx >= _textSegmentKeys.length) {
          continue;
        }
        final ctrl = _textControllers[segIdx];
        if (block.isVirtualTrailing && ctrl.text.isEmpty) {
          continue;
        }
        entries.add(
          LiveGutterBlockEntry.textSegment(
            targetKey: _textSegmentKeys[segIdx],
            startLine: lineNumberAtOffset(_currentFullText, block.startOffset),
            text: ctrl.text,
          ),
        );
      } else if (block is LiveMermaidBlock) {
        final key = _cardBlockKeys.putIfAbsent(blockIdx, () => GlobalKey());
        entries.add(
          LiveGutterBlockEntry.card(
            targetKey: key,
            startLine: lineNumberAtOffset(_currentFullText, block.startOffset),
            endLine: lineNumberAtOffset(_currentFullText, block.endOffset),
            cardTopInset: 12.0,
          ),
        );
      } else if (block is LiveAssetBlock && block.isStandaloneLine) {
        final key = _cardBlockKeys.putIfAbsent(blockIdx, () => GlobalKey());
        final lineNum = lineNumberAtOffset(_currentFullText, block.startOffset);
        entries.add(
          LiveGutterBlockEntry.card(
            targetKey: key,
            startLine: lineNum,
            endLine: lineNum,
            cardTopInset: 10.0,
          ),
        );
      }
    }
    return entries;
  }

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    final bool enableNativeSpellCheck = !kIsWeb &&
        !Platform.environment.containsKey('FLUTTER_TEST') &&
        (Platform.isAndroid || Platform.isIOS);
    final int totalTextSegments = _blocks.whereType<LiveTextBlock>().length;
    final textScaler = MediaQuery.textScalerOf(context);
    // Derive trailing tap-cushion height from screen height (which stays constant during
    // keyboard open/close animations) instead of LayoutBuilder maxHeight so the trailing
    // TextField and gutter never relayout on every keyboard animation frame.
    final double screenHeight = MediaQuery.sizeOf(context).height;
    final double trailingBottomPad =
        screenHeight.isFinite ? (screenHeight * 0.55).clamp(200.0, 520.0) : 240.0;

    return LayoutBuilder(
      builder: (context, constraints) {
        final double viewportMinHeight =
            (constraints.maxHeight - widget.verticalPad * 2).clamp(0.0, double.infinity);

        int textSegCounter = 0;
        final List<Widget> children = [];

        for (int blockIdx = 0; blockIdx < _blocks.length; blockIdx++) {
          final block = _blocks[blockIdx];

          if (block is LiveFrontMatterBlock) {
            final cardKey = _cardBlockKeys.putIfAbsent(blockIdx, () => GlobalKey());
            children.add(
              KeyedSubtree(
                key: cardKey,
                child: LiveFrontMatterCard(
                  key: const ValueKey('live_frontmatter_card'),
                  data: block.data,
                  rawBlock: block.rawBlock,
                  onStructuredChanged: _onFrontMatterStructuredChanged,
                  onRawBlockChanged: (raw) => _onFrontMatterRawChanged(blockIdx, raw),
                ),
              ),
            );
          } else if (block is LiveTextBlock) {
            final segIdx = textSegCounter++;
            final isLastTextSegment = segIdx == totalTextSegments - 1;
            final ctrl = _textControllers[segIdx];
            final focusNode = _textFocusNodes[segIdx];
            final segKey = _textSegmentKeys[segIdx];

            children.add(
              KeyedSubtree(
                key: segKey,
                child: TextField(
                  key: ValueKey('live_text_seg_$segIdx'),
                  controller: ctrl,
                  focusNode: focusNode,
                  keyboardType: TextInputType.multiline,
                  textInputAction: TextInputAction.newline,
                  maxLines: null,
                  textAlignVertical: TextAlignVertical.top,
                  onTapAlwaysCalled: true,
                  onTap: () => _handleSegmentTap(segIdx, block),
                  style: widget.textStyle,
                  cursorColor: GruvboxColors.accent,
                  cursorWidth: 1.75,
                  cursorRadius: const Radius.circular(1),
                  spellCheckConfiguration: enableNativeSpellCheck
                      ? const SpellCheckConfiguration()
                      : const SpellCheckConfiguration.disabled(),
                  decoration: InputDecoration(
                    border: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    isDense: true,
                    filled: false,
                    hintText: block.isVirtualTrailing ? 'Continue writing...' : null,
                    hintStyle: widget.textStyle.copyWith(
                      color: GruvboxColors.fgMuted.withValues(alpha: 0.35),
                    ),
                    contentPadding: EdgeInsets.only(
                      top: 2.0,
                      bottom: isLastTextSegment ? trailingBottomPad : 2.0,
                    ),
                  ),
                  contextMenuBuilder: widget.contextMenuBuilder,
                ),
              ),
            );
          } else if (block is LiveMermaidBlock) {
            final cardKey = _cardBlockKeys.putIfAbsent(blockIdx, () => GlobalKey());
            final isEditingSource = _editingMermaidIndices.contains(blockIdx);
            final srcCtrl = isEditingSource
                ? (_mermaidSourceControllers[blockIdx] ??=
                    TextEditingController(text: block.source))
                : null;
            children.add(
              KeyedSubtree(
                key: cardKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (isEditingSource && srcCtrl != null)
                      Container(
                        margin: const EdgeInsets.only(top: 8.0),
                        padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 8.0),
                        decoration: BoxDecoration(
                          color: GruvboxColors.bgHard.withValues(alpha: 0.85),
                          borderRadius: BorderRadius.circular(6.0),
                          border: Border.all(
                            color: GruvboxColors.accent.withValues(alpha: 0.5),
                          ),
                        ),
                        child: TextField(
                          key: ValueKey('live_mermaid_source_$blockIdx'),
                          controller: srcCtrl,
                          maxLines: null,
                          keyboardType: TextInputType.multiline,
                          style: AppTypography.codeMono(GruvboxColors.fg, fontSize: 12.5),
                          cursorColor: GruvboxColors.accent,
                          decoration: InputDecoration(
                            border: InputBorder.none,
                            isDense: true,
                            contentPadding: EdgeInsets.zero,
                            hintText: 'flowchart TD\n    A[Start] --> B[End]',
                            hintStyle: AppTypography.codeMono(GruvboxColors.fgMuted, fontSize: 12.5),
                          ),
                          onChanged: (val) => _onMermaidSourceEdited(blockIdx, val),
                        ),
                      ),
                    MermaidDiagramCard(
                      source: block.source,
                      isEditingSource: isEditingSource,
                      onToggleEditSource: () => _toggleMermaidSourceEdit(blockIdx),
                      onRemove: () => _removeMermaidBlock(blockIdx),
                    ),
                  ],
                ),
              ),
            );
          } else if (block is LiveAssetBlock) {
            final isEditingSource = _editingAssetIndices.contains(blockIdx);
            final assetChildren = <Widget>[];

            if (isEditingSource && block.isStandaloneLine) {
              final srcCtrl = _assetSourceControllers[blockIdx] ??=
                  TextEditingController(text: block.rawLine);
              assetChildren.add(
                Container(
                  margin: const EdgeInsets.only(top: 6.0, bottom: 2.0),
                  padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 6.0),
                  decoration: BoxDecoration(
                    color: GruvboxColors.bgHard.withValues(alpha: 0.72),
                    borderRadius: BorderRadius.circular(6.0),
                    border: Border.all(color: GruvboxColors.accent.withValues(alpha: 0.45)),
                  ),
                  child: TextField(
                    controller: srcCtrl,
                    autofocus: true,
                    style: AppTypography.codeMono(GruvboxColors.fg, fontSize: 12.5),
                    cursorColor: GruvboxColors.accent,
                    decoration: InputDecoration(
                      border: InputBorder.none,
                      isDense: true,
                      contentPadding: EdgeInsets.zero,
                      hintText: '![caption](path/to/asset)',
                      hintStyle: AppTypography.codeMono(GruvboxColors.fgMuted, fontSize: 12.5),
                    ),
                    onChanged: (val) => _onAssetSourceEdited(blockIdx, val),
                    onSubmitted: (_) => _toggleAssetSourceEdit(blockIdx),
                  ),
                ),
              );
            }

            for (final asset in block.assets) {
              assetChildren.add(
                LiveAssetCard(
                  asset: asset,
                  currentDocUri: widget.currentDocUri,
                  isEditingSource: isEditingSource,
                  onToggleEditSource:
                      block.isStandaloneLine ? () => _toggleAssetSourceEdit(blockIdx) : null,
                  onRemoveAsset:
                      block.isStandaloneLine ? () => _removeStandaloneAssetBlock(blockIdx) : null,
                ),
              );
            }

            if (block.isStandaloneLine && assetChildren.isNotEmpty) {
              final cardKey = _cardBlockKeys.putIfAbsent(blockIdx, () => GlobalKey());
              children.add(
                KeyedSubtree(
                  key: cardKey,
                  child: assetChildren.length == 1
                      ? assetChildren.first
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: assetChildren,
                        ),
                ),
              );
            } else {
              children.addAll(assetChildren);
            }
          }
        }

        // Wrap the entire scroll surface in TextFieldTapRegion so tapping empty margins,
        // gutter, or lower space never fires TextField.onTapOutside (which unfocuses &
        // hides the Android IME right before onTap runs).
        return TextFieldTapRegion(
          child: SingleChildScrollView(
            controller: widget.scrollController,
            padding: EdgeInsets.symmetric(vertical: widget.verticalPad),
            child: GestureDetector(
              key: const ValueKey('live_editor_canvas_tap_area'),
              behavior: HitTestBehavior.opaque,
              onTap: _focusTrailingSegment,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight: viewportMinHeight,
                ),
                child: Stack(
                  children: [
                    NotificationListener<SizeChangedLayoutNotification>(
                      onNotification: (_) {
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          if (mounted) _layoutRevision.value++;
                        });
                        return false;
                      },
                      child: SizeChangedLayoutNotifier(
                        child: Padding(
                          padding: EdgeInsets.only(
                            left: widget.showLineNumbers
                                ? (widget.gutterWidth + widget.horizontalPad)
                                : widget.horizontalPad,
                            right: widget.horizontalPad,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: children,
                          ),
                        ),
                      ),
                    ),
                    if (widget.showLineNumbers)
                      Positioned(
                        left: 0,
                        top: 0,
                        bottom: 0,
                        width: widget.gutterWidth,
                        child: IgnorePointer(
                          child: AnimatedBuilder(
                            animation: Listenable.merge([
                              ..._textControllers,
                              _layoutRevision,
                            ]),
                            builder: (context, _) {
                              final entries = _buildGutterEntries();
                              final entriesSignature = Object.hashAll(
                                entries.map((e) => Object.hash(e.startLine, e.endLine, e.text)),
                              );
                              return CustomPaint(
                                key: _gutterKey,
                                painter: LiveDocumentGutterPainter(
                                  gutterKey: _gutterKey,
                                  entries: entries,
                                  currentLine: widget.currentLine,
                                  textScaler: textScaler,
                                  normalColor: GruvboxColors.fgMuted.withValues(alpha: 0.62),
                                  activeColor: GruvboxColors.accent,
                                  revision: Object.hash(
                                    _layoutRevision.value,
                                    entriesSignature,
                                    _editingAssetIndices.length,
                                    _editingMermaidIndices.length,
                                    widget.editorFont,
                                    constraints.maxWidth,
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
