import 'dart:async' show Timer;
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:quill_papyrus_ai/providers/ai_provider.dart';
import 'package:quill_papyrus_ai/providers/diff_provider.dart';
import 'package:quill_papyrus_ai/providers/editor_provider.dart';
import 'package:quill_papyrus_ai/providers/layout_provider.dart';
import 'package:quill_papyrus_ai/services/diff_service.dart';
import 'package:quill_papyrus_ai/services/external_link_service.dart';
import 'package:quill_papyrus_ai/services/grammar_service.dart';
import 'package:quill_papyrus_ai/theme/app_materials.dart';
import 'package:quill_papyrus_ai/theme/app_typography.dart';
import 'package:quill_papyrus_ai/theme/gruvbox_theme.dart';
import 'package:quill_papyrus_ai/widgets/dialogs/quick_open_dialog.dart';
import 'package:quill_papyrus_ai/widgets/dialogs/global_search_dialog.dart';
import 'package:quill_papyrus_ai/widgets/dialogs/snapshot_manager_dialog.dart';
import 'package:quill_papyrus_ai/widgets/editor/editor_line_gutter.dart';
import 'package:quill_papyrus_ai/widgets/editor/find_replace_bar.dart';
import 'package:quill_papyrus_ai/widgets/editor/live_asset_parser.dart';
import 'package:quill_papyrus_ai/widgets/editor/live_document_editor.dart';
import 'package:quill_papyrus_ai/widgets/editor/live_markdown_controller.dart';
import 'package:quill_papyrus_ai/widgets/editor/markdown_formatting_helper.dart';
import 'package:quill_papyrus_ai/widgets/editor/markdown_toolbar.dart';
import 'package:quill_papyrus_ai/widgets/editor/mobile_keyboard_accessory_bar.dart';
import 'package:quill_papyrus_ai/providers/find_replace_provider.dart';
import 'package:quill_papyrus_ai/providers/pacing_provider.dart';
import 'package:quill_papyrus_ai/providers/theme_provider.dart';

export 'package:quill_papyrus_ai/widgets/editor/live_markdown_controller.dart';

class CodeEditorWidget extends ConsumerStatefulWidget {
  final EditorPaneSlot slot;
  final bool showToolbar;
  final bool showMobileAccessoryBar;
  final void Function(
    TextEditingController controller,
    UndoHistoryController undoController,
  )? onToolbarTargetReady;
  final void Function(TextEditingController disposedController)? onToolbarTargetDisposed;

  const CodeEditorWidget({
    super.key,
    this.slot = EditorPaneSlot.primary,
    this.showToolbar = true,
    this.showMobileAccessoryBar = true,
    this.onToolbarTargetReady,
    this.onToolbarTargetDisposed,
  });

  @override
  ConsumerState<CodeEditorWidget> createState() => _CodeEditorWidgetState();
}

class _CodeEditorWidgetState extends ConsumerState<CodeEditorWidget> {
  late MarkdownTextEditingController _controller;
  MarkdownTextEditingController? _activeSegmentController;
  late UndoHistoryController _undoController;
  final ScrollController _scrollController = ScrollController();
  late final FocusNode _sourceFocusNode = FocusNode(
    onKeyEvent: (node, event) =>
        MarkdownFormattingHelper.handleAndroidHardwareEnter(_controller, event),
  );
  final GlobalKey _textFieldKey = GlobalKey();
  final GlobalKey _gutterKey = GlobalKey();
  String? _cachedLineStartsText;
  List<int> _cachedLineStarts = const [0];
  int _currentLine = 1;

  List<int> _getLineStartOffsets(String text) {
    if (_cachedLineStartsText != text) {
      _cachedLineStartsText = text;
      _cachedLineStarts = computeLineStartOffsets(text);
    }
    return _cachedLineStarts;
  }
  String? _lastLoadedUri;
  bool _isUpdatingFromProvider = false;
  int _lastWordCount = 0;
  Timer? _highlightTimer;
  DetectedWebLink? _activeWebLink;
  String? _dismissedWebLinkKey;

  String _webLinkKey(DetectedWebLink link) =>
      '${link.start}:${link.end}:${link.urlString}';

  void _updateActiveWebLink(DetectedWebLink? link) {
    final prev = _activeWebLink;
    final changed = prev?.urlString != link?.urlString ||
        prev?.start != link?.start ||
        prev?.end != link?.end;
    if (!changed) return;
    if (!mounted) return;
    setState(() {
      _activeWebLink = link;
      if (link == null || _dismissedWebLinkKey != _webLinkKey(link)) {
        _dismissedWebLinkKey = null;
      }
    });
  }

  DetectedWebLink? _detectWebLinkForController(
    TextEditingController ctrl, {
    String? fullDocumentText,
  }) {
    final sel = ctrl.selection;
    final text = ctrl.text;
    if (sel.isValid && !sel.isCollapsed) {
      final start = sel.start.clamp(0, text.length);
      final end = sel.end.clamp(0, text.length);
      final selectedText = text.substring(start, end).trim();
      final directUri = ExternalLinkService.parseWebUrl(selectedText);
      if (directUri != null) {
        return DetectedWebLink(
          uri: directUri,
          displayLabel: directUri.host,
          start: start,
          end: end,
        );
      }
    }
    if (sel.isValid && sel.baseOffset >= 0) {
      final localFound = ExternalLinkService.findWebLinkAtOffset(
        text,
        sel.baseOffset.clamp(0, text.length),
      );
      if (localFound != null) return localFound;
    }
    if (fullDocumentText != null && _activeWebLink != null) {
      return _activeWebLink;
    }
    return null;
  }

  List<ContextMenuButtonItem> _buildWebLinkContextMenuItems(
    DetectedWebLink? link,
  ) {
    if (link == null) return const [];
    return [
      ContextMenuButtonItem(
        label: 'Open Link in Browser',
        onPressed: () {
          ContextMenuController.removeAny();
          ExternalLinkService.confirmAndOpenUrl(
            context,
            link.urlString,
            linkLabel: link.displayLabel,
          );
        },
      ),
      ContextMenuButtonItem(
        label: 'Copy Link URL',
        onPressed: () {
          ContextMenuController.removeAny();
          Clipboard.setData(ClipboardData(text: link.urlString));
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                backgroundColor: GruvboxColors.bg1,
                content: Text(
                  'Link URL copied to clipboard',
                  style: TextStyle(color: GruvboxColors.green),
                ),
                duration: const Duration(seconds: 2),
              ),
            );
          }
        },
      ),
    ];
  }

  void _handleSourceTextFieldTap() {
    _requestKeyboardForSource();
    final isModifierHeld = HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    if (!isModifierHeld) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final link = _detectWebLinkForController(_controller);
      if (link != null) {
        ExternalLinkService.confirmAndOpenUrl(
          context,
          link.urlString,
          linkLabel: link.displayLabel,
        );
      }
    });
  }

  Widget _buildOpenUrlPill(DetectedWebLink link) {
    return Container(
      key: const ValueKey('editor_open_url_pill'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: GruvboxColors.bg1,
        border: Border(
          top: BorderSide(color: GruvboxColors.subtleDivider, width: 0.8),
        ),
      ),
      child: Row(
        children: [
          Icon(
            link.uri.scheme == 'https'
                ? Icons.lock_outline_rounded
                : Icons.public_rounded,
            size: 14,
            color: GruvboxColors.aqua,
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              link.urlString,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.codeMono(GruvboxColors.aqua, fontSize: 11.5),
            ),
          ),
          const SizedBox(width: 8),
          InkWell(
            key: const ValueKey('editor_open_url_action'),
            borderRadius: BorderRadius.circular(6),
            onTap: () => ExternalLinkService.confirmAndOpenUrl(
              context,
              link.urlString,
              linkLabel: link.displayLabel,
            ),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
              decoration: BoxDecoration(
                color: GruvboxColors.aqua.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: GruvboxColors.aqua.withValues(alpha: 0.5),
                  width: 0.8,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.open_in_new_rounded, size: 12, color: GruvboxColors.aqua),
                  const SizedBox(width: 4),
                  Text(
                    'Open',
                    style: AppTypography.uiLabel(
                      GruvboxColors.aqua,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 4),
          IconButton(
            tooltip: 'Copy Link URL',
            icon: Icon(Icons.copy_rounded, size: 14, color: GruvboxColors.fgMuted),
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
            onPressed: () {
              Clipboard.setData(ClipboardData(text: link.urlString));
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  backgroundColor: GruvboxColors.bg1,
                  content: Text(
                    'Link URL copied to clipboard',
                    style: TextStyle(color: GruvboxColors.green),
                  ),
                  duration: const Duration(seconds: 2),
                ),
              );
            },
          ),
          IconButton(
            tooltip: 'Dismiss Link Bar',
            icon: Icon(Icons.close_rounded, size: 14, color: GruvboxColors.fgMuted),
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
            onPressed: () {
              setState(() => _dismissedWebLinkKey = _webLinkKey(link));
            },
          ),
        ],
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    _controller = MarkdownTextEditingController();
    _undoController = UndoHistoryController();
    _controller.addListener(_onTextChanged);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _syncFromProvider();
        _notifyToolbarTarget();
      }
    });
  }

  void _notifyToolbarTarget() {
    final activeCtrl = _activeSegmentController ?? _controller;
    widget.onToolbarTargetReady?.call(activeCtrl, _undoController);
  }

  void _focusThisSlot() {
    final editorState = ref.read(editorProvider);
    if (editorState.isDualPaneOpen && editorState.focusedSlot != widget.slot) {
      ref.read(editorProvider.notifier).setFocusedSlot(widget.slot);
    }
    _notifyToolbarTarget();
  }

  void _updateSlotContent(String text, {bool recordUndo = true}) {
    final slotTab = ref.read(editorProvider).tabForSlot(widget.slot);
    if (slotTab != null) {
      ref.read(editorProvider.notifier).updateContentForUri(
            slotTab.uri,
            text,
            recordUndo: recordUndo,
          );
    } else {
      ref.read(editorProvider.notifier).updateContent(text, recordUndo: recordUndo);
    }
  }

  @override
  void dispose() {
    widget.onToolbarTargetDisposed?.call(_controller);
    if (_activeSegmentController != null) {
      widget.onToolbarTargetDisposed?.call(_activeSegmentController!);
    }
    _highlightTimer?.cancel();
    _controller.removeListener(_onTextChanged);
    _controller.dispose();
    _undoController.dispose();
    _sourceFocusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _requestKeyboardForSource() {
    void trigger() {
      if (!mounted) return;
      final ctx = _textFieldKey.currentContext;
      EditableTextState? editableState;
      if (ctx != null) {
        void visitor(Element element) {
          if (editableState != null) return;
          if (element is StatefulElement && element.state is EditableTextState) {
            editableState = element.state as EditableTextState;
            return;
          }
          element.visitChildren(visitor);
        }

        ctx.visitChildElements(visitor);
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

  void _focusSourceEnd() {
    if (!_sourceFocusNode.hasFocus) {
      _sourceFocusNode.requestFocus();
    }
    _controller.selection = TextSelection.collapsed(offset: _controller.text.length);
    _requestKeyboardForSource();
  }

  void _scrollToOffset(int offset) {
    if (!_scrollController.hasClients) return;
    final text = _controller.text;
    if (offset < 0 || offset > text.length) return;
    final textBefore = text.substring(0, offset);
    final linesBefore = '\n'.allMatches(textBefore).length;
    final targetY = (linesBefore * 22.0 - 60.0).clamp(0.0, _scrollController.position.maxScrollExtent);
    _scrollController.animateTo(
      targetY,
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeOutCubic,
    );
  }

  void _applyActiveHighlight(EditorState editorState) {
    final range = editorState.activeHighlightRange;
    if (range == null) {
      _controller.updateActiveHighlight(null, null);
      return;
    }
    if (range.isValid && range.start <= _controller.text.length) {
      final clampedStart = range.start.clamp(0, _controller.text.length);
      final clampedEnd = range.end.clamp(clampedStart, _controller.text.length);
      _controller.selection = TextSelection(
        baseOffset: clampedStart,
        extentOffset: clampedEnd,
      );
      _scrollToOffset(clampedStart);
    }
    _controller.updateActiveHighlight(range, editorState.activeHighlightColor);

    if (editorState.isReplacementHighlight) {
      _highlightTimer?.cancel();
      _highlightTimer = Timer(const Duration(milliseconds: 6000), () {
        if (mounted) {
          _controller.updateActiveHighlight(null, null);
          ref.read(editorProvider.notifier).clearHighlight();
        }
      });
    }
  }

  void _syncFromProvider() {
    final editorState = ref.read(editorProvider);
    final slotTab = editorState.tabForSlot(widget.slot);
    if (slotTab != null && slotTab.uri != _lastLoadedUri) {
      _lastLoadedUri = slotTab.uri;
      _activeWebLink = null;
      _dismissedWebLinkKey = null;
      if (_controller.text != slotTab.content) {
        _isUpdatingFromProvider = true;
        _controller.text = slotTab.content;
        _controller.grammarIssues = GrammarService.instance.analyze(slotTab.content);
        _lastWordCount = slotTab.content.trim().isEmpty
            ? 0
            : slotTab.content.trim().split(RegExp(r'\s+')).length;
        _isUpdatingFromProvider = false;
      }
    }
    final isTargetedHighlight = editorState.activeHighlightSlot == null ||
        editorState.activeHighlightSlot == widget.slot;
    if (editorState.activeHighlightRange != null && isTargetedHighlight) {
      _applyActiveHighlight(editorState);
    }
  }

  void _onTextChanged() {
    if (_isUpdatingFromProvider) return;

    final text = _controller.text;
    final selection = _controller.selection;

    // Track pacing words delta
    final currentWordCount = text.trim().isEmpty ? 0 : text.trim().split(RegExp(r'\s+')).length;
    if (_lastLoadedUri != null && _lastWordCount != currentWordCount) {
      ref.read(pacingProvider.notifier).logEditDelta(_lastWordCount, currentWordCount);
      _lastWordCount = currentWordCount;
    }

    int line = 1;
    int column = 1;

    if (selection.isValid && selection.baseOffset >= 0) {
      final safeOffset = selection.baseOffset.clamp(0, text.length);
      final textBeforeCursor = text.substring(0, safeOffset);
      final newLines = '\n'.allMatches(textBeforeCursor).length;
      line = newLines + 1;

      final lastNewLineIndex = textBeforeCursor.lastIndexOf('\n');
      column = safeOffset - (lastNewLineIndex == -1 ? 0 : lastNewLineIndex + 1) + 1;
      _updateActiveWebLink(
        ExternalLinkService.findWebLinkAtOffset(text, safeOffset),
      );
    } else {
      _updateActiveWebLink(null);
    }

    if (_currentLine != line) {
      setState(() {
        _currentLine = line;
      });
    }

    // Refresh grammar & spelling issues as author types
    _controller.grammarIssues = GrammarService.instance.analyze(text);

    _updateSlotContent(text);
    ref.read(editorProvider.notifier).updateCursorForSlot(widget.slot, line, column);
  }

  void _indent() {
    final selection = _controller.selection;
    if (!selection.isValid) return;

    if (selection.isCollapsed) {
      final offset = selection.baseOffset;
      final text = _controller.text;
      final newText = text.replaceRange(offset, offset, '  ');
      _controller.value = TextEditingValue(
        text: newText,
        selection: TextSelection.collapsed(offset: offset + 2),
      );
      _updateSlotContent(newText);
    } else {
      final text = _controller.text;
      final start = selection.start;
      final end = selection.end;

      final startLineIdx = text.lastIndexOf('\n', start - 1) + 1;
      final endLineIdx = text.indexOf('\n', end);
      final actualEnd = endLineIdx == -1 ? text.length : endLineIdx;

      final block = text.substring(startLineIdx, actualEnd);
      final lines = block.split('\n');
      final indentedLines = lines.map((l) => '  $l').join('\n');

      final newText = text.replaceRange(startLineIdx, actualEnd, indentedLines);
      _controller.value = TextEditingValue(
        text: newText,
        selection: TextSelection(
          baseOffset: startLineIdx,
          extentOffset: startLineIdx + indentedLines.length,
        ),
      );
      _updateSlotContent(newText);
    }
  }

  void _outdent() {
    final selection = _controller.selection;
    if (!selection.isValid) return;

    final text = _controller.text;
    final start = selection.start;
    final end = selection.end;

    final startLineIdx = text.lastIndexOf('\n', start - 1) + 1;
    final endLineIdx = text.indexOf('\n', end);
    final actualEnd = endLineIdx == -1 ? text.length : endLineIdx;

    final block = text.substring(startLineIdx, actualEnd);
    final lines = block.split('\n');
    final outdentedLines = lines.map((l) {
      if (l.startsWith('  ')) return l.substring(2);
      if (l.startsWith(' ')) return l.substring(1);
      if (l.startsWith('\t')) return l.substring(1);
      return l;
    }).join('\n');

    final newText = text.replaceRange(startLineIdx, actualEnd, outdentedLines);
    _controller.value = TextEditingValue(
      text: newText,
      selection: TextSelection(
        baseOffset: startLineIdx,
        extentOffset: startLineIdx + outdentedLines.length,
      ),
    );
    _updateSlotContent(newText);
  }

  void _toggleCheckboxOrQuote() {
    final selection = _controller.selection;
    if (!selection.isValid) return;

    final text = _controller.text;
    final offset = selection.baseOffset;
    final lineStart = text.lastIndexOf('\n', offset - 1) + 1;
    final lineEndIdx = text.indexOf('\n', offset);
    final lineEnd = lineEndIdx == -1 ? text.length : lineEndIdx;
    final line = text.substring(lineStart, lineEnd);

    String newLine;
    if (line.startsWith('- [ ] ')) {
      newLine = line.replaceFirst('- [ ] ', '- [x] ');
    } else if (line.startsWith('- [x] ')) {
      newLine = line.replaceFirst('- [x] ', '');
    } else if (line.startsWith('- ')) {
      newLine = line.replaceFirst('- ', '- [ ] ');
    } else {
      newLine = '- [ ] $line';
    }

    final newText = text.replaceRange(lineStart, lineEnd, newLine);
    _controller.value = TextEditingValue(
      text: newText,
      selection: TextSelection.collapsed(offset: lineStart + newLine.length),
    );
    _updateSlotContent(newText);
  }

  Future<void> _runAiAction(String action, {TextEditingController? sourceController}) async {
    final targetCtrl = sourceController ?? _controller;
    final selection = targetCtrl.selection;
    if (!selection.isValid || selection.isCollapsed) return;

    final selectedText = targetCtrl.text.substring(selection.start, selection.end);
    final fullText = _controller.text;
    final activeTab = ref.read(editorProvider).tabForSlot(widget.slot);

    // Locate the exact offset inside fullText (handles both single TextField & LiveDocumentEditor segments)
    int docStart = selection.start;
    int docEnd = selection.end;
    if (sourceController != null && sourceController != _controller) {
      final idx = fullText.indexOf(selectedText);
      if (idx == -1) return;
      docStart = idx;
      docEnd = idx + selectedText.length;
    }

    final aiService = ref.read(aiServiceProvider);
    final aiConfig = ref.read(aiProvider).config;

    if (!aiService.isModelLoaded) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: GruvboxColors.bg1,
            content: Text('Load a local AI model first in Studio / AI Assistant (Ctrl+J)', style: TextStyle(color: GruvboxColors.orange)),
          ),
        );
      }
      return;
    }

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: GruvboxColors.bg1,
          content: Text('Generating AI edit proposal...', style: TextStyle(color: GruvboxColors.aqua)),
          duration: const Duration(seconds: 1),
        ),
      );
    }

    final titleMap = {
      'grammar': 'Fix Grammar & Phrasing',
      'summarize': 'Summarize Selection',
      'expand': 'Expand Selection',
      'action_items': 'Extract Action Items',
    };

    try {
      final result = await aiService.generateQuickEdit(
        action: action,
        selectedText: selectedText,
        surroundingContext: fullText,
        config: aiConfig,
        currentDocUri: activeTab?.uri,
      );

      final cleanResult = DiffService.extractCleanAiContent(result);
      final finalContent = cleanResult.isNotEmpty ? cleanResult : result;

      final proposal = DiffService.createProposal(
        originalFullText: fullText,
        proposedReplacement: finalContent,
        selectionStart: docStart,
        selectionEnd: docEnd,
        actionTitle: '${titleMap[action] ?? "AI Edit"} (Selection)',
        targetDocUri: activeTab?.uri,
      );
      ref.read(diffProvider.notifier).showProposal(proposal);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: GruvboxColors.bg1,
            content: Text('AI error: $e', style: TextStyle(color: GruvboxColors.red)),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // Listen for tab switches, external content modifications, or grammar highlight navigation
    ref.listen<EditorState>(editorProvider, (previous, next) {
      final prevTab = previous?.tabForSlot(widget.slot);
      final nextTab = next.tabForSlot(widget.slot);
      if (nextTab != null) {
        final isUriChanged = prevTab?.uri != nextTab.uri || _lastLoadedUri != nextTab.uri;
        if (isUriChanged || _controller.text != nextTab.content) {
          _lastLoadedUri = nextTab.uri;
          if (_controller.text != nextTab.content) {
            _isUpdatingFromProvider = true;
            final currentSelection = _controller.selection;
            _controller.text = nextTab.content;
            _controller.grammarIssues = GrammarService.instance.analyze(nextTab.content);
            if (!isUriChanged &&
                currentSelection.isValid &&
                currentSelection.end <= nextTab.content.length) {
              _controller.selection = currentSelection;
            }
            _isUpdatingFromProvider = false;
          }
        }
      }

      // Highlight and jump to target issue/change range when targeted to this slot
      final isTargetedHighlight =
          next.activeHighlightSlot == null || next.activeHighlightSlot == widget.slot;
      if (next.highlightVersion != previous?.highlightVersion &&
          next.activeHighlightRange != null &&
          isTargetedHighlight) {
        _applyActiveHighlight(next);
      } else if (next.activeHighlightRange == null && previous?.activeHighlightRange != null) {
        _highlightTimer?.cancel();
        _controller.updateActiveHighlight(null, null);
      }
    });

    // Listen for Find & Replace in-document search matches and arrows navigation (scoped to this slot)
    ref.listen<FindReplaceState>(findReplaceProvider, (previous, next) {
      if (next.isVisible && next.targetSlot == widget.slot && next.matches.isNotEmpty) {
        final match = next.currentMatch;
        if (match != null) {
          _scrollToOffset(match.startOffset);
        }
        _controller.updateSearchMatches(
          matches: next.matches,
          currentIndex: next.currentMatchIndex,
        );
      } else {
        _controller.updateSearchMatches(
          matches: const [],
          currentIndex: -1,
        );
      }
    });

    ref.watch(themeProvider);
    final editorFont = ref.watch(layoutProvider.select((s) => s.editorFont));
    final isLivePreview =
        ref.watch(editorProvider.select((s) => s.viewModeForSlot(widget.slot) == EditorViewMode.live));
    final activeDocUri = ref.watch(editorProvider.select((s) => s.tabForSlot(widget.slot)?.uri));
    final activeContent = ref.watch(
      editorProvider.select((s) => s.tabForSlot(widget.slot)?.content ?? _controller.text),
    );
    final useInterleavedAssets = isLivePreview && LiveAssetParser.hasLiveBlocks(activeContent);
    if (!useInterleavedAssets) {
      _activeSegmentController = null;
    }
    final toolbarController =
        (useInterleavedAssets && _activeSegmentController != null)
            ? _activeSegmentController!
            : _controller;
    _controller.isLivePreview = isLivePreview;
    _controller.editorFont = editorFont;
    final textStyle = isLivePreview
        ? editorFont.previewBodyStyle(color: GruvboxColors.fg)
        : editorFont.editorStyle(color: GruvboxColors.fg);

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _focusThisSlot(),
      child: Focus(
        onFocusChange: (hasFocus) {
          if (hasFocus) _focusThisSlot();
        },
        child: CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true): () {
          final slotTab = ref.read(editorProvider).tabForSlot(widget.slot);
          if (slotTab?.canUndo == true) {
            ref.read(editorProvider.notifier).undoForUri(slotTab!.uri);
          } else if (_undoController.value.canUndo) {
            _undoController.undo();
          }
        },
        const SingleActivator(LogicalKeyboardKey.keyY, control: true): () {
          final slotTab = ref.read(editorProvider).tabForSlot(widget.slot);
          if (slotTab?.canRedo == true) {
            ref.read(editorProvider.notifier).redoForUri(slotTab!.uri);
          } else if (_undoController.value.canRedo) {
            _undoController.redo();
          }
        },
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true, shift: true): () {
          final slotTab = ref.read(editorProvider).tabForSlot(widget.slot);
          if (slotTab?.canRedo == true) {
            ref.read(editorProvider.notifier).redoForUri(slotTab!.uri);
          } else if (_undoController.value.canRedo) {
            _undoController.redo();
          }
        },
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): () {
          final slotTab = ref.read(editorProvider).tabForSlot(widget.slot);
          if (slotTab != null) {
            ref.read(editorProvider.notifier).saveFileByUri(slotTab.uri);
          }
        },
        // Quick Open: Ctrl+P / Cmd+P & Ctrl+O / Cmd+O
        const SingleActivator(LogicalKeyboardKey.keyP, control: true): () {
          QuickOpenDialog.show(context);
        },
        const SingleActivator(LogicalKeyboardKey.keyO, control: true): () {
          QuickOpenDialog.show(context);
        },
        // Close Active Tab: Ctrl+W
        const SingleActivator(LogicalKeyboardKey.keyW, control: true): () {
          ref.read(editorProvider.notifier).closeActiveTab();
        },
        // Cycle Open Tabs: Ctrl+Tab & Ctrl+Shift+Tab
        const SingleActivator(LogicalKeyboardKey.tab, control: true): () {
          ref.read(editorProvider.notifier).nextTab();
        },
        const SingleActivator(LogicalKeyboardKey.tab, control: true, shift: true): () {
          ref.read(editorProvider.notifier).previousTab();
        },
        // Indent / Outdent
        const SingleActivator(LogicalKeyboardKey.tab): _indent,
        const SingleActivator(LogicalKeyboardKey.tab, shift: true): _outdent,
        // Toggle Markdown Checklist: Ctrl+/
        const SingleActivator(LogicalKeyboardKey.slash, control: true): _toggleCheckboxOrQuote,
        // Markdown Bold (Ctrl+B / Cmd+B), Italic (Ctrl+I / Cmd+I), Link (Ctrl+K / Cmd+K)
        const SingleActivator(LogicalKeyboardKey.keyB, control: true): () {
          MarkdownFormattingHelper.wrapSelection(toolbarController, '**', '**');
          if (toolbarController == _controller) {
            _updateSlotContent(_controller.text);
          }
        },
        const SingleActivator(LogicalKeyboardKey.keyB, meta: true): () {
          MarkdownFormattingHelper.wrapSelection(toolbarController, '**', '**');
          if (toolbarController == _controller) {
            _updateSlotContent(_controller.text);
          }
        },
        const SingleActivator(LogicalKeyboardKey.keyI, control: true): () {
          MarkdownFormattingHelper.wrapSelection(toolbarController, '*', '*');
          if (toolbarController == _controller) {
            _updateSlotContent(_controller.text);
          }
        },
        const SingleActivator(LogicalKeyboardKey.keyI, meta: true): () {
          MarkdownFormattingHelper.wrapSelection(toolbarController, '*', '*');
          if (toolbarController == _controller) {
            _updateSlotContent(_controller.text);
          }
        },
        const SingleActivator(LogicalKeyboardKey.keyK, control: true): () {
          MarkdownFormattingHelper.wrapSelection(toolbarController, '[', '](url)');
          if (toolbarController == _controller) {
            _updateSlotContent(_controller.text);
          }
        },
        // Toggle File Explorer Sidebar: Ctrl+Shift+E / Cmd+Shift+E
        const SingleActivator(LogicalKeyboardKey.keyE, control: true, shift: true): () {
          ref.read(layoutProvider.notifier).toggleLeftPane();
        },
        const SingleActivator(LogicalKeyboardKey.keyJ, control: true): () {
          ref.read(layoutProvider.notifier).toggleRightPane();
        },
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): () {
          final slotTab = ref.read(editorProvider).tabForSlot(widget.slot);
          ref.read(findReplaceProvider.notifier).openFind(
                replaceMode: false,
                currentBuffer: _controller.text,
                targetSlot: widget.slot,
                targetUri: slotTab?.uri,
              );
        },
        const SingleActivator(LogicalKeyboardKey.keyH, control: true): () {
          final slotTab = ref.read(editorProvider).tabForSlot(widget.slot);
          ref.read(findReplaceProvider.notifier).openFind(
                replaceMode: true,
                currentBuffer: _controller.text,
                targetSlot: widget.slot,
                targetUri: slotTab?.uri,
              );
        },
        const SingleActivator(LogicalKeyboardKey.keyS, control: true, shift: true): () {
          final slotTab = ref.read(editorProvider).tabForSlot(widget.slot);
          if (slotTab != null) {
            SnapshotManagerDialog.show(
              context,
              fileUri: slotTab.uri,
              fileName: slotTab.fileName,
              currentContent: _controller.text,
            );
          }
        },
        const SingleActivator(LogicalKeyboardKey.keyF, control: true, shift: true): () {
          GlobalSearchDialog.show(context);
        },
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (ref.read(findReplaceProvider).isVisible) {
            ref.read(findReplaceProvider.notifier).close();
          } else if (ref.read(layoutProvider).isZenMode) {
            ref.read(layoutProvider.notifier).exitZenMode();
          }
        },
      },
      child: Builder(
        builder: (context) {
          final isZenMode = ref.watch(layoutProvider.select((s) => s.isZenMode));
          final paperGrain = ref.watch(layoutProvider.select((s) => s.paperGrain));
          final isDark = GruvboxColors.activeTheme.isDark;
          return ColoredBox(
            color: isZenMode ? Colors.transparent : GruvboxColors.bg,
            child: Column(
              children: [
                // Find & Replace Docked Bar (scoped to this slot)
                FindReplaceBar(
                  slot: widget.slot,
                  editorController: _controller,
                  onScrollToMatch: (start, end) {
                    _scrollToOffset(start);
                  },
                ),
                // Typesetter's Ribbon (hidden when hoisted to shared dual-pane toolbar)
                if (!isZenMode && widget.showToolbar)
                  Builder(
                    builder: (toolbarCtx) {
                      final hideForPhoneKeyboard =
                          MediaQuery.sizeOf(toolbarCtx).width < 650 &&
                              MediaQuery.viewInsetsOf(toolbarCtx).bottom > 0;
                      return ClipRect(
                        child: AnimatedSize(
                          duration: const Duration(milliseconds: 140),
                          curve: Curves.easeOutCubic,
                          alignment: Alignment.topCenter,
                          child: hideForPhoneKeyboard
                              ? const SizedBox(width: double.infinity, height: 0)
                              : MarkdownToolbar(
                                  controller: toolbarController,
                                  undoController: _undoController,
                                  onSave: () {
                                    final slotTab = ref.read(editorProvider).tabForSlot(widget.slot);
                                    if (slotTab != null) {
                                      ref.read(editorProvider.notifier).saveFileByUri(slotTab.uri);
                                    }
                                    if (slotTab != null && context.mounted) {
                                      ScaffoldMessenger.of(context).hideCurrentSnackBar();
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(
                                          backgroundColor: GruvboxColors.bg1,
                                          duration: const Duration(seconds: 1),
                                          content: Text(
                                            'Saved ${slotTab.fileName}',
                                            style: TextStyle(color: GruvboxColors.green),
                                          ),
                                        ),
                                      );
                                    }
                                  },
                                ),
                        ),
                      );
                    },
                  ),

                // Cotton-Rag Manuscript Surface & Seamless Margin Gutter
                Expanded(
                  child: PaperGrainSurface(
                    intensity: isZenMode ? 0.0 : paperGrain.value,
                    backgroundColor: isZenMode ? Colors.transparent : GruvboxColors.bg,
                    isDark: isDark,
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final showGutter = !isZenMode;
                        final showOuterGutter = showGutter && !useInterleavedAssets;
                        final textScaler = MediaQuery.textScalerOf(context);
                        final verticalPad = (isZenMode || isLivePreview) ? 20.0 : 12.0;
                        final horizontalPad = isLivePreview ? 24.0 : (isZenMode ? 24.0 : 14.0);
                        final lineCountForWidth = _getLineStartOffsets(
                          useInterleavedAssets ? activeContent : _controller.text,
                        ).length;
                        final gutterWidth = showGutter
                            ? EditorLineGutterLayout.computeGutterWidth(
                                lineCount: lineCountForWidth,
                                textScaler: textScaler,
                              )
                            : 0.0;
                        final viewportHeight =
                            (constraints.maxHeight - verticalPad * 2).clamp(0.0, double.infinity);
                        // Calculate available width for text inside the editor padding
                        final editorWidth = (constraints.maxWidth -
                                (showOuterGutter ? gutterWidth : 0.0) -
                                (horizontalPad * 2))
                            .clamp(100.0, 5000.0);

                        return TextFieldTapRegion(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              // Seamless Margin Gutter (Source, Split, and Standard Live modes; hidden in Zen Mode)
                              if (showOuterGutter)
                                GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: _focusSourceEnd,
                                  child: Padding(
                                    padding: EdgeInsets.symmetric(vertical: verticalPad),
                                    child: SizedBox(
                                      width: gutterWidth,
                                      height: viewportHeight,
                                      child: AnimatedBuilder(
                                        animation: Listenable.merge([_scrollController, _controller]),
                                        builder: (context, _) {
                                          final lineStarts = _getLineStartOffsets(_controller.text);
                                          return ClipRect(
                                            child: CustomPaint(
                                              key: _gutterKey,
                                              size: Size(gutterWidth, viewportHeight),
                                              painter: EditorLineGutterPainter(
                                                textFieldKey: _textFieldKey,
                                                gutterKey: _gutterKey,
                                                text: _controller.text,
                                                lineStartOffsets: lineStarts,
                                                currentLine: _currentLine,
                                                scrollOffset: _scrollController.hasClients
                                                    ? _scrollController.offset
                                                    : 0.0,
                                                editorWidth: editorWidth,
                                                viewportHeight: viewportHeight,
                                                editorTextStyle: textStyle,
                                                textScaler: textScaler,
                                                normalColor:
                                                    GruvboxColors.fgMuted.withValues(alpha: 0.62),
                                                activeColor: GruvboxColors.accent,
                                                overlaySignature: Object.hash(
                                                  isLivePreview,
                                                  _controller.value.composing,
                                                  _controller.searchMatches.length,
                                                  _controller.currentSearchMatchIndex,
                                                  _controller.activeHighlightRange,
                                                ),
                                              ),
                                            ),
                                          );
                                        },
                                      ),
                                    ),
                                  ),
                                ),

                            // Text field or Interleaved Live Asset Document Editor
                            Expanded(
                              child: useInterleavedAssets
                                  ? LiveDocumentEditor(
                                      text: activeContent,
                                      currentDocUri: activeDocUri,
                                      textStyle: textStyle,
                                      editorFont: editorFont,
                                      scrollController: _scrollController,
                                      horizontalPad: horizontalPad,
                                      verticalPad: verticalPad,
                                      showLineNumbers: showGutter,
                                      gutterWidth: gutterWidth,
                                      currentLine: _currentLine,
                                      grammarIssues: _controller.grammarIssues,
                                      searchMatches: _controller.searchMatches,
                                      currentSearchMatchIndex: _controller.currentSearchMatchIndex,
                                      activeHighlightRange: _controller.activeHighlightRange,
                                      activeHighlightColor: _controller.activeHighlightColor,
                                      onActiveControllerChanged: (segCtrl) {
                                        if (_activeSegmentController != segCtrl && mounted) {
                                          setState(() {
                                            _activeSegmentController = segCtrl;
                                          });
                                          _notifyToolbarTarget();
                                        }
                                      },
                                      onDocumentChanged: (newFullText) {
                                        final currentWordCount = newFullText.trim().isEmpty
                                            ? 0
                                            : newFullText.trim().split(RegExp(r'\s+')).length;
                                        if (_lastLoadedUri != null && _lastWordCount != currentWordCount) {
                                          ref
                                              .read(pacingProvider.notifier)
                                              .logEditDelta(_lastWordCount, currentWordCount);
                                          _lastWordCount = currentWordCount;
                                        }
                                        _isUpdatingFromProvider = true;
                                        _controller.text = newFullText;
                                        _controller.grammarIssues =
                                            GrammarService.instance.analyze(newFullText);
                                        _isUpdatingFromProvider = false;
                                        _updateSlotContent(newFullText);
                                      },
                                      onCursorChanged: (line, col) {
                                        if (_currentLine != line && mounted) {
                                          setState(() {
                                            _currentLine = line;
                                          });
                                        }
                                        ref.read(editorProvider.notifier).updateCursorForSlot(
                                              widget.slot,
                                              line,
                                              col,
                                            );
                                      },
                                      onCursorWebLinkChanged: _updateActiveWebLink,
                                      onCtrlClickWebLink: (link) {
                                        ExternalLinkService.confirmAndOpenUrl(
                                          context,
                                          link.urlString,
                                          linkLabel: link.displayLabel,
                                        );
                                      },
                                      contextMenuBuilder: (context, editableTextState) {
                                        final List<ContextMenuButtonItem> buttonItems =
                                            editableTextState.contextMenuButtonItems;
                                        final segCtrl = _activeSegmentController;
                                        final link = segCtrl != null
                                            ? _detectWebLinkForController(
                                                segCtrl,
                                                fullDocumentText: activeContent,
                                              )
                                            : _activeWebLink;
                                        final linkItems = _buildWebLinkContextMenuItems(link);
                                        if (linkItems.isNotEmpty) {
                                          buttonItems.insertAll(0, linkItems);
                                        }
                                        final sel = segCtrl?.selection;
                                        if (segCtrl != null && sel != null && sel.isValid && !sel.isCollapsed) {
                                          buttonItems.addAll([
                                            ContextMenuButtonItem(
                                              label: '🪄 Fix Grammar',
                                              onPressed: () {
                                                ContextMenuController.removeAny();
                                                _runAiAction('grammar', sourceController: segCtrl);
                                              },
                                            ),
                                            ContextMenuButtonItem(
                                              label: '📝 Summarize',
                                              onPressed: () {
                                                ContextMenuController.removeAny();
                                                _runAiAction('summarize', sourceController: segCtrl);
                                              },
                                            ),
                                            ContextMenuButtonItem(
                                              label: '💡 Expand',
                                              onPressed: () {
                                                ContextMenuController.removeAny();
                                                _runAiAction('expand', sourceController: segCtrl);
                                              },
                                            ),
                                            ContextMenuButtonItem(
                                              label: '📋 Action Items',
                                              onPressed: () {
                                                ContextMenuController.removeAny();
                                                _runAiAction('action_items', sourceController: segCtrl);
                                              },
                                            ),
                                          ]);
                                        }
                                        return AdaptiveTextSelectionToolbar.buttonItems(
                                          anchors: editableTextState.contextMenuAnchors,
                                          buttonItems: buttonItems,
                                        );
                                      },
                                    )
                                  : GestureDetector(
                                      behavior: HitTestBehavior.opaque,
                                      onTap: _focusSourceEnd,
                                      child: Padding(
                                        padding: EdgeInsets.symmetric(
                                          horizontal: horizontalPad,
                                          vertical: verticalPad,
                                        ),
                                        child: TextField(
                                          key: _textFieldKey,
                                          controller: _controller,
                                          focusNode: _sourceFocusNode,
                                          undoController: _undoController,
                                          scrollController: _scrollController,
                                          keyboardType: TextInputType.multiline,
                                          textInputAction: TextInputAction.newline,
                                          maxLines: null,
                                          expands: true,
                                          textAlignVertical: TextAlignVertical.top,
                                          onTapAlwaysCalled: true,
                                          onTap: _handleSourceTextFieldTap,
                                          style: textStyle,
                                          cursorColor: GruvboxColors.accent,
                                          cursorWidth: 1.75,
                                          cursorRadius: const Radius.circular(1),
                                          spellCheckConfiguration: (!kIsWeb &&
                                                  !Platform.environment.containsKey('FLUTTER_TEST') &&
                                                  (Platform.isAndroid || Platform.isIOS))
                                              ? const SpellCheckConfiguration()
                                              : const SpellCheckConfiguration.disabled(),
                                          decoration: const InputDecoration(
                                            border: InputBorder.none,
                                            focusedBorder: InputBorder.none,
                                            enabledBorder: InputBorder.none,
                                            isDense: true,
                                            filled: false,
                                            contentPadding: EdgeInsets.zero,
                                          ),
                                        contextMenuBuilder: (context, editableTextState) {
                                          final List<ContextMenuButtonItem> buttonItems =
                                              editableTextState.contextMenuButtonItems;

                                          final link = _detectWebLinkForController(_controller);
                                          final linkItems = _buildWebLinkContextMenuItems(link);
                                          if (linkItems.isNotEmpty) {
                                            buttonItems.insertAll(0, linkItems);
                                          }

                                          final selection = _controller.selection;
                                          final hasSelection =
                                              selection.isValid && !selection.isCollapsed;

                                          if (hasSelection) {
                                            buttonItems.addAll([
                                              ContextMenuButtonItem(
                                                label: '🪄 Fix Grammar',
                                                onPressed: () {
                                                  ContextMenuController.removeAny();
                                                  _runAiAction('grammar');
                                                },
                                              ),
                                              ContextMenuButtonItem(
                                                label: '📝 Summarize',
                                                onPressed: () {
                                                  ContextMenuController.removeAny();
                                                  _runAiAction('summarize');
                                                },
                                              ),
                                              ContextMenuButtonItem(
                                                label: '💡 Expand',
                                                onPressed: () {
                                                  ContextMenuController.removeAny();
                                                  _runAiAction('expand');
                                                },
                                              ),
                                              ContextMenuButtonItem(
                                                label: '📋 Action Items',
                                                onPressed: () {
                                                  ContextMenuController.removeAny();
                                                  _runAiAction('action_items');
                                                },
                                              ),
                                            ]);
                                          }

                                          return AdaptiveTextSelectionToolbar.buttonItems(
                                            anchors: editableTextState.contextMenuAnchors,
                                            buttonItems: buttonItems,
                                          );
                                        },
                                      ),
                                    ),
                                  ),
                            ),
                        ],
                      ),
                    );
                    },
                  ),
                ),
              ),

                // Cursor-detected web hyperlink bar (mobile- and desktop-friendly)
                if (_activeWebLink != null &&
                    _dismissedWebLinkKey != _webLinkKey(_activeWebLink!))
                  _buildOpenUrlPill(_activeWebLink!),

                // Docked Mobile Keyboard Accessory Bar on mobile / narrow screens
                // (gated by showMobileAccessoryBar so dual-pane never renders two bars)
                if (!isZenMode && widget.showMobileAccessoryBar)
                  Builder(
                    builder: (barCtx) {
                      final isMobileDevice = !kIsWeb && (Platform.isAndroid || Platform.isIOS);
                      final screenWidth = MediaQuery.sizeOf(barCtx).width;
                      final isNarrowScreen = screenWidth < 650;
                      final isKeyboardVisible = MediaQuery.viewInsetsOf(barCtx).bottom > 0;

                      if (isMobileDevice || isNarrowScreen || isKeyboardVisible) {
                        return MobileKeyboardAccessoryBar(
                          controller: toolbarController,
                          undoController: _undoController,
                          onDismissKeyboard: isKeyboardVisible
                              ? () => FocusScope.of(barCtx).unfocus()
                              : null,
                        );
                      }
                      return const SizedBox.shrink();
                    },
                  ),
              ],
            ),
          );
        },
      ),
        ),
      ),
    );
  }
}
