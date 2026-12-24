import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:quill_papyrus_ai/services/ai_service.dart';
import 'package:quill_papyrus_ai/services/textbundle_service.dart';
import 'package:quill_papyrus_ai/services/workspace_tool_executor.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('WorkspaceToolExecutor (All 7 Local Tools)', () {
    late Directory tempRoot;
    late Directory farmFolder;
    late WorkspaceToolExecutor executor;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('quill_tools_test_');
      farmFolder = Directory(p.join(tempRoot.path, 'Farm-Log'));
      await farmFolder.create(recursive: true);

      await File(p.join(farmFolder.path, 'pasture.md')).writeAsString('''---
title: Pasture Rotation
tags: [farm, grazing]
---

Moved herd to Paddock 3 after morning rain.
''');
      await File(p.join(farmFolder.path, 'health.md')).writeAsString('''# Herd Health
Checked hooves and minerals #livestock #farm
''');
      executor = WorkspaceToolExecutor();
    });

    tearDown(() async {
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    });

    test('extractToolCall parses valid <tool_call> JSON and strips blocks', () {
      const raw = '<tool_call>{"name": "read_file", "arguments": {"path": "pasture.md"}}</tool_call>';
      final call = WorkspaceToolExecutor.extractToolCall(raw);
      expect(call, isNotNull);
      expect(call!.name, equals('read_file'));
      expect(call.arguments['path'], equals('pasture.md'));
      expect(WorkspaceToolExecutor.stripToolCallBlocks(raw), isEmpty);
    });

    test('1. list_files lists markdown files in folder', () async {
      final res = await executor.execute(
        call: const ParsedToolCall(name: 'list_files', arguments: {'folder': 'Farm-Log'}, rawMatch: ''),
        workspaceRoot: tempRoot.path,
      );
      expect(res.didModifyFiles, isFalse);
      expect(res.result.toLowerCase(), contains('farm-log/pasture.md'));
      expect(res.result.toLowerCase(), contains('farm-log/health.md'));
    });

    test('2. search_notes finds matching notes across folder', () async {
      final res = await executor.execute(
        call: const ParsedToolCall(name: 'search_notes', arguments: {'query': 'Paddock 3'}, rawMatch: ''),
        workspaceRoot: tempRoot.path,
        scopedFolderPath: farmFolder.path,
      );
      expect(res.result, contains('pasture.md'));
      expect(res.result, contains('Paddock 3'));
    });

    test('3. read_file returns full file contents', () async {
      final res = await executor.execute(
        call: const ParsedToolCall(name: 'read_file', arguments: {'path': 'pasture.md'}, rawMatch: ''),
        workspaceRoot: tempRoot.path,
        scopedFolderPath: farmFolder.path,
      );
      expect(res.result, contains('Moved herd to Paddock 3'));
    });

    test('4. find_by_tag finds both frontmatter and inline #tags', () async {
      final res = await executor.execute(
        call: const ParsedToolCall(name: 'find_by_tag', arguments: {'tag': '#farm'}, rawMatch: ''),
        workspaceRoot: tempRoot.path,
      );
      expect(res.result, contains('Farm-Log/pasture.md'));
      expect(res.result, contains('Farm-Log/health.md'));
    });

    test('5. get_current_datetime returns current local date and time', () async {
      final res = await executor.execute(
        call: const ParsedToolCall(name: 'get_current_datetime', arguments: {}, rawMatch: ''),
        workspaceRoot: tempRoot.path,
      );
      expect(res.result, contains('Date: '));
      expect(res.result, contains('Local Time: '));
    });

    test('6. create_note creates new file, refuses overwrite, and blocks path traversal', () async {
      final created = await executor.execute(
        call: const ParsedToolCall(
          name: 'create_note',
          arguments: {'path': 'daily-summary', 'content': '# Summary\nAll good.'},
          rawMatch: '',
        ),
        workspaceRoot: tempRoot.path,
        scopedFolderPath: farmFolder.path,
      );
      expect(created.didModifyFiles, isTrue);
      expect(File(p.join(farmFolder.path, 'daily-summary.md')).existsSync(), isTrue);

      // Refuses overwrite
      final dup = await executor.execute(
        call: const ParsedToolCall(
          name: 'create_note',
          arguments: {'path': 'daily-summary.md', 'content': 'Overwrite attempt'},
          rawMatch: '',
        ),
        workspaceRoot: tempRoot.path,
        scopedFolderPath: farmFolder.path,
      );
      expect(dup.didModifyFiles, isFalse);
      expect(dup.result, contains('already exists'));

      // Blocks path traversal outside workspace
      final escape = await executor.execute(
        call: const ParsedToolCall(
          name: 'create_note',
          arguments: {'path': '../../outside.md', 'content': 'nope'},
          rawMatch: '',
        ),
        workspaceRoot: tempRoot.path,
      );
      expect(escape.didModifyFiles, isFalse);
      expect(escape.result, contains('outside workspace'));
    });

    test('7. append_to_note safely appends without overwriting existing content', () async {
      final appended = await executor.execute(
        call: const ParsedToolCall(
          name: 'append_to_note',
          arguments: {'path': 'health.md', 'content': '- [ ] Order mineral blocks'},
          rawMatch: '',
        ),
        workspaceRoot: tempRoot.path,
        scopedFolderPath: farmFolder.path,
      );
      expect(appended.didModifyFiles, isTrue);
      final updated = await File(p.join(farmFolder.path, 'health.md')).readAsString();
      expect(updated, contains('Checked hooves and minerals'));
      expect(updated, contains('- [ ] Order mineral blocks'));
    });

    test('8. analyze_folder scans all files for overview and duplicate passages', () async {
      const sharedScene =
          'Mark woke early to the steady hum of the land, stretched by the porch, and conjured a fresh cup of dark coffee from the ley lines before checking the north pasture fence.';
      await File(p.join(farmFolder.path, 'ch1.md')).writeAsString('# Chapter 1\n\n$sharedScene\n');
      await File(p.join(farmFolder.path, 'ch2.md')).writeAsString('# Chapter 2\n\n$sharedScene\n');

      final overview = await executor.execute(
        call: const ParsedToolCall(
          name: 'analyze_folder',
          arguments: {'folder': 'Farm-Log', 'mode': 'overview'},
          rawMatch: '',
        ),
        workspaceRoot: tempRoot.path,
      );
      expect(overview.result, contains('4 files'));
      expect(overview.result.toLowerCase(), contains('ch1.md'));
      expect(overview.result.toLowerCase(), contains('ch2.md'));

      final dups = await executor.execute(
        call: const ParsedToolCall(
          name: 'analyze_folder',
          arguments: {'folder': 'Farm-Log', 'mode': 'duplicates'},
          rawMatch: '',
        ),
        workspaceRoot: tempRoot.path,
      );
      expect(dups.result.toLowerCase(), contains('ch1.md'));
      expect(dups.result.toLowerCase(), contains('ch2.md'));
      expect(dups.result, contains('100% overlap'));

      // Mode 'scenes' builds cached semantic beat sheets using the provided summarizer
      int summarizerCalls = 0;
      final scenes1 = await executor.execute(
        call: const ParsedToolCall(
          name: 'analyze_folder',
          arguments: {'folder': 'Farm-Log', 'mode': 'scenes'},
          rawMatch: '',
        ),
        workspaceRoot: tempRoot.path,
        sceneSummarizer: (fileName, content) async {
          summarizerCalls++;
          return 'Beat summary for $fileName';
        },
      );
      expect(scenes1.result, contains('Scene Beat Digest'));
      expect(scenes1.result, contains('Beat summary for'));
      expect(summarizerCalls, greaterThanOrEqualTo(4));

      // Second call on unchanged files should hit SQLite cache (0 new summarizer calls)
      final beforeSecond = summarizerCalls;
      final scenes2 = await executor.execute(
        call: const ParsedToolCall(
          name: 'analyze_folder',
          arguments: {'folder': 'Farm-Log', 'mode': 'scenes'},
          rawMatch: '',
        ),
        workspaceRoot: tempRoot.path,
        sceneSummarizer: (fileName, content) async {
          summarizerCalls++;
          return 'Should not be called';
        },
      );
      expect(summarizerCalls, equals(beforeSecond));
      expect(scenes2.result, contains('0 freshly summarized'));
    });

    test('recovers malformed/unclosed <tool_call> JSON with "}]" and normalizes ". md" filename', () async {
      const malformed = '<tool_call>{"name": "create_note", "arguments": {"path": "Chapter 1 Panel Outline. md", "content": "# Chapter 1: The Coffee Ritual\\n\\n## Panel 1\\nPre-dawn farmhouse.\\n\\n"}]';
      final call = WorkspaceToolExecutor.extractToolCall(malformed);
      expect(call, isNotNull);
      expect(call!.name, equals('create_note'));
      expect(call.arguments['path'], equals('Chapter 1 Panel Outline.md'));
      expect(call.arguments['content'], contains('# Chapter 1: The Coffee Ritual'));
      expect(WorkspaceToolExecutor.stripToolCallBlocks(malformed), isEmpty);

      final exec = await executor.execute(
        call: call,
        workspaceRoot: tempRoot.path,
        scopedFolderPath: farmFolder.path,
      );
      expect(exec.didModifyFiles, isTrue);
      final createdFile = File(p.join(farmFolder.path, 'Chapter 1 Panel Outline.md'));
      expect(createdFile.existsSync(), isTrue);
      expect(await createdFile.readAsString(), contains('Pre-dawn farmhouse.'));
    });

    test('parses non-JSON <create_note> and <append_to_note> block tags (closed and unclosed)', () {
      const closedBlock = '''<create_note path="Outlines/Panel Outline. md">
# Chapter 1 Outline
"Quoted dialogue" and raw
multi-line markdown without JSON escaping!
</create_note>''';
      final parsed = WorkspaceToolExecutor.extractToolCall(closedBlock);
      expect(parsed, isNotNull);
      expect(parsed!.name, equals('create_note'));
      expect(parsed.arguments['path'], equals('Outlines/Panel Outline.md'));
      expect(parsed.arguments['content'], contains('"Quoted dialogue"'));
      expect(WorkspaceToolExecutor.stripToolCallBlocks(closedBlock), isEmpty);

      const unclosedAppend = '<append_to_note path="Outlines/Panel Outline.md">\n## Panel 8: The Tomatoes\nMark kneels.';
      final parsedAppend = WorkspaceToolExecutor.extractToolCall(unclosedAppend);
      expect(parsedAppend, isNotNull);
      expect(parsedAppend!.name, equals('append_to_note'));
      expect(parsedAppend.arguments['content'], contains('## Panel 8: The Tomatoes'));
      expect(WorkspaceToolExecutor.stripToolCallBlocks(unclosedAppend), isEmpty);
    });

    test('read_file returns full long chapter (>6500 chars) without truncating at 3200 chars', () async {
      final longChapter = List.generate(120, (i) => 'Paragraph $i: Mark walked across Green Hollow toward the old cabin.').join('\n');
      expect(longChapter.length, greaterThan(6500));
      await File(p.join(farmFolder.path, 'Chapter 1.md')).writeAsString(longChapter);

      final res = await executor.execute(
        call: const ParsedToolCall(
          name: 'read_file',
          arguments: {'path': 'Chapter 1. md'},
          rawMatch: '',
        ),
        workspaceRoot: tempRoot.path,
        scopedFolderPath: farmFolder.path,
        maxReadChars: 12000,
      );
      expect(res.result, contains('Paragraph 119:'));
      expect(res.result, isNot(contains('truncated')));
    });

    test('parses XML attribute-style read_file tag like <read_file path="Character Profiles. md">', () {
      const xmlTag = '<read_file path="Character Profiles. md">';
      final parsed = WorkspaceToolExecutor.extractToolCall(xmlTag);
      expect(parsed, isNotNull);
      expect(parsed!.name, equals('read_file'));
      expect(parsed.arguments['path'], equals('Character Profiles.md'));
      expect(WorkspaceToolExecutor.stripToolCallBlocks(xmlTag), isEmpty);
    });

    test('replace_in_note proposes inline diff with NBSP-tolerant matching without overwriting disk', () async {
      final profileFile = File(p.join(farmFolder.path, 'Character Profiles.md'));
      const original = '### **Character Profile: Mark (The Druid)**\n\n- **Appearance:**\u00A0Slightly hefty with a soft, inviting build.\n\n### **Character Profile: Liam (The Werewolf)**\n';
      await profileFile.writeAsString(original);

      const block = '''<replace_in_note path="Character Profiles. md">
<find>- **Appearance:** Slightly hefty with a soft, inviting build.</find>
<replace>- **Appearance:** Slightly overweight with a soft, welcoming build and warm, earthy presence.</replace>
</replace_in_note>''';

      final parsed = WorkspaceToolExecutor.extractToolCall(block);
      expect(parsed, isNotNull);
      expect(parsed!.name, equals('replace_in_note'));
      expect(parsed.arguments['path'], equals('Character Profiles.md'));
      expect(WorkspaceToolExecutor.stripToolCallBlocks(block), isEmpty);

      ProposedNoteEdit? captured;
      final res = await executor.execute(
        call: parsed,
        workspaceRoot: tempRoot.path,
        scopedFolderPath: farmFolder.path,
        onProposedEdit: (edit) async {
          captured = edit;
        },
      );

      expect(res.didModifyFiles, isFalse);
      expect(res.result, contains('Inline Diff'));
      expect(captured, isNotNull);
      expect(captured!.fileName, equalsIgnoringCase('Character Profiles.md'));
      expect(captured!.originalFullText.substring(captured!.start, captured!.end), contains('Slightly hefty'));
      expect(captured!.replacementText, contains('Slightly overweight'));
      // File on disk must remain untouched until the user accepts the diff
      expect(await profileFile.readAsString(), equals(original));

      // Singular filename ("Character Profile.md") resolves to plural ("Character Profiles.md")
      final fuzzyRead = await executor.execute(
        call: const ParsedToolCall(
          name: 'read_file',
          arguments: {'path': 'Character Profile.md'},
          rawMatch: '',
        ),
        workspaceRoot: tempRoot.path,
        scopedFolderPath: farmFolder.path,
      );
      expect(fuzzyRead.result, contains('Mark (The Druid)'));
    });

    test('recognizes .textbundle notes across list_files, read_file, search_notes, find_by_tag, replace_in_note, and create_note', () async {
      final tbMd = await TextBundleService.createTextBundle(
        parentDir: farmFolder.path,
        title: 'Journal Entry - 2026-12-13',
        initialContent: '''---
title: Old Title
date: 2026-12-13
tags: [journal, morning]
---

# Morning Notes
Drank dark roast coffee and checked the goats.
''',
      );
      // Put a decoy .txt inside assets/ to make sure AI doesn't list internal assets as notes
      await File(p.join(tbMd.parent.path, 'assets', 'caption.txt')).writeAsString('internal asset');

      // 0. Tool instructions explicitly document .textbundle support
      final instructions = WorkspaceToolExecutor.buildToolInstructions(scopedFolderName: 'Farm-Log');
      expect(instructions, contains('.textbundle'));

      // 1. list_files lists the .textbundle cleanly without leaking internal text.markdown or assets
      final listed = await executor.execute(
        call: const ParsedToolCall(name: 'list_files', arguments: {'folder': 'Farm-Log'}, rawMatch: ''),
        workspaceRoot: tempRoot.path,
      );
      expect(listed.result.toLowerCase(), contains('farm-log/journal entry - 2026-12-13.textbundle'));
      expect(listed.result, isNot(contains('text.markdown')));
      expect(listed.result, isNot(contains('caption.txt')));

      // 2. read_file resolves by .textbundle name, stem without extension, and explicit inner path
      for (final queryPath in [
        'Journal Entry - 2026-12-13.textbundle',
        'Journal Entry - 2026-12-13',
        'Farm-Log/Journal Entry - 2026-12-13.textbundle',
      ]) {
        final readRes = await executor.execute(
          call: ParsedToolCall(name: 'read_file', arguments: {'path': queryPath}, rawMatch: ''),
          workspaceRoot: tempRoot.path,
          scopedFolderPath: farmFolder.path,
        );
        expect(readRes.result, contains('Drank dark roast coffee'), reason: 'Failed to read via "$queryPath"');
        expect(readRes.result.toLowerCase(), contains('journal entry - 2026-12-13.textbundle'));
      }

      // 3. find_by_tag finds frontmatter tags inside .textbundle and displays bundle path
      final tagged = await executor.execute(
        call: const ParsedToolCall(name: 'find_by_tag', arguments: {'tag': 'morning'}, rawMatch: ''),
        workspaceRoot: tempRoot.path,
      );
      expect(tagged.result.toLowerCase(), contains('farm-log/journal entry - 2026-12-13.textbundle'));

      // 4. replace_in_note updates YAML frontmatter inside .textbundle and reports bundle name
      ProposedNoteEdit? captured;
      final replaceRes = await executor.execute(
        call: const ParsedToolCall(
          name: 'replace_in_note',
          arguments: {
            'path': 'Journal Entry - 2026-12-13.textbundle',
            'find': 'title: Old Title',
            'replace': 'title: Morning Coffee & Goats',
          },
          rawMatch: '',
        ),
        workspaceRoot: tempRoot.path,
        scopedFolderPath: farmFolder.path,
        onProposedEdit: (edit) async {
          captured = edit;
        },
      );
      expect(replaceRes.result, contains('Inline Diff'));
      expect(captured, isNotNull);
      expect(p.equals(captured!.filePath, tbMd.path), isTrue);
      expect(captured!.fileName, equalsIgnoringCase('Journal Entry - 2026-12-13.textbundle'));
      expect(captured!.replacementText, equals('title: Morning Coffee & Goats'));

      // 5. create_note with .textbundle creates a valid TextBundle v2 package
      final createRes = await executor.execute(
        call: const ParsedToolCall(
          name: 'create_note',
          arguments: {
            'path': 'Field Sketch.textbundle',
            'content': '# Field Sketch\nNotes from the ridge.',
          },
          rawMatch: '',
        ),
        workspaceRoot: tempRoot.path,
        scopedFolderPath: farmFolder.path,
      );
      expect(createRes.didModifyFiles, isTrue);
      final createdBundleDir = Directory(p.join(farmFolder.path, 'Field Sketch.textbundle'));
      expect(await createdBundleDir.exists(), isTrue);
      expect(await File(p.join(createdBundleDir.path, 'info.json')).exists(), isTrue);
      expect(await Directory(p.join(createdBundleDir.path, 'assets')).exists(), isTrue);
      expect(await File(p.join(createdBundleDir.path, 'text.markdown')).readAsString(), contains('Notes from the ridge.'));
    });

    test('base system prompt and tool instructions default to chat and guard write tools', () {
      expect(AiService.baseSystemPrompt, isNot(contains('Quill & Papyrus AI')));
      expect(AiService.baseSystemPrompt.toLowerCase(), contains('directly in chat'));

      final instructions = WorkspaceToolExecutor.buildToolInstructions(
        scopedFolderName: 'Farm-Log',
        activeDocRelPath: 'Farm-Log/pasture.md',
      );
      expect(instructions, contains('Default to answering directly in chat.'));
      expect(instructions, contains('Do NOT call any write tool'));
      expect(instructions, contains('Active Document Context'));
    });

    test('create_note and append_to_note honor onConfirmWrite approval and cancellation', () async {
      PendingWriteToolAction? seenCreate;
      final declinedCreate = await executor.execute(
        call: const ParsedToolCall(
          name: 'create_note',
          arguments: {'path': 'draft.md', 'content': '# Draft\nNot yet approved.'},
          rawMatch: '',
        ),
        workspaceRoot: tempRoot.path,
        scopedFolderPath: farmFolder.path,
        onConfirmWrite: (action) async {
          seenCreate = action;
          return false;
        },
      );
      expect(seenCreate, isNotNull);
      expect(seenCreate!.isCreate, isTrue);
      expect(seenCreate!.displayPath, equalsIgnoringCase('Farm-Log/draft.md'));
      expect(declinedCreate.didModifyFiles, isFalse);
      expect(declinedCreate.result, contains('User declined'));
      expect(File(p.join(farmFolder.path, 'draft.md')).existsSync(), isFalse);

      final approvedCreate = await executor.execute(
        call: const ParsedToolCall(
          name: 'create_note',
          arguments: {'path': 'draft.md', 'content': '# Draft\nApproved!'},
          rawMatch: '',
        ),
        workspaceRoot: tempRoot.path,
        scopedFolderPath: farmFolder.path,
        onConfirmWrite: (_) async => true,
      );
      expect(approvedCreate.didModifyFiles, isTrue);
      expect(File(p.join(farmFolder.path, 'draft.md')).existsSync(), isTrue);

      PendingWriteToolAction? seenAppend;
      final declinedAppend = await executor.execute(
        call: const ParsedToolCall(
          name: 'append_to_note',
          arguments: {'path': 'health.md', 'content': '- [ ] Cancelled line'},
          rawMatch: '',
        ),
        workspaceRoot: tempRoot.path,
        scopedFolderPath: farmFolder.path,
        onConfirmWrite: (action) async {
          seenAppend = action;
          return false;
        },
      );
      expect(seenAppend, isNotNull);
      expect(seenAppend!.isAppend, isTrue);
      expect(seenAppend!.displayPath, equalsIgnoringCase('Farm-Log/health.md'));
      expect(declinedAppend.didModifyFiles, isFalse);
      expect(declinedAppend.result, contains('User declined'));
      expect(
        await File(p.join(farmFolder.path, 'health.md')).readAsString(),
        isNot(contains('Cancelled line')),
      );

      final approvedAppend = await executor.execute(
        call: const ParsedToolCall(
          name: 'append_to_note',
          arguments: {'path': 'health.md', 'content': '- [ ] Approved line'},
          rawMatch: '',
        ),
        workspaceRoot: tempRoot.path,
        scopedFolderPath: farmFolder.path,
        onConfirmWrite: (_) async => true,
      );
      expect(approvedAppend.didModifyFiles, isTrue);
      expect(
        await File(p.join(farmFolder.path, 'health.md')).readAsString(),
        contains('Approved line'),
      );
    });
  });
}
