import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:quill_papyrus_ai/models/file_node.dart';
import 'package:quill_papyrus_ai/models/manuscript_metadata.dart';
import 'package:quill_papyrus_ai/providers/ai_provider.dart';
import 'package:quill_papyrus_ai/providers/editor_provider.dart';
import 'package:quill_papyrus_ai/providers/theme_provider.dart';
import 'package:quill_papyrus_ai/providers/workspace_provider.dart';
import 'package:quill_papyrus_ai/services/corkboard_service.dart';
import 'package:quill_papyrus_ai/theme/app_materials.dart';
import 'package:quill_papyrus_ai/theme/app_typography.dart';
import 'package:quill_papyrus_ai/theme/gruvbox_theme.dart';
import 'package:quill_papyrus_ai/widgets/common/atelier_marks.dart';

class CorkboardView extends ConsumerStatefulWidget {
  final FileNode folderNode;

  const CorkboardView({
    super.key,
    required this.folderNode,
  });

  @override
  ConsumerState<CorkboardView> createState() => _CorkboardViewState();
}

class _CorkboardViewState extends ConsumerState<CorkboardView> {
  List<CorkboardCardData> _cards = [];
  bool _isLoading = true;

  // Inline synopsis editing state
  String? _editingUri;
  final TextEditingController _inlineController = TextEditingController();
  final FocusNode _inlineFocusNode = FocusNode();
  bool _isSavingInline = false;

  // AI summarization state
  final Set<String> _summarizingUris = {};
  bool _isBatchSummarizing = false;
  int _batchCompleted = 0;
  int _batchTotal = 0;

  @override
  void initState() {
    super.initState();
    _loadCards();
  }

  @override
  void dispose() {
    _inlineController.dispose();
    _inlineFocusNode.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant CorkboardView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.folderNode.uri != widget.folderNode.uri ||
        oldWidget.folderNode.children.length != widget.folderNode.children.length) {
      _cancelInlineEdit();
      _loadCards();
    }
  }

  CorkboardService _buildService() {
    final storage = ref.read(safStorageServiceProvider);
    final aiService = ref.read(aiServiceProvider);
    final aiConfig = ref.read(aiProvider).config;
    return CorkboardService(
      readFile: storage.readFile,
      writeFile: storage.writeFile,
      generateAiSummary: (fileName, plainContent) => aiService.summarizeFileScenes(
        fileName,
        plainContent,
        config: aiConfig,
      ),
    );
  }

  Map<String, String> _openTabContentMap() {
    final tabs = ref.read(editorProvider).tabs;
    return {
      for (final tab in tabs)
        if (!tab.isPdf) tab.uri: tab.content,
    };
  }

  Future<void> _loadCards() async {
    setState(() => _isLoading = true);
    final service = _buildService();
    final cards = await service.loadCards(
      widget.folderNode.children,
      openTabContents: _openTabContentMap(),
    );

    if (mounted) {
      setState(() {
        _cards = cards;
        _isLoading = false;
      });
    }
  }

  void _syncLiveTabChanges(EditorState? previous, EditorState next) {
    if (_cards.isEmpty) return;

    final prevByUri = {
      if (previous != null)
        for (final tab in previous.tabs)
          if (!tab.isPdf) tab.uri: tab.content,
    };

    bool anyChanged = false;
    final updatedCards = List<CorkboardCardData>.from(_cards);

    for (final tab in next.tabs) {
      if (tab.isPdf) continue;
      if (prevByUri[tab.uri] == tab.content) continue;

      final idx = updatedCards.indexWhere((c) => c.file.uri == tab.uri);
      if (idx == -1) continue;

      final card = updatedCards[idx];
      final meta = ManuscriptMetadata.extractFromMarkdown(
        tab.content,
        fallbackTitle: card.file.name,
      );
      updatedCards[idx] = card.copyWith(
        metadata: meta,
        wordCount: CorkboardService.countWords(tab.content),
      );
      anyChanged = true;
    }

    if (anyChanged && mounted) {
      setState(() => _cards = updatedCards);
    }
  }

  Future<void> _syncUpdatedFilesToApp(Map<String, String> updatedContents) async {
    final editorNotifier = ref.read(editorProvider.notifier);
    final workspaceNotifier = ref.read(workspaceProvider.notifier);

    for (final entry in updatedContents.entries) {
      workspaceNotifier.updateFileMetadata(entry.key, entry.value);
      await editorNotifier.reloadFile(entry.key);
    }
  }

  Future<void> _onReorder(int oldIndex, int newIndex) async {
    setState(() {
      final item = _cards.removeAt(oldIndex);
      _cards.insert(newIndex, item);
      _cards = [
        for (var i = 0; i < _cards.length; i++)
          _cards[i].copyWith(
            metadata: _cards[i].metadata.copyWith(order: i + 1),
          ),
      ];
    });

    final service = _buildService();
    final updatedContents = await service.persistCardOrder(
      orderedFiles: _cards.map((c) => c.file).toList(),
      openTabContents: _openTabContentMap(),
    );
    if (updatedContents.isNotEmpty) {
      await _syncUpdatedFilesToApp(updatedContents);
    }
  }

  void _startInlineEdit(CorkboardCardData card) {
    setState(() {
      _editingUri = card.file.uri;
      _inlineController.text = card.metadata.synopsis ?? '';
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _inlineFocusNode.requestFocus();
    });
  }

  void _cancelInlineEdit() {
    if (_editingUri == null) return;
    setState(() {
      _editingUri = null;
      _inlineController.clear();
    });
  }

  Future<void> _saveInlineEdit(CorkboardCardData card) async {
    if (_isSavingInline) return;
    setState(() => _isSavingInline = true);

    try {
      final service = _buildService();
      final openTabs = _openTabContentMap();
      final newContent = await service.updateCardSynopsis(
        uri: card.file.uri,
        fallbackTitle: card.file.name,
        synopsis: _inlineController.text,
        currentContentOverride: openTabs[card.file.uri],
      );

      final updatedMeta = ManuscriptMetadata.extractFromMarkdown(
        newContent,
        fallbackTitle: card.file.name,
      );

      await _syncUpdatedFilesToApp({card.file.uri: newContent});

      if (mounted) {
        setState(() {
          final idx = _cards.indexWhere((c) => c.file.uri == card.file.uri);
          if (idx != -1) {
            _cards[idx] = _cards[idx].copyWith(
              metadata: updatedMeta,
              wordCount: CorkboardService.countWords(newContent),
            );
          }
          _editingUri = null;
          _isSavingInline = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isSavingInline = false);
        _showNotice('Could not save summary: $e');
      }
    }
  }

  Future<void> _summarizeSingleCard(CorkboardCardData card) async {
    if (_summarizingUris.contains(card.file.uri) || _isBatchSummarizing) return;

    setState(() => _summarizingUris.add(card.file.uri));
    try {
      final service = _buildService();
      final openTabs = _openTabContentMap();
      final result = await service.generateSummaryForCard(
        file: card.file,
        currentContentOverride: openTabs[card.file.uri],
      );

      if (!mounted) return;

      if (result.aiUnavailable) {
        _showNotice(
          'No local AI model loaded. Load a model in the AI tab (or start LM Studio) to generate summaries.',
        );
        return;
      }

      if (result.updatedContent != null) {
        await _syncUpdatedFilesToApp({card.file.uri: result.updatedContent!});
        final updatedMeta = ManuscriptMetadata.extractFromMarkdown(
          result.updatedContent!,
          fallbackTitle: card.file.name,
        );
        if (mounted) {
          setState(() {
            final idx = _cards.indexWhere((c) => c.file.uri == card.file.uri);
            if (idx != -1) {
              _cards[idx] = _cards[idx].copyWith(
                metadata: updatedMeta,
                wordCount: CorkboardService.countWords(result.updatedContent!),
              );
            }
          });
        }
      } else {
        _showNotice('Document is empty — add some content before summarizing.');
      }
    } finally {
      if (mounted) {
        setState(() => _summarizingUris.remove(card.file.uri));
      }
    }
  }

  Future<void> _summarizeFolder({required bool onlyMissing}) async {
    if (_isBatchSummarizing || _cards.isEmpty) return;

    _cancelInlineEdit();
    setState(() {
      _isBatchSummarizing = true;
      _batchCompleted = 0;
      _batchTotal = _cards.length;
    });

    try {
      final service = _buildService();
      final batch = await service.generateSummariesForFolder(
        cards: List<CorkboardCardData>.from(_cards),
        onlyMissing: onlyMissing,
        openTabContents: _openTabContentMap(),
        onProgress: (completed, total, _) {
          if (mounted) {
            setState(() {
              _batchCompleted = completed;
              _batchTotal = total;
            });
          }
        },
      );

      if (batch.updatedContents.isNotEmpty) {
        await _syncUpdatedFilesToApp(batch.updatedContents);
        await _loadCards();
      }

      if (!mounted) return;

      if (batch.aiUnavailable) {
        _showNotice(
          'No local AI model loaded. Load a model in the AI tab (or start LM Studio) to generate summaries.',
        );
      } else if (batch.updatedCount == 0) {
        _showNotice(
          onlyMissing
              ? 'All documents already have summaries.'
              : 'No non-empty documents found to summarize.',
        );
      } else {
        _showNotice(
          'Updated ${batch.updatedCount} ${batch.updatedCount == 1 ? 'summary' : 'summaries'}.',
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isBatchSummarizing = false);
      }
    }
  }

  void _showNotice(String message) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          duration: const Duration(seconds: 4),
          behavior: SnackBarBehavior.floating,
        ),
      );
  }

  Color _getStatusColor(SceneDraftStatus status) {
    switch (status) {
      case SceneDraftStatus.idea:
        return GruvboxColors.fgMuted;
      case SceneDraftStatus.draft:
        return GruvboxColors.accent;
      case SceneDraftStatus.revised:
        return GruvboxColors.orange;
      case SceneDraftStatus.polished:
        return GruvboxColors.green;
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(themeProvider);
    ref.listen<EditorState>(editorProvider, _syncLiveTabChanges);

    final isDark = GruvboxColors.activeTheme.isDark;

    if (_isLoading) {
      return ColoredBox(
        color: GruvboxColors.bgHard,
        child: Center(
          child: CircularProgressIndicator(color: GruvboxColors.accent, strokeWidth: 2),
        ),
      );
    }

    if (_cards.isEmpty) {
      return ColoredBox(
        color: GruvboxColors.bgHard,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24.0),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                FountainNibMark(size: 32, color: GruvboxColors.fgMuted),
                const SizedBox(height: 12),
                Text(
                  'No markdown documents in this folder',
                  textAlign: TextAlign.center,
                  style: AppTypography.sectionTitle(GruvboxColors.fg, fontSize: 15),
                ),
                const SizedBox(height: 4),
                Text(
                  'Create `.md` files in "${widget.folderNode.name}" to arrange document cards.',
                  textAlign: TextAlign.center,
                  style: AppTypography.uiLabel(GruvboxColors.fgMuted, fontSize: 12),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return ColoredBox(
      color: GruvboxColors.bgHard,
      child: Column(
        children: [
          _buildBoardHeader(),
          Expanded(
            child: ReorderableListView.builder(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
              itemCount: _cards.length,
              onReorderItem: _onReorder,
              proxyDecorator: (child, index, animation) {
                return AnimatedBuilder(
                  animation: animation,
                  builder: (context, _) {
                    final t = Curves.easeOutCubic.transform(animation.value);
                    return Transform.scale(
                      scale: 1.0 + (0.024 * t),
                      child: Material(
                        color: Colors.transparent,
                        elevation: 10 * t,
                        shadowColor: Colors.black54,
                        borderRadius: BorderRadius.circular(8),
                        child: child,
                      ),
                    );
                  },
                );
              },
              itemBuilder: (context, index) {
                final card = _cards[index];
                return _buildIndexCard(card, index, isDark: isDark);
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBoardHeader() {
    final missingCount = _cards
        .where((c) => c.metadata.synopsis == null || c.metadata.synopsis!.trim().isEmpty)
        .length;

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 8, 10, 8),
      decoration: BoxDecoration(
        color: GruvboxColors.bgHard,
        border: Border(
          bottom: BorderSide(color: GruvboxColors.subtleDivider, width: 0.75),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: _isBatchSummarizing
                ? Row(
                    children: [
                      SizedBox(
                        width: 12,
                        height: 12,
                        child: CircularProgressIndicator(
                          strokeWidth: 1.75,
                          color: GruvboxColors.accent,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Summarizing $_batchCompleted/$_batchTotal...',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypography.uiLabel(GruvboxColors.fg2, fontSize: 11.5),
                        ),
                      ),
                    ],
                  )
                : Text(
                    '${widget.folderNode.name}  •  ${_cards.length} ${_cards.length == 1 ? 'doc' : 'docs'}'
                    '${missingCount > 0 ? ' · $missingCount without summary' : ''}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.uiLabel(GruvboxColors.fgMuted, fontSize: 11.5),
                  ),
          ),
          PopupMenuButton<bool>(
            enabled: !_isBatchSummarizing,
            tooltip: 'Auto-summarize with local AI',
            color: GruvboxColors.bg1,
            onSelected: (onlyMissing) => _summarizeFolder(onlyMissing: onlyMissing),
            itemBuilder: (context) => [
              PopupMenuItem<bool>(
                value: true,
                child: Row(
                  children: [
                    Icon(Icons.auto_awesome_rounded, size: 15, color: GruvboxColors.accent),
                    const SizedBox(width: 8),
                    Text(
                      'Summarize Missing ($missingCount)',
                      style: AppTypography.uiLabel(GruvboxColors.fg0, fontSize: 12.5),
                    ),
                  ],
                ),
              ),
              PopupMenuItem<bool>(
                value: false,
                child: Row(
                  children: [
                    Icon(Icons.refresh_rounded, size: 15, color: GruvboxColors.fg2),
                    const SizedBox(width: 8),
                    Text(
                      'Regenerate All (${_cards.length})',
                      style: AppTypography.uiLabel(GruvboxColors.fg0, fontSize: 12.5),
                    ),
                  ],
                ),
              ),
            ],
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: GruvboxColors.accent.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(5),
                border: Border.all(
                  color: GruvboxColors.accent.withValues(alpha: 0.35),
                  width: 0.75,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.auto_awesome_rounded, size: 13, color: GruvboxColors.accent),
                  const SizedBox(width: 5),
                  Text(
                    'Summarize',
                    style: AppTypography.uiLabel(
                      GruvboxColors.accent,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 4),
          IconButton(
            onPressed: _isBatchSummarizing ? null : _loadCards,
            tooltip: 'Refresh board',
            icon: Icon(Icons.refresh_rounded, size: 16, color: GruvboxColors.fgMuted),
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            padding: EdgeInsets.zero,
            visualDensity: VisualDensity.compact,
          ),
        ],
      ),
    );
  }

  /// Archival unruled cotton-rag 3x5 index card (4% visible parchment fiber, NO ruled horizontal lines).
  Widget _buildIndexCard(
    CorkboardCardData card,
    int index, {
    required bool isDark,
  }) {
    final file = card.file;
    final meta = card.metadata;
    final wordCount = card.wordCount;
    final statusColor = _getStatusColor(meta.status);
    final isEditing = _editingUri == file.uri;
    final isSummarizing = _summarizingUris.contains(file.uri);
    final hasSynopsis = meta.synopsis != null && meta.synopsis!.trim().isNotEmpty;

    return Container(
      key: ValueKey(file.uri),
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: GruvboxColors.bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: isEditing ? GruvboxColors.accent.withValues(alpha: 0.6) : GruvboxColors.hairlineBorder,
          width: isEditing ? 1.1 : 0.85,
        ),
        boxShadow: AppMaterials.paperSheetShadows(isDark: isDark),
      ),
      clipBehavior: Clip.antiAlias,
      child: PaperGrainSurface(
        intensity: 0.04,
        backgroundColor: GruvboxColors.bg,
        isDark: isDark,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: isEditing
                ? null
                : () {
                    ref.read(editorProvider.notifier).openFile(file.uri, file.name);
                  },
            child: Padding(
              padding: const EdgeInsets.all(14.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Top card header: Rubber-stamp status badge, POV, Timeline, Card Actions, Grip
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: statusColor.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(3.5),
                          border: Border.all(
                            color: statusColor.withValues(alpha: 0.45),
                            width: 0.75,
                          ),
                        ),
                        child: Text(
                          meta.status.label.toUpperCase(),
                          style: AppTypography.uiLabel(
                            statusColor,
                            fontSize: 9.5,
                            fontWeight: FontWeight.w700,
                          ).copyWith(letterSpacing: 0.8),
                        ),
                      ),
                      if (meta.pov != null && meta.pov!.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        Flexible(
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: GruvboxColors.bg1.withValues(alpha: 0.7),
                              borderRadius: BorderRadius.circular(3.5),
                              border: Border.all(color: GruvboxColors.subtleDivider, width: 0.65),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.person_outline_rounded,
                                    size: 11, color: GruvboxColors.fgMuted),
                                const SizedBox(width: 3),
                                Flexible(
                                  child: Text(
                                    meta.pov!,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: AppTypography.uiLabel(
                                      GruvboxColors.fg2,
                                      fontSize: 10,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                      if (meta.timeline != null && meta.timeline!.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            meta.timeline!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTypography.uiLabel(GruvboxColors.fgMuted, fontSize: 10.5),
                          ),
                        ),
                      ],
                      const Spacer(),
                      if (isSummarizing)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          child: SizedBox(
                            width: 13,
                            height: 13,
                            child: CircularProgressIndicator(
                              strokeWidth: 1.75,
                              color: GruvboxColors.accent,
                            ),
                          ),
                        )
                      else ...[
                        IconButton(
                          onPressed: _isBatchSummarizing ? null : () => _summarizeSingleCard(card),
                          tooltip: 'Generate summary with local AI',
                          icon: Icon(
                            Icons.auto_awesome_rounded,
                            size: 14,
                            color: GruvboxColors.accent.withValues(alpha: 0.85),
                          ),
                          constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
                          padding: EdgeInsets.zero,
                          visualDensity: VisualDensity.compact,
                        ),
                        IconButton(
                          onPressed: isEditing ? _cancelInlineEdit : () => _startInlineEdit(card),
                          tooltip: isEditing ? 'Cancel editing' : 'Edit summary',
                          icon: Icon(
                            isEditing ? Icons.close_rounded : Icons.edit_outlined,
                            size: 14,
                            color: GruvboxColors.fgMuted,
                          ),
                          constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
                          padding: EdgeInsets.zero,
                          visualDensity: VisualDensity.compact,
                        ),
                      ],
                      const SizedBox(width: 2),
                      Icon(
                        Icons.drag_indicator_rounded,
                        color: GruvboxColors.fgMuted.withValues(alpha: 0.65),
                        size: 16,
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),

                  // Editorial Serif Scene Title
                  Text(
                    meta.title.isNotEmpty ? meta.title : file.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.sectionTitle(
                      GruvboxColors.fg0,
                      fontSize: 15.5,
                    ),
                  ),
                  const SizedBox(height: 6),

                  // Unruled Synopsis Body or Inline Editor
                  if (isEditing)
                    _buildInlineSynopsisEditor(card)
                  else
                    GestureDetector(
                      onTap: () => _startInlineEdit(card),
                      child: Text(
                        hasSynopsis
                            ? meta.synopsis!
                            : 'No summary recorded yet. Click to add or use AI summarize.',
                        style: EditorFontFamily.literaryProse
                            .previewBodyStyle(
                              color: hasSynopsis ? GruvboxColors.fg2 : GruvboxColors.fgMuted,
                              fontSizeOverride: 13.0,
                            )
                            .copyWith(
                              height: 1.48,
                              fontStyle: hasSynopsis ? FontStyle.normal : FontStyle.italic,
                            ),
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  const SizedBox(height: 12),

                  // Colophon Footer: Tabular Word Count & Target Progress
                  Row(
                    children: [
                      Text(
                        'DOC ${(index + 1).toString().padLeft(2, '0')}',
                        style: AppTypography.tabularMetric(
                          GruvboxColors.fgMuted.withValues(alpha: 0.7),
                          fontSize: 10,
                        ).copyWith(letterSpacing: 0.7),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        '$wordCount words',
                        style: AppTypography.tabularMetric(
                          GruvboxColors.fgMuted,
                          fontSize: 11,
                        ),
                      ),
                      if (meta.targetWords != null && meta.targetWords! > 0) ...[
                        Text(
                          ' / ${meta.targetWords}',
                          style: AppTypography.tabularMetric(
                            GruvboxColors.fgMuted.withValues(alpha: 0.7),
                            fontSize: 11,
                            fontWeight: FontWeight.w400,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(2),
                            child: LinearProgressIndicator(
                              value: (wordCount / meta.targetWords!).clamp(0.0, 1.0),
                              minHeight: 3,
                              backgroundColor: GruvboxColors.bg2,
                              valueColor: AlwaysStoppedAnimation<Color>(
                                wordCount >= meta.targetWords!
                                    ? GruvboxColors.green
                                    : GruvboxColors.accent,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildInlineSynopsisEditor(CorkboardCardData card) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        TextField(
          controller: _inlineController,
          focusNode: _inlineFocusNode,
          minLines: 2,
          maxLines: 4,
          style: EditorFontFamily.literaryProse.previewBodyStyle(
            color: GruvboxColors.fg0,
            fontSizeOverride: 13.0,
          ),
          decoration: InputDecoration(
            hintText: 'Write a brief summary of this document...',
            hintStyle: TextStyle(color: GruvboxColors.fgMuted, fontSize: 12.5),
            filled: true,
            fillColor: GruvboxColors.bg1.withValues(alpha: 0.6),
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(6),
              borderSide: BorderSide(color: GruvboxColors.subtleDivider),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(6),
              borderSide: BorderSide(color: GruvboxColors.accent, width: 1.1),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            TextButton(
              onPressed: _isSavingInline ? null : _cancelInlineEdit,
              style: TextButton.styleFrom(
                foregroundColor: GruvboxColors.fgMuted,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text('Cancel', style: TextStyle(fontSize: 11.5)),
            ),
            const SizedBox(width: 6),
            FilledButton(
              onPressed: _isSavingInline ? null : () => _saveInlineEdit(card),
              style: FilledButton.styleFrom(
                backgroundColor: GruvboxColors.accent,
                foregroundColor: GruvboxColors.bgHard,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: _isSavingInline
                  ? SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.75,
                        color: GruvboxColors.bgHard,
                      ),
                    )
                  : const Text('Save', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600)),
            ),
          ],
        ),
      ],
    );
  }
}
