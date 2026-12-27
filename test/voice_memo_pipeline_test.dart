import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:quill_papyrus_ai/models/ai_model_config.dart';
import 'package:quill_papyrus_ai/models/editor_tab.dart';
import 'package:quill_papyrus_ai/providers/ai_provider.dart';
import 'package:quill_papyrus_ai/providers/workspace_provider.dart';
import 'package:quill_papyrus_ai/services/ai_service.dart';
import 'package:quill_papyrus_ai/services/quick_note_service.dart';
import 'package:quill_papyrus_ai/services/workspace_tool_executor.dart';
import 'package:quill_papyrus_ai/widgets/editor/voice_recorder_sheet.dart';

void main() {
  group('WorkspaceToolExecutor Voice Memo Discovery & Transcription', () {
    late Directory tempDir;
    late File wavFile;
    late File m4aFile;
    late Directory chaptersDir;
    late WorkspaceToolExecutor executor;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('quill_voice_tool_test_');
      final voiceDir = Directory(p.join(tempDir.path, 'Assets', 'VoiceNotes'))
        ..createSync(recursive: true);
      chaptersDir = Directory(p.join(tempDir.path, 'Chapters'))
        ..createSync(recursive: true);

      wavFile = File(p.join(voiceDir.path, 'Voice_20261216_093000.wav'))
        ..writeAsBytesSync(List<int>.filled(64, 1));
      m4aFile = File(p.join(voiceDir.path, 'Voice_20261216_094500.m4a'))
        ..writeAsBytesSync(List<int>.filled(64, 2));
      File(p.join(chaptersDir.path, 'Chapter1.md'))
          .writeAsStringSync('# Chapter 1\n\n![[Assets/VoiceNotes/Voice_20261216_093000.wav]]\n');

      executor = WorkspaceToolExecutor();
    });

    tearDown(() {
      try {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      } catch (_) {}
    });

    test('list_files discovers voice memo audio files in Assets/VoiceNotes', () async {
      final res = await executor.execute(
        call: const ParsedToolCall(
          name: 'list_files',
          arguments: {},
          rawMatch: '<tool_call>{"name":"list_files","arguments":{}}</tool_call>',
        ),
        workspaceRoot: tempDir.path,
      );

      expect(res.result, contains('Assets/VoiceNotes/Voice_20261216_093000.wav'));
      expect(res.result, contains('Assets/VoiceNotes/Voice_20261216_094500.m4a'));
    });

    test('transcribe_audio finds voice memo by basename even when scoped to another folder', () async {
      File? receivedFile;
      final res = await executor.execute(
        call: const ParsedToolCall(
          name: 'transcribe_audio',
          arguments: {'path': 'Voice_20261216_093000.wav'},
          rawMatch: '<tool_call>{"name":"transcribe_audio","arguments":{"path":"Voice_20261216_093000.wav"}}</tool_call>',
        ),
        workspaceRoot: tempDir.path,
        scopedFolderPath: chaptersDir.path,
        audioTranscriber: (file) async {
          receivedFile = file;
          return 'Remember to revise the opening scene with stronger imagery.';
        },
      );

      expect(receivedFile, isNotNull);
      expect(p.canonicalize(receivedFile!.path), p.canonicalize(wavFile.path));
      expect(res.result, contains('Remember to revise the opening scene with stronger imagery.'));
    });

    test('read_file on an audio file dispatches to audioTranscriber instead of failing', () async {
      File? receivedFile;
      final res = await executor.execute(
        call: const ParsedToolCall(
          name: 'read_file',
          arguments: {'path': 'Assets/VoiceNotes/Voice_20261216_094500.m4a'},
          rawMatch: '<tool_call>{"name":"read_file","arguments":{"path":"Assets/VoiceNotes/Voice_20261216_094500.m4a"}}</tool_call>',
        ),
        workspaceRoot: tempDir.path,
        audioTranscriber: (file) async {
          receivedFile = file;
          return 'Legacy M4A memo transcript.';
        },
      );

      expect(receivedFile, isNotNull);
      expect(p.canonicalize(receivedFile!.path), p.canonicalize(m4aFile.path));
      expect(res.result, contains('Legacy M4A memo transcript.'));
    });

    test('buildToolInstructions documents read_file audio support and activeDocRelPath without redundant transcribe_audio', () {
      final instructions = WorkspaceToolExecutor.buildToolInstructions(
        activeDocRelPath: 'Chapters/Chapter1.md',
      );
      expect(instructions, isNot(contains('transcribe_audio')));
      expect(instructions, contains('read_file'));
      expect(instructions, contains('Chapters/Chapter1.md'));
    });

    test('replace_in_note resolves active document when model emits a generic placeholder path', () async {
      final chapterFile = File(p.join(chaptersDir.path, 'Chapter1.md'));
      ProposedNoteEdit? proposed;
      final res = await executor.execute(
        call: const ParsedToolCall(
          name: 'replace_in_note',
          arguments: {
            'path': 'folder/note.md',
            'find': '# Chapter 1',
            'replace': '# Chapter 1: Awakening',
          },
          rawMatch: '<replace_in_note path="folder/note.md"><find># Chapter 1</find><replace># Chapter 1: Awakening</replace></replace_in_note>',
        ),
        workspaceRoot: tempDir.path,
        activeDocPath: chapterFile.path,
        onProposedEdit: (edit) async {
          proposed = edit;
        },
      );

      expect(proposed, isNotNull);
      expect(p.canonicalize(proposed!.filePath), p.canonicalize(chapterFile.path));
      expect(proposed!.replacementText, '# Chapter 1: Awakening');
      expect(res.result, contains('Inline Diff'));
    });

    test('replace_in_note resolves .textbundle across .md, trailing slash, text.md, and text.markdown variants', () async {
      final bundleDir = Directory(p.join(tempDir.path, 'Journal Entry - 2026-12-16.textbundle'))
        ..createSync(recursive: true);
      final innerMd = File(p.join(bundleDir.path, 'text.markdown'))
        ..writeAsStringSync('---\ntitle: Old\n---\n\n# Entry\n');

      for (final pathVariant in [
        'Journal Entry - 2026-12-16.textbundle',
        'Journal Entry - 2026-12-16.textbundle/',
        'Journal Entry - 2026-12-16.textbundle/text.md',
        'Journal Entry - 2026-12-16.md',
        'text.markdown',
      ]) {
        ProposedNoteEdit? proposed;
        final res = await executor.execute(
          call: ParsedToolCall(
            name: 'replace_in_note',
            arguments: {
              'path': pathVariant,
              'find': 'title: Old',
              'replace': 'title: Updated Frontmatter',
            },
            rawMatch: '<replace_in_note path="$pathVariant"><find>title: Old</find><replace>title: Updated Frontmatter</replace></replace_in_note>',
          ),
          workspaceRoot: tempDir.path,
          activeDocPath: innerMd.path,
          onProposedEdit: (edit) async {
            proposed = edit;
          },
        );

        expect(proposed, isNotNull, reason: 'Failed to resolve variant: $pathVariant');
        expect(p.canonicalize(proposed!.filePath), p.canonicalize(innerMd.path));
        expect(res.result, contains('Inline Diff'));
      }
    });
  });

  group('AiService.transcribeAudio Validation', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('quill_ai_audio_test_');
    });

    tearDown(() {
      try {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      } catch (_) {}
    });

    test('throws FileSystemException when audio file does not exist', () async {
      final ai = AiService();
      final missing = File(p.join(tempDir.path, 'missing.wav'));

      await expectLater(
        () => ai.transcribeAudio(missing),
        throwsA(isA<FileSystemException>()),
      );
    });

    test('findCompanionMmprojFile discovers matching multimodal projector next to GGUF model', () {
      final modelDir = Directory(p.join(tempDir.path, 'gemma4'))..createSync(recursive: true);
      final e2bModel = File(p.join(modelDir.path, 'gemma-4-e2b-it-Q4_K_M.gguf'))..writeAsBytesSync([1]);
      final e4bModel = File(p.join(modelDir.path, 'gemma-4-e4b-it-Q4_K_M.gguf'))..writeAsBytesSync([1]);
      final mmprojE2b = File(p.join(modelDir.path, 'mmproj-gemma-4-e2b-f16.gguf'))..writeAsBytesSync([1]);
      final mmprojE4b = File(p.join(modelDir.path, 'mmproj-gemma-4-e4b-f16.gguf'))..writeAsBytesSync([1]);

      expect(
        p.canonicalize(AiService.findCompanionMmprojFile(e2bModel.path)!),
        p.canonicalize(mmprojE2b.path),
      );
      expect(
        p.canonicalize(AiService.findCompanionMmprojFile(e4bModel.path)!),
        p.canonicalize(mmprojE4b.path),
      );
    });

    test('throws StateError when audio file is empty (0 bytes)', () async {
      final ai = AiService();
      final empty = File(p.join(tempDir.path, 'empty.wav'))..writeAsBytesSync(const []);

      await expectLater(
        () => ai.transcribeAudio(empty),
        throwsA(isA<StateError>()),
      );
    });

    test('isMissingAudioResponse detects missing/rejected audio refusals without false positives', () {
      expect(AiService.isMissingAudioResponse("I don't see any audio attached."), isTrue);
      expect(
        AiService.isMissingAudioResponse("I don't see an audio file attached to your message. Please provide it."),
        isTrue,
      );
      expect(AiService.isMissingAudioResponse('There is no audio attached to transcribe.'), isTrue);
      expect(AiService.isMissingAudioResponse('Please attach the audio recording first.'), isTrue);
      expect(AiService.isMissingAudioResponse("I can't hear or access any audio in this chat."), isTrue);
      expect(
        AiService.isMissingAudioResponse(
          '⚠️ The local desktop AI server (http://127.0.0.1:1234) rejected the audio payload (HTTP 400).',
        ),
        isTrue,
      );

      // Legitimate transcripts mentioning "audio" must NOT be flagged
      expect(AiService.isMissingAudioResponse('- [ ] Milk\n- [ ] Eggs\n- [ ] Audio cable'), isFalse);
      expect(
        AiService.isMissingAudioResponse('Remember to check the audio levels before recording tomorrow.'),
        isFalse,
      );
    });

    test('transcribeAudio throws clear error instead of saving refusal when LM Studio drops input_audio', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async => server.close(force: true));

      server.listen((HttpRequest req) async {
        if (req.uri.path == '/v1/models') {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({'data': [{'id': 'google/gemma-4-e4b'}]}));
          await req.response.close();
        } else if (req.uri.path == '/v1/chat/completions') {
          await utf8.decoder.bind(req).join();
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.set(HttpHeaders.contentTypeHeader, 'text/event-stream');
          req.response.write(
            'data: {"choices":[{"delta":{"content":"I don\'t see any audio attached. Please provide the audio file."}}]}\n\n',
          );
          req.response.write('data: [DONE]\n\n');
          await req.response.close();
        } else {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        }
      });

      final wav = File(p.join(tempDir.path, 'grocery.wav'))
        ..writeAsBytesSync(List<int>.filled(128, 7));
      final ai = AiService();
      final config = AiModelConfig(
        useLmStudio: true,
        lmStudioBaseUrl: '127.0.0.1:${server.port}',
      );

      await expectLater(
        () => ai.transcribeAudio(wav, config: config),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            allOf(contains('audio'), contains('LM Studio')),
          ),
        ),
      );
    });

    test('transcribeAudio falls back to local audio transcriber when remote server drops input_audio', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async => server.close(force: true));

      server.listen((HttpRequest req) async {
        if (req.uri.path == '/v1/models') {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({'data': [{'id': 'google/gemma-4-e4b'}]}));
          await req.response.close();
        } else if (req.uri.path == '/v1/chat/completions') {
          await utf8.decoder.bind(req).join();
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.set(HttpHeaders.contentTypeHeader, 'text/event-stream');
          req.response.write(
            'data: {"choices":[{"delta":{"content":"I don\'t see any audio attached."}}]}\n\n',
          );
          req.response.write('data: [DONE]\n\n');
          await req.response.close();
        } else {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        }
      });

      final wav = File(p.join(tempDir.path, 'grocery_fallback.wav'))
        ..writeAsBytesSync(List<int>.filled(128, 9));
      bool fallbackCalled = false;
      final ai = AiService(
        onLocalAudioFallback: (file, cfg) async {
          fallbackCalled = true;
          expect(cfg.useLmStudio, isFalse);
          expect(file.path, equals(wav.path));
          return '- [ ] Milk\n- [ ] Eggs\n- [ ] Bread';
        },
      );
      final config = AiModelConfig(
        useLmStudio: true,
        lmStudioBaseUrl: '127.0.0.1:${server.port}',
      );

      final transcript = await ai.transcribeAudio(wav, config: config);
      expect(fallbackCalled, isTrue);
      expect(transcript, equals('- [ ] Milk\n- [ ] Eggs\n- [ ] Bread'));
    });

    test('transcribeAudio returns remote transcript directly when server supports input_audio', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async => server.close(force: true));

      server.listen((HttpRequest req) async {
        if (req.uri.path == '/v1/models') {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({'data': [{'id': 'gemma-4-e4b'}]}));
          await req.response.close();
        } else if (req.uri.path == '/v1/chat/completions') {
          await utf8.decoder.bind(req).join();
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.set(HttpHeaders.contentTypeHeader, 'text/event-stream');
          req.response.write(
            'data: {"choices":[{"delta":{"content":"- [ ] Apples\\n- [ ] Coffee"}}]}\n\n',
          );
          req.response.write('data: [DONE]\n\n');
          await req.response.close();
        } else {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        }
      });

      final wav = File(p.join(tempDir.path, 'grocery_ok.wav'))
        ..writeAsBytesSync(List<int>.filled(128, 5));
      bool fallbackCalled = false;
      final ai = AiService(
        onLocalAudioFallback: (file, cfg) async {
          fallbackCalled = true;
          return 'should not be called';
        },
      );
      final config = AiModelConfig(
        useLmStudio: true,
        lmStudioBaseUrl: '127.0.0.1:${server.port}',
      );

      final transcript = await ai.transcribeAudio(wav, config: config);
      expect(fallbackCalled, isFalse);
      expect(transcript, equals('- [ ] Apples\n- [ ] Coffee'));
    });

    test('suggestNoteTitle uses configured OpenAI-compatible endpoint when available', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async => server.close(force: true));

      server.listen((HttpRequest req) async {
        if (req.uri.path == '/v1/models') {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({'data': [{'id': 'google/gemma-4-e2b'}]}));
          await req.response.close();
        } else if (req.uri.path == '/v1/chat/completions') {
          await utf8.decoder.bind(req).join();
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({
            'choices': [
              {
                'message': {'content': '"Chainsaw & Grocery Run"'},
              },
            ],
          }));
          await req.response.close();
        } else {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        }
      });

      final ai = AiService();
      final title = await ai.suggestNoteTitle(
        '- [ ] Alfa food\n- [ ] Soda\n- [ ] Bar and chain oil for the chainsaw',
        config: AiModelConfig(
          useLmStudio: true,
          lmStudioBaseUrl: '127.0.0.1:${server.port}',
        ),
      );
      expect(title, equals('Chainsaw & Grocery Run'));
    });

    test('needsListFormattingPass triggers only for unformatted spoken list dictations', () {
      expect(
        AiService.needsListFormattingPass(
          "Okay, just giving this another try. We're going to make a checklist for soda, milk, bananas, bread. It's going to be a grocery list.",
        ),
        isTrue,
      );
      expect(
        AiService.needsListFormattingPass('- [ ] Soda\n- [ ] Milk\n- [ ] Bananas'),
        isFalse,
      );
      expect(
        AiService.needsListFormattingPass('Just had an idea for chapter four about the lighthouse keeper.'),
        isFalse,
      );
    });

    test('formatSpokenListIfRequested converts raw checklist dictation into Markdown checkboxes', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async => server.close(force: true));

      server.listen((HttpRequest req) async {
        if (req.uri.path == '/v1/models') {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({'data': [{'id': 'google/gemma-4-e2b'}]}));
          await req.response.close();
        } else if (req.uri.path == '/v1/chat/completions') {
          await utf8.decoder.bind(req).join();
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({
            'choices': [
              {
                'message': {
                  'content': '- [ ] Soda\n- [ ] Milk\n- [ ] Bananas\n- [ ] Bread',
                },
              },
            ],
          }));
          await req.response.close();
        } else {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        }
      });

      final ai = AiService();
      final formatted = await ai.formatSpokenListIfRequested(
        "Okay, just giving this another try. We're going to make a checklist for soda, milk, bananas, bread. It's going to be a grocery list.",
        config: AiModelConfig(
          useLmStudio: true,
          lmStudioBaseUrl: '127.0.0.1:${server.port}',
        ),
      );
      expect(formatted, equals('- [ ] Soda\n- [ ] Milk\n- [ ] Bananas\n- [ ] Bread'));
    });
  });

  group('VoiceRecorderSheet & EditorTab Audio Contracts', () {
    test('VoiceRecorderSheet builds a .wav file path for native speech-to-text compatibility', () {
      final path = VoiceRecorderSheet.buildVoiceMemoPath(
        '/vault/Assets/VoiceNotes',
        DateTime(2026, 12, 16, 9, 45, 30),
      );
      expect(path.endsWith('Voice_20261216_094530.wav'), isTrue);
    });

    test('EditorTab recognizes audio files as binary audio viewers', () {
      const wavTab = EditorTab(
        uri: '/vault/Assets/VoiceNotes/Voice_20261216_094530.wav',
        fileName: 'Voice_20261216_094530.wav',
        content: '',
        savedContent: '',
      );
      const m4aTab = EditorTab(
        uri: '/vault/Assets/VoiceNotes/memo.m4a',
        fileName: 'memo.m4a',
        content: '',
        savedContent: '',
      );
      const mdTab = EditorTab(
        uri: '/vault/note.md',
        fileName: 'note.md',
        content: '# Hello',
        savedContent: '# Hello',
      );

      expect(wavTab.isAudio, isTrue);
      expect(wavTab.isBinaryViewer, isTrue);
      expect(m4aTab.isAudio, isTrue);
      expect(m4aTab.isBinaryViewer, isTrue);
      expect(mdTab.isAudio, isFalse);
      expect(mdTab.isBinaryViewer, isFalse);
    });

    test('shouldSuppressToolsForAttachedAudio suppresses workspace tools for direct chat voice clips', () {
      expect(AiService.shouldSuppressToolsForAttachedAudio(''), isTrue);
      expect(
        AiService.shouldSuppressToolsForAttachedAudio(AiService.defaultAudioTranscriptionPrompt),
        isTrue,
      );
      expect(
        AiService.shouldSuppressToolsForAttachedAudio('Summarize what I just said'),
        isTrue,
      );
      expect(
        AiService.shouldSuppressToolsForAttachedAudio('Save this into a new note called Ideas'),
        isFalse,
      );
    });

    test('AiNotifier treats spoken chat clips as actionable prompts unless user explicitly typed transcribe', () {
      expect(AiNotifier.isPureTranscriptionInstruction(''), isFalse);
      expect(AiNotifier.isPureTranscriptionInstruction('Make this paragraph punchier'), isFalse);
      expect(AiNotifier.isPureTranscriptionInstruction('transcribe'), isTrue);
      expect(AiNotifier.isPureTranscriptionInstruction('Please transcribe this audio.'), isTrue);

      final spokenOnly = AiNotifier.composeVoicePrompt(
        typedText: '',
        transcript: 'Change the title to Chapter Two',
      );
      expect(spokenOnly, equals('Change the title to Chapter Two'));

      final typedAndSpoken = AiNotifier.composeVoicePrompt(
        typedText: 'Apply this to the opening:',
        transcript: 'Make it more mysterious',
      );
      expect(typedAndSpoken, equals('Apply this to the opening:\n\nMake it more mysterious'));
    });

    test('defaultAudioTranscriptionPrompt does not force action items', () {
      expect(
        AiService.defaultAudioTranscriptionPrompt.toLowerCase(),
        contains('do not add headers, commentary, or action items'),
      );
    });

    test('appendEntryToDailyNote creates streamlined daily note without blank checkbox', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('com.jessiejensen.quill_papyrus_ai/widget'),
        (MethodCall methodCall) async => null,
      );

      final tempDir = Directory.systemTemp.createTempSync('quill_streamlined_daily_');
      final container = ProviderContainer();
      try {
        await container.read(workspaceProvider.notifier).loadWorkspace(tempDir.path);
        final service = container.read(quickNoteServiceProvider);
        final dailyPath = await service.appendEntryToDailyNote(
          sectionTitle: 'Voice Memo',
          content: '![[Assets/VoiceNotes/Voice_20261216_101500.wav]]\n\nJust a quick thought.',
          sourceTag: 'voice',
        );
        expect(dailyPath, isNotNull);
        final text = File(dailyPath!).readAsStringSync();
        expect(text, contains('Voice Memo'));
        expect(text, contains('Just a quick thought.'));
        expect(text, isNot(contains('- [ ]')));
        expect(text, isNot(contains('Native Entry')));
      } finally {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
          const MethodChannel('com.jessiejensen.quill_papyrus_ai/widget'),
          null,
        );
        container.dispose();
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      }
    });

    test('AiService.sanitizeSuggestedTitle and fallbackTitleFromContent produce clean filenames', () {
      expect(
        AiService.sanitizeSuggestedTitle('Title: "Hardware & Grocery List".md\nExtra explanation'),
        equals('Hardware & Grocery List'),
      );
      expect(
        AiService.sanitizeSuggestedTitle('## - [ ] Chainsaw Oil / Supplies?'),
        equals('Chainsaw Oil Supplies'),
      );
      expect(
        AiService.fallbackTitleFromContent(
          '![[Assets/VoiceNotes/Voice_1.wav]]\n\n- [ ] Alfa food\n- [ ] Soda\n- [ ] Bar and chain oil',
        ),
        equals('Alfa food'),
      );
    });
  });
}
