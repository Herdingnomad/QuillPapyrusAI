import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:quill_papyrus_ai/models/ai_model_config.dart';
import 'package:quill_papyrus_ai/models/app_theme_data.dart';
import 'package:quill_papyrus_ai/models/chat.dart';
import 'package:quill_papyrus_ai/models/document_template.dart';
import 'package:quill_papyrus_ai/models/pacing_quota.dart';
import 'package:quill_papyrus_ai/services/database_service.dart';

/// Controls which data categories are included in a backup or restore operation.
///
/// Server API keys stored in platform secure storage (`SecureSecretService`) are
/// strictly excluded from backups and restores (ADR-0003).
class BackupOptions {
  final bool includeSettings;
  final bool includeAiChats;
  final bool includeCustomThemes;
  final bool includeTemplates;
  final bool includePacing;

  const BackupOptions({
    this.includeSettings = true,
    this.includeAiChats = true,
    this.includeCustomThemes = true,
    this.includeTemplates = true,
    this.includePacing = true,
  });

  bool get hasAnySelected =>
      includeSettings ||
      includeAiChats ||
      includeCustomThemes ||
      includeTemplates ||
      includePacing;

  BackupOptions copyWith({
    bool? includeSettings,
    bool? includeAiChats,
    bool? includeCustomThemes,
    bool? includeTemplates,
    bool? includePacing,
  }) {
    return BackupOptions(
      includeSettings: includeSettings ?? this.includeSettings,
      includeAiChats: includeAiChats ?? this.includeAiChats,
      includeCustomThemes: includeCustomThemes ?? this.includeCustomThemes,
      includeTemplates: includeTemplates ?? this.includeTemplates,
      includePacing: includePacing ?? this.includePacing,
    );
  }
}

/// How restored items interact with existing local data.
enum BackupRestoreMode {
  /// Keeps existing local chats, themes, templates, and pacing sessions while
  /// adding or updating matching IDs/keys from the backup.
  merge,

  /// Clears selected categories before restoring the backup contents.
  replace,
}

/// Counts of items stored in the local database or contained inside a backup file.
class BackupSummary {
  final int settingsCount;
  final int chatCount;
  final int messageCount;
  final int customThemeCount;
  final int templateCount;
  final int manuscriptTargetCount;
  final int writingSessionCount;

  const BackupSummary({
    this.settingsCount = 0,
    this.chatCount = 0,
    this.messageCount = 0,
    this.customThemeCount = 0,
    this.templateCount = 0,
    this.manuscriptTargetCount = 0,
    this.writingSessionCount = 0,
  });

  int get pacingCount => manuscriptTargetCount + writingSessionCount;

  bool get isEmpty =>
      settingsCount == 0 &&
      chatCount == 0 &&
      messageCount == 0 &&
      customThemeCount == 0 &&
      templateCount == 0 &&
      pacingCount == 0;
}

/// A portable, schema-versioned backup of Quill & Papyrus AI settings and data.
class AppBackupBundle {
  static const int currentSchemaVersion = 1;
  static const String bundleType = 'quill_papyrus_backup';

  final int schemaVersion;
  final String appName;
  final DateTime exportedAt;
  final String platform;

  final Map<String, String>? settings;
  final List<Chat>? chats;
  final List<ChatMessage>? messages;
  final List<AppThemeData>? customThemes;
  final List<DocumentTemplate>? templates;
  final List<ManuscriptTarget>? manuscriptTargets;
  final List<WritingSession>? writingSessions;

  const AppBackupBundle({
    this.schemaVersion = currentSchemaVersion,
    this.appName = 'Quill & Papyrus AI',
    required this.exportedAt,
    required this.platform,
    this.settings,
    this.chats,
    this.messages,
    this.customThemes,
    this.templates,
    this.manuscriptTargets,
    this.writingSessions,
  });

  bool get hasSettings => settings != null;
  bool get hasAiChats => chats != null;
  bool get hasCustomThemes => customThemes != null;
  bool get hasTemplates => templates != null;
  bool get hasPacing => manuscriptTargets != null || writingSessions != null;

  BackupSummary get summary => BackupSummary(
        settingsCount: settings?.length ?? 0,
        chatCount: chats?.length ?? 0,
        messageCount: messages?.length ?? 0,
        customThemeCount: customThemes?.length ?? 0,
        templateCount: templates?.length ?? 0,
        manuscriptTargetCount: manuscriptTargets?.length ?? 0,
        writingSessionCount: writingSessions?.length ?? 0,
      );

  Map<String, dynamic> toJsonMap() {
    final map = <String, dynamic>{
      'type': bundleType,
      'schemaVersion': schemaVersion,
      'appName': appName,
      'exportedAt': exportedAt.toUtc().toIso8601String(),
      'platform': platform,
      'excludesApiKeys': true,
    };

    if (settings != null) {
      map['settings'] = BackupService.sanitizeSettings(settings!);
    }

    if (chats != null) {
      final messagesByChat = <String, List<ChatMessage>>{};
      for (final msg in (messages ?? const <ChatMessage>[])) {
        messagesByChat.putIfAbsent(msg.chatId, () => <ChatMessage>[]).add(msg);
      }
      map['chats'] = chats!.map((chat) {
        final chatMessages = messagesByChat[chat.id] ?? const <ChatMessage>[];
        return <String, dynamic>{
          'id': chat.id,
          'title': chat.title,
          'created_at': chat.createdAt.millisecondsSinceEpoch,
          'updated_at': chat.updatedAt.millisecondsSinceEpoch,
          'linked_doc_uri': chat.linkedDocUri,
          'messages': chatMessages
              .map((m) => <String, dynamic>{
                    'id': m.id,
                    'chat_id': m.chatId,
                    'sender': m.sender.name,
                    'content': m.content,
                    'timestamp': m.timestamp.millisecondsSinceEpoch,
                  })
              .toList(),
        };
      }).toList();
    }

    if (customThemes != null) {
      map['customThemes'] = customThemes!.map((t) => t.toMap()).toList();
    }

    if (templates != null) {
      map['templates'] = templates!.map((t) => t.toMap()).toList();
    }

    if (manuscriptTargets != null || writingSessions != null) {
      map['pacing'] = <String, dynamic>{
        'manuscriptTargets': (manuscriptTargets ?? const <ManuscriptTarget>[])
            .map((t) => t.toMap())
            .toList(),
        'writingSessions': (writingSessions ?? const <WritingSession>[])
            .map((s) => s.toMap())
            .toList(),
      };
    }

    return map;
  }

  String toJsonString({bool pretty = true}) {
    final map = toJsonMap();
    if (pretty) {
      return const JsonEncoder.withIndent('  ').convert(map);
    }
    return jsonEncode(map);
  }

  factory AppBackupBundle.fromJsonString(String rawJson) {
    final dynamic decoded;
    try {
      decoded = jsonDecode(rawJson);
    } catch (e) {
      throw FormatException('Backup file is not valid JSON: $e');
    }

    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Backup root must be a JSON object.');
    }

    final type = decoded['type'];
    if (type != null && type != bundleType) {
      throw FormatException('Unrecognized backup file type "$type".');
    }

    final rawVersion = decoded['schemaVersion'];
    if (rawVersion is! int || rawVersion < 1) {
      throw const FormatException('Backup file is missing a valid schemaVersion.');
    }
    if (rawVersion > currentSchemaVersion) {
      throw FormatException(
        'Backup schema version $rawVersion is newer than supported version $currentSchemaVersion. '
        'Please update Quill & Papyrus AI before restoring this file.',
      );
    }

    final hasKnownSection = decoded.containsKey('settings') ||
        decoded.containsKey('chats') ||
        decoded.containsKey('customThemes') ||
        decoded.containsKey('templates') ||
        decoded.containsKey('pacing');
    if (!hasKnownSection) {
      throw const FormatException(
        'Backup file does not contain any recognizable settings, chats, themes, templates, or pacing sections.',
      );
    }

    DateTime exportedAt = DateTime.now().toUtc();
    final rawExportedAt = decoded['exportedAt'];
    if (rawExportedAt is String) {
      exportedAt = DateTime.tryParse(rawExportedAt)?.toUtc() ?? exportedAt;
    }

    // Settings (always sanitized — API keys strictly excluded)
    Map<String, String>? settings;
    if (decoded.containsKey('settings') && decoded['settings'] is Map) {
      final rawMap = decoded['settings'] as Map;
      final parsed = <String, String>{};
      for (final entry in rawMap.entries) {
        final key = entry.key?.toString();
        final value = entry.value?.toString();
        if (key != null && value != null) {
          parsed[key] = value;
        }
      }
      settings = BackupService.sanitizeSettings(parsed);
    }

    // Chats & nested Messages
    List<Chat>? chats;
    List<ChatMessage>? messages;
    if (decoded.containsKey('chats') && decoded['chats'] is List) {
      chats = <Chat>[];
      messages = <ChatMessage>[];
      for (final rawChat in (decoded['chats'] as List)) {
        if (rawChat is! Map) continue;
        final chatMap = Map<String, dynamic>.from(rawChat);
        final id = chatMap['id']?.toString() ?? '';
        if (id.isEmpty) continue;
        final title = chatMap['title']?.toString() ?? 'Restored Conversation';
        final createdMs = _asInt(chatMap['created_at']) ??
            DateTime.now().millisecondsSinceEpoch;
        final updatedMs = _asInt(chatMap['updated_at']) ?? createdMs;
        final linkedDocUri = chatMap['linked_doc_uri']?.toString();

        chats.add(Chat(
          id: id,
          title: title,
          createdAt: DateTime.fromMillisecondsSinceEpoch(createdMs),
          updatedAt: DateTime.fromMillisecondsSinceEpoch(updatedMs),
          linkedDocUri: linkedDocUri,
        ));

        final rawMessages = chatMap['messages'];
        if (rawMessages is List) {
          for (final rawMsg in rawMessages) {
            if (rawMsg is! Map) continue;
            final msgMap = Map<String, dynamic>.from(rawMsg);
            final msgId = msgMap['id']?.toString() ?? '';
            if (msgId.isEmpty) continue;
            final senderStr = msgMap['sender']?.toString() ?? 'user';
            final sender = MessageSender.values.firstWhere(
              (s) => s.name == senderStr,
              orElse: () => MessageSender.user,
            );
            final content = msgMap['content']?.toString() ?? '';
            final tsMs = _asInt(msgMap['timestamp']) ?? updatedMs;
            messages.add(ChatMessage(
              id: msgId,
              chatId: id,
              sender: sender,
              content: content,
              timestamp: DateTime.fromMillisecondsSinceEpoch(tsMs),
            ));
          }
        }
      }
    }

    // Custom Themes
    List<AppThemeData>? customThemes;
    if (decoded.containsKey('customThemes') && decoded['customThemes'] is List) {
      customThemes = <AppThemeData>[];
      for (final rawTheme in (decoded['customThemes'] as List)) {
        if (rawTheme is! Map) continue;
        try {
          customThemes.add(
            AppThemeData.fromMap(Map<String, dynamic>.from(rawTheme))
                .copyWith(isCustom: true),
          );
        } catch (_) {}
      }
    }

    // Document Templates
    List<DocumentTemplate>? templates;
    if (decoded.containsKey('templates') && decoded['templates'] is List) {
      templates = <DocumentTemplate>[];
      for (final rawTmpl in (decoded['templates'] as List)) {
        if (rawTmpl is! Map) continue;
        try {
          templates.add(
            DocumentTemplate.fromMap(Map<String, dynamic>.from(rawTmpl)),
          );
        } catch (_) {}
      }
    }

    // Pacing Goals & Writing Sessions
    List<ManuscriptTarget>? manuscriptTargets;
    List<WritingSession>? writingSessions;
    if (decoded.containsKey('pacing') && decoded['pacing'] is Map) {
      final pacingMap = Map<String, dynamic>.from(decoded['pacing'] as Map);
      manuscriptTargets = <ManuscriptTarget>[];
      writingSessions = <WritingSession>[];

      final rawTargets = pacingMap['manuscriptTargets'];
      if (rawTargets is List) {
        for (final rawTarget in rawTargets) {
          if (rawTarget is! Map) continue;
          try {
            manuscriptTargets.add(
              ManuscriptTarget.fromMap(Map<String, dynamic>.from(rawTarget)),
            );
          } catch (_) {}
        }
      }

      final rawSessions = pacingMap['writingSessions'];
      if (rawSessions is List) {
        for (final rawSession in rawSessions) {
          if (rawSession is! Map) continue;
          try {
            writingSessions.add(
              WritingSession.fromMap(Map<String, dynamic>.from(rawSession)),
            );
          } catch (_) {}
        }
      }
    }

    return AppBackupBundle(
      schemaVersion: rawVersion,
      appName: decoded['appName']?.toString() ?? 'Quill & Papyrus AI',
      exportedAt: exportedAt,
      platform: decoded['platform']?.toString() ?? 'unknown',
      settings: settings,
      chats: chats,
      messages: messages,
      customThemes: customThemes,
      templates: templates,
      manuscriptTargets: manuscriptTargets,
      writingSessions: writingSessions,
    );
  }

  static int? _asInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }
}

/// Result returned after exporting a backup JSON file to disk.
class BackupExportResult {
  final String filePath;
  final BackupSummary summary;
  final int byteLength;

  const BackupExportResult({
    required this.filePath,
    required this.summary,
    required this.byteLength,
  });
}

/// Result returned after restoring a backup bundle into SQLite.
class BackupRestoreResult {
  final int settingsRestored;
  final int chatsRestored;
  final int messagesRestored;
  final int customThemesRestored;
  final int templatesRestored;
  final int manuscriptTargetsRestored;
  final int writingSessionsRestored;
  final List<String> skippedLocalPaths;

  const BackupRestoreResult({
    this.settingsRestored = 0,
    this.chatsRestored = 0,
    this.messagesRestored = 0,
    this.customThemesRestored = 0,
    this.templatesRestored = 0,
    this.manuscriptTargetsRestored = 0,
    this.writingSessionsRestored = 0,
    this.skippedLocalPaths = const [],
  });

  int get totalItemsRestored =>
      settingsRestored +
      chatsRestored +
      messagesRestored +
      customThemesRestored +
      templatesRestored +
      manuscriptTargetsRestored +
      writingSessionsRestored;
}

/// Metadata for a backup file discovered inside `<workspace>/.quill/backups/`.
class DiscoveredBackupFile {
  final String filePath;
  final String fileName;
  final DateTime modifiedAt;
  final int sizeBytes;

  const DiscoveredBackupFile({
    required this.filePath,
    required this.fileName,
    required this.modifiedAt,
    required this.sizeBytes,
  });
}

/// Exports and restores Quill & Papyrus AI app settings, AI chats, custom themes,
/// templates, and pacing data using portable JSON backup files.
///
/// Server API keys are strictly excluded from every backup and restore operation.
class BackupService {
  static final BackupService instance = BackupService();

  /// Local filesystem path keys that are device-specific and should only be
  /// restored if the path exists on the target device.
  static const Set<String> deviceLocalPathSettingKeys = {
    'default_model_path',
    'last_opened_workspace_uri',
    'sync_folder_path',
  };

  /// Settings keys that must never be exported or imported (API keys / secrets).
  static const Set<String> blockedSecretSettingKeys = {
    'lm_studio_api_key',
  };

  final DatabaseService _db;

  BackupService({DatabaseService? databaseService})
      : _db = databaseService ?? DatabaseService.instance;

  /// Strips API keys and secret fields from an `app_settings` map.
  static Map<String, String> sanitizeSettings(Map<String, String> rawSettings) {
    final cleaned = <String, String>{};
    for (final entry in rawSettings.entries) {
      final key = entry.key;
      final lower = key.toLowerCase();
      if (blockedSecretSettingKeys.contains(lower) ||
          lower.contains('api_key') ||
          lower.contains('apikey') ||
          lower.contains('secret') ||
          lower.contains('token')) {
        continue;
      }

      if (key == 'saved_openai_endpoints') {
        final profiles = SavedEndpointProfile.decodeList(entry.value);
        final stripped = profiles.map((p) => p.copyWith(apiKey: '')).toList();
        cleaned[key] = SavedEndpointProfile.encodeList(stripped);
      } else {
        cleaned[key] = entry.value;
      }
    }
    return cleaned;
  }

  /// Generates a timestamped filename like `quill_papyrus_backup_20261230_171500.json`.
  static String suggestedBackupFileName([DateTime? now]) {
    final dt = now ?? DateTime.now();
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    final ss = dt.second.toString().padLeft(2, '0');
    return 'quill_papyrus_backup_$y$m${d}_$hh$mm$ss.json';
  }

  /// Returns `<workspaceRoot>/.quill/backups`.
  static String vaultBackupDirectory(String workspaceRoot) =>
      p.join(workspaceRoot, '.quill', 'backups');

  /// Queries live counts of all backupable local data for UI preview.
  Future<BackupSummary> getLocalDataSummary() async {
    final settings = sanitizeSettings(await _db.getAllSettings());
    final chats = await _db.getChats();
    final messages = await _db.getAllMessages();
    final customThemes = await _db.getCustomThemes();
    final templates = await _db.getTemplates();
    final targets = await _db.getAllManuscriptTargets();
    final sessions = await _db.getAllWritingSessions();

    return BackupSummary(
      settingsCount: settings.length,
      chatCount: chats.length,
      messageCount: messages.length,
      customThemeCount: customThemes.length,
      templateCount: templates.length,
      manuscriptTargetCount: targets.length,
      writingSessionCount: sessions.length,
    );
  }

  /// Builds an in-memory [AppBackupBundle] from local SQLite tables according to [options].
  Future<AppBackupBundle> createBundle(
    BackupOptions options, {
    DateTime? exportedAt,
    String? platform,
  }) async {
    Map<String, String>? settings;
    List<Chat>? chats;
    List<ChatMessage>? messages;
    List<AppThemeData>? customThemes;
    List<DocumentTemplate>? templates;
    List<ManuscriptTarget>? targets;
    List<WritingSession>? sessions;

    if (options.includeSettings) {
      settings = sanitizeSettings(await _db.getAllSettings());
    }
    if (options.includeAiChats) {
      chats = await _db.getChats();
      messages = await _db.getAllMessages();
    }
    if (options.includeCustomThemes) {
      customThemes = await _db.getCustomThemes();
    }
    if (options.includeTemplates) {
      templates = await _db.getTemplates();
    }
    if (options.includePacing) {
      targets = await _db.getAllManuscriptTargets();
      sessions = await _db.getAllWritingSessions();
    }

    return AppBackupBundle(
      exportedAt: (exportedAt ?? DateTime.now()).toUtc(),
      platform: platform ?? Platform.operatingSystem,
      settings: settings,
      chats: chats,
      messages: messages,
      customThemes: customThemes,
      templates: templates,
      manuscriptTargets: targets,
      writingSessions: sessions,
    );
  }

  /// Writes a portable JSON backup atomically into [directoryPath].
  Future<BackupExportResult> exportToDirectory(
    String directoryPath,
    BackupOptions options, {
    String? fileName,
  }) async {
    final dir = Directory(directoryPath);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }

    final bundle = await createBundle(options);
    final jsonText = bundle.toJsonString(pretty: true);
    final bytes = utf8.encode(jsonText);

    final resolvedName = (fileName != null && fileName.trim().isNotEmpty)
        ? (fileName.trim().endsWith('.json')
            ? fileName.trim()
            : '${fileName.trim()}.json')
        : suggestedBackupFileName();
    final targetPath = p.join(directoryPath, resolvedName);
    final tmpPath = '$targetPath.tmp';

    final tmpFile = File(tmpPath);
    await tmpFile.writeAsBytes(bytes, flush: true);
    try {
      await tmpFile.rename(targetPath);
    } catch (_) {
      await File(targetPath).writeAsBytes(bytes, flush: true);
      if (await tmpFile.exists()) {
        await tmpFile.delete();
      }
    }

    return BackupExportResult(
      filePath: targetPath,
      summary: bundle.summary,
      byteLength: bytes.length,
    );
  }

  /// Lists existing `.json` backup files inside `<workspaceRoot>/.quill/backups/`
  /// sorted newest-first.
  Future<List<DiscoveredBackupFile>> listVaultBackups(
    String? workspaceRoot,
  ) async {
    if (workspaceRoot == null || workspaceRoot.trim().isEmpty) {
      return const [];
    }
    final dir = Directory(vaultBackupDirectory(workspaceRoot));
    if (!await dir.exists()) {
      return const [];
    }

    final results = <DiscoveredBackupFile>[];
    try {
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        if (!entity.path.toLowerCase().endsWith('.json')) continue;
        try {
          final stat = await entity.stat();
          results.add(DiscoveredBackupFile(
            filePath: entity.path,
            fileName: p.basename(entity.path),
            modifiedAt: stat.modified,
            sizeBytes: stat.size,
          ));
        } catch (_) {}
      }
    } catch (_) {}

    results.sort((a, b) => b.modifiedAt.compareTo(a.modifiedAt));
    return results;
  }

  /// Reads, parses, and validates a backup `.json` file from disk.
  Future<AppBackupBundle> inspectBackupFile(String filePath) async {
    final file = File(filePath);
    if (!await file.exists()) {
      throw FileSystemException('Backup file not found', filePath);
    }
    final raw = await file.readAsString(encoding: utf8);
    return AppBackupBundle.fromJsonString(raw);
  }

  /// Restores selected sections of [bundle] into local SQLite.
  ///
  /// Device-local path keys (`default_model_path`, `last_opened_workspace_uri`,
  /// `sync_folder_path`) are only applied when [pathExists] confirms the path
  /// exists on the current device; otherwise they are skipped and reported in
  /// [BackupRestoreResult.skippedLocalPaths].
  Future<BackupRestoreResult> restoreBundle(
    AppBackupBundle bundle,
    BackupOptions options, {
    BackupRestoreMode mode = BackupRestoreMode.merge,
    bool Function(String path)? pathExists,
  }) async {
    final checkExists = pathExists ?? _defaultPathExists;

    int settingsRestored = 0;
    int chatsRestored = 0;
    int messagesRestored = 0;
    int customThemesRestored = 0;
    int templatesRestored = 0;
    int targetsRestored = 0;
    int sessionsRestored = 0;
    final skippedLocalPaths = <String>[];

    // 1. App Settings (strictly sanitized, cross-device path safe)
    if (options.includeSettings && bundle.settings != null) {
      final sanitized = sanitizeSettings(bundle.settings!);

      // Preserve existing valid device-local paths if replace mode is chosen
      // and the backup's path doesn't exist on this device.
      final preservedLocalPaths = <String, String>{};
      if (mode == BackupRestoreMode.replace) {
        final existing = await _db.getAllSettings();
        for (final key in deviceLocalPathSettingKeys) {
          final currentVal = existing[key];
          if (currentVal != null && currentVal.isNotEmpty) {
            preservedLocalPaths[key] = currentVal;
          }
        }
        await _db.clearAllSettings();
      }

      for (final entry in sanitized.entries) {
        final key = entry.key;
        final value = entry.value;

        if (deviceLocalPathSettingKeys.contains(key)) {
          if (value.trim().isEmpty) {
            if (mode == BackupRestoreMode.replace &&
                preservedLocalPaths.containsKey(key)) {
              await _db.setSetting(key, preservedLocalPaths[key]!);
            }
            continue;
          }
          if (!checkExists(value)) {
            skippedLocalPaths.add('$key: $value');
            if (mode == BackupRestoreMode.replace &&
                preservedLocalPaths.containsKey(key)) {
              await _db.setSetting(key, preservedLocalPaths[key]!);
            }
            continue;
          }
        }

        await _db.setSetting(key, value);
        settingsRestored++;
      }

      // If replace mode cleared a device-local key not present in the backup at all,
      // keep the current device's path intact.
      if (mode == BackupRestoreMode.replace) {
        for (final entry in preservedLocalPaths.entries) {
          if (!sanitized.containsKey(entry.key)) {
            await _db.setSetting(entry.key, entry.value);
          }
        }
      }
    }

    // 2. AI Chats & Messages
    if (options.includeAiChats && bundle.chats != null) {
      if (mode == BackupRestoreMode.replace) {
        await _db.clearChatsAndMessages();
      }
      final chatIds = <String>{};
      for (final chat in bundle.chats!) {
        await _db.insertChat(chat);
        chatIds.add(chat.id);
        chatsRestored++;
      }
      for (final msg in (bundle.messages ?? const <ChatMessage>[])) {
        if (!chatIds.contains(msg.chatId)) continue;
        await _db.insertMessage(msg);
        messagesRestored++;
      }
    }

    // 3. Custom Themes
    if (options.includeCustomThemes && bundle.customThemes != null) {
      if (mode == BackupRestoreMode.replace) {
        await _db.clearCustomThemes();
      }
      for (final theme in bundle.customThemes!) {
        await _db.upsertCustomTheme(theme.copyWith(isCustom: true));
        customThemesRestored++;
      }
    }

    // 4. Document Templates
    if (options.includeTemplates && bundle.templates != null) {
      if (mode == BackupRestoreMode.replace) {
        await _db.clearCustomTemplates();
      }
      for (final template in bundle.templates!) {
        await _db.upsertTemplate(template);
        templatesRestored++;
      }
    }

    // 5. Pacing Goals & Writing Sessions
    if (options.includePacing && bundle.hasPacing) {
      if (mode == BackupRestoreMode.replace) {
        await _db.clearPacingData();
      }
      for (final target in (bundle.manuscriptTargets ?? const <ManuscriptTarget>[])) {
        await _db.saveManuscriptTarget(target);
        targetsRestored++;
      }
      for (final session in (bundle.writingSessions ?? const <WritingSession>[])) {
        await _db.upsertWritingSession(session);
        sessionsRestored++;
      }
    }

    return BackupRestoreResult(
      settingsRestored: settingsRestored,
      chatsRestored: chatsRestored,
      messagesRestored: messagesRestored,
      customThemesRestored: customThemesRestored,
      templatesRestored: templatesRestored,
      manuscriptTargetsRestored: targetsRestored,
      writingSessionsRestored: sessionsRestored,
      skippedLocalPaths: skippedLocalPaths,
    );
  }

  static bool _defaultPathExists(String path) {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return false;
    try {
      return File(trimmed).existsSync() || Directory(trimmed).existsSync();
    } catch (_) {
      return false;
    }
  }
}
