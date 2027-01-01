import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quill_papyrus_ai/providers/editor_provider.dart';
import 'package:quill_papyrus_ai/providers/workspace_provider.dart';
import 'package:quill_papyrus_ai/services/saf_storage_service.dart';
import 'package:quill_papyrus_ai/widgets/editor/markdown_toolbar.dart';
import 'package:quill_papyrus_ai/widgets/preview/markdown_preview.dart';

class _MemStorage extends SafStorageService {
  final Map<String, String> files;
  _MemStorage(this.files);

  @override
  Future<String> readFile(String uri) async => files[uri] ?? '';

  @override
  Future<void> writeFile(String uri, String content) async {
    files[uri] = content;
  }
}

void main() {
  group('Insert Dropdown: Expandable Sections, Footnotes & Reference Links', () {
    testWidgets('Inserts expandable section, auto-numbered footnotes, and auto-numbered reference links', (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final controller = TextEditingController(text: 'Intro paragraph.');
      addTearDown(controller.dispose);
      controller.selection = TextSelection.collapsed(offset: controller.text.length);

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: MarkdownToolbar(controller: controller),
            ),
          ),
        ),
      );
      await tester.pump();

      Future<void> pickInsertItem(String label) async {
        await tester.tap(find.text('Insert'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      // 1. Insert Footnote -> [^1] + [^1]: Footnote text
      await pickInsertItem('Footnote ([^1])');
      expect(controller.text, contains('Intro paragraph.[^1]'));
      expect(controller.text, contains('[^1]: Footnote text'));

      // 2. Insert Reference Link -> [link text][1] + [1]: https://example.com
      controller.selection = const TextSelection.collapsed(offset: 5);
      await pickInsertItem('Reference Link ([text][1])');
      expect(controller.text, contains('[link text][1]'));
      expect(controller.text, contains('[1]: https://example.com'));

      // 3. Insert Expandable Section -> <details><summary>Section title</summary>...</details>
      controller.selection = TextSelection.collapsed(offset: controller.text.length);
      await pickInsertItem('Expandable Section (<details>)');
      expect(controller.text, contains('<details>'));
      expect(controller.text, contains('<summary>Section title</summary>'));
      expect(controller.text, contains('</details>'));
    });

    testWidgets('MarkdownPreview renders interactive expandable sections, footnotes, and reference links', (tester) async {
      final storage = _MemStorage({
        '/vault/rich.md': '''# Rich Doc

See the [reference guide][1] and this note[^1].

<details>
<summary>Spoiler Notes</summary>

Hidden chapter twist revealed here.

</details>

[1]: https://example.com
[^1]: Cited from archival journal.
''',
      });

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
                  return const MarkdownPreview();
                },
              ),
            ),
          ),
        ),
      );

      await tester.runAsync(() async {
        await ref.read(editorProvider.notifier).openFile('/vault/rich.md', 'rich.md');
      });
      await tester.pumpAndSettle();

      // Summary is visible, hidden body is collapsed initially
      expect(find.text('Spoiler Notes'), findsOneWidget);
      expect(find.text('Hidden chapter twist revealed here.'), findsNothing);

      // Tapping summary expands the details body
      await tester.tap(find.text('Spoiler Notes'));
      await tester.pumpAndSettle();
      expect(find.text('Hidden chapter twist revealed here.'), findsOneWidget);

      // Footnote badge & definition render cleanly
      expect(find.text('1'), findsOneWidget);
      expect(find.textContaining('Cited from archival journal.'), findsOneWidget);
    });
  });
}
