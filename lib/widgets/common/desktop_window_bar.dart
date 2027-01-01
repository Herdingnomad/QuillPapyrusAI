import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:quill_papyrus_ai/providers/editor_provider.dart';
import 'package:quill_papyrus_ai/providers/layout_provider.dart';
import 'package:quill_papyrus_ai/providers/theme_provider.dart';
import 'package:quill_papyrus_ai/providers/workspace_provider.dart';
import 'package:quill_papyrus_ai/services/quick_note_service.dart';
import 'package:quill_papyrus_ai/theme/app_materials.dart';
import 'package:quill_papyrus_ai/theme/app_motion.dart';
import 'package:quill_papyrus_ai/theme/app_typography.dart';
import 'package:quill_papyrus_ai/theme/gruvbox_theme.dart';
import 'package:quill_papyrus_ai/widgets/common/atelier_marks.dart';
import 'package:quill_papyrus_ai/widgets/common/tactile_pressable.dart';
import 'package:quill_papyrus_ai/widgets/dialogs/quick_open_dialog.dart';
import 'package:quill_papyrus_ai/widgets/dialogs/theme_manager_dialog.dart';
import 'package:quill_papyrus_ai/widgets/editor/voice_recorder_sheet.dart';

class DesktopWindowBar extends ConsumerWidget {
  const DesktopWindowBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(themeProvider);
    final layoutState = ref.watch(layoutProvider);
    final editorState = ref.watch(editorProvider);
    final workspaceState = ref.watch(workspaceProvider);
    final activeTab = editorState.activeTab;

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final showPillLabels = width >= 820;
        final showShortcutBadge = width >= 920;
        final maxBreadcrumbWidth = (width * 0.30).clamp(110.0, 280.0);

        return FrostedChrome(
          blur: 20.0,
          backgroundColor: GruvboxColors.bgHard,
          border: Border(
            bottom: BorderSide(
              color: GruvboxColors.subtleDivider,
              width: 0.75,
            ),
          ),
          child: Container(
            height: 42,
            padding: const EdgeInsets.symmetric(horizontal: 12.0),
            child: Row(
              children: [
                // Left: Handmade Brand Identity (Nib + Literary Wordmark)
                FountainNibMark(
                  size: 16,
                  color: GruvboxColors.accent,
                ),
                const SizedBox(width: 7),
                Text(
                  'Quill & Papyrus',
                  style: AppTypography.brandWordmark(GruvboxColors.fg, fontSize: 14.5),
                ),

                const SizedBox(width: 12),
                Container(width: 0.75, height: 14, color: GruvboxColors.subtleDivider),
                const SizedBox(width: 8),

                // Left Pane Toggle Pill
                _HeaderPillButton(
                  leading: Icon(
                    Icons.folder_outlined,
                    size: 14,
                    color: layoutState.isLeftPaneVisible ? GruvboxColors.accent : GruvboxColors.fgMuted,
                  ),
                  label: showPillLabels ? 'Files' : null,
                  isActive: layoutState.isLeftPaneVisible,
                  tooltip: 'Toggle File Tree (Ctrl+Shift+E)',
                  onTap: () => ref.read(layoutProvider.notifier).toggleLeftPane(),
                ),

                const SizedBox(width: 4),

                // Right Pane / Studio Toggle Pill
                _HeaderPillButton(
                  leading: InkQuillSparkMark(
                    size: 14,
                    color: layoutState.isRightPaneVisible ? GruvboxColors.accent : GruvboxColors.fgMuted,
                  ),
                  label: showPillLabels ? 'Studio' : null,
                  isActive: layoutState.isRightPaneVisible,
                  tooltip: 'Toggle Studio & AI Assistant (Ctrl+J)',
                  onTap: () => ref.read(layoutProvider.notifier).toggleRightPane(),
                ),

                const SizedBox(width: 8),

                // Unified Center Document Folio & Quick Open Pill (VS Code style)
                Expanded(
                  child: Center(
                    child: TactilePressable(
                      tooltip: activeTab != null
                          ? '${activeTab.fileName} • Click for Quick Open (Ctrl+P)'
                          : 'Quick Open Files (Ctrl+P)',
                      onTap: () => QuickOpenDialog.show(context),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 4),
                        decoration: BoxDecoration(
                          color: GruvboxColors.bg1.withValues(alpha: 0.72),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: GruvboxColors.subtleDivider, width: 0.75),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              activeTab != null
                                  ? (activeTab.isPdf
                                      ? Icons.picture_as_pdf_outlined
                                      : Icons.article_outlined)
                                  : Icons.search_rounded,
                              size: 13.5,
                              color: GruvboxColors.fgMuted,
                            ),
                            const SizedBox(width: 6),
                            ConstrainedBox(
                              constraints: BoxConstraints(maxWidth: maxBreadcrumbWidth),
                              child: Text(
                                activeTab != null
                                    ? activeTab.fileName
                                    : (workspaceState.rootUri != null
                                        ? 'Quick Open • ${workspaceState.rootUri!.split(RegExp(r'[/\\]')).last}'
                                        : 'Quick Open'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppTypography.uiLabel(
                                  activeTab != null ? GruvboxColors.fg : GruvboxColors.fgMuted,
                                  fontSize: 12,
                                  fontWeight: activeTab != null ? FontWeight.w600 : FontWeight.w500,
                                ),
                              ),
                            ),
                            if (activeTab?.isDirty == true) ...[
                              const SizedBox(width: 6),
                              Container(
                                width: 6,
                                height: 6,
                                decoration: BoxDecoration(
                                  color: GruvboxColors.accent,
                                  shape: BoxShape.circle,
                                ),
                              ),
                            ],
                            if (activeTab != null) ...[
                              const SizedBox(width: 7),
                              Icon(Icons.search_rounded, size: 12.5, color: GruvboxColors.fgMuted),
                            ],
                            if (showShortcutBadge) ...[
                              const SizedBox(width: 7),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                                decoration: BoxDecoration(
                                  color: GruvboxColors.bg2.withValues(alpha: 0.7),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text(
                                  'Ctrl P',
                                  style: AppTypography.tabularMetric(
                                    GruvboxColors.fgMuted,
                                    fontSize: 9.5,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),

                const SizedBox(width: 8),

                // Quick Note (+)
                _HeaderIconButton(
                  icon: Icons.add,
                  tooltip: 'Quick Note (Ctrl+N)',
                  onTap: () => ref.read(quickNoteServiceProvider).createQuickNote(),
                ),

                // Record Voice Memo
                _HeaderIconButton(
                  icon: Icons.mic_none_rounded,
                  tooltip: 'Record Voice Memo',
                  onTap: () => VoiceRecorderSheet.show(context),
                ),

                // Theme Manager
                _HeaderIconButton(
                  icon: Icons.palette_outlined,
                  tooltip: 'Color Themes & Styling',
                  onTap: () => showThemeManagerDialog(context, ref),
                ),

                // Enter Zen Mode
                _HeaderIconButton(
                  icon: Icons.crop_free_rounded,
                  tooltip: 'Zen Mode (F11)',
                  onTap: () => ref.read(layoutProvider.notifier).toggleZenMode(),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _HeaderPillButton extends StatelessWidget {
  final Widget leading;
  final String? label;
  final bool isActive;
  final String tooltip;
  final VoidCallback onTap;

  const _HeaderPillButton({
    required this.leading,
    this.label,
    required this.isActive,
    required this.tooltip,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return TactilePressable(
      pressedScale: 0.95,
      tooltip: tooltip,
      onTap: onTap,
      child: AnimatedContainer(
        duration: AppMotion.fastTransition,
        curve: AppMotion.snappyEaseOut,
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          color: isActive ? GruvboxColors.bg1 : Colors.transparent,
          borderRadius: BorderRadius.circular(7),
          border: Border.all(
            color: isActive ? GruvboxColors.subtleDivider : Colors.transparent,
            width: 0.75,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            leading,
            if (label != null) ...[
              const SizedBox(width: 6),
              Text(
                label!,
                style: AppTypography.uiLabel(
                  isActive ? GruvboxColors.fg : GruvboxColors.fgMuted,
                  fontSize: 11.5,
                  fontWeight: isActive ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _HeaderIconButton extends StatefulWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  const _HeaderIconButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  @override
  State<_HeaderIconButton> createState() => _HeaderIconButtonState();
}

class _HeaderIconButtonState extends State<_HeaderIconButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: TactilePressable(
        pressedScale: 0.92,
        tooltip: widget.tooltip,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: AppMotion.pressFeedback,
          curve: AppMotion.snappyEaseOut,
          width: (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) ? 38 : 30,
          height: (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) ? 38 : 30,
          margin: const EdgeInsets.only(left: 2),
          decoration: BoxDecoration(
            color: _hovered ? GruvboxColors.bg1 : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
          ),
          alignment: Alignment.center,
          child: Icon(
            widget.icon,
            size: 16.5,
            color: _hovered ? GruvboxColors.fg : GruvboxColors.fgMuted,
          ),
        ),
      ),
    );
  }
}
