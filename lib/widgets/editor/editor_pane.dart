import 'dart:io' show File, Platform;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:quill_papyrus_ai/models/editor_tab.dart';
import 'package:quill_papyrus_ai/models/file_node.dart';
import 'package:quill_papyrus_ai/providers/editor_provider.dart';
import 'package:quill_papyrus_ai/providers/find_replace_provider.dart';
import 'package:quill_papyrus_ai/services/textbundle_service.dart';
import 'package:quill_papyrus_ai/providers/layout_provider.dart';
import 'package:quill_papyrus_ai/providers/theme_provider.dart';
import 'package:quill_papyrus_ai/providers/workspace_provider.dart';
import 'package:quill_papyrus_ai/services/quick_note_service.dart';
import 'package:quill_papyrus_ai/theme/app_materials.dart';
import 'package:quill_papyrus_ai/theme/app_motion.dart';
import 'package:quill_papyrus_ai/theme/app_typography.dart';
import 'package:quill_papyrus_ai/theme/gruvbox_theme.dart';
import 'package:quill_papyrus_ai/widgets/common/atelier_marks.dart';
import 'package:quill_papyrus_ai/widgets/common/pane_resize_divider.dart';
import 'package:quill_papyrus_ai/widgets/common/tactile_pressable.dart';
import 'package:quill_papyrus_ai/widgets/dialogs/compiler_dialog.dart';
import 'package:quill_papyrus_ai/widgets/dialogs/global_search_dialog.dart';
import 'package:quill_papyrus_ai/widgets/dialogs/pacing_dialog.dart';
import 'package:quill_papyrus_ai/services/document_scanner_service.dart';
import 'package:quill_papyrus_ai/widgets/dialogs/quick_open_dialog.dart';
import 'package:quill_papyrus_ai/widgets/dialogs/snapshot_manager_dialog.dart';
import 'package:quill_papyrus_ai/widgets/editor/archive_viewer_widget.dart';
import 'package:quill_papyrus_ai/widgets/editor/code_editor_widget.dart';
import 'package:quill_papyrus_ai/widgets/editor/inline_diff_widget.dart';
import 'package:quill_papyrus_ai/widgets/editor/markdown_toolbar.dart';
import 'package:quill_papyrus_ai/widgets/editor/pacing_status_widget.dart';
import 'package:quill_papyrus_ai/widgets/editor/sync_status_indicator.dart';
import 'package:quill_papyrus_ai/widgets/pdf/pdf_viewer_widget.dart';
import 'package:quill_papyrus_ai/widgets/preview/audio_player_card.dart';
import 'package:quill_papyrus_ai/widgets/preview/markdown_preview.dart';

typedef _ToolbarTarget = ({
  TextEditingController controller,
  UndoHistoryController undoController,
});

class EditorPane extends ConsumerStatefulWidget {
  const EditorPane({super.key});

  @override
  ConsumerState<EditorPane> createState() => _EditorPaneState();
}

class _EditorPaneState extends ConsumerState<EditorPane> {
  final ValueNotifier<_ToolbarTarget?> _primaryToolbarTarget = ValueNotifier(null);
  final ValueNotifier<_ToolbarTarget?> _secondaryToolbarTarget = ValueNotifier(null);

  bool _isDraggingSplit = false;
  double _dragStartRatio = LayoutNotifier.defaultDualPaneSplitRatio;
  double _dragDeltaPx = 0.0;

  @override
  void dispose() {
    _primaryToolbarTarget.dispose();
    _secondaryToolbarTarget.dispose();
    super.dispose();
  }

  void _updateToolbarTarget(
    EditorPaneSlot slot,
    TextEditingController controller,
    UndoHistoryController undoController,
  ) {
    final notifier =
        slot == EditorPaneSlot.secondary ? _secondaryToolbarTarget : _primaryToolbarTarget;
    final current = notifier.value;
    if (current != null &&
        identical(current.controller, controller) &&
        identical(current.undoController, undoController)) {
      return;
    }
    final nextTarget = (controller: controller, undoController: undoController);
    if (SchedulerBinding.instance.schedulerPhase != SchedulerPhase.persistentCallbacks) {
      notifier.value = nextTarget;
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        notifier.value = nextTarget;
      });
    }
  }

  void _clearToolbarTarget(EditorPaneSlot slot, TextEditingController disposedController) {
    final notifier =
        slot == EditorPaneSlot.secondary ? _secondaryToolbarTarget : _primaryToolbarTarget;
    final current = notifier.value;
    if (current != null && identical(current.controller, disposedController)) {
      notifier.value = null;
    }
  }

  List<FileNode> _collectRecentMarkdownFiles(FileNode? root, {int limit = 3}) {
    if (root == null) return const [];
    final files = <FileNode>[];
    void walk(FileNode node) {
      if (!node.isDirectory) {
        final lower = node.name.toLowerCase();
        if (lower.endsWith('.md') || lower.endsWith('.markdown') || lower.endsWith('.txt')) {
          files.add(node);
        }
        return;
      }
      for (final child in node.children) {
        walk(child);
      }
    }

    walk(root);
    files.sort((a, b) {
      final aTime = a.lastModified ?? DateTime.fromMillisecondsSinceEpoch(0);
      final bTime = b.lastModified ?? DateTime.fromMillisecondsSinceEpoch(0);
      return bTime.compareTo(aTime);
    });
    return files.take(limit).toList();
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(themeProvider);
    final editorState = ref.watch(editorProvider);
    final workspaceState = ref.watch(workspaceProvider);
    final layoutState = ref.watch(layoutProvider);
    final activeTab = editorState.activeTab;
    final tabs = editorState.tabs;
    final isDark = GruvboxColors.activeTheme.isDark;
    final mediaSize = MediaQuery.sizeOf(context);
    // Side-by-side dual editing is enabled for Tablets, Unfolded Foldables, DeX, Windows, & Linux
    final isDualFormFactor = mediaSize.width >= 680.0 && mediaSize.height >= 480.0;

    if (tabs.isEmpty) {
      final recentFiles = _collectRecentMarkdownFiles(workspaceState.fileTree);
      final isTouchPhone = !kIsWeb && (Platform.isAndroid || Platform.isIOS) && MediaQuery.sizeOf(context).width < 650;

      final emptyCanvas = PaperGrainSurface(
        intensity: layoutState.paperGrain.value,
        backgroundColor: GruvboxColors.bg,
        isDark: isDark,
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 36),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 500),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Handcrafted Nib Seal
                  Container(
                    width: 56,
                    height: 56,
                    decoration: BoxDecoration(
                      color: GruvboxColors.bg1.withValues(alpha: 0.72),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: GruvboxColors.accent.withValues(alpha: 0.35),
                        width: 1.0,
                      ),
                    ),
                    alignment: Alignment.center,
                    child: FountainNibMark(
                      size: 26,
                      color: GruvboxColors.accent,
                    ),
                  ),
                  const SizedBox(height: 18),

                  Text(
                    'Quill & Papyrus',
                    textAlign: TextAlign.center,
                    style: AppTypography.folioDisplay(
                      GruvboxColors.fg,
                      fontSize: 30,
                    ),
                  ),
                  const SizedBox(height: 16),

                  AtelierDividerFlourish(
                    color: GruvboxColors.accent,
                    width: 148,
                  ),
                  const SizedBox(height: 24),

                  // Letterpress Action Rows / Cards
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final isCompact = constraints.maxWidth < 420;
                      final actionCards = [
                        if (workspaceState.fileTree != null)
                          _EmptyStateActionCard(
                            icon: Icons.note_add_outlined,
                            title: 'New File',
                            isPrimary: true,
                            onTap: () => _showCreateFileDialog(
                              context,
                              ref,
                              workspaceState.selectedFolderUri ?? workspaceState.fileTree!.uri,
                            ),
                          ),
                        _EmptyStateActionCard(
                          icon: Icons.edit_outlined,
                          title: 'Quick Note',
                          isPrimary: workspaceState.fileTree == null,
                          onTap: () => ref.read(quickNoteServiceProvider).createQuickNote(),
                        ),
                        _EmptyStateActionCard(
                          icon: Icons.search_rounded,
                          title: 'Quick Open',
                          onTap: () => QuickOpenDialog.show(context),
                        ),
                        _EmptyStateActionCard(
                          icon: Icons.document_scanner_outlined,
                          title: 'Scan to PDF',
                          onTap: () => ref.read(documentScannerServiceProvider).scanAndSave(context),
                        ),
                      ];

                      if (isCompact) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: actionCards
                              .map(
                                (card) => Padding(
                                  padding: const EdgeInsets.only(bottom: 8.0),
                                  child: card,
                                ),
                              )
                              .toList(),
                        );
                      }

                      return Row(
                        children: actionCards
                            .map(
                              (card) => Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 4.0),
                                  child: card,
                                ),
                              ),
                            )
                            .toList(),
                      );
                    },
                  ),

                  // Recent Manuscripts Folio List (when workspace has files)
                  if (recentFiles.isNotEmpty) ...[
                    const SizedBox(height: 24),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Padding(
                        padding: const EdgeInsets.only(left: 4, bottom: 8),
                        child: Text(
                          'RECENT DOCUMENTS',
                          style: AppTypography.uiLabel(
                            GruvboxColors.fgMuted,
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                          ).copyWith(letterSpacing: 1.2),
                        ),
                      ),
                    ),
                    Container(
                      decoration: BoxDecoration(
                        color: GruvboxColors.bgHard.withValues(alpha: 0.55),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: GruvboxColors.subtleDivider, width: 0.75),
                      ),
                      child: Column(
                        children: [
                          for (int i = 0; i < recentFiles.length; i++) ...[
                            if (i > 0)
                              Divider(
                                height: 1,
                                thickness: 0.6,
                                color: GruvboxColors.subtleDivider,
                              ),
                            _RecentManuscriptRow(
                              file: recentFiles[i],
                              onTap: () => ref
                                  .read(editorProvider.notifier)
                                  .openFile(recentFiles[i].uri, recentFiles[i].name),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],

                  const SizedBox(height: 24),

                  // Quiet Shortcut Footer (desktop / hardware keyboard viewports only)
                  if (!isTouchPhone)
                    const Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 14,
                      runSpacing: 8,
                      children: [
                        _ShortcutHint(keyCombo: 'Ctrl P', label: 'Quick Open'),
                        _ShortcutHint(keyCombo: 'Ctrl Shift E', label: 'Files'),
                        _ShortcutHint(keyCombo: 'Ctrl J', label: 'Studio'),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ),
      );

      if (layoutState.isZenMode) {
        return Stack(
          children: [
            emptyCanvas,
            Positioned(
              top: 14,
              right: 18,
              child: FilledButton.tonalIcon(
                style: FilledButton.styleFrom(
                  backgroundColor: GruvboxColors.bg1,
                  foregroundColor: GruvboxColors.accent,
                ),
                icon: const Icon(Icons.fullscreen_exit_rounded, size: 16),
                label: const Text('Exit Zen Mode'),
                onPressed: () => ref.read(layoutProvider.notifier).exitZenMode(),
              ),
            ),
          ],
        );
      }

      return emptyCanvas;
    }

    final isDirty = activeTab?.isDirty ?? false;

    if (layoutState.isZenMode) {
      return ColoredBox(
        color: GruvboxColors.bgHard,
        child: LayoutBuilder(
          builder: (context, zenConstraints) {
            final screenWidth = zenConstraints.maxWidth;
            final isWideScreen = screenWidth >= 650;
            final double maxZenSheetWidth =
                layoutState.isReadableLineLength ? 860.0 : double.infinity;

            return Stack(
              children: [
                // Cotton-Rag Manuscript Sheet on Desk Mat (expands with window unless Centered Measure is enabled)
                Center(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: maxZenSheetWidth),
                    child: Container(
                      margin: EdgeInsets.symmetric(
                        horizontal: isWideScreen ? 32.0 : 8.0,
                        vertical: isWideScreen ? 20.0 : 6.0,
                      ),
                      decoration: BoxDecoration(
                        color: GruvboxColors.bg,
                        borderRadius: BorderRadius.circular(isWideScreen ? 10 : 6),
                        border: Border.all(
                          color: isWideScreen
                              ? GruvboxColors.hairlineBorder
                              : Colors.transparent,
                          width: 0.75,
                        ),
                        boxShadow: isWideScreen
                            ? AppMaterials.paperSheetShadows(isDark: isDark)
                            : null,
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(isWideScreen ? 10 : 6),
                        child: PaperGrainSurface(
                          intensity: layoutState.paperGrain.value,
                          backgroundColor: GruvboxColors.bg,
                          isDark: isDark,
                          child: Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: isWideScreen ? 28.0 : 12.0,
                              vertical: isWideScreen ? 24.0 : 12.0,
                            ),
                            child: Column(
                              children: [
                                InlineDiffWidget(),
                                Expanded(
                                  child: (activeTab != null && activeTab.isPdf)
                                      ? PdfViewerWidget(
                                          filePath: activeTab.uri,
                                          fileName: activeTab.fileName,
                                        )
                                      : ((activeTab != null && activeTab.isArchive)
                                          ? ArchiveViewerWidget(
                                              filePath: activeTab.uri,
                                              documentName: activeTab.fileName,
                                            )
                                          : ((editorState.focusedViewMode == EditorViewMode.preview)
                                              ? MarkdownPreview(slot: editorState.focusedSlot)
                                              : CodeEditorWidget(slot: editorState.focusedSlot))),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),

                // Auto-receding Floating Minimal Zen HUD Pill
                Positioned(
                  top: 14,
                  right: 18,
                  child: _ZenFloatingHud(
                    wordCount: editorState.wordCount,
                    isDirty: isDirty,
                    editorFont: layoutState.editorFont,
                    onSelectFont: (font) =>
                        ref.read(layoutProvider.notifier).setEditorFont(font),
                    onSave: () async {
                      await ref.read(editorProvider.notifier).saveActiveFile();
                      final tab = ref.read(editorProvider).activeTab;
                      if (context.mounted && tab != null) {
                        ScaffoldMessenger.of(context).hideCurrentSnackBar();
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            backgroundColor: GruvboxColors.bg1,
                            duration: const Duration(seconds: 1),
                            content: Text(
                              'Saved ${tab.fileName}',
                              style: TextStyle(color: GruvboxColors.green),
                            ),
                          ),
                        );
                      }
                    },
                    onExitZen: () => ref.read(layoutProvider.notifier).exitZenMode(),
                  ),
                ),
              ],
            );
          },
        ),
      );
    }

    return ColoredBox(
      color: GruvboxColors.bg,
      child: Column(
        children: [
          // Seamless Book-Spine Sheet Tab Bar & Editor Header
          Container(
            height: 39,
            decoration: BoxDecoration(
              color: GruvboxColors.bgHard,
              border: Border(
                bottom: BorderSide(color: GruvboxColors.subtleDivider, width: 0.75),
              ),
            ),
            child: LayoutBuilder(
              builder: (context, headerConstraints) {
                final headerWidth = headerConstraints.maxWidth;
                final isMobile = !kIsWeb && (Platform.isAndroid || Platform.isIOS);
                final isCompact = isMobile || headerWidth < 680;

                return Row(
                  children: [
                    // Scrollable book-spine sheet tabs
                    Expanded(
                      child: ListView.builder(
                        scrollDirection: Axis.horizontal,
                        physics: const BouncingScrollPhysics(),
                        itemCount: tabs.length,
                        itemBuilder: (context, index) {
                          final tab = tabs[index];
                          final isActive = index == editorState.activeTabIndex;
                          final tabSlot = editorState.isDualPaneOpen
                              ? editorState.slotForUri(tab.uri)
                              : null;

                          return TactilePressable(
                            tooltip: tab.fileName,
                            pressedScale: 0.985,
                            onTap: () => ref.read(editorProvider.notifier).switchTab(index),
                            onSecondaryTap: () {
                              final RenderBox? box = context.findRenderObject() as RenderBox?;
                              final pos = box != null ? box.localToGlobal(Offset.zero) : Offset.zero;
                              _showTabContextMenu(context, ref, index, pos + const Offset(40, 30));
                            },
                            child: AnimatedContainer(
                              duration: AppMotion.fastTransition,
                              curve: AppMotion.snappyEaseOut,
                              constraints: const BoxConstraints(minWidth: 88, maxWidth: 196),
                              padding: const EdgeInsets.only(left: 11, right: 7),
                              decoration: BoxDecoration(
                                color: isActive
                                    ? GruvboxColors.bg
                                    : (tabSlot != null
                                        ? GruvboxColors.bg.withValues(alpha: 0.45)
                                        : GruvboxColors.bgHard),
                                border: Border(
                                  top: BorderSide(
                                    color: isActive
                                        ? GruvboxColors.accent
                                        : (tabSlot != null
                                            ? GruvboxColors.aqua.withValues(alpha: 0.65)
                                            : Colors.transparent),
                                    width: 1.75,
                                  ),
                                  right: BorderSide(
                                    color: GruvboxColors.subtleDivider,
                                    width: 0.75,
                                  ),
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (tabSlot != null) ...[
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                                      margin: const EdgeInsets.only(right: 5),
                                      decoration: BoxDecoration(
                                        color: isActive
                                            ? GruvboxColors.accent.withValues(alpha: 0.18)
                                            : GruvboxColors.bg1,
                                        borderRadius: BorderRadius.circular(3.5),
                                        border: Border.all(
                                          color: isActive
                                              ? GruvboxColors.accent.withValues(alpha: 0.6)
                                              : GruvboxColors.subtleDivider,
                                          width: 0.6,
                                        ),
                                      ),
                                      child: Text(
                                        tabSlot == EditorPaneSlot.primary ? 'L' : 'R',
                                        style: AppTypography.tabularMetric(
                                          isActive ? GruvboxColors.accent : GruvboxColors.fgMuted,
                                          fontSize: 9.5,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                  ],
                                  Icon(
                                    tab.isPdf
                                        ? Icons.picture_as_pdf_outlined
                                        : (tab.isArchive
                                            ? Icons.folder_zip_outlined
                                            : (tab.fileName.toLowerCase().endsWith('.textbundle')
                                                ? Icons.inventory_2_outlined
                                                : (tab.fileName.endsWith('.md')
                                                    ? Icons.article_outlined
                                                    : Icons.insert_drive_file_outlined))),
                                    color: tab.isPdf
                                        ? GruvboxColors.red
                                        : (tab.isArchive
                                            ? GruvboxColors.orange
                                            : (tab.fileName.toLowerCase().endsWith('.textbundle')
                                                ? GruvboxColors.purple
                                                : (isActive ? GruvboxColors.accent : GruvboxColors.fgMuted))),
                                    size: 13.5,
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      tab.fileName,
                                      overflow: TextOverflow.ellipsis,
                                      maxLines: 1,
                                      style: AppTypography.uiLabel(
                                        isActive ? GruvboxColors.fg : GruvboxColors.fgMuted,
                                        fontSize: 12.0,
                                        fontWeight: isActive ? FontWeight.w600 : FontWeight.w400,
                                      ),
                                    ),
                                  ),
                                  if (tab.isDirty) ...[
                                    const SizedBox(width: 5),
                                    Container(
                                      width: 5.5,
                                      height: 5.5,
                                      decoration: BoxDecoration(
                                        color: GruvboxColors.orange,
                                        shape: BoxShape.circle,
                                      ),
                                    ),
                                  ],
                                  const SizedBox(width: 4),
                                  TactilePressable(
                                    tooltip: 'Close ${tab.fileName}',
                                    pressedScale: 0.85,
                                    onTap: () => ref.read(editorProvider.notifier).closeTab(index),
                                    child: Padding(
                                      padding: const EdgeInsets.all(6.0),
                                      child: Icon(
                                        Icons.close_rounded,
                                        color: isActive
                                            ? GruvboxColors.fgMuted
                                            : GruvboxColors.fgMuted.withValues(alpha: 0.65),
                                        size: 13.5,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ),

                    // Quick New File button
                    if (workspaceState.fileTree != null)
                      TactilePressable(
                        tooltip: 'New File',
                        onTap: () => _showCreateFileDialog(
                          context,
                          ref,
                          workspaceState.selectedFolderUri ?? workspaceState.fileTree!.uri,
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                          child: Icon(Icons.add_rounded, color: GruvboxColors.fgMuted, size: 17),
                        ),
                      ),

                    // All Open Tabs Dropdown Menu
                    if (tabs.length > 1)
                      PopupMenuButton<int>(
                        icon: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                          decoration: BoxDecoration(
                            color: GruvboxColors.bg.withValues(alpha: 0.7),
                            borderRadius: BorderRadius.circular(5),
                            border: Border.all(color: GruvboxColors.subtleDivider, width: 0.75),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.layers_outlined, size: 12.5, color: GruvboxColors.fgMuted),
                              const SizedBox(width: 3),
                              Text(
                                '${tabs.length}',
                                style: AppTypography.tabularMetric(
                                  GruvboxColors.fg,
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ),
                        ),
                        tooltip: 'All Open Tabs (${tabs.length})',
                        padding: EdgeInsets.zero,
                        color: GruvboxColors.bg1,
                        onSelected: (selectedIndex) {
                          if (selectedIndex == -2) {
                            final activeIdx = editorState.activeTabIndex;
                            for (var i = tabs.length - 1; i >= 0; i--) {
                              if (i != activeIdx) {
                                ref.read(editorProvider.notifier).closeTab(i);
                              }
                            }
                          } else if (selectedIndex >= 0) {
                            ref.read(editorProvider.notifier).switchTab(selectedIndex);
                          }
                        },
                        itemBuilder: (ctx) => [
                          ...tabs.asMap().entries.map((entry) {
                            final idx = entry.key;
                            final t = entry.value;
                            final isCurrent = idx == editorState.activeTabIndex;
                            return PopupMenuItem<int>(
                              value: idx,
                              height: 34,
                              child: Row(
                                children: [
                                  Icon(
                                    isCurrent
                                        ? Icons.check_rounded
                                        : (t.isPdf
                                            ? Icons.picture_as_pdf_outlined
                                            : (t.isArchive
                                                ? Icons.folder_zip_outlined
                                                : (t.fileName.toLowerCase().endsWith('.textbundle')
                                                    ? Icons.inventory_2_outlined
                                                    : Icons.article_outlined))),
                                    size: 14,
                                    color: isCurrent
                                        ? GruvboxColors.accent
                                        : (t.isPdf
                                            ? GruvboxColors.red
                                            : (t.isArchive
                                                ? GruvboxColors.orange
                                                : GruvboxColors.fgMuted)),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      t.fileName,
                                      overflow: TextOverflow.ellipsis,
                                      style: AppTypography.uiLabel(
                                        isCurrent ? GruvboxColors.accent : GruvboxColors.fg,
                                        fontSize: 12.5,
                                        fontWeight: isCurrent ? FontWeight.w600 : FontWeight.w400,
                                      ),
                                    ),
                                  ),
                                  if (t.isDirty)
                                    Container(
                                      width: 6,
                                      height: 6,
                                      margin: const EdgeInsets.only(left: 6),
                                      decoration: BoxDecoration(
                                        color: GruvboxColors.orange,
                                        shape: BoxShape.circle,
                                      ),
                                    ),
                                ],
                              ),
                            );
                          }),
                          const PopupMenuDivider(),
                          PopupMenuItem<int>(
                            value: -2,
                            height: 30,
                            child: Row(
                              children: [
                                Icon(Icons.close_fullscreen_rounded, size: 14, color: GruvboxColors.fgMuted),
                                const SizedBox(width: 8),
                                Text(
                                  'Close Other Tabs',
                                  style: AppTypography.uiLabel(GruvboxColors.fgMuted, fontSize: 12),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),

                    // Side-by-Side Dual Document Toggle (Tablets, Foldables, DeX, Windows, Linux)
                    if (isDualFormFactor && (tabs.length >= 2 || editorState.isDualPaneOpen))
                      TactilePressable(
                        tooltip: editorState.isDualPaneOpen
                            ? 'Close Side-by-Side Split (Ctrl+\\)'
                            : 'Open Two Files Side-by-Side (Ctrl+\\)',
                        pressedScale: 0.94,
                        onTap: () =>
                            ref.read(editorProvider.notifier).toggleDualPaneWithNextTab(),
                        child: Container(
                          key: const ValueKey('dual_pane_toggle_button'),
                          margin: const EdgeInsets.symmetric(horizontal: 3),
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3.5),
                          decoration: BoxDecoration(
                            color: editorState.isDualPaneOpen
                                ? GruvboxColors.accent.withValues(alpha: 0.16)
                                : GruvboxColors.bg.withValues(alpha: 0.65),
                            borderRadius: BorderRadius.circular(5.5),
                            border: Border.all(
                              color: editorState.isDualPaneOpen
                                  ? GruvboxColors.accent.withValues(alpha: 0.65)
                                  : GruvboxColors.subtleDivider,
                              width: 0.75,
                            ),
                          ),
                          child: Icon(
                            Icons.view_column_outlined,
                            size: 14.5,
                            color: editorState.isDualPaneOpen
                                ? GruvboxColors.accent
                                : GruvboxColors.fgMuted,
                          ),
                        ),
                      ),

                    // Segmented View Mode Toggles (hidden on binary PDF/Archive/Audio tabs)
                    if (activeTab == null || !activeTab.isBinaryViewer) ...[
                      const SizedBox(width: 4),
                      Container(width: 1, height: 15, color: GruvboxColors.subtleDivider),
                      const SizedBox(width: 4),

                      Container(
                        padding: const EdgeInsets.all(2),
                        margin: const EdgeInsets.symmetric(horizontal: 2.0),
                        decoration: BoxDecoration(
                          color: GruvboxColors.bg.withValues(alpha: 0.65),
                          borderRadius: BorderRadius.circular(6.0),
                          border: Border.all(color: GruvboxColors.subtleDivider, width: 0.6),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _ViewModeButton(
                              icon: Icons.edit_note_rounded,
                              tooltip: 'Live View',
                              isActive: editorState.focusedViewMode == EditorViewMode.live,
                              onTap: () =>
                                  ref.read(editorProvider.notifier).setViewMode(EditorViewMode.live),
                            ),
                            _ViewModeButton(
                              icon: Icons.notes_rounded,
                              tooltip: 'Source View',
                              isActive: editorState.focusedViewMode == EditorViewMode.source,
                              onTap: () => ref
                                  .read(editorProvider.notifier)
                                  .setViewMode(EditorViewMode.source),
                            ),
                            if (!editorState.isDualPaneOpen)
                              _ViewModeButton(
                                icon: Icons.vertical_split_outlined,
                                tooltip: 'Split View',
                                isActive: editorState.focusedViewMode == EditorViewMode.split,
                                onTap: () => ref
                                    .read(editorProvider.notifier)
                                    .setViewMode(EditorViewMode.split),
                              ),
                            _ViewModeButton(
                              icon: Icons.auto_stories_outlined,
                              tooltip: 'Preview View',
                              isActive: editorState.focusedViewMode == EditorViewMode.preview,
                              onTap: () => ref
                                  .read(editorProvider.notifier)
                                  .setViewMode(EditorViewMode.preview),
                            ),
                          ],
                        ),
                      ),
                    ],

                    const SizedBox(width: 4),
                    Container(width: 1, height: 15, color: GruvboxColors.subtleDivider),
                    const SizedBox(width: 4),

                    if (isCompact) ...[
                      _buildCompactStudioMenuButton(context, ref, activeTab, layoutState),
                    ] else ...[
                      // View Menu Dropdown
                      _buildTopBarMenuButton(
                        icon: Icons.view_quilt_outlined,
                        label: 'View',
                        tooltip: 'View Options (Hide Sidebars, Zen Mode, Paper Grain)',
                        onSelected: (val) {
                          if (val == 'focus') {
                            ref.read(layoutProvider.notifier).toggleFocusMode();
                          } else if (val == 'zen') {
                            ref.read(layoutProvider.notifier).toggleZenMode();
                          } else if (val == 'readable') {
                            ref.read(layoutProvider.notifier).toggleReadableLineLength();
                          } else if (val == 'grain') {
                            ref.read(layoutProvider.notifier).cyclePaperGrain();
                          }
                        },
                        items: [
                          PopupMenuItem(
                            value: 'focus',
                            child: Row(
                              children: [
                                Icon(
                                  layoutState.isFocusMode ? Icons.fullscreen_exit : Icons.fullscreen,
                                  size: 16,
                                  color: layoutState.isFocusMode
                                      ? GruvboxColors.accent
                                      : GruvboxColors.fgMuted,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    layoutState.isFocusMode
                                        ? 'Show Sidebars'
                                        : 'Hide Sidebars',
                                    style: TextStyle(color: GruvboxColors.fg, fontSize: 12),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          PopupMenuItem(
                            value: 'zen',
                            child: Row(
                              children: [
                                Icon(Icons.self_improvement_outlined,
                                    size: 16, color: GruvboxColors.fg2),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    'Zen Mode (F11)',
                                    style: TextStyle(color: GruvboxColors.fg, fontSize: 12),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          PopupMenuItem(
                            value: 'readable',
                            child: Row(
                              children: [
                                Icon(
                                  layoutState.isReadableLineLength
                                      ? Icons.format_align_justify
                                      : Icons.format_align_center,
                                  size: 16,
                                  color: layoutState.isReadableLineLength
                                      ? GruvboxColors.accent
                                      : GruvboxColors.fgMuted,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    layoutState.isReadableLineLength
                                        ? 'Expand to Full Pane Width'
                                        : 'Centered Line Measure',
                                    style: TextStyle(color: GruvboxColors.fg, fontSize: 12),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          PopupMenuItem(
                            value: 'grain',
                            child: Row(
                              children: [
                                Icon(Icons.texture_rounded, size: 16, color: GruvboxColors.fg2),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    'Paper Grain: ${layoutState.paperGrain.label}',
                                    style: TextStyle(color: GruvboxColors.fg, fontSize: 12),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),

                      // Search Menu Dropdown
                      _buildTopBarMenuButton(
                        icon: Icons.search_rounded,
                        label: 'Search',
                        tooltip: 'Find & Replace / Global Search',
                        onSelected: (val) {
                          if (val == 'find') {
                            ref.read(findReplaceProvider.notifier).openFind(
                                  replaceMode: false,
                                  currentBuffer: activeTab?.content,
                                );
                          } else if (val == 'global') {
                            GlobalSearchDialog.show(context);
                          }
                        },
                        items: [
                          PopupMenuItem(
                            value: 'find',
                            child: Row(
                              children: [
                                Icon(Icons.search_rounded, size: 16, color: GruvboxColors.fg2),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text('Find & Replace (Ctrl+F)',
                                      style: TextStyle(color: GruvboxColors.fg, fontSize: 12)),
                                ),
                              ],
                            ),
                          ),
                          PopupMenuItem(
                            value: 'global',
                            child: Row(
                              children: [
                                Icon(Icons.manage_search_rounded,
                                    size: 16, color: GruvboxColors.fg2),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text('Search Workspace (Ctrl+Shift+F)',
                                      style: TextStyle(color: GruvboxColors.fg, fontSize: 12)),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),

                      // Document Menu Dropdown (Active document tools only)
                      _buildTopBarMenuButton(
                        icon: Icons.tune_rounded,
                        label: 'Document',
                        tooltip: 'Snapshots, Word Goals & Export',
                        onSelected: (val) {
                          if (val == 'compile') {
                            CompilerDialog.show(context);
                          } else if (val == 'snapshots') {
                            if (activeTab != null) {
                              SnapshotManagerDialog.show(
                                context,
                                fileUri: activeTab.uri,
                                fileName: activeTab.fileName,
                                currentContent: activeTab.content,
                              );
                            }
                          } else if (val == 'pacing') {
                            PacingDialog.show(context);
                          }
                        },
                        items: [
                          if (activeTab != null)
                            PopupMenuItem(
                              value: 'snapshots',
                              child: Row(
                                children: [
                                  Icon(Icons.camera_alt_outlined,
                                      size: 16, color: GruvboxColors.fg2),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text('Snapshots (Ctrl+Shift+S)',
                                        style: TextStyle(color: GruvboxColors.fg, fontSize: 12)),
                                  ),
                                ],
                              ),
                            ),
                          PopupMenuItem(
                            value: 'pacing',
                            child: Row(
                              children: [
                                Icon(Icons.track_changes_rounded,
                                    size: 16, color: GruvboxColors.accent),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text('Word Goals & Pacing',
                                      style: TextStyle(color: GruvboxColors.fg, fontSize: 12)),
                                ),
                              ],
                            ),
                          ),
                          PopupMenuItem(
                            value: 'compile',
                            child: Row(
                              children: [
                                Icon(Icons.print_outlined, size: 16, color: GruvboxColors.fg2),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text('Export Document (EPUB/PDF/DOCX)',
                                      style: TextStyle(color: GruvboxColors.fg, fontSize: 12)),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ],
                    const SizedBox(width: 6),
                  ],
                );
              },
            ),
          ),

          // Active Inline Diff view (single-pane only; in dual-pane each slot hosts its own scoped diff)
          if (!editorState.isDualPaneOpen || !isDualFormFactor) InlineDiffWidget(),

          // Content area: Single-Pane OR Side-by-Side Dual-Document Split
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final canRenderDualPane =
                    isDualFormFactor && constraints.maxWidth >= 560.0;
                final showDualPane = editorState.isDualPaneOpen && canRenderDualPane;

                if (showDualPane) {
                  return _buildDualPaneBody(
                    context: context,
                    constraints: constraints,
                    editorState: editorState,
                    layoutState: layoutState,
                  );
                }

                // Single-pane (or temporarily suspended dual-pane on narrow/portrait viewport)
                final singleSlot = editorState.isDualPaneOpen
                    ? editorState.focusedSlot
                    : EditorPaneSlot.primary;
                final singleTab = editorState.tabForSlot(singleSlot) ?? activeTab;
                final singleViewMode = editorState.viewModeForSlot(singleSlot);

                final binaryBody = _buildBinaryViewerIfNeeded(singleTab);
                if (binaryBody != null) return binaryBody;

                final useReadableWidth =
                    layoutState.isReadableLineLength &&
                    singleViewMode != EditorViewMode.split &&
                    constraints.maxWidth >= 960;
                final Widget editorRow = Row(
                  children: [
                    if (singleViewMode == EditorViewMode.live ||
                        singleViewMode == EditorViewMode.source ||
                        singleViewMode == EditorViewMode.split)
                      Expanded(child: CodeEditorWidget(slot: singleSlot)),
                    if (singleViewMode == EditorViewMode.split)
                      Container(width: 1, color: GruvboxColors.subtleDivider),
                    if (singleViewMode == EditorViewMode.preview ||
                        singleViewMode == EditorViewMode.split)
                      Expanded(child: MarkdownPreview(slot: singleSlot)),
                  ],
                );

                if (!useReadableWidth) {
                  return editorRow;
                }

                return ColoredBox(
                  color: GruvboxColors.bgHard.withValues(alpha: 0.45),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 920),
                      child: Container(
                        decoration: BoxDecoration(
                          color: GruvboxColors.bg,
                          border: Border.symmetric(
                            vertical: BorderSide(
                              color: GruvboxColors.subtleDivider,
                              width: 0.75,
                            ),
                          ),
                        ),
                        child: editorRow,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),

          // Quiet Colophon Status Bar (hidden on phones when soft keyboard is open to maximize writing space)
          if (!(MediaQuery.sizeOf(context).width < 650 && MediaQuery.of(context).viewInsets.bottom > 0))
            Container(
              constraints: const BoxConstraints(minHeight: 26),
              decoration: BoxDecoration(
                color: GruvboxColors.bgHard,
                border: Border(
                  top: BorderSide(color: GruvboxColors.subtleDivider, width: 0.75),
                ),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final showPacing = constraints.maxWidth >= 720;
                  final showTypeface = constraints.maxWidth >= 460;
                  final hasSaveError = editorState.lastSaveError != null;
                  return Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          physics: const BouncingScrollPhysics(),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                'Ln ${editorState.cursorLine}, Col ${editorState.cursorColumn}',
                                maxLines: 1,
                                style: AppTypography.tabularMetric(
                                  GruvboxColors.fgMuted,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              if (showTypeface) ...[
                                const SizedBox(width: 10),
                                TactilePressable(
                                  tooltip: 'Cycle Editor Font (${layoutState.editorFont.label})',
                                  onTap: () => ref.read(layoutProvider.notifier).cycleEditorFont(),
                                  child: Text(
                                    layoutState.editorFont.label,
                                    maxLines: 1,
                                    style: AppTypography.uiLabel(
                                      GruvboxColors.fgMuted,
                                      fontSize: 11,
                                    ),
                                  ),
                                ),
                              ],
                              const SizedBox(width: 8),
                              SyncStatusIndicator(),
                              if (showPacing) ...[
                                const SizedBox(width: 8),
                                PacingStatusWidget(),
                              ],
                              if (editorState.isDualPaneOpen && !isDualFormFactor) ...[
                                const SizedBox(width: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                                  decoration: BoxDecoration(
                                    color: GruvboxColors.accent.withValues(alpha: 0.14),
                                    borderRadius: BorderRadius.circular(4),
                                    border: Border.all(
                                      color: GruvboxColors.accent.withValues(alpha: 0.4),
                                      width: 0.6,
                                    ),
                                  ),
                                  child: Text(
                                    'Split paused (widen screen)',
                                    style: AppTypography.uiLabel(
                                      GruvboxColors.accent,
                                      fontSize: 10,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: (constraints.maxWidth * 0.44).clamp(90.0, 290.0),
                        ),
                        child: Text(
                          hasSaveError
                              ? 'Save Error  â€¢  ${editorState.wordCount} words'
                              : '${isDirty ? "Savingâ€¦" : "Saved"}  â€¢  ${editorState.wordCount} words',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.right,
                          style: AppTypography.tabularMetric(
                            hasSaveError
                                ? GruvboxColors.red
                                : (isDirty ? GruvboxColors.accent : GruvboxColors.fgMuted),
                            fontSize: 11,
                            fontWeight: (isDirty || hasSaveError) ? FontWeight.w600 : FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget? _buildBinaryViewerIfNeeded(EditorTab? tab) {
    if (tab == null) return null;
    if (tab.isPdf) {
      return PdfViewerWidget(
        key: ValueKey('pdf_${tab.uri}'),
        filePath: tab.uri,
        fileName: tab.fileName,
        showAppBar: false,
      );
    }
    if (tab.isArchive) {
      return ArchiveViewerWidget(
        key: ValueKey('archive_${tab.uri}'),
        filePath: tab.uri,
        documentName: tab.fileName,
      );
    }
    if (tab.isAudio) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: AudioPlayerCard(
              audioPath: tab.uri,
              title: tab.fileName,
            ),
          ),
        ),
      );
    }
    if (tab.isImage) {
      final imgFile = File(tab.uri);
      return Container(
        color: GruvboxColors.bgHard,
        child: Column(
          children: [
            Expanded(
              child: InteractiveViewer(
                minScale: 0.5,
                maxScale: 6.0,
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: Image.file(
                      imgFile,
                      key: ValueKey(tab.uri),
                      fit: BoxFit.contain,
                      errorBuilder: (_, error, _) => Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.broken_image_outlined, size: 42, color: GruvboxColors.red),
                          const SizedBox(height: 10),
                          Text(
                            'Unable to display ${tab.fileName}',
                            style: TextStyle(color: GruvboxColors.fg, fontSize: 13),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: GruvboxColors.bg1,
                border: Border(top: BorderSide(color: GruvboxColors.subtleDivider, width: 0.75)),
              ),
              child: Row(
                children: [
                  Icon(Icons.image_outlined, size: 15, color: GruvboxColors.aqua),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      tab.fileName,
                      style: TextStyle(color: GruvboxColors.fg, fontSize: 12),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Text(
                    'Pinch or scroll to zoom',
                    style: TextStyle(color: GruvboxColors.gray, fontSize: 11),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }
    return null;
  }

  Widget _buildDualPaneBody({
    required BuildContext context,
    required BoxConstraints constraints,
    required EditorState editorState,
    required LayoutState layoutState,
  }) {
    final focusedSlot = editorState.focusedSlot;
    final focusedTab = editorState.tabForSlot(focusedSlot);
    final focusedViewMode = editorState.viewModeForSlot(focusedSlot);
    final showSharedToolbar = focusedTab != null &&
        !focusedTab.isBinaryViewer &&
        focusedViewMode != EditorViewMode.preview;
    final activeTargetNotifier = focusedSlot == EditorPaneSlot.secondary
        ? _secondaryToolbarTarget
        : _primaryToolbarTarget;

    const double dividerWidth = 10.0;
    final double usableWidth = (constraints.maxWidth - dividerWidth).clamp(200.0, 10000.0);
    final double primaryWidth = (usableWidth * layoutState.dualPaneSplitRatio)
        .clamp(usableWidth * LayoutNotifier.minDualPaneSplitRatio,
            usableWidth * LayoutNotifier.maxDualPaneSplitRatio);

    return Column(
      children: [
        // Option 1: Single shared Typesetter's Ribbon targeting the currently focused pane
        if (showSharedToolbar)
          ValueListenableBuilder<_ToolbarTarget?>(
            valueListenable: activeTargetNotifier,
            builder: (context, target, _) {
              if (target == null) return const SizedBox.shrink();
              return MarkdownToolbar(
                key: ValueKey('shared_dual_toolbar_${focusedSlot.name}'),
                controller: target.controller,
                undoController: target.undoController,
                onSave: () {
                  final tab = ref.read(editorProvider).tabForSlot(focusedSlot);
                  if (tab != null) {
                    ref.read(editorProvider.notifier).saveFileByUri(tab.uri);
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).hideCurrentSnackBar();
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          backgroundColor: GruvboxColors.bg1,
                          duration: const Duration(seconds: 1),
                          content: Text(
                            'Saved ${tab.fileName}',
                            style: TextStyle(color: GruvboxColors.green),
                          ),
                        ),
                      );
                    }
                  }
                },
              );
            },
          ),

        // Side-by-side resizable documents
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: primaryWidth,
                child: _buildDualSlotPane(
                  context: context,
                  slot: EditorPaneSlot.primary,
                  editorState: editorState,
                ),
              ),
              PaneResizeDivider(
                key: const ValueKey('dual_pane_resize_divider'),
                isDragging: _isDraggingSplit,
                tooltip: 'Drag to resize split â€¢ Double-click for 50/50',
                onDoubleTap: () =>
                    ref.read(layoutProvider.notifier).resetDualPaneSplitRatio(),
                onDragStart: (_) {
                  _dragStartRatio = ref.read(layoutProvider).dualPaneSplitRatio;
                  _dragDeltaPx = 0.0;
                  setState(() => _isDraggingSplit = true);
                },
                onDragUpdate: (details) {
                  _dragDeltaPx += details.delta.dx;
                  final nextRatio = _dragStartRatio + (_dragDeltaPx / usableWidth);
                  ref.read(layoutProvider.notifier).updateDualPaneSplitRatio(nextRatio);
                },
                onDragEnd: (_) {
                  setState(() => _isDraggingSplit = false);
                  ref.read(layoutProvider.notifier).persistDualPaneSplitRatio();
                },
                onDragCancel: () {
                  setState(() => _isDraggingSplit = false);
                },
              ),
              Expanded(
                child: _buildDualSlotPane(
                  context: context,
                  slot: EditorPaneSlot.secondary,
                  editorState: editorState,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildDualSlotPane({
    required BuildContext context,
    required EditorPaneSlot slot,
    required EditorState editorState,
  }) {
    final tab = editorState.tabForSlot(slot);
    final isFocused = editorState.focusedSlot == slot;
    final viewMode = editorState.viewModeForSlot(slot);
    final tabs = editorState.tabs;

    final Widget body;
    final binaryViewer = _buildBinaryViewerIfNeeded(tab);
    if (binaryViewer != null) {
      body = Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (_) => ref.read(editorProvider.notifier).setFocusedSlot(slot),
        child: binaryViewer,
      );
    } else if (viewMode == EditorViewMode.preview) {
      body = MarkdownPreview(
        key: ValueKey('dual_preview_${slot.name}'),
        slot: slot,
      );
    } else {
      body = CodeEditorWidget(
        key: ValueKey('dual_editor_${slot.name}'),
        slot: slot,
        showToolbar: false,
        showMobileAccessoryBar: isFocused,
        onToolbarTargetReady: (ctrl, undoCtrl) =>
            _updateToolbarTarget(slot, ctrl, undoCtrl),
        onToolbarTargetDisposed: (ctrl) => _clearToolbarTarget(slot, ctrl),
      );
    }

    return Column(
      key: ValueKey('dual_pane_slot_${slot.name}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Slim 28px per-pane header with focus accent bar, quick file picker, mode switch & swap/close
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => ref.read(editorProvider.notifier).setFocusedSlot(slot),
          child: Container(
            height: 28,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(
              color: isFocused
                  ? GruvboxColors.bg
                  : GruvboxColors.bgHard.withValues(alpha: 0.72),
              border: Border(
                top: BorderSide(
                  color: isFocused ? GruvboxColors.accent : Colors.transparent,
                  width: 2.0,
                ),
                bottom: BorderSide(
                  color: GruvboxColors.subtleDivider,
                  width: 0.75,
                ),
              ),
            ),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                  decoration: BoxDecoration(
                    color: isFocused
                        ? GruvboxColors.accent.withValues(alpha: 0.16)
                        : GruvboxColors.bg1,
                    borderRadius: BorderRadius.circular(3.5),
                    border: Border.all(
                      color: isFocused
                          ? GruvboxColors.accent.withValues(alpha: 0.55)
                          : GruvboxColors.subtleDivider,
                      width: 0.6,
                    ),
                  ),
                  child: Text(
                    slot == EditorPaneSlot.primary ? 'L' : 'R',
                    style: AppTypography.tabularMetric(
                      isFocused ? GruvboxColors.accent : GruvboxColors.fgMuted,
                      fontSize: 9.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: PopupMenuButton<int>(
                    tooltip: 'Switch document in ${slot == EditorPaneSlot.primary ? "left" : "right"} pane',
                    padding: EdgeInsets.zero,
                    color: GruvboxColors.bg1,
                    onSelected: (idx) =>
                        ref.read(editorProvider.notifier).openTabInSlot(idx, slot),
                    itemBuilder: (_) => tabs.asMap().entries.map((entry) {
                      final idx = entry.key;
                      final t = entry.value;
                      final isThisTab = tab != null && t.uri == tab.uri;
                      return PopupMenuItem<int>(
                        value: idx,
                        height: 32,
                        child: Row(
                          children: [
                            Icon(
                              isThisTab ? Icons.check_rounded : Icons.article_outlined,
                              size: 13.5,
                              color: isThisTab ? GruvboxColors.accent : GruvboxColors.fgMuted,
                            ),
                            const SizedBox(width: 7),
                            Expanded(
                              child: Text(
                                t.fileName,
                                overflow: TextOverflow.ellipsis,
                                style: AppTypography.uiLabel(
                                  isThisTab ? GruvboxColors.accent : GruvboxColors.fg,
                                  fontSize: 12,
                                  fontWeight: isThisTab ? FontWeight.w600 : FontWeight.w400,
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    }).toList(),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            tab?.fileName ?? 'No document',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTypography.uiLabel(
                              isFocused ? GruvboxColors.fg : GruvboxColors.fgMuted,
                              fontSize: 11.5,
                              fontWeight: isFocused ? FontWeight.w600 : FontWeight.w500,
                            ),
                          ),
                        ),
                        if (tab?.isDirty == true) ...[
                          const SizedBox(width: 5),
                          Container(
                            width: 5,
                            height: 5,
                            decoration: BoxDecoration(
                              color: GruvboxColors.orange,
                              shape: BoxShape.circle,
                            ),
                          ),
                        ],
                        const SizedBox(width: 2),
                        Icon(
                          Icons.keyboard_arrow_down_rounded,
                          size: 13,
                          color: GruvboxColors.fgMuted,
                        ),
                      ],
                    ),
                  ),
                ),
                if (tab != null && !tab.isBinaryViewer) ...[
                  _MiniPaneModeButton(
                    icon: Icons.edit_note_rounded,
                    tooltip: 'Live View',
                    isActive: viewMode == EditorViewMode.live,
                    onTap: () {
                      ref.read(editorProvider.notifier).setFocusedSlot(slot);
                      ref.read(editorProvider.notifier).setViewModeForSlot(slot, EditorViewMode.live);
                    },
                  ),
                  _MiniPaneModeButton(
                    icon: Icons.notes_rounded,
                    tooltip: 'Source View',
                    isActive: viewMode == EditorViewMode.source,
                    onTap: () {
                      ref.read(editorProvider.notifier).setFocusedSlot(slot);
                      ref.read(editorProvider.notifier).setViewModeForSlot(slot, EditorViewMode.source);
                    },
                  ),
                  _MiniPaneModeButton(
                    icon: Icons.auto_stories_outlined,
                    tooltip: 'Preview View',
                    isActive: viewMode == EditorViewMode.preview,
                    onTap: () {
                      ref.read(editorProvider.notifier).setFocusedSlot(slot);
                      ref.read(editorProvider.notifier).setViewModeForSlot(slot, EditorViewMode.preview);
                    },
                  ),
                  const SizedBox(width: 2),
                ],
                if (slot == EditorPaneSlot.primary)
                  TactilePressable(
                    tooltip: 'Swap Left & Right Documents',
                    pressedScale: 0.9,
                    onTap: () => ref.read(editorProvider.notifier).swapPanes(),
                    child: Padding(
                      padding: const EdgeInsets.all(3),
                      child: Icon(
                        Icons.swap_horiz_rounded,
                        size: 14,
                        color: GruvboxColors.fgMuted,
                      ),
                    ),
                  )
                else
                  TactilePressable(
                    tooltip: 'Close Split (Keep File Open)',
                    pressedScale: 0.9,
                    onTap: () => ref.read(editorProvider.notifier).closeSecondaryPane(),
                    child: Padding(
                      padding: const EdgeInsets.all(3),
                      child: Icon(
                        Icons.close_rounded,
                        size: 14,
                        color: GruvboxColors.fgMuted,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        InlineDiffWidget(slot: slot),
        Expanded(child: body),
      ],
    );
  }

  void _showCreateFileDialog(BuildContext context, WidgetRef ref, String parentUri) {
    final controller = TextEditingController();
    final workspaceState = ref.read(workspaceProvider);
    final isRoot = parentUri == workspaceState.rootUri;
    final parentLabel = isRoot ? 'Workspace Root' : p.basename(parentUri);
    bool isTextBundle = false;

    Future<void> submit(BuildContext dialogCtx) async {
      final rawName = controller.text.trim();
      if (rawName.isEmpty) return;
      final lower = rawName.toLowerCase();
      final stem = lower.endsWith('.textbundle')
          ? rawName.substring(0, rawName.length - '.textbundle'.length).trim()
          : (lower.endsWith('.md')
              ? rawName.substring(0, rawName.length - 3).trim()
              : rawName);
      if (stem.isEmpty) return;

      if (isTextBundle) {
        final mdFile = await TextBundleService.createTextBundle(
          parentDir: parentUri,
          title: stem,
          initialContent: '# $stem\n\n',
        );
        await ref.read(workspaceProvider.notifier).refreshWorkspace();
        ref.read(workspaceProvider.notifier).expandDirectory(parentUri);
        final bundleName = p.basename(p.dirname(mdFile.path));
        ref.read(workspaceProvider.notifier).selectFile(mdFile.path);
        await ref.read(editorProvider.notifier).openFile(mdFile.path, bundleName);
      } else {
        final finalName = '$stem.md';
        final newUri = await ref.read(workspaceProvider.notifier).createFile(parentUri, finalName);
        if (newUri != null) {
          ref.read(editorProvider.notifier).openFile(newUri, finalName);
        }
        ref.read(workspaceProvider.notifier).expandDirectory(parentUri);
      }
      if (dialogCtx.mounted) {
        Navigator.pop(dialogCtx);
      }
    }

    showDialog(
      context: context,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          return AlertDialog(
            backgroundColor: GruvboxColors.bg1,
            scrollable: true,
            insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
            titlePadding: const EdgeInsets.fromLTRB(20, 16, 20, 6),
            contentPadding: const EdgeInsets.fromLTRB(20, 6, 20, 12),
            actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            title: Row(
              children: [
                Text(
                  'New Document',
                  style: AppTypography.sectionTitle(GruvboxColors.fg, fontSize: 16),
                ),
                const SizedBox(width: 8),
                Icon(Icons.folder_outlined, size: 13, color: GruvboxColors.accent),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    parentLabel,
                    style: AppTypography.uiLabel(GruvboxColors.fgMuted, fontSize: 11),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        onTap: () => setDialogState(() => isTextBundle = false),
                        borderRadius: BorderRadius.circular(6),
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 8),
                          decoration: BoxDecoration(
                            color: !isTextBundle
                                ? GruvboxColors.accent.withValues(alpha: 0.18)
                                : GruvboxColors.bgHard,
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: !isTextBundle ? GruvboxColors.accent : GruvboxColors.bg3,
                              width: !isTextBundle ? 1.4 : 0.8,
                            ),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                Icons.article_outlined,
                                size: 15,
                                color: !isTextBundle ? GruvboxColors.accent : GruvboxColors.fgMuted,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                'Markdown',
                                style: TextStyle(
                                  color: !isTextBundle ? GruvboxColors.accent : GruvboxColors.fg,
                                  fontSize: 12,
                                  fontWeight: !isTextBundle ? FontWeight.bold : FontWeight.normal,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: InkWell(
                        onTap: () => setDialogState(() => isTextBundle = true),
                        borderRadius: BorderRadius.circular(6),
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 8),
                          decoration: BoxDecoration(
                            color: isTextBundle
                                ? GruvboxColors.purple.withValues(alpha: 0.2)
                                : GruvboxColors.bgHard,
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: isTextBundle ? GruvboxColors.purple : GruvboxColors.bg3,
                              width: isTextBundle ? 1.4 : 0.8,
                            ),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                Icons.inventory_2_outlined,
                                size: 15,
                                color: isTextBundle ? GruvboxColors.purple : GruvboxColors.fgMuted,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                'TextBundle',
                                style: TextStyle(
                                  color: isTextBundle ? GruvboxColors.purple : GruvboxColors.fg,
                                  fontSize: 12,
                                  fontWeight: isTextBundle ? FontWeight.bold : FontWeight.normal,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: controller,
                  autofocus: true,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => submit(dialogCtx),
                  style: TextStyle(color: GruvboxColors.fg, fontSize: 14),
                  decoration: InputDecoration(
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    hintText: 'Document name',
                    hintStyle: TextStyle(color: GruvboxColors.fgMuted),
                    suffixText: isTextBundle ? '.textbundle' : '.md',
                    suffixStyle: TextStyle(
                      color: isTextBundle ? GruvboxColors.purple : GruvboxColors.fgMuted,
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogCtx),
                child: Text('Cancel', style: TextStyle(color: GruvboxColors.fgMuted)),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: isTextBundle ? GruvboxColors.purple : GruvboxColors.accent,
                  foregroundColor: GruvboxColors.bgHard,
                ),
                onPressed: () => submit(dialogCtx),
                child: const Text('Create & Open'),
              ),
            ],
          );
        },
      ),
    );
  }

  void _showTabContextMenu(BuildContext context, WidgetRef ref, int index, Offset position) {
    final editorState = ref.read(editorProvider);
    if (index < 0 || index >= editorState.tabs.length) return;
    final tab = editorState.tabs[index];
    final size = MediaQuery.sizeOf(context);
    final canOpenSideBySide =
        size.width >= 680.0 && size.height >= 480.0 && editorState.tabs.length > 1;

    showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(position.dx, position.dy, position.dx + 1, position.dy + 1),
      color: GruvboxColors.bg1,
      items: [
        if (canOpenSideBySide)
          PopupMenuItem(
            value: 'open_to_side',
            height: 32,
            child: Row(
              children: [
                Icon(Icons.view_column_outlined, size: 14, color: GruvboxColors.accent),
                const SizedBox(width: 8),
                Text('Open to the Side', style: TextStyle(color: GruvboxColors.fg, fontSize: 12)),
              ],
            ),
          ),
        PopupMenuItem(
          value: 'close',
          height: 32,
          child: Row(
            children: [
              Icon(Icons.close_rounded, size: 14, color: GruvboxColors.fgMuted),
              const SizedBox(width: 8),
              Text('Close Tab (Ctrl+W)', style: TextStyle(color: GruvboxColors.fg, fontSize: 12)),
            ],
          ),
        ),
        if (editorState.tabs.length > 1) ...[
          PopupMenuItem(
            value: 'close_others',
            height: 32,
            child: Row(
              children: [
                Icon(Icons.close_fullscreen_rounded, size: 14, color: GruvboxColors.fgMuted),
                const SizedBox(width: 8),
                Text('Close Other Tabs', style: TextStyle(color: GruvboxColors.fg, fontSize: 12)),
              ],
            ),
          ),
          if (index < editorState.tabs.length - 1)
            PopupMenuItem(
              value: 'close_right',
              height: 32,
              child: Row(
                children: [
                  Icon(Icons.arrow_forward_rounded, size: 14, color: GruvboxColors.fgMuted),
                  const SizedBox(width: 8),
                  Text('Close Tabs to the Right', style: TextStyle(color: GruvboxColors.fg, fontSize: 12)),
                ],
              ),
            ),
        ],
        PopupMenuItem(
          value: 'copy_path',
          height: 32,
          child: Row(
            children: [
              Icon(Icons.copy_rounded, size: 14, color: GruvboxColors.fgMuted),
              const SizedBox(width: 8),
              Text('Copy File Path', style: TextStyle(color: GruvboxColors.fg, fontSize: 12)),
            ],
          ),
        ),
      ],
    ).then((choice) {
      if (!context.mounted) return;
      if (choice == 'open_to_side') {
        ref.read(editorProvider.notifier).openTabInSlot(index, EditorPaneSlot.secondary);
      } else if (choice == 'close') {
        ref.read(editorProvider.notifier).closeTab(index);
      } else if (choice == 'close_others') {
        ref.read(editorProvider.notifier).closeOtherTabs(index);
      } else if (choice == 'close_right') {
        ref.read(editorProvider.notifier).closeTabsToTheRight(index);
      } else if (choice == 'copy_path') {
        Clipboard.setData(ClipboardData(text: tab.uri));
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: GruvboxColors.bg1,
            duration: const Duration(seconds: 1),
            content: Text('Copied path: ${tab.fileName}', style: TextStyle(color: GruvboxColors.green)),
          ),
        );
      }
    });
  }

  Widget _buildCompactStudioMenuButton(
    BuildContext context,
    WidgetRef ref,
    EditorTab? activeTab,
    LayoutState layoutState,
  ) {
    return TactilePressable(
      tooltip: 'Editor & Canvas Options',
      pressedScale: 0.94,
      onTap: () {
        final isMobile = !kIsWeb && (Platform.isAndroid || Platform.isIOS);
        if (isMobile || MediaQuery.of(context).size.width < 700) {
          _showStudioBottomSheet(context, ref, activeTab, layoutState);
        } else {
          _showStudioPopupMenu(context, ref, activeTab, layoutState);
        }
      },
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 2.0),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: GruvboxColors.bg.withValues(alpha: 0.65),
          borderRadius: BorderRadius.circular(5.0),
          border: Border.all(color: GruvboxColors.subtleDivider, width: 0.65),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.tune_rounded, size: 13, color: GruvboxColors.fg2),
            const SizedBox(width: 4),
            Text(
              'Canvas',
              style: AppTypography.uiLabel(
                GruvboxColors.fg,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showStudioPopupMenu(
    BuildContext context,
    WidgetRef ref,
    EditorTab? activeTab,
    LayoutState layoutState,
  ) {
    final RenderBox? button = context.findRenderObject() as RenderBox?;
    final RenderBox overlay = Navigator.of(context).overlay!.context.findRenderObject()! as RenderBox;
    final position = button != null
        ? RelativeRect.fromRect(
            Rect.fromPoints(
              button.localToGlobal(Offset.zero, ancestor: overlay),
              button.localToGlobal(button.size.bottomRight(Offset.zero), ancestor: overlay),
            ),
            Offset.zero & overlay.size,
          )
        : const RelativeRect.fromLTRB(100, 100, 0, 0);

    showMenu<String>(
      context: context,
      position: position,
      color: GruvboxColors.bg1,
      elevation: 8,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: GruvboxColors.hairlineBorder),
      ),
      items: [
        PopupMenuItem(
          enabled: false,
          height: 24,
          child: Text('VIEW & CANVAS', style: TextStyle(color: GruvboxColors.fgMuted, fontSize: 10, fontWeight: FontWeight.bold)),
        ),
        PopupMenuItem(
          value: 'focus',
          child: Row(
            children: [
              Icon(layoutState.isFocusMode ? Icons.fullscreen_exit : Icons.fullscreen, size: 16, color: layoutState.isFocusMode ? GruvboxColors.accent : GruvboxColors.fgMuted),
              const SizedBox(width: 8),
              Text(layoutState.isFocusMode ? 'Exit Focus Mode' : 'Focus Mode (Hide Sidebars)', style: TextStyle(color: GruvboxColors.fg, fontSize: 12)),
            ],
          ),
        ),
        PopupMenuItem(
          value: 'zen',
          child: Row(
            children: [
              Icon(Icons.self_improvement_outlined, size: 16, color: GruvboxColors.fg2),
              const SizedBox(width: 8),
              Text('Focus Mode (Canvas)', style: TextStyle(color: GruvboxColors.fg, fontSize: 12)),
            ],
          ),
        ),
        PopupMenuItem(
          value: 'readable',
          child: Row(
            children: [
              Icon(
                layoutState.isReadableLineLength
                    ? Icons.format_align_justify
                    : Icons.format_align_center,
                size: 16,
                color: layoutState.isReadableLineLength ? GruvboxColors.accent : GruvboxColors.fg2,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  layoutState.isReadableLineLength
                      ? 'Expand to Full Pane Width'
                      : 'Centered Line Measure',
                  style: TextStyle(color: GruvboxColors.fg, fontSize: 12),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
        const PopupMenuDivider(),
        PopupMenuItem(
          enabled: false,
          height: 24,
          child: Text('SEARCH', style: TextStyle(color: GruvboxColors.fgMuted, fontSize: 10, fontWeight: FontWeight.bold)),
        ),
        PopupMenuItem(
          value: 'find',
          child: Row(
            children: [
              Icon(Icons.search_rounded, size: 16, color: GruvboxColors.fg2),
              const SizedBox(width: 8),
              Text('Find & Replace (Ctrl+F)', style: TextStyle(color: GruvboxColors.fg, fontSize: 12)),
            ],
          ),
        ),
        PopupMenuItem(
          value: 'global',
          child: Row(
            children: [
              Icon(Icons.manage_search_rounded, size: 16, color: GruvboxColors.fg2),
              const SizedBox(width: 8),
              Text('Search Workspace (Ctrl+Shift+F)', style: TextStyle(color: GruvboxColors.fg, fontSize: 12)),
            ],
          ),
        ),
        const PopupMenuDivider(),
        PopupMenuItem(
          enabled: false,
          height: 24,
          child: Text('DOCUMENT', style: TextStyle(color: GruvboxColors.fgMuted, fontSize: 10, fontWeight: FontWeight.bold)),
        ),
        if (activeTab != null)
          PopupMenuItem(
            value: 'snapshots',
            child: Row(
              children: [
                Icon(Icons.camera_alt_outlined, size: 16, color: GruvboxColors.fg2),
                const SizedBox(width: 8),
                Text('Snapshots (Ctrl+Shift+S)', style: TextStyle(color: GruvboxColors.fg, fontSize: 12)),
              ],
            ),
          ),
        PopupMenuItem(
          value: 'pacing',
          child: Row(
            children: [
              Icon(Icons.track_changes_rounded, size: 16, color: GruvboxColors.accent),
              const SizedBox(width: 8),
              Text('Word Goals & Pacing', style: TextStyle(color: GruvboxColors.fg, fontSize: 12)),
            ],
          ),
        ),
        PopupMenuItem(
          value: 'compile',
          child: Row(
            children: [
              Icon(Icons.print_outlined, size: 16, color: GruvboxColors.fg2),
              const SizedBox(width: 8),
              Text('Export Document', style: TextStyle(color: GruvboxColors.fg, fontSize: 12)),
            ],
          ),
        ),
      ],
    ).then((val) {
      if (val == null || !context.mounted) return;
      if (val == 'focus') {
        ref.read(layoutProvider.notifier).toggleFocusMode();
      } else if (val == 'zen') {
        ref.read(layoutProvider.notifier).toggleZenMode();
      } else if (val == 'readable') {
        ref.read(layoutProvider.notifier).toggleReadableLineLength();
      } else if (val == 'find') {
        ref.read(findReplaceProvider.notifier).openFind(
              replaceMode: false,
              currentBuffer: activeTab?.content,
            );
      } else if (val == 'global') {
        GlobalSearchDialog.show(context);
      } else if (val == 'compile') {
        CompilerDialog.show(context);
      } else if (val == 'pacing') {
        PacingDialog.show(context);
      } else if (val == 'snapshots') {
        if (activeTab != null) {
          SnapshotManagerDialog.show(
            context,
            fileUri: activeTab.uri,
            fileName: activeTab.fileName,
            currentContent: activeTab.content,
          );
        }
      }
    });
  }

  void _showStudioBottomSheet(
    BuildContext context,
    WidgetRef ref,
    EditorTab? activeTab,
    LayoutState layoutState,
  ) {
    String? expandedSection;
    showModalBottomSheet(
      context: context,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (modalCtx) {
        return StatefulBuilder(
          builder: (sheetCtx, setSheetState) {
            void toggleSection(String id) {
              setSheetState(() {
                expandedSection = expandedSection == id ? null : id;
              });
            }

            return Container(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(sheetCtx).height * 0.85,
              ),
              decoration: BoxDecoration(
                color: GruvboxColors.bg1,
                borderRadius: const BorderRadius.vertical(top: Radius.circular(18)),
                border: Border(
                  top: BorderSide(color: GruvboxColors.hairlineBorder, width: 1),
                  left: BorderSide(color: GruvboxColors.hairlineBorder, width: 1),
                  right: BorderSide(color: GruvboxColors.hairlineBorder, width: 1),
                ),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: SafeArea(
                top: false,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Center(
                        child: Container(
                          width: 36,
                          height: 4,
                          margin: const EdgeInsets.only(bottom: 12),
                          decoration: BoxDecoration(
                            color: GruvboxColors.fgMuted.withValues(alpha: 0.4),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                      Row(
                        children: [
                          FountainNibMark(size: 16, color: GruvboxColors.accent),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Editor & Canvas',
                              style: AppTypography.sectionTitle(GruvboxColors.fg, fontSize: 15.5),
                            ),
                          ),
                          IconButton(
                            icon: Icon(Icons.close_rounded, size: 18, color: GruvboxColors.fgMuted),
                            onPressed: () => Navigator.of(modalCtx).pop(),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      _buildSheetSectionHeader('EDITOR FONT'),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                        child: Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: EditorFontFamily.values.map((font) {
                            final isSelected = font == layoutState.editorFont;
                            return TactilePressable(
                              onTap: () {
                                ref.read(layoutProvider.notifier).setEditorFont(font);
                                Navigator.of(modalCtx).pop();
                              },
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                decoration: BoxDecoration(
                                  color: isSelected
                                      ? GruvboxColors.accent.withValues(alpha: 0.14)
                                      : GruvboxColors.bg,
                                  borderRadius: BorderRadius.circular(7),
                                  border: Border.all(
                                    color: isSelected
                                        ? GruvboxColors.accent
                                        : GruvboxColors.subtleDivider,
                                  ),
                                ),
                                child: Text(
                                  font.label,
                                  style: font.editorStyle(
                                    color: isSelected ? GruvboxColors.accent : GruvboxColors.fg,
                                    fontSizeOverride: 12,
                                    heightOverride: 1.2,
                                    fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
                                  ),
                                ),
                              ),
                            );
                          }).toList(),
                        ),
                      ),
                      _buildSheetSectionHeader('PAPER GRAIN TEXTURE'),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                        child: Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: PaperGrainIntensity.values.map((grain) {
                            final isSelected = grain == layoutState.paperGrain;
                            return TactilePressable(
                              tooltip: 'Paper grain: ${grain.label}',
                              onTap: () {
                                ref.read(layoutProvider.notifier).setPaperGrain(grain);
                                Navigator.of(modalCtx).pop();
                              },
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                decoration: BoxDecoration(
                                  color: isSelected
                                      ? GruvboxColors.accent.withValues(alpha: 0.14)
                                      : GruvboxColors.bg,
                                  borderRadius: BorderRadius.circular(7),
                                  border: Border.all(
                                    color: isSelected
                                        ? GruvboxColors.accent
                                        : GruvboxColors.subtleDivider,
                                  ),
                                ),
                                child: Text(
                                  grain.label,
                                  style: AppTypography.uiLabel(
                                    isSelected ? GruvboxColors.accent : GruvboxColors.fg,
                                    fontSize: 12,
                                    fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
                                  ),
                                ),
                              ),
                            );
                          }).toList(),
                        ),
                      ),
                      const SizedBox(height: 10),
                      _buildSheetAccordionCard(
                        icon: Icons.view_quilt_outlined,
                        iconColor: GruvboxColors.accent,
                        title: 'View & Layout',
                        subtitle: 'Sidebars, Zen Mode & line measure',
                        count: 3,
                        isExpanded: expandedSection == 'view',
                        onToggle: () => toggleSection('view'),
                        children: [
                          _buildSheetActionTile(
                            icon: layoutState.isFocusMode ? Icons.fullscreen_exit : Icons.fullscreen,
                            iconColor: layoutState.isFocusMode ? GruvboxColors.accent : GruvboxColors.fg2,
                            title: layoutState.isFocusMode ? 'Show Sidebars' : 'Hide Sidebars',
                            onTap: () {
                              Navigator.of(modalCtx).pop();
                              ref.read(layoutProvider.notifier).toggleFocusMode();
                            },
                          ),
                          _buildSheetActionTile(
                            icon: Icons.self_improvement_outlined,
                            iconColor: GruvboxColors.fg2,
                            title: 'Zen Mode (Distraction Free)',
                            onTap: () {
                              Navigator.of(modalCtx).pop();
                              ref.read(layoutProvider.notifier).toggleZenMode();
                            },
                          ),
                          _buildSheetActionTile(
                            icon: layoutState.isReadableLineLength
                                ? Icons.format_align_justify
                                : Icons.format_align_center,
                            iconColor: layoutState.isReadableLineLength
                                ? GruvboxColors.accent
                                : GruvboxColors.fg2,
                            title: layoutState.isReadableLineLength
                                ? 'Expand to Full Pane Width'
                                : 'Centered Line Measure',
                            onTap: () {
                              Navigator.of(modalCtx).pop();
                              ref.read(layoutProvider.notifier).toggleReadableLineLength();
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      _buildSheetAccordionCard(
                        icon: Icons.search_rounded,
                        iconColor: GruvboxColors.yellow,
                        title: 'Search & Navigate',
                        subtitle: 'Find in file, workspace search & Quick Open',
                        count: 3,
                        isExpanded: expandedSection == 'search',
                        onToggle: () => toggleSection('search'),
                        children: [
                          _buildSheetActionTile(
                            icon: Icons.search_rounded,
                            iconColor: GruvboxColors.fg2,
                            title: 'Find & Replace in Document',
                            onTap: () {
                              Navigator.of(modalCtx).pop();
                              ref.read(findReplaceProvider.notifier).openFind(
                                    replaceMode: false,
                                    currentBuffer: activeTab?.content,
                                  );
                            },
                          ),
                          _buildSheetActionTile(
                            icon: Icons.manage_search_rounded,
                            iconColor: GruvboxColors.fg2,
                            title: 'Search Workspace Files',
                            onTap: () {
                              Navigator.of(modalCtx).pop();
                              GlobalSearchDialog.show(context);
                            },
                          ),
                          _buildSheetActionTile(
                            icon: Icons.file_open_outlined,
                            iconColor: GruvboxColors.fg2,
                            title: 'Quick Open Document',
                            onTap: () {
                              Navigator.of(modalCtx).pop();
                              QuickOpenDialog.show(context);
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      _buildSheetAccordionCard(
                        icon: Icons.description_outlined,
                        iconColor: GruvboxColors.purple,
                        title: 'Document',
                        subtitle: 'Snapshots, word goals & export',
                        count: activeTab != null ? 3 : 2,
                        isExpanded: expandedSection == 'document',
                        onToggle: () => toggleSection('document'),
                        children: [
                          if (activeTab != null)
                            _buildSheetActionTile(
                              icon: Icons.camera_alt_outlined,
                              iconColor: GruvboxColors.fg2,
                              title: 'Snapshots & Revisions',
                              onTap: () {
                                Navigator.of(modalCtx).pop();
                                SnapshotManagerDialog.show(
                                  context,
                                  fileUri: activeTab.uri,
                                  fileName: activeTab.fileName,
                                  currentContent: activeTab.content,
                                );
                              },
                            ),
                          _buildSheetActionTile(
                            icon: Icons.track_changes_rounded,
                            iconColor: GruvboxColors.accent,
                            title: 'Word Goals & Pacing',
                            onTap: () {
                              Navigator.of(modalCtx).pop();
                              PacingDialog.show(context);
                            },
                          ),
                          _buildSheetActionTile(
                            icon: Icons.print_outlined,
                            iconColor: GruvboxColors.fg2,
                            title: 'Export Document (EPUB/PDF/DOCX)',
                            onTap: () {
                              Navigator.of(modalCtx).pop();
                              CompilerDialog.show(context);
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildSheetAccordionCard({
    required IconData icon,
    required Color iconColor,
    required String title,
    required String subtitle,
    required int count,
    required bool isExpanded,
    required VoidCallback onToggle,
    required List<Widget> children,
  }) {
    return AnimatedContainer(
      duration: AppMotion.fastTransition,
      curve: AppMotion.snappyEaseOut,
      decoration: BoxDecoration(
        color: isExpanded
            ? GruvboxColors.bg.withValues(alpha: 0.92)
            : GruvboxColors.bg.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(11),
        border: Border.all(
          color: isExpanded
              ? GruvboxColors.accent.withValues(alpha: 0.45)
              : GruvboxColors.subtleDivider,
          width: isExpanded ? 1.0 : 0.75,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(11),
            onTap: onToggle,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                children: [
                  Container(
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(
                      color: iconColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(7),
                    ),
                    alignment: Alignment.center,
                    child: Icon(icon, size: 16, color: iconColor),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: AppTypography.uiLabel(
                            GruvboxColors.fg,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          subtitle,
                          style: AppTypography.uiLabel(GruvboxColors.fgMuted, fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: GruvboxColors.bg1,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: GruvboxColors.subtleDivider, width: 0.6),
                    ),
                    child: Text(
                      '$count',
                      style: AppTypography.tabularMetric(GruvboxColors.fgMuted, fontSize: 10.5),
                    ),
                  ),
                  const SizedBox(width: 6),
                  AnimatedRotation(
                    turns: isExpanded ? 0.5 : 0.0,
                    duration: AppMotion.fastTransition,
                    child: Icon(
                      Icons.expand_more_rounded,
                      size: 18,
                      color: isExpanded ? GruvboxColors.accent : GruvboxColors.fgMuted,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (isExpanded) ...[
            Divider(height: 1, thickness: 0.75, color: GruvboxColors.subtleDivider),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
              child: Column(children: children),
            ),
          ],
        ],
      ),
    );
  }


  Widget _buildSheetSectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, top: 8, bottom: 4),
      child: Text(
        title,
        style: AppTypography.uiLabel(
          GruvboxColors.fgMuted,
          fontSize: 10,
          fontWeight: FontWeight.w700,
        ).copyWith(letterSpacing: 1.0),
      ),
    );
  }

  Widget _buildSheetActionTile({
    required IconData icon,
    required Color iconColor,
    required String title,
    String? subtitle,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: Row(
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: GruvboxColors.bg,
                  borderRadius: BorderRadius.circular(7),
                  border: Border.all(color: GruvboxColors.subtleDivider),
                ),
                child: Icon(icon, size: 16, color: iconColor),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: AppTypography.uiLabel(
                        GruvboxColors.fg,
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    if (subtitle != null)
                      Text(
                        subtitle,
                        style: AppTypography.uiLabel(GruvboxColors.fgMuted, fontSize: 11),
                      ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, size: 16, color: GruvboxColors.fgMuted),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTopBarMenuButton({
    required IconData icon,
    required String label,
    required String tooltip,
    required ValueChanged<String> onSelected,
    required List<PopupMenuEntry<String>> items,
  }) {
    return PopupMenuButton<String>(
      tooltip: tooltip,
      color: GruvboxColors.bg1,
      elevation: 8,
      shadowColor: Colors.black45,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: GruvboxColors.hairlineBorder),
      ),
      onSelected: onSelected,
      itemBuilder: (context) => items,
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 2.0),
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(5.0),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13.5, color: GruvboxColors.fgMuted),
            const SizedBox(width: 4),
            Text(
              label,
              style: AppTypography.uiLabel(
                GruvboxColors.fg2,
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
              ),
            ),
            const SizedBox(width: 1),
            Icon(Icons.keyboard_arrow_down_rounded, size: 13, color: GruvboxColors.fgMuted),
          ],
        ),
      ),
    );
  }
}

class _ZenFloatingHud extends StatefulWidget {
  final int wordCount;
  final bool isDirty;
  final EditorFontFamily editorFont;
  final ValueChanged<EditorFontFamily> onSelectFont;
  final VoidCallback onSave;
  final VoidCallback onExitZen;

  const _ZenFloatingHud({
    required this.wordCount,
    required this.isDirty,
    required this.editorFont,
    required this.onSelectFont,
    required this.onSave,
    required this.onExitZen,
  });

  @override
  State<_ZenFloatingHud> createState() => _ZenFloatingHudState();
}

class _ZenFloatingHudState extends State<_ZenFloatingHud> {
  bool _isHovered = false;

  @override
  Widget build(BuildContext context) {
    final isMobile = !kIsWeb && (Platform.isAndroid || Platform.isIOS);
    final double targetOpacity =
        (isMobile || _isHovered || widget.isDirty) ? 1.0 : 0.34;

    return MouseRegion(
      onEnter: (_) => setState(() => _isHovered = true),
      onExit: (_) => setState(() => _isHovered = false),
      child: AnimatedOpacity(
        duration: AppMotion.smoothTransition,
        curve: AppMotion.snappyEaseOut,
        opacity: targetOpacity,
        child: FrostedChrome(
          borderRadius: BorderRadius.circular(18),
          backgroundColor: GruvboxColors.bgGlass,
          border: Border.all(color: GruvboxColors.hairlineBorder, width: 0.75),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Typeface quick selector in Zen Mode
              PopupMenuButton<EditorFontFamily>(
                tooltip: 'Editor Font (${widget.editorFont.label})',
                onSelected: widget.onSelectFont,
                color: GruvboxColors.bg1,
                itemBuilder: (ctx) => EditorFontFamily.values.map((f) {
                  final active = f == widget.editorFont;
                  return PopupMenuItem<EditorFontFamily>(
                    value: f,
                    height: 36,
                    child: Row(
                      children: [
                        Icon(
                          active ? Icons.check_rounded : Icons.text_fields_rounded,
                          size: 14,
                          color: active ? GruvboxColors.accent : GruvboxColors.fgMuted,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            f.label,
                            style: f.editorStyle(
                              color: active ? GruvboxColors.accent : GruvboxColors.fg,
                              fontSizeOverride: 12.5,
                              heightOverride: 1.2,
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                }).toList(),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                  decoration: BoxDecoration(
                    color: GruvboxColors.bg1.withValues(alpha: 0.6),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: GruvboxColors.subtleDivider),
                  ),
                  child: Text(
                    widget.editorFont.shortLabel,
                    style: AppTypography.uiLabel(GruvboxColors.fg2, fontSize: 11),
                  ),
                ),
              ),
              const SizedBox(width: 6),

              // Tabular Word Count Pill
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: GruvboxColors.bg1.withValues(alpha: 0.6),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: GruvboxColors.subtleDivider),
                ),
                child: Text(
                  '${widget.wordCount} words',
                  style: AppTypography.tabularMetric(
                    GruvboxColors.fgMuted,
                    fontSize: 11,
                  ),
                ),
              ),
              const SizedBox(width: 6),

              // Quick Save Button
              TactilePressable(
                tooltip: widget.isDirty ? 'Save Changes (Ctrl+S)' : 'All Changes Saved',
                onTap: widget.onSave,
                child: AnimatedContainer(
                  duration: AppMotion.fastTransition,
                  curve: AppMotion.snappyEaseOut,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: widget.isDirty
                        ? GruvboxColors.orange.withValues(alpha: 0.18)
                        : GruvboxColors.bg1.withValues(alpha: 0.6),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: widget.isDirty
                          ? GruvboxColors.orange.withValues(alpha: 0.7)
                          : GruvboxColors.subtleDivider,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        widget.isDirty ? Icons.save_outlined : Icons.check_rounded,
                        size: 13,
                        color: widget.isDirty ? GruvboxColors.orange : GruvboxColors.fgMuted,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        widget.isDirty ? 'Save' : 'Saved',
                        style: AppTypography.uiLabel(
                          widget.isDirty ? GruvboxColors.orange : GruvboxColors.fgMuted,
                          fontSize: 11,
                          fontWeight: widget.isDirty ? FontWeight.w600 : FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 6),

              // Exit Zen Mode Button
              TactilePressable(
                tooltip: 'Exit Zen Mode (Esc)',
                onTap: widget.onExitZen,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: GruvboxColors.accent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: GruvboxColors.accent.withValues(alpha: 0.45)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.fullscreen_exit_rounded, size: 14, color: GruvboxColors.accent),
                      const SizedBox(width: 4),
                      Text(
                        'Exit Zen',
                        style: AppTypography.uiLabel(
                          GruvboxColors.fg,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MiniPaneModeButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final bool isActive;
  final VoidCallback onTap;

  const _MiniPaneModeButton({
    required this.icon,
    required this.tooltip,
    required this.isActive,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return TactilePressable(
      tooltip: tooltip,
      pressedScale: 0.92,
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 1),
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        decoration: BoxDecoration(
          color: isActive ? GruvboxColors.bg1 : Colors.transparent,
          borderRadius: BorderRadius.circular(4),
          border: isActive
              ? Border.all(color: GruvboxColors.hairlineBorder, width: 0.6)
              : null,
        ),
        child: Icon(
          icon,
          size: 13,
          color: isActive ? GruvboxColors.accent : GruvboxColors.fgMuted,
        ),
      ),
    );
  }
}

class _ViewModeButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final bool isActive;
  final VoidCallback onTap;

  const _ViewModeButton({
    required this.icon,
    required this.tooltip,
    required this.isActive,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return TactilePressable(
      onTap: onTap,
      tooltip: tooltip,
      pressedScale: 0.94,
      child: AnimatedContainer(
        duration: AppMotion.fastTransition,
        curve: AppMotion.snappyEaseOut,
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3.5),
        decoration: BoxDecoration(
          color: isActive ? GruvboxColors.bg1 : Colors.transparent,
          borderRadius: BorderRadius.circular(4.5),
          border: isActive
              ? Border.all(color: GruvboxColors.hairlineBorder, width: 0.65)
              : null,
        ),
        child: Icon(
          icon,
          color: isActive ? GruvboxColors.accent : GruvboxColors.fgMuted,
          size: 14.5,
        ),
      ),
    );
  }
}

class _EmptyStateActionCard extends StatefulWidget {
  final IconData icon;
  final String title;
  final bool isPrimary;
  final VoidCallback onTap;

  const _EmptyStateActionCard({
    required this.icon,
    required this.title,
    this.isPrimary = false,
    required this.onTap,
  });

  @override
  State<_EmptyStateActionCard> createState() => _EmptyStateActionCardState();
}

class _EmptyStateActionCardState extends State<_EmptyStateActionCard> {
  bool _isHovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _isHovered = true),
      onExit: (_) => setState(() => _isHovered = false),
      child: TactilePressable(
        pressedScale: 0.97,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: AppMotion.fastTransition,
          curve: AppMotion.snappyEaseOut,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
          decoration: BoxDecoration(
            color: _isHovered
                ? GruvboxColors.bg1
                : GruvboxColors.bgHard.withValues(alpha: 0.65),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: _isHovered || widget.isPrimary
                  ? GruvboxColors.accent.withValues(alpha: _isHovered ? 0.55 : 0.28)
                  : GruvboxColors.subtleDivider,
              width: 0.75,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                widget.icon,
                color: widget.isPrimary || _isHovered
                    ? GruvboxColors.accent
                    : GruvboxColors.fg2,
                size: 20,
              ),
              const SizedBox(height: 8),
              Text(
                widget.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTypography.uiLabel(
                  GruvboxColors.fg,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RecentManuscriptRow extends StatefulWidget {
  final FileNode file;
  final VoidCallback onTap;

  const _RecentManuscriptRow({
    required this.file,
    required this.onTap,
  });

  @override
  State<_RecentManuscriptRow> createState() => _RecentManuscriptRowState();
}

class _RecentManuscriptRowState extends State<_RecentManuscriptRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: TactilePressable(
        pressedScale: 0.99,
        onTap: widget.onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          color: _hovered ? GruvboxColors.bg1.withValues(alpha: 0.6) : Colors.transparent,
          child: Row(
            children: [
              Icon(
                Icons.article_outlined,
                size: 14,
                color: _hovered ? GruvboxColors.accent : GruvboxColors.fgMuted,
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  p.basenameWithoutExtension(widget.file.name),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.sectionTitle(
                    GruvboxColors.fg,
                    fontSize: 13.5,
                  ),
                ),
              ),
              Icon(
                Icons.north_east_rounded,
                size: 13,
                color: _hovered ? GruvboxColors.accent : GruvboxColors.fgMuted.withValues(alpha: 0.6),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ShortcutHint extends StatelessWidget {
  final String keyCombo;
  final String label;

  const _ShortcutHint({required this.keyCombo, required this.label});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            color: GruvboxColors.bgHard.withValues(alpha: 0.7),
            borderRadius: BorderRadius.circular(4),
            border: Border.all(color: GruvboxColors.subtleDivider, width: 0.75),
          ),
          child: Text(
            keyCombo,
            style: AppTypography.codeMono(
              GruvboxColors.fg2,
              fontSize: 10,
              fontWeight: FontWeight.w600,
              height: 1.2,
            ),
          ),
        ),
        const SizedBox(width: 5),
        Text(
          label,
          style: AppTypography.uiLabel(GruvboxColors.fgMuted, fontSize: 11),
        ),
      ],
    );
  }
}
