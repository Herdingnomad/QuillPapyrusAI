import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' show DisplayFeatureType;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:quill_papyrus_ai/layout/single_pane_nav.dart';
import 'package:quill_papyrus_ai/layout/three_pane_layout.dart';
import 'package:quill_papyrus_ai/models/workspace_state.dart';
import 'package:quill_papyrus_ai/providers/ai_provider.dart';
import 'package:quill_papyrus_ai/providers/editor_provider.dart';
import 'package:quill_papyrus_ai/providers/layout_provider.dart';
import 'package:quill_papyrus_ai/providers/theme_provider.dart';
import 'package:quill_papyrus_ai/providers/workspace_provider.dart';
import 'package:quill_papyrus_ai/services/device_mode_service.dart';
import 'package:quill_papyrus_ai/services/quick_note_service.dart';
import 'package:quill_papyrus_ai/services/widget_service.dart';
import 'package:quill_papyrus_ai/theme/gruvbox_theme.dart';
import 'package:quill_papyrus_ai/widgets/common/desktop_window_bar.dart';
import 'package:quill_papyrus_ai/widgets/dialogs/global_search_dialog.dart';
import 'package:quill_papyrus_ai/widgets/dialogs/quick_open_dialog.dart';
import 'package:quill_papyrus_ai/widgets/editor/editor_pane.dart';
import 'package:quill_papyrus_ai/widgets/file_tree/file_tree_panel.dart';
import 'package:quill_papyrus_ai/widgets/sidecar/sidecar_pane.dart';
import 'package:quill_papyrus_ai/widgets/editor/voice_recorder_sheet.dart';

class AdaptiveShell extends ConsumerStatefulWidget {
  const AdaptiveShell({super.key});

  @override
  ConsumerState<AdaptiveShell> createState() => _AdaptiveShellState();
}

class _AdaptiveShellState extends ConsumerState<AdaptiveShell> with WidgetsBindingObserver {
  Timer? _inactivityUnloadTimer;
  StreamSubscription<String>? _actionSubscription;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final state = ref.read(workspaceProvider);
      if (state.status == WorkspaceStatus.initial) {
        await ref.read(workspaceProvider.notifier).loadDefaultWorkspace();
      }
      if (!mounted) return;

      // Check if launched via AppWidget action or deep-link
      final initialAction = await ref.read(widgetServiceProvider).getInitialAction();
      if (!mounted) return;
      if (initialAction != null && initialAction.isNotEmpty) {
        _handleActionUri(initialAction);
      }

      // Sync workspace root, active Atelier theme, and initialize quick note notification
      final wsRoot = ref.read(workspaceProvider).rootUri;
      if (wsRoot != null) {
        ref.read(widgetServiceProvider).updateWorkspaceRoot(wsRoot);
      }
      ref.read(widgetServiceProvider).updateWidgetTheme(ref.read(themeProvider).activeTheme);
      ref.read(widgetServiceProvider).showQuickNoteNotification();
    });

    // Listen for incoming widget actions while app is already running
    _actionSubscription = ref.read(widgetServiceProvider).actionStream.listen((action) {
      if (mounted) {
        _handleActionUri(action);
      }
    });
  }

  Future<void> _handleActionUri(String action) async {
    final uri = Uri.tryParse(action);
    if (uri != null && uri.scheme == 'quillpapyrus') {
      final host = uri.host.toLowerCase();
      final path = uri.path.toLowerCase();
      if (host == 'voice-note' || path == '/voice-note') {
        await ref.read(quickNoteServiceProvider).ensureVaultDirectories();
        if (mounted) {
          VoiceRecorderSheet.show(
            context,
            initialDestination: VoiceNoteDestination.newQuickNote,
          );
        }
        return;
      } else if (host == 'ai-chat' || path == '/ai-chat') {
        ref.read(layoutProvider.notifier).setRightPaneVisible(true);
        return;
      }
    }
    await ref.read(quickNoteServiceProvider).handleActionUri(action);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _inactivityUnloadTimer?.cancel();
    _actionSubscription?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // User returned / focused app - cancel any pending model unload timer
      _inactivityUnloadTimer?.cancel();
      _inactivityUnloadTimer = null;
      // Refresh workspace so notes captured via widget or notification appear immediately
      if (ref.read(workspaceProvider).rootUri != null) {
        ref.read(workspaceProvider.notifier).refreshWorkspace();
      }
    } else if (state == AppLifecycleState.detached) {
      // Process is terminating - immediately flush unwritten editor drafts to disk & unload native model
      ref.read(editorProvider.notifier).flushPendingWrites();
      _inactivityUnloadTimer?.cancel();
      ref.read(aiProvider.notifier).unloadModel();
    } else if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) {
      // Immediately flush pending debounced writes to disk so backgrounding never loses data
      ref.read(editorProvider.notifier).flushPendingWrites();

      // In Samsung DeX multi-window, clicking an adjacent window sends Quill to paused.
      // Do NOT unload immediately. Start a 5-minute grace timer before unloading RAM.
      _inactivityUnloadTimer?.cancel();
      _inactivityUnloadTimer = Timer(const Duration(minutes: 5), () {
        ref.read(aiProvider.notifier).unloadModel();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    // Watch themeProvider so live theme changes repaint the entire shell without stale const subtrees
    ref.watch(themeProvider);
    ref.listen<ThemeState>(themeProvider, (previous, next) {
      if (previous?.activeTheme != next.activeTheme) {
        ref.read(widgetServiceProvider).updateWidgetTheme(next.activeTheme);
      }
    });

    // Auto-collapse sidebars on medium viewports (680-1100dp) when entering side-by-side
    // dual-pane mode, and restore them cleanly on exit.
    ref.listen<bool>(
      editorProvider.select((s) => s.isDualPaneOpen),
      (wasDual, isDual) {
        if (wasDual == isDual) return;
        final size = MediaQuery.sizeOf(context);
        if (isDual) {
          if (size.width >= 680.0 && size.height >= 480.0 && size.width < 1120.0) {
            ref.read(layoutProvider.notifier).collapseSidebarsForDualPane();
          }
        } else {
          ref.read(layoutProvider.notifier).restoreSidebarsAfterDualPane();
        }
      },
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        // Material 3 compact breakpoint is 600dp.
        // Samsung Galaxy Z Fold folded cover screen is ~360-410dp.
        // Samsung Galaxy Z Fold unfolded screen is ~768-884dp.
        // Samsung DeX desktop display is typically >= 1000dp.
        bool isFoldedOrNarrow = constraints.maxWidth < 650;

        try {
          final displayFeatures = MediaQuery.of(context).displayFeatures;
          final hasActiveFold = displayFeatures.any(
            (f) => f.type == DisplayFeatureType.hinge || f.type == DisplayFeatureType.fold,
          );
          if (hasActiveFold && constraints.maxWidth >= 600) {
            isFoldedOrNarrow = false;
          }
        } catch (_) {
          // Fallback to width-based
        }

        final isZenMode = ref.watch(layoutProvider).isZenMode;
        final deviceMode = ref.watch(deviceModeProvider);
        final isDesktopOs = !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS);
        // Only pad top on mobile devices in full-screen phone mode.
        // In Samsung DeX, multi-window mode, or desktop OS, the window has a caption bar or DeX taskbar, so no top padding is needed.
        final shouldPadTop = !isDesktopOs && !deviceMode.isDeXOrMultiWindow;

        final Widget content = isFoldedOrNarrow
            ? SinglePaneNav()
            : Scaffold(
                backgroundColor: GruvboxColors.bg,
                body: SafeArea(
                  top: shouldPadTop,
                  child: Column(
                    children: [
                      if (!isZenMode) DesktopWindowBar(),
                      Expanded(
                        child: ThreePaneLayout(
                          leftPane: FileTreePanel(),
                          centerPane: EditorPane(),
                          rightPane: SidecarPane(),
                        ),
                      ),
                    ],
                  ),
                ),
              );

        return CallbackShortcuts(
          bindings: {
            // Escape: Exit Zen Mode
            const SingleActivator(LogicalKeyboardKey.escape): () {
              if (ref.read(layoutProvider).isZenMode) {
                ref.read(layoutProvider.notifier).exitZenMode();
              }
            },
            // Save: Ctrl+S / Cmd+S
            const SingleActivator(LogicalKeyboardKey.keyS, control: true): () {
              ref.read(editorProvider.notifier).saveActiveFile();
            },
            const SingleActivator(LogicalKeyboardKey.keyS, meta: true): () {
              ref.read(editorProvider.notifier).saveActiveFile();
            },
            // Quick Note / New Note: Ctrl+N / Cmd+N
            const SingleActivator(LogicalKeyboardKey.keyN, control: true): () {
              ref.read(quickNoteServiceProvider).createQuickNote();
            },
            const SingleActivator(LogicalKeyboardKey.keyN, meta: true): () {
              ref.read(quickNoteServiceProvider).createQuickNote();
            },
            // Quick Open File Switcher: Ctrl+P / Cmd+P & Ctrl+O / Cmd+O
            const SingleActivator(LogicalKeyboardKey.keyP, control: true): () {
              QuickOpenDialog.show(context);
            },
            const SingleActivator(LogicalKeyboardKey.keyP, meta: true): () {
              QuickOpenDialog.show(context);
            },
            const SingleActivator(LogicalKeyboardKey.keyO, control: true): () {
              QuickOpenDialog.show(context);
            },
            const SingleActivator(LogicalKeyboardKey.keyO, meta: true): () {
              QuickOpenDialog.show(context);
            },
            // Close Active Tab: Ctrl+W / Cmd+W
            const SingleActivator(LogicalKeyboardKey.keyW, control: true): () {
              ref.read(editorProvider.notifier).closeActiveTab();
            },
            const SingleActivator(LogicalKeyboardKey.keyW, meta: true): () {
              ref.read(editorProvider.notifier).closeActiveTab();
            },
            // Cycle Tabs: Ctrl+Tab (next) & Ctrl+Shift+Tab (prev)
            const SingleActivator(LogicalKeyboardKey.tab, control: true): () {
              ref.read(editorProvider.notifier).nextTab();
            },
            const SingleActivator(LogicalKeyboardKey.tab, control: true, shift: true): () {
              ref.read(editorProvider.notifier).previousTab();
            },
            // Command Palette: Ctrl+Shift+P / Cmd+Shift+P
            const SingleActivator(LogicalKeyboardKey.keyP, control: true, shift: true): () {
              QuickOpenDialog.show(context, initialQuery: '>');
            },
            const SingleActivator(LogicalKeyboardKey.keyP, meta: true, shift: true): () {
              QuickOpenDialog.show(context, initialQuery: '>');
            },
            // Global Search: Ctrl+Shift+F / Cmd+Shift+F
            const SingleActivator(LogicalKeyboardKey.keyF, control: true, shift: true): () {
              GlobalSearchDialog.show(context);
            },
            const SingleActivator(LogicalKeyboardKey.keyF, meta: true, shift: true): () {
              GlobalSearchDialog.show(context);
            },
            // Toggle Zen Mode: F11
            const SingleActivator(LogicalKeyboardKey.f11): () {
              ref.read(layoutProvider.notifier).toggleZenMode();
            },
            // Toggle File Explorer Sidebar: Ctrl+Shift+E / Cmd+Shift+E (frees Ctrl+B for Bold)
            const SingleActivator(LogicalKeyboardKey.keyE, control: true, shift: true): () {
              ref.read(layoutProvider.notifier).toggleLeftPane();
            },
            const SingleActivator(LogicalKeyboardKey.keyE, meta: true, shift: true): () {
              ref.read(layoutProvider.notifier).toggleLeftPane();
            },
            // Toggle Studio / AI Assistant Sidebar: Ctrl+J / Cmd+J
            const SingleActivator(LogicalKeyboardKey.keyJ, control: true): () {
              ref.read(layoutProvider.notifier).toggleRightPane();
            },
            const SingleActivator(LogicalKeyboardKey.keyJ, meta: true): () {
              ref.read(layoutProvider.notifier).toggleRightPane();
            },
            // View Mode shortcuts: Ctrl+1 (Live), Ctrl+2 (Source), Ctrl+3 (Split), Ctrl+4 (Preview)
            const SingleActivator(LogicalKeyboardKey.digit1, control: true): () {
              ref.read(editorProvider.notifier).setViewMode(EditorViewMode.live);
            },
            const SingleActivator(LogicalKeyboardKey.digit2, control: true): () {
              ref.read(editorProvider.notifier).setViewMode(EditorViewMode.source);
            },
            const SingleActivator(LogicalKeyboardKey.digit3, control: true): () {
              ref.read(editorProvider.notifier).setViewMode(EditorViewMode.split);
            },
            const SingleActivator(LogicalKeyboardKey.digit4, control: true): () {
              ref.read(editorProvider.notifier).setViewMode(EditorViewMode.preview);
            },
            // Toggle Live / Source Edit Mode: Ctrl+E / Cmd+E
            const SingleActivator(LogicalKeyboardKey.keyE, control: true): () {
              final currentMode = ref.read(editorProvider).focusedViewMode;
              ref.read(editorProvider.notifier).setViewMode(
                currentMode == EditorViewMode.live ? EditorViewMode.source : EditorViewMode.live,
              );
            },
            const SingleActivator(LogicalKeyboardKey.keyE, meta: true): () {
              final currentMode = ref.read(editorProvider).focusedViewMode;
              ref.read(editorProvider.notifier).setViewMode(
                currentMode == EditorViewMode.live ? EditorViewMode.source : EditorViewMode.live,
              );
            },
            // Toggle Side-by-Side Dual Document Split: Ctrl+\ / Cmd+\
            const SingleActivator(LogicalKeyboardKey.backslash, control: true): () {
              final size = MediaQuery.sizeOf(context);
              if (size.width >= 680.0 && size.height >= 480.0) {
                ref.read(editorProvider.notifier).toggleDualPaneWithNextTab();
              }
            },
            const SingleActivator(LogicalKeyboardKey.backslash, meta: true): () {
              final size = MediaQuery.sizeOf(context);
              if (size.width >= 680.0 && size.height >= 480.0) {
                ref.read(editorProvider.notifier).toggleDualPaneWithNextTab();
              }
            },
            // Switch focus between Primary & Secondary split panes: Ctrl+Alt+Left / Right
            const SingleActivator(LogicalKeyboardKey.arrowLeft, control: true, alt: true): () {
              ref.read(editorProvider.notifier).setFocusedSlot(EditorPaneSlot.primary);
            },
            const SingleActivator(LogicalKeyboardKey.arrowRight, control: true, alt: true): () {
              ref.read(editorProvider.notifier).setFocusedSlot(EditorPaneSlot.secondary);
            },
          },
          child: Focus(
            autofocus: true,
            child: PopScope(
              canPop: !isZenMode,
              onPopInvokedWithResult: (didPop, result) {
                if (!didPop && isZenMode) {
                  ref.read(layoutProvider.notifier).exitZenMode();
                }
              },
              child: content,
            ),
          ),
        );
      },
    );
  }
}
