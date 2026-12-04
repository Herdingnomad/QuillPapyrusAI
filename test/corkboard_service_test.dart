import 'package:flutter_test/flutter_test.dart';
import 'package:quill_papyrus_ai/models/file_node.dart';
import 'package:quill_papyrus_ai/models/manuscript_metadata.dart';
import 'package:quill_papyrus_ai/services/corkboard_service.dart';

void main() {
  group('CorkboardService', () {
    late Map<String, String> fakeDisk;
    late List<FileNode> folderFiles;

    setUp(() {
      fakeDisk = {
        '/vault/ch1.md': '''---
title: Chapter 1
order: 2
synopsis: Existing chapter one summary.
---
# Chapter 1

Elena brews espresso before dawn.''',
        '/vault/ch2.md': '''---
title: Chapter 2
order: 1
---
# Chapter 2

Marcus arrives at the harbor in heavy fog.''',
        '/vault/notes.md': '''# Outline Notes

Quick bullet points for act one.''',
        '/vault/image.png': 'binary',
      };

      folderFiles = [
        FileNode(name: 'ch1.md', path: '/vault/ch1.md', uri: '/vault/ch1.md', isDirectory: false),
        FileNode(name: 'ch2.md', path: '/vault/ch2.md', uri: '/vault/ch2.md', isDirectory: false),
        FileNode(name: 'notes.md', path: '/vault/notes.md', uri: '/vault/notes.md', isDirectory: false),
        FileNode(name: 'image.png', path: '/vault/image.png', uri: '/vault/image.png', isDirectory: false),
        FileNode(name: 'subfolder', path: '/vault/subfolder', uri: '/vault/subfolder', isDirectory: true),
      ];
    });

    test('loadCards filters markdown files, sorts by frontmatter order, and prefers open tab content', () async {
      final service = CorkboardService(
        readFile: (uri) async => fakeDisk[uri]!,
        writeFile: (uri, content) async => fakeDisk[uri] = content,
      );

      final cards = await service.loadCards(
        folderFiles,
        openTabContents: {
          '/vault/notes.md': '''---
title: Outline Notes
synopsis: Live unsaved summary from editor
---
# Outline Notes

Updated unsaved draft text here.''',
        },
      );

      expect(cards.length, 3);
      // Sorted by order: ch2 (order 1), ch1 (order 2), notes (order null -> last)
      expect(cards[0].file.uri, '/vault/ch2.md');
      expect(cards[1].file.uri, '/vault/ch1.md');
      expect(cards[2].file.uri, '/vault/notes.md');

      // Live unsaved tab content is reflected
      expect(cards[2].metadata.synopsis, 'Live unsaved summary from editor');
      expect(cards[1].metadata.synopsis, 'Existing chapter one summary.');
      expect(cards[0].metadata.synopsis, isNull);
    });

    test('updateCardSynopsis writes synopsis to frontmatter and allows clearing it', () async {
      final service = CorkboardService(
        readFile: (uri) async => fakeDisk[uri]!,
        writeFile: (uri, content) async => fakeDisk[uri] = content,
      );

      // Add synopsis to file that had none
      final updated = await service.updateCardSynopsis(
        uri: '/vault/ch2.md',
        fallbackTitle: 'ch2.md',
        synopsis: 'Marcus steps off the ferry into a foggy harbor.',
      );

      final metaAfterAdd = ManuscriptMetadata.extractFromMarkdown(updated, fallbackTitle: 'ch2.md');
      expect(metaAfterAdd.synopsis, 'Marcus steps off the ferry into a foggy harbor.');
      expect(metaAfterAdd.order, 1);
      expect(updated, contains('Marcus arrives at the harbor in heavy fog.'));
      expect(fakeDisk['/vault/ch2.md'], updated);

      // Clear synopsis completely
      final cleared = await service.updateCardSynopsis(
        uri: '/vault/ch2.md',
        fallbackTitle: 'ch2.md',
        synopsis: '   ',
      );

      final metaAfterClear = ManuscriptMetadata.extractFromMarkdown(cleared, fallbackTitle: 'ch2.md');
      expect(metaAfterClear.synopsis, isNull);
      expect(metaAfterClear.order, 1);
    });

    test('persistCardOrder writes 1-based order to frontmatter and skips unchanged files', () async {
      final writtenUris = <String>[];
      final service = CorkboardService(
        readFile: (uri) async => fakeDisk[uri]!,
        writeFile: (uri, content) async {
          writtenUris.add(uri);
          fakeDisk[uri] = content;
        },
      );

      // Reorder: notes (was null -> 1), ch1 (was 2 -> 2 unchanged!), ch2 (was 1 -> 3)
      final reordered = [
        folderFiles[2], // notes.md
        folderFiles[0], // ch1.md
        folderFiles[1], // ch2.md
      ];

      final updates = await service.persistCardOrder(orderedFiles: reordered);

      expect(updates.keys, containsAll(['/vault/notes.md', '/vault/ch2.md']));
      expect(updates.containsKey('/vault/ch1.md'), isFalse);
      expect(writtenUris, ['/vault/notes.md', '/vault/ch2.md']);

      expect(
        ManuscriptMetadata.extractFromMarkdown(fakeDisk['/vault/notes.md']!).order,
        1,
      );
      expect(
        ManuscriptMetadata.extractFromMarkdown(fakeDisk['/vault/ch1.md']!).order,
        2,
      );
      expect(
        ManuscriptMetadata.extractFromMarkdown(fakeDisk['/vault/ch2.md']!).order,
        3,
      );
    });

    test('generateSummaryForCard uses AI summary and never falls back to beat summarizer when AI is unavailable', () async {
      final serviceNoAi = CorkboardService(
        readFile: (uri) async => fakeDisk[uri]!,
        writeFile: (uri, content) async => fakeDisk[uri] = content,
        generateAiSummary: (fileName, plainContent) async => '',
      );

      final resultNoAi = await serviceNoAi.generateSummaryForCard(file: folderFiles[1]);
      expect(resultNoAi.aiUnavailable, isTrue);
      expect(resultNoAi.synopsis, isNull);
      expect(resultNoAi.updatedContent, isNull);
      // Disk file must remain untouched
      expect(
        ManuscriptMetadata.extractFromMarkdown(fakeDisk['/vault/ch2.md']!).synopsis,
        isNull,
      );

      String? capturedBody;
      final serviceWithAi = CorkboardService(
        readFile: (uri) async => fakeDisk[uri]!,
        writeFile: (uri, content) async => fakeDisk[uri] = content,
        generateAiSummary: (fileName, plainContent) async {
          capturedBody = plainContent;
          return 'Marcus arrives at the fog-shrouded harbor.';
        },
      );

      final resultWithAi = await serviceWithAi.generateSummaryForCard(file: folderFiles[1]);
      expect(resultWithAi.aiUnavailable, isFalse);
      expect(resultWithAi.synopsis, 'Marcus arrives at the fog-shrouded harbor.');
      expect(capturedBody, isNot(contains('order: 1')));
      expect(capturedBody, contains('Marcus arrives at the harbor'));
      expect(
        ManuscriptMetadata.extractFromMarkdown(fakeDisk['/vault/ch2.md']!).synopsis,
        'Marcus arrives at the fog-shrouded harbor.',
      );
    });

    test('generateSummariesForFolder respects onlyMissing flag and stops early if AI is unavailable', () async {
      var aiCalls = 0;
      final service = CorkboardService(
        readFile: (uri) async => fakeDisk[uri]!,
        writeFile: (uri, content) async => fakeDisk[uri] = content,
        generateAiSummary: (fileName, plainContent) async {
          aiCalls++;
          return 'AI summary for $fileName';
        },
      );

      final cards = await service.loadCards(folderFiles);
      final batch = await service.generateSummariesForFolder(
        cards: cards,
        onlyMissing: true,
      );

      // ch1 already had a synopsis -> skipped; ch2 and notes updated
      expect(aiCalls, 2);
      expect(batch.updatedCount, 2);
      expect(batch.skippedCount, 1);
      expect(batch.failedCount, 0);
      expect(batch.aiUnavailable, isFalse);

      // When AI is unavailable, stops on first failure without retrying every card
      var unavailableCalls = 0;
      final unavailableService = CorkboardService(
        readFile: (uri) async => fakeDisk[uri]!,
        writeFile: (uri, content) async => fakeDisk[uri] = content,
        generateAiSummary: (fileName, plainContent) async {
          unavailableCalls++;
          return '';
        },
      );

      final unavailableBatch = await unavailableService.generateSummariesForFolder(
        cards: cards,
        onlyMissing: false,
      );
      expect(unavailableCalls, 1);
      expect(unavailableBatch.aiUnavailable, isTrue);
      expect(unavailableBatch.updatedCount, 0);
    });
  });
}
