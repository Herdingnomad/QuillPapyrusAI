import 'package:flutter_test/flutter_test.dart';
import 'package:quill_papyrus_ai/services/widget_service.dart';

void main() {
  group('WidgetService.extractCleanSnippet', () {
    test('strips YAML frontmatter and returns first prose lines', () {
      const markdown = '''---
title: Quick Note - 2026-12-03 22:00
tags: [quicknote, inbox]
date: 2026-12-03 22:00
---

# Chapter One
The lantern flickered against the **rain-soaked** glass.
Second paragraph line ignored because we cap at two lines.
''';
      final snippet = WidgetService.extractCleanSnippet(markdown);
      expect(
        snippet,
        'Chapter One · The lantern flickered against the rain-soaked glass.',
      );
    });

    test('cleans checkboxes, bullets, wikilinks, and markdown links', () {
      const markdown = '''
- [ ] Review [[Scene 04|Harbor Scene]] with [editor](https://example.com)
> Remember `tone` and *pacing*
''';
      final snippet = WidgetService.extractCleanSnippet(markdown);
      expect(
        snippet,
        'Review Harbor Scene with editor · Remember tone and pacing',
      );
    });

    test('returns Empty note when only frontmatter or whitespace exists', () {
      const markdown = '''---
title: Blank
---

   
---
''';
      expect(WidgetService.extractCleanSnippet(markdown), 'Empty note');
    });

    test('truncates long snippets with ellipsis', () {
      final longLine = 'A' * 150;
      final snippet = WidgetService.extractCleanSnippet(longLine, maxLength: 50);
      expect(snippet.length, lessThanOrEqualTo(50));
      expect(snippet.endsWith('...'), isTrue);
    });
  });
}
