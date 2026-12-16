import 'package:flutter_test/flutter_test.dart';
import 'package:quill_papyrus_ai/services/rag_service.dart';

void main() {
  group('RagService', () {
    test('builds prompt context with active document and headings', () async {
      final rag = RagService();

      const docContent = '''---
title: Getting Started
tags: [tutorial]
---

# Introduction
This is the active document content.

## Section 1
Detailed instructions go here.
''';

      final context = await rag.buildPromptContext(
        query: 'instructions',
        currentDocUri: '/storage/emulated/0/Documents/GettingStarted.md',
        currentDocContent: docContent,
        parentFolder: 'Documents',
      );

      expect(context.contains('Active Document Context (GettingStarted.md)'), isTrue);
      expect(context.contains('This is the active document content'), isTrue);
    });

    test('singleDocumentFocus dedicates full context to one document without workspace list', () async {
      final rag = RagService();
      final longChapter = List.generate(110, (i) => 'Beat $i: Mark tended the heirloom tomatoes and saw woodsmoke from the cabin.').join('\n');
      expect(longChapter.length, greaterThan(7000));

      final context = await rag.buildPromptContext(
        query: 'Create a panel by panel outline of Chapter 1',
        ragEnabled: true,
        singleDocumentFocus: true,
        currentDocUri: '/vault/Book/Chapter 1.md',
        currentDocContent: longChapter,
        parentFolder: 'Book',
        directoryFiles: ['Book/Chapter 1.md', 'Book/Chapter 2.md', 'Book/Notes.md'],
        contextSize: 8192,
      );

      expect(context, contains('Focused Single Document Context (Chapter 1.md)'));
      expect(context, contains('Beat 109:'));
      expect(context, isNot(contains('NOTES IN FOLDER')));
      expect(context, isNot(contains('Chapter 2.md')));
    });

    test('displays .textbundle bundle name instead of text.markdown in Active Document Context', () async {
      final rag = RagService();
      final context = await rag.buildPromptContext(
        query: 'update yaml frontmatter',
        currentDocUri: '/vault/Journal/Journal Entry - 2026-12-13.textbundle/text.markdown',
        currentDocContent: '# Morning Notes\nCoffee on the porch.',
        parentFolder: 'Journal',
      );

      expect(context, contains('Active Document Context (Journal Entry - 2026-12-13.textbundle)'));
      expect(context, isNot(contains('(text.markdown)')));
    });
  });
}
