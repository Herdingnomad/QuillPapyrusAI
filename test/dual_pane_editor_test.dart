import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quill_papyrus_ai/layout/adaptive_shell.dart';
import 'package:quill_papyrus_ai/providers/editor_provider.dart';
import 'package:quill_papyrus_ai/providers/find_replace_provider.dart';
import 'package:quill_papyrus_ai/providers/layout_provider.dart';
import 'package:quill_papyrus_ai/providers/workspace_provider.dart';
import 'package:quill_papyrus_ai/services/saf_storage_service.dart';
import 'package:quill_papyrus_ai/widgets/editor/code_editor_widget.dart';
import 'package:quill_papyrus_ai/widgets/editor/editor_pane.dart';
import 'package:quill_papyrus_ai/widgets/editor/find_replace_bar.dart';
import 'package:quill_papyrus_ai/widgets/editor/markdown_toolbar.dart';
import 'package:quill_papyrus_ai/widgets/preview/markdown_preview.dart';

class _FakeSafStorage extends SafStorageService {
  final Map<String, String> files;
  final List<String> savedUris = [];

  _FakeSafStorage(this.files);

  @override
  Future<String> readFile(String uri) async => files[uri] ?? '';

  @override
  Future<void> writeFile(String uri, String content) async {
    files[uri] = content;
    savedUris.add(uri);
  }
}

void main() {
  group('Dual-Pane Editor State & Persistence Unit Tests', () {
    test('Opens two distinct files side-by-side, focuses independently, edits without cross-contamination', () async {
      final storage = _FakeSafStorage({
        '/vault/ch1.md': '# Chapter 1\nOriginal one.',
        '/vault/outline.md': '# Outline\nBeat one.',
      });
      final notifier = EditorNotifier(storage);
      addTearDown(notifier.dispose);

      await notifier.openFile('/vault/ch1.md', 'ch1.md');
      await notifier.openFileInSecondary('/vault/outline.md', 'outline.md');

      expect(notifier.state.isDualPaneOpen, isTrue);
      expect(notifier.state.primaryTab?.uri, '/vault/ch1.md');
      expect(notifier.state.secondaryTab?.uri, '/vault/outline.md');
      expect(notifier.state.focusedSlot, EditorPaneSlot.secondary);
      expect(notifier.state.activeTab?.uri, '/vault/outline.md');

      // Editing primary by URI while secondary is focused must not corrupt secondary
      notifier.updateContentForUri('/vault/ch1.md', '# Chapter 1\nRevised one.');
      expect(notifier.state.primaryTab?.content, '# Chapter 1\nRevised one.');
      expect(notifier.state.secondaryTab?.content, '# Outline\nBeat one.');

      // Editing secondary by URI updates only secondary
      notifier.updateContentForUri('/vault/outline.md', '# Outline\nBeat two.');
      expect(notifier.state.primaryTab?.content, '# Chapter 1\nRevised one.');
      expect(notifier.state.secondaryTab?.content, '# Outline\nBeat two.');

      // Per-URI undo affects only that document
      notifier.undoForUri('/vault/ch1.md');
      expect(notifier.state.primaryTab?.content, '# Chapter 1\nOriginal one.');
      expect(notifier.state.secondaryTab?.content, '# Outline\nBeat two.');

      // Switching focus syncs activeTab / activeFileUri for downstream consumers
      notifier.setFocusedSlot(EditorPaneSlot.primary);
      expect(notifier.state.activeFileUri, '/vault/ch1.md');
      notifier.setFocusedSlot(EditorPaneSlot.secondary);
      expect(notifier.state.activeFileUri, '/vault/outline.md');

      // Swapping panes swaps both URIs and view modes
      notifier.setViewModeForSlot(EditorPaneSlot.primary, EditorViewMode.source);
      notifier.setViewModeForSlot(EditorPaneSlot.secondary, EditorViewMode.preview);
      notifier.swapPanes();
      expect(notifier.state.primaryTab?.uri, '/vault/outline.md');
      expect(notifier.state.secondaryTab?.uri, '/vault/ch1.md');
      expect(notifier.state.viewModeForSlot(EditorPaneSlot.primary), EditorViewMode.preview);
      expect(notifier.state.viewModeForSlot(EditorPaneSlot.secondary), EditorViewMode.source);

      // Closing secondary pane exits split while keeping both tabs open
      notifier.closeSecondaryPane();
      expect(notifier.state.isDualPaneOpen, isFalse);
      expect(notifier.state.tabs.length, 2);
      expect(notifier.state.focusedSlot, EditorPaneSlot.primary);
    });

    test('Prevents same-file duplicate split, collapses same-file split mode, and handles tab close/rename', () async {
      final storage = _FakeSafStorage({
        '/vault/a.md': 'Alpha',
        '/vault/b.md': 'Beta',
      });
      final notifier = EditorNotifier(storage);
      addTearDown(notifier.dispose);

      await notifier.openFile('/vault/a.md', 'a.md');
      notifier.setViewMode(EditorViewMode.split);
      expect(notifier.state.viewMode, EditorViewMode.split);

      // Attempting to open A in secondary while only A exists does not duplicate
      await notifier.openFileInSecondary('/vault/a.md', 'a.md');
      expect(notifier.state.isDualPaneOpen, isFalse);

      // Opening B in secondary collapses primary same-file split -> live
      await notifier.openFileInSecondary('/vault/b.md', 'b.md');
      expect(notifier.state.isDualPaneOpen, isTrue);
      expect(notifier.state.viewModeForSlot(EditorPaneSlot.primary), EditorViewMode.live);

      // Renaming a file updates its slot URI
      notifier.updateFileUri('/vault/b.md', '/vault/b_renamed.md', newFileName: 'b_renamed.md');
      expect(notifier.state.secondaryTab?.uri, '/vault/b_renamed.md');

      // Closing primary tab promotes secondary to primary and exits split cleanly
      await notifier.closeTab('/vault/a.md');
      expect(notifier.state.isDualPaneOpen, isFalse);
      expect(notifier.state.primaryTab?.uri, '/vault/b_renamed.md');
      expect(notifier.state.activeTab?.uri, '/vault/b_renamed.md');
    });

    test('LayoutNotifier collapses and restores sidebars for dual-pane & clamps split ratio', () {
      final layout = LayoutNotifier();
      addTearDown(layout.dispose);

      expect(layout.state.isLeftPaneVisible, isTrue);
      expect(layout.state.isRightPaneVisible, isFalse);

      layout.collapseSidebarsForDualPane();
      expect(layout.state.isLeftPaneVisible, isFalse);
      expect(layout.state.isRightPaneVisible, isFalse);

      layout.restoreSidebarsAfterDualPane();
      expect(layout.state.isLeftPaneVisible, isTrue);
      expect(layout.state.isRightPaneVisible, isFalse);

      layout.updateDualPaneSplitRatio(0.1);
      expect(layout.state.dualPaneSplitRatio, LayoutNotifier.minDualPaneSplitRatio);
      layout.updateDualPaneSplitRatio(0.95);
      expect(layout.state.dualPaneSplitRatio, LayoutNotifier.maxDualPaneSplitRatio);
      layout.resetDualPaneSplitRatio();
      expect(layout.state.dualPaneSplitRatio, LayoutNotifier.defaultDualPaneSplitRatio);
    });
  });

  group('Dual-Pane Editor Widget & Responsive Breakpoint Tests', () {
    testWidgets('Renders two side-by-side editors with 1 shared toolbar on wide tablet/desktop and suspends on landscape phone', (tester) async {
      final storage = _FakeSafStorage({
        '/vault/chapter.md': 'Chapter prose content',
        '/vault/notes.md': 'Reference research notes',
      });

      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      late WidgetRef ref;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            safStorageServiceProvider.overrideWithValue(storage),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Consumer(
                builder: (ctx, r, _) {
                  ref = r;
                  return const EditorPane();
                },
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.runAsync(() async {
        await ref.read(editorProvider.notifier).openFile('/vault/chapter.md', 'chapter.md');
        await ref.read(editorProvider.notifier).openFileInSecondary('/vault/notes.md', 'notes.md');
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // Both panes render side-by-side with ONE shared MarkdownToolbar (Option 1)
      expect(find.byKey(const ValueKey('dual_pane_slot_primary')), findsOneWidget);
      expect(find.byKey(const ValueKey('dual_pane_slot_secondary')), findsOneWidget);
      expect(find.byKey(const ValueKey('dual_pane_resize_divider')), findsOneWidget);
      expect(find.byType(CodeEditorWidget), findsNWidgets(2));
      expect(find.byType(MarkdownToolbar), findsOneWidget);

      // Independent per-pane view mode: secondary in Preview while primary stays Live
      ref.read(editorProvider.notifier).setViewModeForSlot(EditorPaneSlot.secondary, EditorViewMode.preview);
      await tester.pump();
      expect(find.byType(CodeEditorWidget), findsOneWidget);
      expect(find.byType(MarkdownPreview), findsOneWidget);

      // Scoped FindReplaceBar opens only on the targeted slot
      ref.read(editorProvider.notifier).setViewModeForSlot(EditorPaneSlot.secondary, EditorViewMode.live);
      await tester.pump();
      ref.read(findReplaceProvider.notifier).openFind(
            currentBuffer: 'Reference research notes',
            targetSlot: EditorPaneSlot.secondary,
            targetUri: '/vault/notes.md',
          );
      await tester.pump();
      expect(find.byType(FindReplaceBar), findsNWidgets(2));
      expect(find.text('Find in document...'), findsOneWidget);
      ref.read(findReplaceProvider.notifier).close();
      await tester.pump();

      // Zen Mode stays single-document (confirmed choice #4)
      ref.read(layoutProvider.notifier).toggleZenMode();
      await tester.pump();
      expect(find.byKey(const ValueKey('dual_pane_slot_primary')), findsNothing);
      expect(find.byKey(const ValueKey('dual_pane_slot_secondary')), findsNothing);
      expect(find.byType(CodeEditorWidget), findsOneWidget);
      ref.read(layoutProvider.notifier).exitZenMode();
      await tester.pump();

      // Landscape phone (height < 480dp) suspends split while retaining both tabs (confirmed choice #2)
      tester.view.physicalSize = const Size(844, 390);
      await tester.pump();
      expect(find.byKey(const ValueKey('dual_pane_slot_secondary')), findsNothing);
      expect(ref.read(editorProvider).isDualPaneOpen, isTrue);
      expect(find.text('Split paused (widen screen)'), findsOneWidget);

      // Widening back to tablet/desktop automatically restores dual-pane
      tester.view.physicalSize = const Size(1024, 720);
      await tester.pump();
      expect(find.byKey(const ValueKey('dual_pane_slot_primary')), findsOneWidget);
      expect(find.byKey(const ValueKey('dual_pane_slot_secondary')), findsOneWidget);
    });

    testWidgets('AdaptiveShell auto-collapses open sidebars on medium screens (680-1120dp) and restores on split close', (tester) async {
      final storage = _FakeSafStorage({
        '/vault/one.md': 'First doc',
        '/vault/two.md': 'Second doc',
      });

      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(900, 700);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      late WidgetRef ref;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            safStorageServiceProvider.overrideWithValue(storage),
          ],
          child: MaterialApp(
            home: Consumer(
              builder: (ctx, r, _) {
                ref = r;
                return const AdaptiveShell();
              },
            ),
          ),
        ),
      );
      await tester.pump();

      expect(ref.read(layoutProvider).isLeftPaneVisible, isTrue);

      await tester.runAsync(() async {
        await ref.read(editorProvider.notifier).openFile('/vault/one.md', 'one.md');
        await ref.read(editorProvider.notifier).openFileInSecondary('/vault/two.md', 'two.md');
      });
      await tester.pump();

      // Sidebars automatically collapsed to give the two documents full horizontal space
      expect(ref.read(layoutProvider).isLeftPaneVisible, isFalse);
      expect(ref.read(layoutProvider).isRightPaneVisible, isFalse);

      // Exiting split restores the prior sidebar state
      ref.read(editorProvider.notifier).closeSecondaryPane();
      await tester.pump();
      expect(ref.read(layoutProvider).isLeftPaneVisible, isTrue);
    });
  });
}
