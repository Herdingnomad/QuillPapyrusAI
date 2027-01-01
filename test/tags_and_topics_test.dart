import 'dart:io';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:quill_papyrus_ai/models/file_node.dart';
import 'package:quill_papyrus_ai/models/workspace_state.dart';
import 'package:quill_papyrus_ai/providers/tag_provider.dart';
import 'package:quill_papyrus_ai/providers/workspace_provider.dart';
import 'package:quill_papyrus_ai/services/ai_service.dart';
import 'package:quill_papyrus_ai/services/frontmatter_service.dart';
import 'package:quill_papyrus_ai/services/indexer_service.dart';
import 'package:quill_papyrus_ai/services/saf_storage_service.dart';
import 'package:quill_papyrus_ai/services/textbundle_service.dart';
import 'package:quill_papyrus_ai/widgets/file_tree/file_tree_panel.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  group('Tags and Topics Indexing and Filtering Tests', () {
    test('WorkspaceState maintains tag and topic indices', () {
      final state = WorkspaceState(
        tags: ['flutter', 'ai'],
        tagIndex: {
          'flutter': ['/doc1.md', '/doc2.md'],
          'ai': ['/doc2.md'],
        },
        topics: ['mobile', 'research'],
        topicIndex: {
          'mobile': ['/doc1.md'],
          'research': ['/doc2.md'],
        },
      );

      expect(state.tags, containsAll(['flutter', 'ai']));
      expect(state.tagIndex['flutter'], hasLength(2));
      expect(state.topics, containsAll(['mobile', 'research']));
      expect(state.topicIndex['research'], contains('/doc2.md'));
    });

    test('Topic toggle in document content', () {
      const doc = '''---
title: "Project Notes"
topics: [planning, architecture]
---
# Body
''';

      // Toggle existing topic -> removes it
      final withoutPlanning = FrontMatterService.toggleTopic(doc, 'planning');
      expect(FrontMatterService.hasTopic(withoutPlanning, 'planning'), isFalse);
      expect(FrontMatterService.hasTopic(withoutPlanning, 'architecture'), isTrue);

      // Toggle new topic -> adds it
      final withHardware = FrontMatterService.toggleTopic(withoutPlanning, 'hardware');
      expect(FrontMatterService.hasTopic(withHardware, 'hardware'), isTrue);
      expect(FrontMatterService.hasTopic(withHardware, 'architecture'), isTrue);
    });

    test('Tag and Topic intersection filtering in ProviderContainer', () {
      final container = ProviderContainer(
        overrides: [
          workspaceProvider.overrideWith((ref) {
            final notifier = WorkspaceNotifier(SafStorageService());
            notifier.state = notifier.state.copyWith(
              tags: ['journaling', 'tech'],
              tagIndex: {
                'journaling': ['/journals/today.md', '/journals/yesterday.md'],
                'tech': ['/journals/today.md', '/docs/readme.md'],
              },
              topics: ['writing', 'hardware'],
              topicIndex: {
                'writing': ['/journals/today.md', '/journals/yesterday.md'],
                'hardware': ['/docs/readme.md'],
              },
            );
            return notifier;
          }),
        ],
      );

      // Initially no filter is active
      expect(container.read(activeTagFilterProvider), isNull);
      expect(container.read(activeTopicFilterProvider), isNull);
      expect(container.read(filteredFileUrisProvider), isNull);

      // Filter by tag 'journaling'
      container.read(activeTagFilterProvider.notifier).state = 'journaling';
      expect(container.read(filteredFileUrisProvider), containsAll(['/journals/today.md', '/journals/yesterday.md']));
      expect(container.read(filteredFileUrisProvider), isNot(contains('/docs/readme.md')));

      // Filter by both tag 'tech' and topic 'writing' -> intersection is only /journals/today.md
      container.read(activeTagFilterProvider.notifier).state = 'tech';
      container.read(activeTopicFilterProvider.notifier).state = 'writing';
      final filtered = container.read(filteredFileUrisProvider);
      expect(filtered, equals(['/journals/today.md']));

      // Filter by topic 'hardware' only
      container.read(activeTagFilterProvider.notifier).state = null;
      container.read(activeTopicFilterProvider.notifier).state = 'hardware';
      expect(container.read(filteredFileUrisProvider), equals(['/docs/readme.md']));
    });

    test('FrontMatterService generates full journal entry structure', () {
      final now = DateTime(2025, 9, 5);
      final fm = FrontMatterService.generateFullFrontMatter(
        title: 'Journal Entry - Coffee & App Testing',
        date: now,
        dayOfWeek: 'Saturday',
        mood: 'Reflective / Productive',
        tags: ['journaling', 'technology', 'productivity', 'personal_log'],
        topics: ['writing', 'journaling', 'app_testing', 'hardware'],
        status: 'complete',
      );

      expect(fm.contains('title: Journal Entry - Coffee & App Testing'), isTrue);
      expect(fm.contains('date: 2025-09-05'), isTrue);
      expect(fm.contains('day_of_week: Saturday'), isTrue);
      expect(fm.contains('mood: Reflective / Productive'), isTrue);
      expect(fm.contains('tags: [journaling, technology, productivity, personal_log]'), isTrue);
      expect(fm.contains('topics: [writing, journaling, app_testing, hardware]'), isTrue);
      expect(fm.contains('status: complete'), isTrue);
    });

    test('AiService generates intelligent frontmatter from document content', () async {
      final aiService = AiService();
      const content = '''# Morning Coffee & App Testing
Enjoying a quiet morning coffee while running automated tests on the mobile app.
We need to verify hardware compatibility and complete the remaining tasks.

- [ ] Check Bluetooth connectivity
''';

      final inferred = await aiService.generateFrontMatterForDocument(
        documentContent: content,
        workspaceTags: ['journaling', 'technology'],
        workspaceTopics: ['app_testing', 'hardware'],
      );

      expect(inferred.title, 'Morning Coffee & App Testing');
      expect(inferred.mood, 'Reflective / Productive');
      expect(inferred.tags, containsAll(['journaling', 'technology']));
      expect(inferred.topics, containsAll(['app_testing', 'hardware']));
      expect(inferred.status, 'in_progress'); // because of uncompleted checklist '- [ ]'
    });

    test('AiService generates document templates with frontmatter and markdown body', () {
      final aiService = AiService();

      // Journal template
      final journalTemplate = aiService.generateDocumentTemplate(templateTypeOrPrompt: 'daily_journal');
      expect(journalTemplate.startsWith('---'), isTrue);
      expect(journalTemplate.contains('title: Journal Entry - Coffee & App Testing'), isTrue);
      expect(journalTemplate.contains('mood: Reflective / Productive'), isTrue);
      expect(journalTemplate.contains('tags: [journaling, technology, productivity, personal_log]'), isTrue);
      expect(journalTemplate.contains('topics: [writing, journaling, app_testing, hardware]'), isTrue);
      expect(journalTemplate.contains('# ☕ Daily Journal'), isTrue);

      // Custom topic template
      final customTemplate = aiService.generateDocumentTemplate(templateTypeOrPrompt: 'Colorado Mountain Hike');
      expect(customTemplate.startsWith('---'), isTrue);
      expect(customTemplate.contains('title: Colorado Mountain Hike'), isTrue);
      expect(customTemplate.contains('topics: [writing, research, planning]'), isTrue);
      expect(customTemplate.contains('# 📌 Colorado Mountain Hike'), isTrue);
    });
  });

  group('Workspace Tag/Topic Tracking across .md, .markdown, and .textbundle', () {
    late Directory tempDir;

    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    });

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('quill_tags_topics_test_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('loadWorkspace and refreshWorkspace index tags and topics from .md, .markdown, and .textbundle', () async {
      final mdFile = File(p.join(tempDir.path, 'Plain.md'));
      await mdFile.writeAsString('''---
title: Plain MD
tags: [daily, farm]
topics: [journal]
---
# Plain
''');

      final markdownFile = File(p.join(tempDir.path, 'LongExt.markdown'));
      await markdownFile.writeAsString('''---
title: Long Markdown
tags: [archive]
topics: [notes]
---
# Long
''');

      final tbMd = await TextBundleService.createTextBundle(
        parentDir: tempDir.path,
        title: 'Field Journal',
        initialContent: '''---
title: Field Journal
tags: [farm, bundle_tag]
topics: [agriculture, bundle_topic]
---
# Field Journal
''',
      );
      final bundleDirPath = tbMd.parent.path;

      // Also test a .textbundle using text.md instead of text.markdown
      final legacyBundle = Directory(p.join(tempDir.path, 'Legacy Note.textbundle'));
      await legacyBundle.create(recursive: true);
      await File(p.join(legacyBundle.path, 'text.md')).writeAsString('''---
title: Legacy Note
tags: [legacy_tag]
topics: [legacy_topic]
---
# Legacy
''');

      final notifier = WorkspaceNotifier(SafStorageService());
      await notifier.loadWorkspace(tempDir.path);

      expect(notifier.state.tags, containsAll(['daily', 'farm', 'archive', 'bundle_tag', 'legacy_tag']));
      expect(notifier.state.topics, containsAll(['journal', 'notes', 'agriculture', 'bundle_topic', 'legacy_topic']));

      // Canonical URIs: .textbundle entries are keyed by their bundle directory URI, not inner text.markdown
      expect(notifier.state.tagIndex['bundle_tag'], equals([bundleDirPath]));
      expect(notifier.state.topicIndex['bundle_topic'], equals([bundleDirPath]));
      expect(notifier.state.tagIndex['legacy_tag'], equals([legacyBundle.path]));
      expect(notifier.state.topicIndex['legacy_topic'], equals([legacyBundle.path]));
      expect(notifier.state.tagIndex['farm'], containsAll([mdFile.path, bundleDirPath]));

      // Updating metadata with the inner text.markdown path normalizes to the bundle URI
      const updatedBundleContent = '''---
title: Field Journal
tags: [farm, edited_tag]
topics: [edited_topic]
---
# Field Journal
''';
      await tbMd.writeAsString(updatedBundleContent);
      notifier.updateFileMetadata(tbMd.path, updatedBundleContent);

      expect(notifier.state.tagIndex['edited_tag'], equals([bundleDirPath]));
      expect(notifier.state.topicIndex['edited_topic'], equals([bundleDirPath]));
      // Removed tags/topics from frontmatter should NOT linger as stale (0) entries
      expect(notifier.state.tags, isNot(contains('bundle_tag')));
      expect(notifier.state.topics, isNot(contains('bundle_topic')));
      expect(notifier.state.topics, isNot(contains('agriculture')));

      // Refreshing workspace must preserve the .textbundle's updated tags and topics
      await notifier.refreshWorkspace();
      await notifier.waitForBackgroundWork();
      expect(notifier.state.tagIndex['edited_tag'], equals([bundleDirPath]));
      expect(notifier.state.topicIndex['edited_topic'], equals([bundleDirPath]));
      expect(notifier.state.tags, isNot(contains('bundle_tag')));
      expect(notifier.state.topics, isNot(contains('bundle_topic')));
    });

    test('preserves explicitly added custom tags/topics until attached or deleted, removes stale doc tags', () async {
      final mdFile = File(p.join(tempDir.path, 'Note.md'));
      await mdFile.writeAsString('''---
title: Note
tags: [alpha]
topics: [planning]
---
Body
''');

      final notifier = WorkspaceNotifier(SafStorageService());
      await notifier.loadWorkspace(tempDir.path);

      // Explicitly add workspace-only custom tag/topic
      notifier.addWorkspaceTag('custom_only');
      notifier.addWorkspaceTopic('custom_topic');
      await notifier.refreshWorkspace();
      await notifier.waitForBackgroundWork();
      expect(notifier.state.tags, containsAll(['alpha', 'custom_only']));
      expect(notifier.state.topics, containsAll(['planning', 'custom_topic']));

      // Remove alpha/planning from document frontmatter -> stale doc entries disappear, custom ones stay
      const clearedDoc = '''---
title: Note
tags: []
topics: []
---
Body
''';
      await mdFile.writeAsString(clearedDoc);
      notifier.updateFileMetadata(mdFile.path, clearedDoc);
      expect(notifier.state.tags, equals(['custom_only']));
      expect(notifier.state.topics, equals(['custom_topic']));
    });

    test('renaming and deleting workspace tags/topics rewrites both .md and .textbundle and preserves customFields',
        () async {
      final mdFile = File(p.join(tempDir.path, 'Chapter.md'));
      await mdFile.writeAsString('''---
title: Chapter 1
tags: [draft_tag]
topics: [worldbuilding]
order: 3
synopsis: Opening scene
---
Body
''');

      final tbMd = await TextBundleService.createTextBundle(
        parentDir: tempDir.path,
        title: 'Bundle Scene',
        initialContent: '''---
title: Bundle Scene
tags: [draft_tag]
topics: [worldbuilding]
order: 4
author: Jessie
---
Bundle body
''',
      );

      final notifier = WorkspaceNotifier(SafStorageService());
      await notifier.loadWorkspace(tempDir.path);

      notifier.updateWorkspaceTag('draft_tag', 'final_tag');
      notifier.updateWorkspaceTopic('worldbuilding', 'lore');
      await notifier.waitForBackgroundWork();

      final mdAfterRename = FrontMatterService.parse(await mdFile.readAsString());
      final tbAfterRename = FrontMatterService.parse(await tbMd.readAsString());

      expect(mdAfterRename!.tags, equals(['final_tag']));
      expect(mdAfterRename.topics, equals(['lore']));
      expect(mdAfterRename.customFields['order'], equals(3));
      expect(mdAfterRename.customFields['synopsis'], equals('Opening scene'));

      expect(tbAfterRename!.tags, equals(['final_tag']));
      expect(tbAfterRename.topics, equals(['lore']));
      expect(tbAfterRename.customFields['order'], equals(4));
      expect(tbAfterRename.customFields['author'], equals('Jessie'));

      notifier.deleteWorkspaceTag('final_tag');
      notifier.deleteWorkspaceTopic('lore');
      await notifier.waitForBackgroundWork();

      final mdAfterDelete = FrontMatterService.parse(await mdFile.readAsString());
      final tbAfterDelete = FrontMatterService.parse(await tbMd.readAsString());

      expect(mdAfterDelete!.tags, isEmpty);
      expect(mdAfterDelete.topics, isEmpty);
      expect(mdAfterDelete.customFields['order'], equals(3));

      expect(tbAfterDelete!.tags, isEmpty);
      expect(tbAfterDelete.topics, isEmpty);
      expect(tbAfterDelete.customFields['author'], equals('Jessie'));
    });

    test('IndexerService indexes and searches both tags and topics across .md and .textbundle', () async {
      final folder = Directory(p.join(tempDir.path, 'Journals'));
      await folder.create(recursive: true);

      await File(p.join(folder.path, 'Daily.md')).writeAsString('''---
title: Daily
tags: [coffee_tag]
topics: [morning_routine]
---
# Today
Nothing mentioning the tag or topic in body.
''');

      await TextBundleService.createTextBundle(
        parentDir: folder.path,
        title: 'Sketch Log',
        initialContent: '''---
title: Sketch Log
tags: [watercolor_tag]
topics: [botanical_study]
---
# Sketch
Plain body text.
''',
      );

      final storage = SafStorageService();
      final tree = await storage.buildFileTree(tempDir.path);
      final indexer = IndexerService();
      await indexer.indexWorkspace(tree, storage);

      final byTag = await indexer.search('watercolor_tag');
      expect(byTag, isNotEmpty);
      expect(byTag.first.fileName, equals('Sketch Log.textbundle'));
      expect(byTag.first.tags, contains('watercolor_tag'));
      expect(byTag.first.topics, contains('botanical_study'));

      final byTopic = await indexer.search('botanical_study');
      expect(byTopic, isNotEmpty);
      expect(byTopic.first.fileName, equals('Sketch Log.textbundle'));

      final scopedMiss = await indexer.search('coffee_tag', parentFolder: 'OtherFolder');
      expect(scopedMiss, isEmpty);
    });

    testWidgets('FileTreePanel filtered view displays .textbundle by bundle name instead of text.markdown',
        (tester) async {
      const rootUri = '/vault';
      const bundleUri = '/vault/Field Journal.textbundle';
      const innerMdUri = '/vault/Field Journal.textbundle/text.markdown';

      final rootTree = FileNode(
        uri: rootUri,
        name: 'vault',
        path: '',
        isDirectory: true,
        children: [
          FileNode(
            uri: bundleUri,
            name: 'Field Journal.textbundle',
            path: 'Field Journal.textbundle',
            isDirectory: true,
            children: const [
              FileNode(
                uri: innerMdUri,
                name: 'text.markdown',
                path: 'Field Journal.textbundle/text.markdown',
                isDirectory: false,
              ),
            ],
          ),
        ],
      );

      final notifier = WorkspaceNotifier(SafStorageService());
      notifier.state = WorkspaceState(
        status: WorkspaceStatus.loaded,
        rootUri: rootUri,
        rootName: 'vault',
        fileTree: rootTree,
        tags: const ['field_tag'],
        tagIndex: const {'field_tag': [bundleUri]},
        topics: const ['field_topic'],
        topicIndex: const {'field_topic': [bundleUri]},
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            workspaceProvider.overrideWith((ref) => notifier),
            activeTopicFilterProvider.overrideWith((ref) => 'field_topic'),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: SizedBox(width: 320, height: 600, child: FileTreePanel()),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Field Journal.textbundle'), findsOneWidget);
      expect(find.text('text.markdown'), findsNothing);
    });
  });
}
