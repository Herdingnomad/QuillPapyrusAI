import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:quill_papyrus_ai/models/file_node.dart';
import 'package:quill_papyrus_ai/providers/editor_provider.dart';
import 'package:quill_papyrus_ai/providers/theme_provider.dart';
import 'package:quill_papyrus_ai/providers/workspace_provider.dart';
import 'package:quill_papyrus_ai/theme/app_motion.dart';
import 'package:quill_papyrus_ai/theme/app_typography.dart';
import 'package:quill_papyrus_ai/theme/gruvbox_theme.dart';
import 'package:quill_papyrus_ai/widgets/ai/ai_panel.dart';
import 'package:quill_papyrus_ai/widgets/common/atelier_marks.dart';
import 'package:quill_papyrus_ai/widgets/common/tactile_pressable.dart';
import 'package:quill_papyrus_ai/widgets/corkboard/corkboard_view.dart';
import 'package:quill_papyrus_ai/widgets/editor/document_map_widget.dart';
import 'package:quill_papyrus_ai/widgets/editor/grammar_check_widget.dart';
import 'package:quill_papyrus_ai/widgets/editor/scene_metadata_inspector.dart';

enum SidecarTab {
  aiAssistant,
  documentMap,
  grammarCheck,
  sceneMetadata,
  corkboard,
}

class SidecarPane extends ConsumerStatefulWidget {
  const SidecarPane({super.key});

  @override
  ConsumerState<SidecarPane> createState() => _SidecarPaneState();
}

class _SidecarPaneState extends ConsumerState<SidecarPane> {
  SidecarTab _activeTab = SidecarTab.aiAssistant;

  @override
  Widget build(BuildContext context) {
    ref.watch(themeProvider);
    final editorState = ref.watch(editorProvider);
    final workspaceState = ref.watch(workspaceProvider);
    final activeTab = editorState.activeTab;

    FileNode? targetFolder;
    if (workspaceState.fileTree != null) {
      if (workspaceState.selectedFolderUri != null) {
        targetFolder = workspaceState.fileTree!.findByUri(workspaceState.selectedFolderUri!);
      }
      targetFolder ??= workspaceState.fileTree;
    }

    return ColoredBox(
      color: GruvboxColors.bgHard,
      child: LayoutBuilder(
        builder: (context, paneConstraints) {
          final showInactiveLabels = paneConstraints.maxWidth >= 285;
          return Column(
            children: [
              // Recessed Segmented Studio Switcher
              Container(
                constraints: const BoxConstraints(minHeight: 40),
                padding: const EdgeInsets.fromLTRB(6, 5, 6, 5),
                decoration: BoxDecoration(
                  color: GruvboxColors.bgHard,
                  border: Border(
                    bottom: BorderSide(color: GruvboxColors.subtleDivider, width: 0.75),
                  ),
                ),
                child: Container(
                  padding: const EdgeInsets.all(2),
                  decoration: BoxDecoration(
                    color: GruvboxColors.bg.withValues(alpha: 0.65),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: GruvboxColors.subtleDivider, width: 0.5),
                  ),
                  child: Row(
                    children: [
                      _buildTabButton(
                        tab: SidecarTab.aiAssistant,
                        customLeading: (selected) => InkQuillSparkMark(
                          size: 13.5,
                          color: selected ? GruvboxColors.accent : GruvboxColors.fgMuted,
                        ),
                        label: 'AI',
                        showInactiveLabels: showInactiveLabels,
                      ),
                      _buildTabButton(
                        tab: SidecarTab.documentMap,
                        icon: Icons.segment_rounded,
                        label: 'Outline',
                        showInactiveLabels: showInactiveLabels,
                      ),
                      _buildTabButton(
                        tab: SidecarTab.grammarCheck,
                        icon: Icons.spellcheck_rounded,
                        label: 'Grammar',
                        showInactiveLabels: showInactiveLabels,
                      ),
                      _buildTabButton(
                        tab: SidecarTab.sceneMetadata,
                        icon: Icons.tune_rounded,
                        label: 'Info',
                        showInactiveLabels: showInactiveLabels,
                      ),
                      _buildTabButton(
                        tab: SidecarTab.corkboard,
                        icon: Icons.grid_view_rounded,
                        label: 'Board',
                        showInactiveLabels: showInactiveLabels,
                      ),
                    ],
                  ),
                ),
              ),

              Expanded(
                child: _buildActiveTabContent(activeTab, targetFolder),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildActiveTabContent(dynamic activeTab, FileNode? targetFolder) {
    switch (_activeTab) {
      case SidecarTab.aiAssistant:
        return AiPanel();
      case SidecarTab.documentMap:
        return activeTab != null
            ? DocumentMapWidget(
                content: activeTab.content,
                onHeadingSelected: (line, offset) {
                  final String content = activeTab.content;
                  final safeOffset = offset.clamp(0, content.length);
                  final lineEnd = content.indexOf('\n', safeOffset);
                  final spanLen = ((lineEnd == -1 ? content.length : lineEnd) - safeOffset).clamp(1, 120);
                  ref.read(editorProvider.notifier).updateCursor(line, 1);
                  ref.read(editorProvider.notifier).highlightRange(
                        offset: safeOffset,
                        length: spanLen,
                        color: GruvboxColors.accent,
                        isReplacement: true,
                      );
                },
              )
            : _buildQuietEmptyHint('Open a document to inspect its heading outline');
      case SidecarTab.grammarCheck:
        return activeTab != null
            ? GrammarCheckWidget(
                content: activeTab.content,
                onNavigateToLine: (line, offset) {
                  final String content = activeTab.content;
                  final safeOffset = offset.clamp(0, content.length);
                  ref.read(editorProvider.notifier).updateCursor(line, 1);
                  ref.read(editorProvider.notifier).highlightRange(
                        offset: safeOffset,
                        length: 1,
                        color: GruvboxColors.orange,
                        isReplacement: true,
                      );
                },
              )
            : _buildQuietEmptyHint('Open a document to review grammar & spelling');
      case SidecarTab.sceneMetadata:
        return SceneMetadataInspector();
      case SidecarTab.corkboard:
        return targetFolder != null
            ? CorkboardView(folderNode: targetFolder)
            : _buildQuietEmptyHint('Select a folder to view document cards');
    }
  }

  Widget _buildQuietEmptyHint(String message) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24.0),
        child: Text(
          message,
          textAlign: TextAlign.center,
          style: AppTypography.uiLabel(GruvboxColors.fgMuted, fontSize: 12.5),
        ),
      ),
    );
  }

  Widget _buildTabButton({
    required SidecarTab tab,
    IconData? icon,
    Widget Function(bool isSelected)? customLeading,
    required String label,
    required bool showInactiveLabels,
  }) {
    final isSelected = _activeTab == tab;
    final showLabel = isSelected || showInactiveLabels;

    return Expanded(
      flex: isSelected && !showInactiveLabels ? 2 : 1,
      child: TactilePressable(
        tooltip: label,
        pressedScale: 0.95,
        onTap: () => setState(() => _activeTab = tab),
        child: AnimatedContainer(
          duration: AppMotion.fastTransition,
          curve: AppMotion.snappyEaseOut,
          decoration: BoxDecoration(
            color: isSelected ? GruvboxColors.bg1 : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
            border: isSelected
                ? Border.all(color: GruvboxColors.hairlineBorder, width: 0.75)
                : null,
          ),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 4),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (customLeading != null)
                customLeading(isSelected)
              else if (icon != null)
                Icon(
                  icon,
                  size: 13.5,
                  color: isSelected ? GruvboxColors.accent : GruvboxColors.fgMuted,
                ),
              if (showLabel) ...[
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.uiLabel(
                      isSelected ? GruvboxColors.fg : GruvboxColors.fgMuted,
                      fontSize: 11,
                      fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
