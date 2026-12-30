import 'package:flutter_test/flutter_test.dart';
import 'package:quill_papyrus_ai/models/ai_model_config.dart';
import 'package:quill_papyrus_ai/providers/ai_provider.dart';
import 'package:quill_papyrus_ai/services/ai_service.dart';
import 'package:quill_papyrus_ai/services/database_service.dart';
import 'package:quill_papyrus_ai/services/secure_secret_service.dart';
import 'package:quill_papyrus_ai/services/sync_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('SecureSecretService & AiNotifier API key storage', () {
    test('SecureSecretService writes, trims, reads, and deletes secrets in memory', () async {
      final secrets = SecureSecretService.inMemory();

      expect(await secrets.read('k1'), isNull);
      await secrets.write('k1', '  my-secret-token  ');
      expect(await secrets.read('k1'), equals('my-secret-token'));

      // Writing empty/whitespace removes the key
      await secrets.write('k1', '   ');
      expect(await secrets.read('k1'), isNull);

      await secrets.write('k2', 'abc');
      await secrets.delete('k2');
      expect(await secrets.read('k2'), isNull);
    });

    test('AiNotifier stores API keys only in SecureSecretService and migrates legacy SQLite keys', () async {
      final db = DatabaseService.instance;
      final secrets = SecureSecretService.inMemory();

      // Seed legacy plaintext keys into SQLite app_settings
      await db.setSetting('lm_studio_enabled', 'false');
      await db.setSetting('lm_studio_base_url', 'http://127.0.0.1:1234');
      await db.setSetting('lm_studio_api_key', 'legacy-active-key');
      await db.setSetting(
        'saved_openai_endpoints',
        SavedEndpointProfile.encodeList(const [
          SavedEndpointProfile(
            id: 'legacy-prof-1',
            name: 'Home GPU',
            baseUrl: 'http://100.64.1.10:1234',
            apiKey: 'legacy-profile-key',
            modelId: 'gemma-4-e4b',
          ),
        ]),
      );

      final notifier = AiNotifier(
        AiService(),
        dbService: db,
        secretService: secrets,
      );
      addTearDown(notifier.dispose);
      await notifier.initChats();

      // Hydrated state has both migrated keys
      expect(notifier.state.config.lmStudioApiKey, equals('legacy-active-key'));
      expect(notifier.state.savedEndpoints, hasLength(1));
      expect(notifier.state.savedEndpoints.first.apiKey, equals('legacy-profile-key'));

      // Secure storage now holds both keys
      expect(await secrets.read(SecureSecretService.lmStudioApiKey), equals('legacy-active-key'));
      expect(
        await secrets.read(SecureSecretService.endpointApiKey('legacy-prof-1')),
        equals('legacy-profile-key'),
      );

      // Plaintext SQLite settings have been scrubbed
      expect(await db.getSetting('lm_studio_api_key'), equals(''));
      final rawEndpointsJson = await db.getSetting('saved_openai_endpoints');
      expect(rawEndpointsJson, isNot(contains('legacy-profile-key')));

      // Saving a new endpoint stores its key only in secure storage
      final saved = await notifier.saveEndpointProfile(
        name: 'Office Rig',
        baseUrl: 'http://100.64.1.20:1234',
        apiKey: 'new-office-secret',
        modelId: 'gemma-4-e4b',
      );
      expect(
        await secrets.read(SecureSecretService.endpointApiKey(saved.id)),
        equals('new-office-secret'),
      );
      final updatedRawEndpoints = await db.getSetting('saved_openai_endpoints');
      expect(updatedRawEndpoints, isNot(contains('new-office-secret')));

      // Deleting the endpoint also deletes its secret
      await notifier.deleteEndpointProfile(saved.id);
      expect(await secrets.read(SecureSecretService.endpointApiKey(saved.id)), isNull);
    });
  });

  group('SyncService default path resolution', () {
    test('effectiveSyncPath resolves dynamically to a Journal-Log directory', () {
      final path = SyncService.instance.effectiveSyncPath;
      expect(path.isNotEmpty, isTrue);
      expect(path.endsWith('Journal-Log'), isTrue);
    });
  });
}
