import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:quill_papyrus_ai/providers/editor_provider.dart';
import 'package:quill_papyrus_ai/services/saf_storage_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _DelayedWriteStorage extends SafStorageService {
  final Map<String, String> files = {};
  Completer<void>? nextWriteGate;
  final List<String> writtenSnapshots = [];

  @override
  Future<String> readFile(String uri) async => files[uri] ?? '';

  @override
  Future<void> writeFile(String uri, String content) async {
    writtenSnapshots.add(content);
    final gate = nextWriteGate;
    if (gate != null) {
      nextWriteGate = null;
      await gate.future;
    }
    files[uri] = content;
  }
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('typing or backspacing during an in-flight atomic save never reverts live content', () async {
    final storage = _DelayedWriteStorage();
    storage.files['/vault/note.md'] = 'hello';
    final notifier = EditorNotifier(storage);

    await notifier.openFile('/vault/note.md', 'note.md');
    expect(notifier.state.activeTab?.content, 'hello');

    // User types 'x' -> "hellox"
    notifier.updateContent('hellox');
    expect(notifier.state.activeTab?.content, 'hellox');

    // Hold the in-flight disk write open
    final writeGate = Completer<void>();
    storage.nextWriteGate = writeGate;

    // Trigger atomic save (same path as debounced write-back / saveActiveFile)
    final saveFuture = notifier.saveActiveFile();

    // Yield once so writeFile starts and blocks on writeGate
    await Future<void>.delayed(Duration.zero);
    expect(storage.writtenSnapshots, ['hellox']);

    // While the atomic save is still writing "hellox" to disk, user hits Backspace -> "hello"
    notifier.updateContent('hello');
    expect(notifier.state.activeTab?.content, 'hello');

    // Now the in-flight atomic save finishes
    writeGate.complete();
    await saveFuture;

    // Live editor content MUST still be "hello" (NOT reverted to "hellox"!)
    expect(notifier.state.activeTab?.content, 'hello');
    // And savedContent reflects what actually hit disk ("hellox"), so tab stays dirty for follow-up save
    expect(notifier.state.activeTab?.savedContent, 'hellox');
    expect(notifier.state.activeTab?.isDirty, isTrue);

    notifier.dispose();
  });

  test('writeBackDebounceDuration gives a comfortable typing pause (>= 1200ms)', () {
    expect(
      EditorNotifier.writeBackDebounceDuration.inMilliseconds,
      greaterThanOrEqualTo(1200),
    );
  });
}
