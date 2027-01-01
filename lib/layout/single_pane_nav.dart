import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:quill_papyrus_ai/providers/diff_provider.dart';
import 'package:quill_papyrus_ai/providers/editor_provider.dart';
import 'package:quill_papyrus_ai/providers/layout_provider.dart';
import 'package:quill_papyrus_ai/providers/theme_provider.dart';
import 'package:quill_papyrus_ai/services/quick_note_service.dart';
import 'package:quill_papyrus_ai/theme/app_materials.dart';
import 'package:quill_papyrus_ai/theme/app_motion.dart';
import 'package:quill_papyrus_ai/theme/app_typography.dart';
import 'package:quill_papyrus_ai/theme/gruvbox_theme.dart';
import 'package:quill_papyrus_ai/widgets/common/atelier_marks.dart';
import 'package:quill_papyrus_ai/widgets/common/tactile_pressable.dart';
import 'package:quill_papyrus_ai/widgets/dialogs/quick_open_dialog.dart';
import 'package:quill_papyrus_ai/widgets/dialogs/theme_manager_dialog.dart';
import 'package:quill_papyrus_ai/widgets/editor/editor_pane.dart';
import 'package:quill_papyrus_ai/widgets/editor/voice_recorder_sheet.dart';
import 'package:quill_papyrus_ai/widgets/file_tree/file_tree_panel.dart';
import 'package:quill_papyrus_ai/widgets/sidecar/sidecar_pane.dart';

class SinglePaneNav extends ConsumerStatefulWidget {
  const SinglePaneNav({super.key});

  @override
  ConsumerState<SinglePaneNav> createState() => _SinglePaneNavState();
}

class _SinglePaneNavState extends ConsumerState<SinglePaneNav> {
  int _currentIndex = 1;
  late final PageController _pageController;
  bool _isAnimatingToPage = false;

  @override
  void initState() {
    super.initState();
    _pageController = PageController(initialPage: _currentIndex);
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _goToPage(int index) async {
    final target = index.clamp(0, 2);
    if (_currentIndex == target &&
        (!_pageController.hasClients || _pageController.page?.round() == target)) {
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    HapticFeedback.selectionClick();
    setState(() {
      _currentIndex = target;
    });
    if (_pageController.hasClients) {
      _isAnimatingToPage = true;
      try {
        await _pageController.animateToPage(
          target,
          duration: AppMotion.paneTransition,
          curve: AppMotion.snappyEaseOut,
        );
      } finally {
        _isAnimatingToPage = false;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<LayoutState>(layoutProvider, (previous, next) {
      if (previous == null) return;
      if (previous.isLeftPaneVisible != next.isLeftPaneVisible) {
        if (_currentIndex == 0 && !next.isLeftPaneVisible) {
          _goToPage(1);
        } else if (_currentIndex != 0 && next.isLeftPaneVisible) {
          _goToPage(0);
        }
      } else if (previous.isRightPaneVisible != next.isRightPaneVisible) {
        if (_currentIndex == 2 && !next.isRightPaneVisible) {
          _goToPage(1);
        } else if (_currentIndex != 2 && next.isRightPaneVisible) {
          _goToPage(2);
        }
      }
    });

    // Auto-switch to Editor (Page 1) when user opens/switches a document or jumps from Outline/Grammar
    ref.listen<EditorState>(editorProvider, (previous, next) {
      if (previous == null) return;
      final tabChanged = next.activeTab?.uri != null &&
          next.activeTab?.uri != previous.activeTab?.uri;
      final highlightJumped = next.highlightVersion != previous.highlightVersion &&
          next.activeHighlightRange != null;
      if ((tabChanged || highlightJumped) && _currentIndex != 1) {
        _goToPage(1);
      }
    });

    // Auto-switch to Editor (Page 1) when an inline AI diff is proposed from Studio/AI tab
    ref.listen<DiffState>(diffProvider, (previous, next) {
      if (next.proposal != null && next.proposal != previous?.proposal && _currentIndex != 1) {
        _goToPage(1);
      }
    });

    ref.watch(themeProvider);
    final layoutState = ref.watch(layoutProvider);
    final editorState = ref.watch(editorProvider);
    final isZen = layoutState.isZenMode;
    final activeTab = editorState.activeTab;

    const panes = <Widget>[
      _KeepAlivePane(child: FileTreePanel()),
      _KeepAlivePane(child: EditorPane()),
      _KeepAlivePane(child: SidecarPane()),
    ];

    return Scaffold(
      backgroundColor: GruvboxColors.bg,
      appBar: isZen
          ? null
          : PreferredSize(
              preferredSize: const Size.fromHeight(48),
              child: SafeArea(
                bottom: false,
                child: FrostedChrome(
                  blur: 20.0,
                  backgroundColor: GruvboxColors.bgHard.withValues(alpha: 0.92),
                  border: Border(
                    bottom: BorderSide(
                      color: GruvboxColors.subtleDivider,
                      width: 0.75,
                    ),
                  ),
                  child: Container(
                    height: 48,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Row(
                      children: [
                        FountainNibMark(
                          size: 16,
                          color: GruvboxColors.accent,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: TactilePressable(
                              tooltip: 'Quick Open (Ctrl+P)',
                              onTap: () => QuickOpenDialog.show(context),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                decoration: BoxDecoration(
                                  color: GruvboxColors.bg1.withValues(alpha: 0.72),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                    color: GruvboxColors.subtleDivider,
                                    width: 0.75,
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Flexible(
                                      child: Text(
                                        activeTab != null ? activeTab.fileName : 'Quick Open...',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: activeTab != null
                                            ? AppTypography.sectionTitle(
                                                GruvboxColors.fg,
                                                fontSize: 14,
                                              )
                                            : AppTypography.uiLabel(
                                                GruvboxColors.fgMuted,
                                                fontSize: 13,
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
                                    const SizedBox(width: 7),
                                    Icon(
                                      Icons.search_rounded,
                                      size: 14.5,
                                      color: GruvboxColors.fgMuted,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                        TactilePressable(
                          tooltip: 'Quick Note',
                          onTap: () => ref.read(quickNoteServiceProvider).createQuickNote(),
                          child: Padding(
                            padding: const EdgeInsets.all(10.0),
                            child: Icon(Icons.add, size: 20, color: GruvboxColors.fgMuted),
                          ),
                        ),
                        PopupMenuButton<String>(
                          tooltip: 'More Actions',
                          icon: Icon(Icons.more_vert_rounded, size: 19, color: GruvboxColors.fgMuted),
                          color: GruvboxColors.bg1,
                          onSelected: (val) {
                            if (val == 'voice') {
                              VoiceRecorderSheet.show(context);
                            } else if (val == 'themes') {
                              showThemeManagerDialog(context, ref);
                            } else if (val == 'zen') {
                              ref.read(layoutProvider.notifier).toggleZenMode();
                            }
                          },
                          itemBuilder: (_) => [
                            PopupMenuItem(
                              value: 'voice',
                              child: Row(
                                children: [
                                  Icon(Icons.mic_none_rounded, size: 16, color: GruvboxColors.fg2),
                                  const SizedBox(width: 10),
                                  Text('Record Voice Memo', style: TextStyle(color: GruvboxColors.fg, fontSize: 13)),
                                ],
                              ),
                            ),
                            PopupMenuItem(
                              value: 'themes',
                              child: Row(
                                children: [
                                  Icon(Icons.palette_outlined, size: 16, color: GruvboxColors.accent),
                                  const SizedBox(width: 10),
                                  Text('Color Themes', style: TextStyle(color: GruvboxColors.fg, fontSize: 13)),
                                ],
                              ),
                            ),
                            PopupMenuItem(
                              value: 'zen',
                              child: Row(
                                children: [
                                  Icon(Icons.crop_free_rounded, size: 16, color: GruvboxColors.fg2),
                                  const SizedBox(width: 10),
                                  Text('Zen Mode', style: TextStyle(color: GruvboxColors.fg, fontSize: 13)),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
      body: SafeArea(
        top: isZen,
        child: Builder(
          builder: (pageCtx) {
            final isKeyboardOpen = MediaQuery.viewInsetsOf(pageCtx).bottom > 0;
            return PageView(
              controller: _pageController,
              // Disable horizontal swipe while typing (keyboard open) or in Zen Mode
              physics: (isZen || isKeyboardOpen)
                  ? const NeverScrollableScrollPhysics()
                  : const PageScrollPhysics(parent: ClampingScrollPhysics()),
              onPageChanged: (index) {
                if (_isAnimatingToPage) return;
                if (_currentIndex != index) {
                  FocusManager.instance.primaryFocus?.unfocus();
                  HapticFeedback.selectionClick();
                  setState(() {
                    _currentIndex = index;
                  });
                }
              },
              children: panes,
            );
          },
        ),
      ),
      // Keep bottomNavigationBar mounted behind the rising keyboard (only hide in Zen Mode)
      // so Flutter's Scaffold smoothly transitions contentBottom via
      // max(viewInsets.bottom, bottomNavHeight) without a frame-1 downward snap.
      bottomNavigationBar: isZen
          ? null
          : SafeArea(
              top: false,
              child: RepaintBoundary(
                child: Container(
                  margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(20),
                    boxShadow: AppMaterials.paperSheetShadows(
                      isDark: GruvboxColors.activeTheme.isDark,
                      elevationScale: 1.1,
                    ),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(20),
                    child: FrostedChrome(
                      backgroundColor: GruvboxColors.bgHard.withValues(alpha: 0.92),
                      blur: 22.0,
                      border: Border.all(
                        color: GruvboxColors.hairlineBorder,
                        width: 0.75,
                      ),
                      child: MediaQuery.removePadding(
                        context: context,
                        removeBottom: true,
                        child: Theme(
                          data: Theme.of(context).copyWith(
                            splashColor: Colors.transparent,
                            highlightColor: Colors.transparent,
                          ),
                          child: BottomNavigationBar(
                            currentIndex: _currentIndex,
                            backgroundColor: Colors.transparent,
                            elevation: 0,
                            selectedItemColor: GruvboxColors.accent,
                            unselectedItemColor: GruvboxColors.fgMuted,
                            selectedLabelStyle: AppTypography.uiLabel(
                              GruvboxColors.accent,
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                            ),
                            unselectedLabelStyle: AppTypography.uiLabel(
                              GruvboxColors.fgMuted,
                              fontSize: 11.5,
                            ),
                            type: BottomNavigationBarType.fixed,
                            onTap: _goToPage,
                            items: [
                              const BottomNavigationBarItem(
                                icon: Icon(Icons.folder_outlined, size: 20),
                                activeIcon: Icon(Icons.folder_rounded, size: 20),
                                label: 'Files',
                              ),
                              BottomNavigationBarItem(
                                icon: FountainNibMark(size: 19, color: GruvboxColors.fgMuted),
                                activeIcon: FountainNibMark(size: 19, color: GruvboxColors.accent),
                                label: 'Editor',
                              ),
                              BottomNavigationBarItem(
                                icon: InkQuillSparkMark(size: 19, color: GruvboxColors.fgMuted),
                                activeIcon: InkQuillSparkMark(size: 19, color: GruvboxColors.accent),
                                label: 'Studio',
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
    );
  }
}

class _KeepAlivePane extends StatefulWidget {
  final Widget child;

  const _KeepAlivePane({required this.child});

  @override
  State<_KeepAlivePane> createState() => _KeepAlivePaneState();
}

class _KeepAlivePaneState extends State<_KeepAlivePane>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}
