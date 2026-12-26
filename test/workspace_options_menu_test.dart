import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quill_papyrus_ai/models/file_node.dart';
import 'package:quill_papyrus_ai/models/workspace_state.dart';
import 'package:quill_papyrus_ai/providers/workspace_provider.dart';
import 'package:quill_papyrus_ai/theme/gruvbox_theme.dart';
import 'package:quill_papyrus_ai/widgets/file_tree/file_tree_panel.dart';
import 'package:quill_papyrus_ai/widgets/file_tree/workspace_options_menu.dart';

void main() {
  group('WorkspaceOptionsMenu contract & completeness', () {
    test('covers all 20 WorkspaceOptionAction values on Android with fallback vault and has zero duplicates', () {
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
    });
  });
}
