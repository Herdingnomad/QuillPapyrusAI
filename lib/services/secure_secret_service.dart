import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Stores sensitive user credentials (such as optional LAN/Tailscale OpenAI-compatible
/// Bearer API keys) in platform secure storage (Android Keystore, Windows DPAPI,
/// Linux libsecret) instead of plaintext SQLite `app_settings`.
///
/// Automatically uses an isolated in-memory store under `flutter test` and falls back
/// gracefully if a desktop environment lacks an active secret service daemon.
class SecureSecretService {
  static const String lmStudioApiKey = 'lm_studio_api_key';

  static String endpointApiKey(String profileId) =>
      'openai_endpoint_api_key_$profileId';

  static final SecureSecretService instance = SecureSecretService._();

  final FlutterSecureStorage? _storage;
  final Map<String, String> _memoryStore;
  final bool _memoryOnly;

  SecureSecretService._()
      : _memoryOnly = Platform.environment.containsKey('FLUTTER_TEST'),
        _memoryStore = <String, String>{},
        _storage = Platform.environment.containsKey('FLUTTER_TEST')
            ? null
            : const FlutterSecureStorage(
                aOptions: AndroidOptions(),
                wOptions: WindowsOptions(),
                lOptions: LinuxOptions(),
              );

  /// Creates an isolated in-memory secret store for unit tests.
  @visibleForTesting
  SecureSecretService.inMemory([Map<String, String>? initialValues])
      : _storage = null,
        _memoryOnly = true,
        _memoryStore = Map<String, String>.from(initialValues ?? const {});

  Future<String?> read(String key) async {
    if (_memoryOnly || _storage == null) {
      return _memoryStore[key];
    }
    try {
      final value = await _storage.read(key: key);
      if (value != null) {
        _memoryStore[key] = value;
      }
      return value;
    } on MissingPluginException {
      return _memoryStore[key];
    } on PlatformException {
      return _memoryStore[key];
    } catch (_) {
      return _memoryStore[key];
    }
  }

  Future<void> write(String key, String value) async {
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      await delete(key);
      return;
    }
    _memoryStore[key] = trimmed;
    if (_memoryOnly || _storage == null) {
      return;
    }
    try {
      await _storage.write(key: key, value: trimmed);
    } on MissingPluginException {
      // Keep in-memory copy for non-plugin environments.
    } on PlatformException {
      // Keep in-memory copy if OS keyring is unavailable.
    } catch (_) {}
  }

  Future<void> delete(String key) async {
    _memoryStore.remove(key);
    if (_memoryOnly || _storage == null) {
      return;
    }
    try {
      await _storage.delete(key: key);
    } on MissingPluginException {
      // No-op in non-plugin environments.
    } on PlatformException {
      // No-op if OS keyring is unavailable.
    } catch (_) {}
  }

  @visibleForTesting
  void clearMemory() {
    _memoryStore.clear();
  }
}
