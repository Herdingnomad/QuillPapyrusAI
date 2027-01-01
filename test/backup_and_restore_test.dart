import 'dart:convert';
import 'dart:io';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:quill_papyrus_ai/models/ai_model_config.dart';
import 'package:quill_papyrus_ai/models/app_theme_data.dart';
import 'package:quill_papyrus_ai/models/chat.dart';
import 'package:quill_papyrus_ai/models/document_template.dart';
import 'package:quill_papyrus_ai/models/pacing_quota.dart';
import 'package:quill_papyrus_ai/services/backup_service.dart';
import 'package:quill_papyrus_ai/services/database_service.dart';
import 'package:quill_papyrus_ai/services/secure_secret_service.dart';
import 'package:quill_papyrus_ai/theme/gruvbox_theme.dart';
import 'package:quill_papyrus_ai/widgets/dialogs/backup_restore_dialog.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  Future<void> clearDatabase(DatabaseService db) async {
    await db.clearAllSettings();
    await db.clearChatsAndMessages();
    await db.clearCustomThemes();
    await db.clearCustomTemplates();
    await db.clearPacingData();
  }

  group('BackupService export, inspect, and restore', () {
    late DatabaseService db;
    late BackupService service;
    late Directory tempDir;

    setUp(() async {
      db = DatabaseService.instance;
      service = BackupService(databaseService: db);
      await clearDatabase(db);
      tempDir = await Directory.systemTemp.createTemp('quill_backup_test_');
    });

    tearDown(() async {
      await clearDatabase(db);
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('exports and round-trip restores settings, AI chats, custom themes, templates, and pacing', () async {
      // Seed settings (including a valid existing local path and an endpoint profile)
      await db.setSetting('editor_font_family', 'literary_prose');
      await db.setSetting('ai_context_size', '16384');
      await db.setSetting('active_theme_id', 'custom_autumn');
      await db.setSetting('sync_folder_path', tempDir.path);
      await db.setSetting(
        'saved_openai_endpoints',
        SavedEndpointProfile.encodeList(const [
          SavedEndpointProfile(
            id: 'ep-1',
            name: 'Desktop GPU',
            baseUrl: 'http://192.168.1.50:1234',
            apiKey: 'should-never-be-exported',
            modelId: 'gemma-4-e4b',
          ),
        ]),
      );

      // Seed AI chat + messages
      final now = DateTime(2026, 12, 30, 12, 0);
      await db.insertChat(Chat(
        id: 'chat-1',
        title: 'Chapter 3 Brainstorm',
        createdAt: now,
        updatedAt: now.add(const Duration(minutes: 5)),
        linkedDocUri: '/vault/chapter3.md',
      ));
      await db.insertMessage(ChatMessage(
        id: 'msg-1',
        chatId: 'chat-1',
        sender: MessageSender.user,
        content: 'Help me outline chapter 3.',
        timestamp: now.add(const Duration(minutes: 1)),
      ));
      await db.insertMessage(ChatMessage(
        id: 'msg-2',
        chatId: 'chat-1',
        sender: MessageSender.assistant,
        content: 'Here is a three-beat outline for Chapter 3.',
        timestamp: now.add(const Duration(minutes: 2)),
      ));

      // Seed custom theme
      final customTheme = AppThemeData.gruvboxDark.copyWith(
        id: 'custom_autumn',
        name: 'Autumn Ink',
        isCustom: true,
      );
      await db.upsertCustomTheme(customTheme);

      // Seed custom template
      final customTemplate = DocumentTemplate(
        id: 'tmpl_scene',
        title: 'Scene Beat Sheet',
        description: 'Custom fiction scene layout',
        category: 'Fiction',
        icon: 'description',
        content: '# {{title}}\n\n- Goal:\n- Conflict:\n',
        isBuiltIn: false,
        createdAt: now,
        updatedAt: now,
      );
      await db.upsertTemplate(customTemplate);

      // Seed pacing targets & writing sessions
      await db.saveManuscriptTarget(ManuscriptTarget(
        id: 'default',
        targetManuscriptWords: 90000,
        targetDailyWords: 2000,
        deadline: '2027-06-01',
        updatedAt: now,
      ));
      await db.upsertWritingSession(WritingSession(
        id: 'sess-1',
        date: '2026-12-30',
        wordsWritten: 1850,
        wordsDeleted: 150,
        netWords: 1700,
        durationSeconds: 3600,
        lastActive: now,
      ));

      // Export to disk
      final exportResult = await service.exportToDirectory(
        tempDir.path,
        const BackupOptions(),
        fileName: 'full_backup.json',
      );
      expect(File(exportResult.filePath).existsSync(), isTrue);
      expect(exportResult.summary.chatCount, equals(1));
      expect(exportResult.summary.messageCount, equals(2));
      expect(exportResult.summary.customThemeCount, equals(1));
      expect(exportResult.summary.manuscriptTargetCount, equals(1));
      expect(exportResult.summary.writingSessionCount, equals(1));

      // Wipe database completely
      await clearDatabase(db);
      expect(await db.getChats(), isEmpty);
      expect(await db.getCustomThemes(), isEmpty);
      expect(await db.getAllWritingSessions(), isEmpty);

      // Inspect & restore
      final inspected = await service.inspectBackupFile(exportResult.filePath);
      expect(inspected.schemaVersion, equals(AppBackupBundle.currentSchemaVersion));
      expect(inspected.summary.chatCount, equals(1));
      expect(inspected.summary.messageCount, equals(2));

      final restoreResult = await service.restoreBundle(
        inspected,
        const BackupOptions(),
        mode: BackupRestoreMode.merge,
      );
      expect(restoreResult.chatsRestored, equals(1));
      expect(restoreResult.messagesRestored, equals(2));
      expect(restoreResult.customThemesRestored, equals(1));
      expect(restoreResult.manuscriptTargetsRestored, equals(1));
      expect(restoreResult.writingSessionsRestored, equals(1));
      expect(restoreResult.skippedLocalPaths, isEmpty);

      // Verify restored SQLite contents
      expect(await db.getSetting('editor_font_family'), equals('literary_prose'));
      expect(await db.getSetting('ai_context_size'), equals('16384'));
      expect(await db.getSetting('active_theme_id'), equals('custom_autumn'));
      final restoredChats = await db.getChats();
      expect(restoredChats.map((c) => c.title), contains('Chapter 3 Brainstorm'));
      final restoredMessages = await db.getMessages('chat-1');
      expect(restoredMessages, hasLength(2));
      expect(restoredMessages.last.content, contains('three-beat outline'));
      final restoredThemes = await db.getCustomThemes();
      expect(restoredThemes.map((t) => t.name), contains('Autumn Ink'));
      final restoredTemplates = await db.getTemplates();
      expect(restoredTemplates.any((t) => t.id == 'tmpl_scene'), isTrue);
      final restoredTarget = await db.getManuscriptTarget();
      expect(restoredTarget.targetManuscriptWords, equals(90000));
      final restoredSessions = await db.getAllWritingSessions();
      expect(restoredSessions, hasLength(1));
      expect(restoredSessions.first.netWords, equals(1700));
    });

    test('strictly excludes API keys from both export and restore', () async {
      // Seed secrets in secure storage and legacy plaintext keys in SQLite
      await SecureSecretService.instance
          .write(SecureSecretService.lmStudioApiKey, 'top-secret-secure-key');
      await db.setSetting('lm_studio_api_key', 'legacy-plaintext-key');
      await db.setSetting('custom_secret_token', 'should-be-dropped');
      await db.setSetting(
        'saved_openai_endpoints',
        SavedEndpointProfile.encodeList(const [
          SavedEndpointProfile(
            id: 'ep-secret',
            name: 'LAN Ollama',
            baseUrl: 'http://100.64.0.2:11434',
            apiKey: 'embedded-endpoint-secret',
            modelId: 'gemma4',
          ),
        ]),
      );

      final exportResult = await service.exportToDirectory(
        tempDir.path,
        const BackupOptions(),
        fileName: 'sanitized.json',
      );
      final rawJson = await File(exportResult.filePath).readAsString();

      // Zero secret values may appear anywhere in the exported file
      expect(rawJson, isNot(contains('top-secret-secure-key')));
      expect(rawJson, isNot(contains('legacy-plaintext-key')));
      expect(rawJson, isNot(contains('should-be-dropped')));
      expect(rawJson, isNot(contains('embedded-endpoint-secret')));
      expect(rawJson, contains('"excludesApiKeys": true'));
      expect(rawJson, contains('LAN Ollama'));

      // Even if a malicious/hand-edited JSON injects API keys, restore must scrub them
      final tampered = jsonDecode(rawJson) as Map<String, dynamic>;
      (tampered['settings'] as Map<String, dynamic>)['lm_studio_api_key'] = 'injected-key';
      (tampered['settings'] as Map<String, dynamic>)['saved_openai_endpoints'] =
          SavedEndpointProfile.encodeList(const [
        SavedEndpointProfile(
          id: 'ep-secret',
          name: 'LAN Ollama',
          baseUrl: 'http://100.64.0.2:11434',
          apiKey: 'injected-endpoint-key',
          modelId: 'gemma4',
        ),
      ]);

      await clearDatabase(db);
      final bundle = AppBackupBundle.fromJsonString(jsonEncode(tampered));
      await service.restoreBundle(bundle, const BackupOptions());

      expect(await db.getSetting('lm_studio_api_key'), isNull);
      final savedEndpointsRaw = await db.getSetting('saved_openai_endpoints');
      expect(savedEndpointsRaw, isNot(contains('injected-endpoint-key')));
      // Secure storage value was never overwritten or wiped by restore
      expect(
        await SecureSecretService.instance.read(SecureSecretService.lmStudioApiKey),
        equals('top-secret-secure-key'),
      );
      await SecureSecretService.instance.delete(SecureSecretService.lmStudioApiKey);
    });

    test('supports merge vs replace modes and skips non-existent cross-device paths', () async {
      final now = DateTime(2026, 12, 30, 14, 0);
      // Existing local chat & valid local model path
      await db.setSetting('default_model_path', tempDir.path);
      await db.insertChat(Chat(
        id: 'local-chat',
        title: 'Local Existing Chat',
        createdAt: now,
        updatedAt: now,
      ));

      // Create a backup bundle originating from another OS with a non-existent path
      final incomingBundle = AppBackupBundle(
        exportedAt: now,
        platform: 'android',
        settings: const {
          'editor_font_family': 'courier_prime',
          'default_model_path': '/storage/emulated/0/Download/does_not_exist.litertlm',
          'last_opened_workspace_uri': '/storage/emulated/0/Documents/MissingVault',
        },
        chats: [
          Chat(
            id: 'backup-chat',
            title: 'Backup Chat',
            createdAt: now,
            updatedAt: now,
          ),
        ],
        messages: [
          ChatMessage(
            id: 'b-msg-1',
            chatId: 'backup-chat',
            sender: MessageSender.user,
            content: 'Hello from backup',
            timestamp: now,
          ),
        ],
      );

      // Merge mode keeps existing local chat and adds backup chat, while skipping missing paths
      final mergeResult = await service.restoreBundle(
        incomingBundle,
        const BackupOptions(
          includeSettings: true,
          includeAiChats: true,
          includeCustomThemes: false,
          includeTemplates: false,
          includePacing: false,
        ),
        mode: BackupRestoreMode.merge,
      );
      expect(mergeResult.skippedLocalPaths, hasLength(2));
      expect(await db.getSetting('editor_font_family'), equals('courier_prime'));
      expect(await db.getSetting('default_model_path'), equals(tempDir.path));
      expect((await db.getChats()).map((c) => c.id).toSet(), equals({'local-chat', 'backup-chat'}));

      // Replace mode clears local chat, keeps only backup chat, and preserves valid local path
      await service.restoreBundle(
        incomingBundle,
        const BackupOptions(
          includeSettings: true,
          includeAiChats: true,
          includeCustomThemes: false,
          includeTemplates: false,
          includePacing: false,
        ),
        mode: BackupRestoreMode.replace,
      );
      expect((await db.getChats()).map((c) => c.id).toList(), equals(['backup-chat']));
      expect(await db.getSetting('default_model_path'), equals(tempDir.path));
    });

    test('rejects invalid JSON and unsupported schema versions with FormatException', () {
      expect(
        () => AppBackupBundle.fromJsonString('{not valid json'),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => AppBackupBundle.fromJsonString(jsonEncode({
          'type': AppBackupBundle.bundleType,
          'schemaVersion': 99,
          'settings': {},
        })),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => AppBackupBundle.fromJsonString(jsonEncode({
          'type': 'unrelated_file',
          'schemaVersion': 1,
          'settings': {},
        })),
        throwsA(isA<FormatException>()),
      );
    });

    test('lists vault backups inside .quill/backups sorted newest-first', () async {
      final vaultBackupDir = BackupService.vaultBackupDirectory(tempDir.path);
      final first = await service.exportToDirectory(
        vaultBackupDir,
        const BackupOptions(),
        fileName: 'older.json',
      );
      await File(first.filePath).setLastModified(DateTime(2026, 1, 1));

      final second = await service.exportToDirectory(
        vaultBackupDir,
        const BackupOptions(),
        fileName: 'newer.json',
      );
      await File(second.filePath).setLastModified(DateTime(2026, 12, 30));

      final discovered = await service.listVaultBackups(tempDir.path);
      expect(discovered.map((d) => d.fileName).toList(), equals(['newer.json', 'older.json']));
      expect(discovered.first.filePath, equals(p.join(vaultBackupDir, 'newer.json')));
    });
  });

  group('BackupRestoreDialog widget UI', () {
    testWidgets('renders Backup and Restore tabs with API-key exclusion notice', (tester) async {
      tester.view.physicalSize = const Size(1000, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final fakeService = _FakeBackupService(
        summary: const BackupSummary(
          settingsCount: 12,
          chatCount: 3,
          messageCount: 19,
          customThemeCount: 1,
          templateCount: 7,
          manuscriptTargetCount: 1,
          writingSessionCount: 4,
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: GruvboxTheme.darkTheme(),
            home: Scaffold(
              body: BackupRestoreDialog(backupService: fakeService),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Backup & Restore'), findsOneWidget);
      expect(find.textContaining('Server API keys stay in OS secure storage'), findsOneWidget);
      expect(find.text('App Settings'), findsOneWidget);
      expect(find.text('AI Chats'), findsOneWidget);
      expect(find.textContaining('3 conversations • 19 messages'), findsOneWidget);
      expect(find.text('Custom Themes'), findsOneWidget);
      expect(find.text('Document Templates'), findsOneWidget);
      expect(find.text('Pacing Goals & Writing History'), findsOneWidget);

      // Switch to Restore tab
      await tester.tap(find.text('Restore'));
      await tester.pumpAndSettle();
      expect(find.text('Browse Backup File (.json)...'), findsOneWidget);
    });
  });
}

class _FakeBackupService extends BackupService {
  final BackupSummary summary;

  _FakeBackupService({required this.summary});

  @override
  Future<BackupSummary> getLocalDataSummary() async => summary;

  @override
  Future<List<DiscoveredBackupFile>> listVaultBackups(String? workspaceRoot) async =>
      const [];
}
