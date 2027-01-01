import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quill_papyrus_ai/layout/single_pane_nav.dart';
import 'package:quill_papyrus_ai/models/editor_tab.dart';
import 'package:quill_papyrus_ai/models/file_node.dart';
import 'package:quill_papyrus_ai/models/workspace_state.dart';
import 'package:quill_papyrus_ai/providers/editor_provider.dart';
import 'package:quill_papyrus_ai/providers/workspace_provider.dart';
import 'package:quill_papyrus_ai/theme/gruvbox_theme.dart';
import 'package:quill_papyrus_ai/widgets/common/desktop_window_bar.dart';
import 'package:quill_papyrus_ai/widgets/editor/editor_pane.dart';
import 'package:quill_papyrus_ai/widgets/editor/markdown_toolbar.dart';
import 'package:quill_papyrus_ai/widgets/file_tree/file_tree_item.dart';
import 'package:quill_papyrus_ai/widgets/file_tree/file_tree_panel.dart';
import 'package:quill_papyrus_ai/widgets/file_tree/workspace_options_menu.dart';

void main() {
  group('WorkspaceOptionsMenu contract & completeness', () {
    test('covers all 21 WorkspaceOptionAction values on Android with fallback vault and has zero duplicates', () {
      final quick = buildWorkspaceQuickActions();
      final groups = buildWorkspaceMenuGroups(
        selectedFolderLabel: 'Chapters',
        isWindows: false,
        isAndroid: true,
        hasAndroidFallbackVault: true,
      );

      expect(quick.map((e) => e.action).toList(), equals([
        WorkspaceOptionAction.globalSearch,
        WorkspaceOptionAction.journalTextBundle,
        WorkspaceOptionAction.newTextBundle,
        WorkspaceOptionAction.syncNow,
        WorkspaceOptionAction.refresh,
      ]));

      expect(groups.length, equals(4));

      final allActions = [
        ...quick.map((e) => e.action),
        ...groups.expand((g) => g.items.map((e) => e.action)),
      ];
      expect(allActions.toSet().length, equals(allActions.length),
          reason: 'No duplicate actions allowed');
      expect(allActions.toSet(), equals(WorkspaceOptionAction.values.toSet()),
          reason: 'Every WorkspaceOptionAction must be reachable');

      final tools = groups.firstWhere((g) => g.id == 'tools');
      expect(
        tools.items.any((i) => i.label == 'Set Goal for Chapters...'),
        isTrue,
      );
      final importGroup = groups.firstWhere((g) => g.id == 'import_open');
      expect(
        importGroup.items.any((i) => i.label == 'Scan Document to PDF...'),
        isTrue,
      );
      final vaultGroup = groups.firstWhere((g) => g.id == 'vault_sync');
      expect(
        vaultGroup.items.any((i) => i.action == WorkspaceOptionAction.backupRestore),
        isTrue,
      );
    });

    test('adapts platform-specific actions cleanly on Windows Desktop', () {
      final groups = buildWorkspaceMenuGroups(
        selectedFolderLabel: 'Root',
        isWindows: true,
        isAndroid: false,
        hasAndroidFallbackVault: false,
      );

      final allItems = groups.expand((g) => g.items).toList();
      expect(
        allItems.any((i) => i.label == 'Scan with Windows Camera...'),
        isTrue,
      );
      expect(
        allItems.any((i) => i.action == WorkspaceOptionAction.permissions),
        isFalse,
      );
      expect(
        allItems.any((i) => i.action == WorkspaceOptionAction.openDocumentsFallback),
        isFalse,
      );
    });
  });

  group('WorkspaceOptionsMenuButton adaptive UI', () {
    testWidgets('Desktop (>= 650px) opens cascading MenuAnchor with 4 quick actions and 4 submenus', (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final selected = <WorkspaceOptionAction>[];

      await tester.pumpWidget(
        MaterialApp(
          theme: GruvboxTheme.darkTheme(),
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: WorkspaceOptionsMenuButton(
                selectedFolderLabel: 'Journal',
                hasAndroidFallbackVault: false,
                isWindowsOverride: true,
                isAndroidOverride: false,
                onSelected: selected.add,
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byTooltip('Workspace Options'));
      await tester.pumpAndSettle();

      // Top-level shows 5 quick actions + 4 submenu triggers (not a 20-item flat list)
      expect(find.text('Search Workspace...'), findsOneWidget);
      expect(find.text("New Today's Entry (.textbundle)"), findsOneWidget);
      expect(find.text('New TextBundle Note...'), findsOneWidget);
      expect(find.text('Sync Now'), findsOneWidget);
      expect(find.text('Refresh Workspace'), findsOneWidget);
      expect(find.text('Create & Templates'), findsOneWidget);
      expect(find.text('Import, Scan & Open'), findsOneWidget);
      expect(find.text('Vault & Sync'), findsOneWidget);
      expect(find.text('Tools & Customize'), findsOneWidget);
      expect(find.text('Export Document...'), findsNothing);

      // SubmenuButton relies on Flutter's built-in arrow without a duplicate trailingIcon
      for (final sub in tester.widgetList<SubmenuButton>(find.byType(SubmenuButton))) {
        expect(sub.trailingIcon, isNull);
      }

      // Tap top-level New TextBundle quick action
      await tester.tap(find.text('New TextBundle Note...'));
      await tester.pumpAndSettle();
      expect(selected, equals([WorkspaceOptionAction.newTextBundle]));

      // Re-open menu, open Tools & Customize submenu, and select Export Document...
      await tester.tap(find.byTooltip('Workspace Options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Tools & Customize'));
      await tester.pumpAndSettle();
      expect(find.text('Export Document...'), findsOneWidget);
      expect(find.text('Set Goal for Journal...'), findsOneWidget);

      await tester.tap(find.text('Export Document...'));
      await tester.pumpAndSettle();
      expect(
        selected,
        equals([
          WorkspaceOptionAction.newTextBundle,
          WorkspaceOptionAction.compiler,
        ]),
      );
    });

    testWidgets('Phone (< 650px) opens bottom sheet with 4 quick actions and 4 accordion category cards', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final selected = <WorkspaceOptionAction>[];

      await tester.pumpWidget(
        MaterialApp(
          theme: GruvboxTheme.darkTheme(),
          home: Scaffold(
            body: Center(
              child: WorkspaceOptionsMenuButton(
                selectedFolderLabel: 'Notes',
                hasAndroidFallbackVault: false,
                isWindowsOverride: false,
                isAndroidOverride: true,
                onSelected: selected.add,
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byTooltip('Workspace Options'));
      await tester.pumpAndSettle();

      // Quick Actions grid visible immediately
      expect(find.text('Search Workspace'), findsOneWidget);
      expect(find.text("Today's TextBundle"), findsOneWidget);
      expect(find.text('New TextBundle'), findsOneWidget);
      expect(find.text('Sync Now'), findsOneWidget);
      expect(find.text('Refresh'), findsOneWidget);

      // All 4 category cards start collapsed
      expect(find.text('Create & Templates'), findsOneWidget);
      expect(find.text('Import, Scan & Open'), findsOneWidget);
      expect(find.text('Vault & Sync'), findsOneWidget);
      expect(find.text('Tools & Customize'), findsOneWidget);
      expect(find.text('View PDF Document...'), findsNothing);

      // Expand Import, Scan & Open -> reveals items
      await tester.tap(find.text('Import, Scan & Open'));
      await tester.pumpAndSettle();
      expect(find.text('View PDF Document...'), findsOneWidget);
      expect(find.text('Open .zip / .textpack...'), findsOneWidget);

      // Accordion behavior: expanding Vault & Sync collapses Import, Scan & Open
      await tester.tap(find.text('Vault & Sync'));
      await tester.pumpAndSettle();
      expect(find.text('View PDF Document...'), findsNothing);
      expect(find.text('All Files Access'), findsOneWidget);

      // Select an item inside expanded accordion -> fires callback and dismisses sheet
      await tester.tap(find.text('Sync Settings & Folders...'));
      await tester.pumpAndSettle();
      expect(selected, equals([WorkspaceOptionAction.syncSettings]));
      expect(find.text('CATEGORIES'), findsNothing);
    });
  });

  group('FileTreePanel integration', () {
    testWidgets('FileTreePanel renders WorkspaceOptionsMenuButton instead of flat PopupMenuButton', (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final root = FileNode(
        uri: 'memory://vault',
        path: 'memory://vault',
        name: 'Vault',
        isDirectory: true,
        children: const [],
      );

      late WidgetRef capturedRef;
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: GruvboxTheme.darkTheme(),
            home: Scaffold(
              body: SizedBox(
                width: 280,
                child: Consumer(
                  builder: (context, ref, _) {
                    capturedRef = ref;
                    return const FileTreePanel();
                  },
                ),
              ),
            ),
          ),
        ),
      );

      capturedRef.read(workspaceProvider.notifier).state = WorkspaceState(
        rootUri: root.uri,
        fileTree: root,
        selectedFolderUri: root.uri,
      );
      await tester.pumpAndSettle();

      expect(find.byType(WorkspaceOptionsMenuButton), findsOneWidget);
      // Root row keeps New File & New Folder icons, removing icons already inside Workspace Options
      expect(find.byTooltip('New File in Root'), findsOneWidget);
      expect(find.byTooltip('New Folder in Root'), findsOneWidget);
      expect(find.byTooltip("New Today's Journal Entry"), findsNothing);
      expect(find.byTooltip('Document Templates'), findsNothing);
    });
  });

  group('Deduplicated & organized editor, toolbar, and item menus', () {
    testWidgets('EditorPane phone Canvas sheet uses "Editor & Canvas" accordion without vault duplicates', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      late WidgetRef capturedRef;
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: GruvboxTheme.darkTheme(),
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) {
                  capturedRef = ref;
                  return const EditorPane();
                },
              ),
            ),
          ),
        ),
      );

      capturedRef.read(editorProvider.notifier).state = const EditorState(
        tabs: [
          EditorTab(
            uri: 'memory://chapter.md',
            fileName: 'chapter.md',
            content: '# Chapter 1\nHello world',
            savedContent: '# Chapter 1\nHello world',
          ),
        ],
        activeTabIndex: 0,
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Canvas'));
      await tester.pumpAndSettle();

      expect(find.text('Editor & Canvas'), findsOneWidget);
      expect(find.text('Workspace Options'), findsNothing);
      expect(find.text('View & Layout'), findsOneWidget);
      expect(find.text('Search & Navigate'), findsOneWidget);
      expect(find.text('Document'), findsOneWidget);

      // Vault-level duplicates removed from Editor & Canvas sheet
      expect(find.text('Cloud Folder Sync Settings'), findsNothing);
      expect(find.text('View PDF Document in App'), findsNothing);
      expect(find.text('Color Themes & Styling'), findsNothing);

      // Expand Document accordion -> reveals Snapshots, Word Goals, Export
      await tester.tap(find.text('Document'));
      await tester.pumpAndSettle();
      expect(find.text('Snapshots & Revisions'), findsOneWidget);
      expect(find.text('Word Goals & Pacing'), findsOneWidget);
    });

    testWidgets('MarkdownToolbar Insert has section headers and Publish removes Themes & Snapshots duplicates', (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final controller = TextEditingController(text: 'Hello');
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: GruvboxTheme.darkTheme(),
            home: Scaffold(
              body: MarkdownToolbar(controller: controller),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Insert'));
      await tester.pumpAndSettle();
      expect(find.text('MEDIA & VOICE'), findsOneWidget);
      expect(find.text('BLOCKS'), findsOneWidget);
      expect(find.text('STRUCTURE'), findsOneWidget);
      // Close Insert menu
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Publish'));
      await tester.pumpAndSettle();
      expect(find.text('Export Document (EPUB/PDF/DOCX)'), findsOneWidget);
      expect(find.text('Export Themed HTML'), findsOneWidget);
      expect(find.text('Color Themes & Hex Builder'), findsNothing);
      expect(find.text('Snapshots (Ctrl+Shift+S)'), findsNothing);
    });

    testWidgets('FileTreeItem folder menu opens grouped bottom sheet on phone (< 650px)', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      const folder = FileNode(
        uri: 'memory://vault/Chapters',
        path: 'memory://vault/Chapters',
        name: 'Chapters',
        isDirectory: true,
        children: [],
      );

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: GruvboxTheme.darkTheme(),
            home: const Scaffold(
              body: FileTreeItem(node: folder, indentLevel: 0),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Actions'));
      await tester.pumpAndSettle();

      expect(find.text('CREATE'), findsOneWidget);
      expect(find.text('FOLDER TOOLS'), findsOneWidget);
      expect(find.text('MANAGE'), findsOneWidget);
      expect(find.text('New TextBundle Note'), findsOneWidget);
      expect(find.text('Delete'), findsOneWidget);
    });

    testWidgets('SinglePaneNav phone AppBar menu keeps global actions without duplicate Export Document', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: GruvboxTheme.darkTheme(),
            home: const SinglePaneNav(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('More Actions'));
      await tester.pumpAndSettle();

      expect(find.text('Record Voice Memo'), findsOneWidget);
      expect(find.text('Color Themes'), findsOneWidget);
      expect(find.text('Zen Mode'), findsOneWidget);
      expect(find.text('Export Document'), findsNothing);
    });

    testWidgets('DesktopWindowBar and SinglePaneNav expose a single unified Quick Open pill', (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      late WidgetRef refDesktop;
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: GruvboxTheme.darkTheme(),
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) {
                  refDesktop = ref;
                  return const DesktopWindowBar();
                },
              ),
            ),
          ),
        ),
      );
      refDesktop.read(editorProvider.notifier).state = const EditorState(
        tabs: [
          EditorTab(
            uri: 'memory://draft.md',
            fileName: 'draft.md',
            content: 'Hello',
            savedContent: 'Hello',
          ),
        ],
        activeTabIndex: 0,
      );
      await tester.pumpAndSettle();

      // Only one Quick Open trigger (the centered filename pill)
      expect(find.byIcon(Icons.search_rounded), findsOneWidget);
      expect(find.byIcon(Icons.search), findsNothing);
      expect(find.text('draft.md'), findsOneWidget);

      // Phone SinglePaneNav also exposes a single unified Quick Open pill
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: GruvboxTheme.darkTheme(),
            home: const SinglePaneNav(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byTooltip('Quick Open (Ctrl+P)'), findsOneWidget);
      expect(find.byIcon(Icons.search), findsNothing);
    });
  });
}
