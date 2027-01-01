import 'dart:async';
import 'dart:convert';
import 'package:path/path.dart';
import 'package:path_provider/path_provider.dart';
import 'package:quill_papyrus_ai/models/app_theme_data.dart';
import 'package:quill_papyrus_ai/models/chat.dart';
import 'package:quill_papyrus_ai/models/document_template.dart';
import 'package:quill_papyrus_ai/models/pacing_quota.dart';
import 'package:quill_papyrus_ai/models/scene_snapshot.dart';
import 'package:quill_papyrus_ai/models/sync_models.dart';
import 'package:quill_papyrus_ai/services/diff_service.dart';
import 'package:sqflite/sqflite.dart';

class DatabaseService {
  DatabaseService._();
  static final DatabaseService instance = DatabaseService._();

  Database? _database;
  Future<Database>? _initFuture;
  Zone? _initZone;
  Future<void> _writingActivityQueue = Future<void>.value();

  Future<Database> get database {
    if (_database != null) return Future<Database>.value(_database!);
    if (_initFuture != null && identical(_initZone, Zone.current)) {
      return _initFuture!;
    }
    _initZone = Zone.current;
    return _initFuture = _openDatabaseSafely();
  }

  Future<Database> _openDatabaseSafely() async {
    try {
      final db = await _initDatabase();
      _database = db;
      return db;
    } catch (_) {
      if (identical(_initZone, Zone.current)) {
        _initFuture = null;
        _initZone = null;
      }
      rethrow;
    }
  }

  Future<Database> _initDatabase() async {
    try {
      final documentsDirectory = await getApplicationDocumentsDirectory();
      final path = join(documentsDirectory.path, 'quill_papyrus.db');

      final db = await openDatabase(
        path,
        version: 3,
        onConfigure: (db) async {
          await db.execute('PRAGMA foreign_keys = ON');
        },
        onCreate: _onCreate,
        onUpgrade: _onUpgrade,
      );
      await _ensureAllTablesExist(db);
      return db;
    } catch (e) {
      // In-memory fallback if disk DB fails
      final db = await openDatabase(
        inMemoryDatabasePath,
        version: 3,
        onConfigure: (db) async {
          await db.execute('PRAGMA foreign_keys = ON');
        },
        onCreate: _onCreate,
        onUpgrade: _onUpgrade,
      );
      await _ensureAllTablesExist(db);
      return db;
    }
  }

  Future<void> _onCreate(Database db, int version) async {
    await _ensureAllTablesExist(db);
  }

  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 3) {
      try {
        await db.execute('DROP TABLE IF EXISTS workspace_index');
      } catch (_) {}
    }
    await _ensureAllTablesExist(db);
  }

  Future<void> _ensureAllTablesExist(Database db) async {
    try {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS chats (
          id TEXT PRIMARY KEY,
          title TEXT NOT NULL,
          created_at INTEGER NOT NULL,
          updated_at INTEGER NOT NULL,
          linked_doc_uri TEXT
        )
      ''');

      await db.execute('''
        CREATE TABLE IF NOT EXISTS messages (
          id TEXT PRIMARY KEY,
          chat_id TEXT NOT NULL,
          sender TEXT CHECK (sender IN ('user', 'assistant', 'system')),
          content TEXT NOT NULL,
          timestamp INTEGER NOT NULL,
          FOREIGN KEY (chat_id) REFERENCES chats (id) ON DELETE CASCADE
        )
      ''');

      // Ensure workspace_index includes the topics column (recreate derived FTS cache if outdated)
      try {
        final cols = await db.rawQuery('PRAGMA table_info(workspace_index)');
        if (cols.isNotEmpty && !cols.any((c) => c['name'] == 'topics')) {
          await db.execute('DROP TABLE IF EXISTS workspace_index');
        }
      } catch (_) {}

      try {
        await db.execute('''
          CREATE VIRTUAL TABLE IF NOT EXISTS workspace_index USING fts5(
            file_uri UNINDEXED,
            file_name,
            parent_folder,
            heading_context,
            content,
            tags,
            topics
          )
        ''');
      } catch (_) {
        await db.execute('''
          CREATE TABLE IF NOT EXISTS workspace_index (
            file_uri TEXT,
            file_name TEXT,
            parent_folder TEXT,
            heading_context TEXT,
            content TEXT,
            tags TEXT,
            topics TEXT
          )
        ''');
      }

      await db.execute('''
        CREATE TABLE IF NOT EXISTS custom_themes (
          id TEXT PRIMARY KEY,
          name TEXT NOT NULL,
          is_dark INTEGER NOT NULL,
          colors_json TEXT NOT NULL,
          created_at INTEGER NOT NULL,
          updated_at INTEGER NOT NULL
        )
      ''');

      await db.execute('''
        CREATE TABLE IF NOT EXISTS templates (
          id TEXT PRIMARY KEY,
          title TEXT NOT NULL,
          description TEXT NOT NULL,
          category TEXT NOT NULL,
          icon TEXT NOT NULL,
          content TEXT NOT NULL,
          is_builtin INTEGER NOT NULL,
          created_at INTEGER NOT NULL,
          updated_at INTEGER NOT NULL
        )
      ''');

      await db.execute('''
        CREATE TABLE IF NOT EXISTS app_settings (
          key TEXT PRIMARY KEY,
          value TEXT NOT NULL
        )
      ''');

      await db.execute('''
        CREATE TABLE IF NOT EXISTS scene_snapshots (
          id TEXT PRIMARY KEY,
          file_uri TEXT NOT NULL,
          title TEXT NOT NULL,
          content TEXT NOT NULL,
          word_count INTEGER NOT NULL,
          timestamp INTEGER NOT NULL,
          note TEXT
        )
      ''');
      await db.execute('CREATE INDEX IF NOT EXISTS idx_snapshots_uri ON scene_snapshots(file_uri)');

      await db.execute('''
        CREATE TABLE IF NOT EXISTS sync_manifest (
          relative_path TEXT PRIMARY KEY,
          sha256_hash TEXT NOT NULL,
          last_modified INTEGER NOT NULL,
          file_size INTEGER NOT NULL,
          sync_timestamp INTEGER NOT NULL
        )
      ''');

      await db.execute('''
        CREATE TABLE IF NOT EXISTS manuscript_targets (
          id TEXT PRIMARY KEY,
          target_manuscript_words INTEGER NOT NULL DEFAULT 80000,
          target_daily_words INTEGER NOT NULL DEFAULT 1500,
          deadline TEXT,
          updated_at INTEGER NOT NULL
        )
      ''');

      await db.execute('''
        CREATE TABLE IF NOT EXISTS writing_sessions (
          id TEXT PRIMARY KEY,
          date TEXT NOT NULL,
          words_written INTEGER NOT NULL,
          words_deleted INTEGER NOT NULL,
          net_words INTEGER NOT NULL,
          duration_seconds INTEGER NOT NULL,
          last_active INTEGER NOT NULL
        )
      ''');
      await db.execute('CREATE INDEX IF NOT EXISTS idx_writing_date ON writing_sessions(date)');

      await db.execute('''
        CREATE TABLE IF NOT EXISTS hot_exit_drafts (
          file_uri TEXT PRIMARY KEY,
          content TEXT NOT NULL,
          cursor_position INTEGER NOT NULL DEFAULT 0,
          updated_at INTEGER NOT NULL
        )
      ''');

      await db.execute('''
        CREATE TABLE IF NOT EXISTS scene_digests (
          file_uri TEXT PRIMARY KEY,
          parent_folder TEXT NOT NULL,
          file_name TEXT NOT NULL,
          content_hash TEXT NOT NULL,
          digest TEXT NOT NULL,
          updated_at INTEGER NOT NULL
        )
      ''');
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_scene_digests_folder ON scene_digests(parent_folder)',
      );

      // Seed default templates if empty
      final countResult = await db.rawQuery('SELECT COUNT(*) as count FROM templates');
      final count = Sqflite.firstIntValue(countResult) ?? 0;
      if (count == 0) {
        for (final tmpl in DocumentTemplate.defaultTemplates) {
          await db.insert('templates', tmpl.toMap(), conflictAlgorithm: ConflictAlgorithm.ignore);
        }
      }

      // Repair any stuck messages from previous token stripping bugs
      try {
        await db.execute('''
          UPDATE messages
          SET content = REPLACE(content, 'Iamfunctioningwell.HowmayIassistyou', 'I am functioning well. How may I assist you?')
          WHERE content LIKE '%Iamfunctioningwell%';
        ''');
        await db.execute('''
          UPDATE messages
          SET content = REPLACE(content, 'Hello!HowcanIhelpyoutoday?<<', 'Hello! How can I help you today?')
          WHERE content LIKE '%Hello!HowcanIhelpyoutoday?<<%';
        ''');
        await db.execute('''
          UPDATE messages
          SET content = REPLACE(content, 'Hello!HowcanIhelpyoutoday?', 'Hello! How can I help you today?')
          WHERE content LIKE '%Hello!HowcanIhelpyoutoday?%';
        ''');
      } catch (_) {}
    } catch (_) {}
  }

  // Chats
  Future<void> insertChat(Chat chat) async {
    try {
      final db = await database;
      await db.insert(
        'chats',
        {
          'id': chat.id,
          'title': chat.title,
          'created_at': chat.createdAt.millisecondsSinceEpoch,
          'updated_at': chat.updatedAt.millisecondsSinceEpoch,
          'linked_doc_uri': chat.linkedDocUri,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } catch (_) {}
  }

  Future<List<Chat>> getChats() async {
    try {
      final db = await database;
      final List<Map<String, dynamic>> maps = await db.query('chats', orderBy: 'updated_at DESC');
      return List.generate(maps.length, (i) {
        return Chat(
          id: maps[i]['id'] as String,
          title: maps[i]['title'] as String,
          createdAt: DateTime.fromMillisecondsSinceEpoch(maps[i]['created_at'] as int),
          updatedAt: DateTime.fromMillisecondsSinceEpoch(maps[i]['updated_at'] as int),
          linkedDocUri: maps[i]['linked_doc_uri'] as String?,
        );
      });
    } catch (_) {
      return [];
    }
  }

  Future<Chat?> getChatById(String id) async {
    try {
      final db = await database;
      final maps = await db.query('chats', where: 'id = ?', whereArgs: [id]);
      if (maps.isNotEmpty) {
        return Chat(
          id: maps.first['id'] as String,
          title: maps.first['title'] as String,
          createdAt: DateTime.fromMillisecondsSinceEpoch(maps.first['created_at'] as int),
          updatedAt: DateTime.fromMillisecondsSinceEpoch(maps.first['updated_at'] as int),
          linkedDocUri: maps.first['linked_doc_uri'] as String?,
        );
      }
    } catch (_) {}
    return null;
  }

  Future<void> updateChat(Chat chat) async {
    try {
      final db = await database;
      await db.update(
        'chats',
        {
          'title': chat.title,
          'updated_at': chat.updatedAt.millisecondsSinceEpoch,
          'linked_doc_uri': chat.linkedDocUri,
        },
        where: 'id = ?',
        whereArgs: [chat.id],
      );
    } catch (_) {}
  }

  Future<void> deleteChat(String id) async {
    try {
      final db = await database;
      await db.delete('chats', where: 'id = ?', whereArgs: [id]);
    } catch (_) {}
  }

  // Messages
  Future<void> insertMessage(ChatMessage message) async {
    try {
      final db = await database;
      await db.insert(
        'messages',
        {
          'id': message.id,
          'chat_id': message.chatId,
          'sender': message.sender.name,
          'content': message.content,
          'timestamp': message.timestamp.millisecondsSinceEpoch,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } catch (_) {}
  }

  Future<List<ChatMessage>> getMessages(String chatId) async {
    try {
      final db = await database;
      final maps = await db.query(
        'messages',
        where: 'chat_id = ?',
        whereArgs: [chatId],
        orderBy: 'timestamp ASC',
      );
      return List.generate(maps.length, (i) {
        final rawContent = maps[i]['content'] as String;
        final cleanContent = DiffService.repairMissingSpaces(
          DiffService.cleanSpecialTokens(rawContent),
        );
        return ChatMessage(
          id: maps[i]['id'] as String,
          chatId: maps[i]['chat_id'] as String,
          sender: MessageSender.values.firstWhere(
            (e) => e.name == maps[i]['sender'],
            orElse: () => MessageSender.user,
          ),
          content: cleanContent,
          timestamp: DateTime.fromMillisecondsSinceEpoch(maps[i]['timestamp'] as int),
        );
      });
    } catch (_) {
      return [];
    }
  }

  Future<void> deleteMessage(String id) async {
    try {
      final db = await database;
      await db.delete('messages', where: 'id = ?', whereArgs: [id]);
    } catch (_) {}
  }

  Future<List<ChatMessage>> getAllMessages() async {
    try {
      final db = await database;
      final maps = await db.query('messages', orderBy: 'timestamp ASC');
      return List.generate(maps.length, (i) {
        final rawContent = maps[i]['content'] as String;
        final cleanContent = DiffService.repairMissingSpaces(
          DiffService.cleanSpecialTokens(rawContent),
        );
        return ChatMessage(
          id: maps[i]['id'] as String,
          chatId: maps[i]['chat_id'] as String,
          sender: MessageSender.values.firstWhere(
            (e) => e.name == maps[i]['sender'],
            orElse: () => MessageSender.user,
          ),
          content: cleanContent,
          timestamp: DateTime.fromMillisecondsSinceEpoch(maps[i]['timestamp'] as int),
        );
      });
    } catch (_) {
      return [];
    }
  }

  Future<void> clearChatsAndMessages() async {
    try {
      final db = await database;
      await db.transaction((txn) async {
        await txn.delete('messages');
        await txn.delete('chats');
      });
    } catch (_) {}
  }

  // Workspace Index
  Future<void> upsertWorkspaceIndex({
    required String fileUri,
    required String fileName,
    required String parentFolder,
    required String headingContext,
    required String content,
    required String tags,
    String topics = '',
  }) async {
    try {
      final db = await database;
      await db.insert(
        'workspace_index',
        {
          'file_uri': fileUri,
          'file_name': fileName,
          'parent_folder': parentFolder,
          'heading_context': headingContext,
          'content': content,
          'tags': tags,
          'topics': topics,
        },
      );
    } catch (_) {}
  }

  Future<void> replaceFileInWorkspaceIndex(
    String fileUri,
    List<Map<String, Object?>> rows,
  ) async {
    try {
      final db = await database;
      await db.transaction((txn) async {
        await txn.delete('workspace_index', where: 'file_uri = ?', whereArgs: [fileUri]);
        for (final row in rows) {
          await txn.insert('workspace_index', row);
        }
      });
    } catch (_) {}
  }

  static String _escapeLike(String input) =>
      input.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_');

  Future<List<Map<String, dynamic>>> searchWorkspace(String query, {String? parentFolder}) async {
    try {
      final db = await database;
      final clean = query.trim();
      if (clean.isEmpty) return [];

      final escaped = _escapeLike(clean);
      String sql =
          "SELECT * FROM workspace_index WHERE (content LIKE ? ESCAPE '\\' OR heading_context LIKE ? ESCAPE '\\' OR file_name LIKE ? ESCAPE '\\' OR tags LIKE ? ESCAPE '\\' OR topics LIKE ? ESCAPE '\\')";
      List<dynamic> args = ['%$escaped%', '%$escaped%', '%$escaped%', '%$escaped%', '%$escaped%'];

      if (parentFolder != null &&
          parentFolder.isNotEmpty &&
          parentFolder.toLowerCase() != 'all' &&
          parentFolder.toLowerCase() != 'root') {
        final normFolder = parentFolder.replaceAll(r'\', '/');
        final escapedFolder = _escapeLike(normFolder);
        sql += " AND (REPLACE(parent_folder, '\\', '/') = ? OR REPLACE(parent_folder, '\\', '/') LIKE ? ESCAPE '\\')";
        args.add(normFolder);
        args.add('$escapedFolder/%');
      }

      return await db.rawQuery(sql, args);
    } catch (_) {
      return [];
    }
  }

  Future<void> clearWorkspaceIndex() async {
    try {
      final db = await database;
      await db.delete('workspace_index');
    } catch (_) {}
  }

  Future<void> deleteFromWorkspaceIndex(String fileUri) async {
    try {
      final db = await database;
      await db.delete('workspace_index', where: 'file_uri = ?', whereArgs: [fileUri]);
    } catch (_) {}
  }

  // Custom Themes CRUD
  Future<List<AppThemeData>> getCustomThemes() async {
    try {
      final db = await database;
      final maps = await db.query('custom_themes', orderBy: 'updated_at DESC');
      final list = <AppThemeData>[];
      for (final m in maps) {
        try {
          final colorsJson = m['colors_json'] as String;
          final colorsMap = (jsonDecode(colorsJson) as Map<String, dynamic>?) ?? {};
          list.add(AppThemeData.fromMap({
            'id': m['id'] as String,
            'name': m['name'] as String,
            'isDark': m['is_dark'] as int,
            'isCustom': 1,
            'colors': colorsMap,
          }));
        } catch (_) {}
      }
      return list;
    } catch (_) {
      return [];
    }
  }

  Future<void> upsertCustomTheme(AppThemeData theme) async {
    try {
      final db = await database;
      final colors = theme.toMap()['colors'];
      final now = DateTime.now().millisecondsSinceEpoch;
      await db.insert(
        'custom_themes',
        {
          'id': theme.id,
          'name': theme.name,
          'is_dark': theme.isDark ? 1 : 0,
          'colors_json': jsonEncode(colors),
          'created_at': now,
          'updated_at': now,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } catch (_) {}
  }

  Future<void> deleteCustomTheme(String id) async {
    try {
      final db = await database;
      await db.delete('custom_themes', where: 'id = ?', whereArgs: [id]);
    } catch (_) {}
  }

  Future<void> clearCustomThemes() async {
    try {
      final db = await database;
      await db.delete('custom_themes');
    } catch (_) {}
  }

  // Templates CRUD
  Future<List<DocumentTemplate>> getTemplates() async {
    try {
      final db = await database;
      final maps = await db.query('templates', orderBy: 'is_builtin DESC, updated_at DESC');
      return maps.map((m) => DocumentTemplate.fromMap(m)).toList();
    } catch (_) {
      return DocumentTemplate.defaultTemplates;
    }
  }

  Future<void> upsertTemplate(DocumentTemplate template) async {
    try {
      final db = await database;
      await db.insert(
        'templates',
        template.toMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } catch (_) {}
  }

  Future<void> deleteTemplate(String id) async {
    try {
      final db = await database;
      await db.delete('templates', where: 'id = ?', whereArgs: [id]);
    } catch (_) {}
  }

  Future<void> clearCustomTemplates() async {
    try {
      final db = await database;
      await db.delete('templates', where: 'is_builtin = 0');
    } catch (_) {}
  }

  // App Settings (Key-Value)
  Future<String?> getSetting(String key) async {
    try {
      final db = await database;
      final maps = await db.query('app_settings', where: 'key = ?', whereArgs: [key]);
      if (maps.isNotEmpty) {
        return maps.first['value'] as String?;
      }
    } catch (_) {}
    return null;
  }

  Future<void> setSetting(String key, String value) async {
    try {
      final db = await database;
      await db.insert(
        'app_settings',
        {
          'key': key,
          'value': value,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } catch (_) {}
  }

  Future<Map<String, String>> getAllSettings() async {
    try {
      final db = await database;
      final maps = await db.query('app_settings', orderBy: 'key ASC');
      final result = <String, String>{};
      for (final row in maps) {
        final key = row['key'] as String?;
        final value = row['value'] as String?;
        if (key != null && value != null) {
          result[key] = value;
        }
      }
      return result;
    } catch (_) {
      return {};
    }
  }

  Future<void> deleteSetting(String key) async {
    try {
      final db = await database;
      await db.delete('app_settings', where: 'key = ?', whereArgs: [key]);
    } catch (_) {}
  }

  Future<void> clearAllSettings() async {
    try {
      final db = await database;
      await db.delete('app_settings');
    } catch (_) {}
  }

  // Scene Snapshots
  Future<void> saveSnapshot(SceneSnapshot snapshot) async {
    try {
      final db = await database;
      await db.insert(
        'scene_snapshots',
        snapshot.toMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } catch (_) {}
  }

  Future<List<SceneSnapshot>> getSnapshotsForFile(String fileUri) async {
    try {
      final db = await database;
      final maps = await db.query(
        'scene_snapshots',
        where: 'file_uri = ?',
        whereArgs: [fileUri],
        orderBy: 'timestamp DESC',
      );
      return maps.map((m) => SceneSnapshot.fromMap(m)).toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> deleteSnapshot(String id) async {
    try {
      final db = await database;
      await db.delete('scene_snapshots', where: 'id = ?', whereArgs: [id]);
    } catch (_) {}
  }

  // Sync Manifest
  Future<Map<String, SyncManifestEntry>> getSyncManifest() async {
    try {
      final db = await database;
      final maps = await db.query('sync_manifest');
      final result = <String, SyncManifestEntry>{};
      for (final m in maps) {
        final entry = SyncManifestEntry.fromMap(m);
        result[entry.relativePath] = entry;
      }
      return result;
    } catch (_) {
      return {};
    }
  }

  Future<void> updateSyncManifestEntry(SyncManifestEntry entry) async {
    try {
      final db = await database;
      await db.insert(
        'sync_manifest',
        entry.toMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } catch (_) {}
  }

  Future<void> removeSyncManifestEntry(String relativePath) async {
    try {
      final db = await database;
      await db.delete('sync_manifest', where: 'relative_path = ?', whereArgs: [relativePath]);
    } catch (_) {}
  }

  // Manuscript Targets & Writing Sessions
  Future<ManuscriptTarget> getManuscriptTarget({String id = 'default'}) async {
    try {
      final db = await database;
      final maps = await db.query('manuscript_targets', where: 'id = ?', whereArgs: [id]);
      if (maps.isNotEmpty) {
        return ManuscriptTarget.fromMap(maps.first);
      }
    } catch (_) {}
    return ManuscriptTarget(id: id, updatedAt: DateTime.now());
  }

  Future<List<ManuscriptTarget>> getAllManuscriptTargets() async {
    try {
      final db = await database;
      final maps = await db.query('manuscript_targets');
      return maps.map((m) => ManuscriptTarget.fromMap(m)).toList();
    } catch (_) {}
    return [];
  }

  Future<void> deleteManuscriptTarget(String id) async {
    try {
      final db = await database;
      await db.delete('manuscript_targets', where: 'id = ?', whereArgs: [id]);
    } catch (_) {}
  }

  Future<void> saveManuscriptTarget(ManuscriptTarget target) async {
    try {
      final db = await database;
      await db.insert(
        'manuscript_targets',
        target.toMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } catch (_) {}
  }

  Future<WritingSession?> getTodaySession() async {
    final today = _formatDate(DateTime.now());
    try {
      final db = await database;
      final maps = await db.query('writing_sessions', where: 'date = ?', whereArgs: [today]);
      if (maps.isNotEmpty) {
        return WritingSession.fromMap(maps.first);
      }
    } catch (_) {}
    return null;
  }

  Future<void> recordWritingActivity({
    required int wordsAdded,
    required int wordsDeleted,
    int durationSeconds = 0,
  }) {
    _writingActivityQueue = _writingActivityQueue.then((_) async {
      final now = DateTime.now();
      final today = _formatDate(now);
      try {
        final db = await database;
        final existing = await getTodaySession();
        if (existing != null) {
          final updated = WritingSession(
            id: existing.id,
            date: today,
            wordsWritten: existing.wordsWritten + wordsAdded,
            wordsDeleted: existing.wordsDeleted + wordsDeleted,
            netWords: existing.netWords + (wordsAdded - wordsDeleted),
            durationSeconds: existing.durationSeconds + durationSeconds,
            lastActive: now,
          );
          await db.update('writing_sessions', updated.toMap(), where: 'id = ?', whereArgs: [existing.id]);
        } else {
          final session = WritingSession(
            id: 'session_${now.millisecondsSinceEpoch}',
            date: today,
            wordsWritten: wordsAdded,
            wordsDeleted: wordsDeleted,
            netWords: wordsAdded - wordsDeleted,
            durationSeconds: durationSeconds,
            lastActive: now,
          );
          await db.insert('writing_sessions', session.toMap(), conflictAlgorithm: ConflictAlgorithm.replace);
        }
      } catch (_) {}
    }).catchError((_) {});
    return _writingActivityQueue;
  }

  Future<List<WritingSession>> getRecentSessions({int days = 14}) async {
    try {
      final db = await database;
      final maps = await db.query(
        'writing_sessions',
        orderBy: 'date DESC',
        limit: days,
      );
      return maps.map((m) => WritingSession.fromMap(m)).toList();
    } catch (_) {
      return [];
    }
  }

  Future<List<WritingSession>> getAllWritingSessions() async {
    try {
      final db = await database;
      final maps = await db.query('writing_sessions', orderBy: 'date DESC');
      return maps.map((m) => WritingSession.fromMap(m)).toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> upsertWritingSession(WritingSession session) async {
    try {
      final db = await database;
      await db.insert(
        'writing_sessions',
        session.toMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } catch (_) {}
  }

  Future<void> clearPacingData() async {
    try {
      final db = await database;
      await db.transaction((txn) async {
        await txn.delete('manuscript_targets');
        await txn.delete('writing_sessions');
      });
    } catch (_) {}
  }

  // --- Hot Exit Drafts Engine ---

  Future<void> upsertDraft(String fileUri, String content, {int cursorPosition = 0}) async {
    try {
      final db = await database;
      await db.insert(
        'hot_exit_drafts',
        {
          'file_uri': fileUri,
          'content': content,
          'cursor_position': cursorPosition,
          'updated_at': DateTime.now().millisecondsSinceEpoch,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } catch (_) {}
  }

  Future<Map<String, dynamic>?> getDraft(String fileUri) async {
    try {
      final db = await database;
      final maps = await db.query(
        'hot_exit_drafts',
        where: 'file_uri = ?',
        whereArgs: [fileUri],
        limit: 1,
      );
      if (maps.isNotEmpty) {
        return maps.first;
      }
    } catch (_) {}
    return null;
  }

  Future<List<Map<String, dynamic>>> getAllDrafts() async {
    try {
      final db = await database;
      return await db.query('hot_exit_drafts');
    } catch (_) {
      return [];
    }
  }

  Future<void> deleteDraft(String fileUri) async {
    try {
      final db = await database;
      await db.delete(
        'hot_exit_drafts',
        where: 'file_uri = ?',
        whereArgs: [fileUri],
      );
    } catch (_) {}
  }

  Future<void> clearAllDrafts() async {
    try {
      final db = await database;
      await db.delete('hot_exit_drafts');
    } catch (_) {}
  }

  // Cached Scene Digests (for cross-chapter semantic similarity & continuity analysis)
  Future<Map<String, dynamic>?> getSceneDigest(String fileUri) async {
    try {
      final db = await database;
      final rows = await db.query(
        'scene_digests',
        where: 'file_uri = ?',
        whereArgs: [fileUri],
        limit: 1,
      );
      return rows.isNotEmpty ? rows.first : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> upsertSceneDigest({
    required String fileUri,
    required String parentFolder,
    required String fileName,
    required String contentHash,
    required String digest,
  }) async {
    try {
      final db = await database;
      await db.insert(
        'scene_digests',
        {
          'file_uri': fileUri,
          'parent_folder': parentFolder,
          'file_name': fileName,
          'content_hash': contentHash,
          'digest': digest,
          'updated_at': DateTime.now().millisecondsSinceEpoch,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } catch (_) {}
  }

  Future<List<Map<String, dynamic>>> getSceneDigestsForFolder(String parentFolder) async {
    try {
      final db = await database;
      return await db.query(
        'scene_digests',
        where: 'parent_folder = ?',
        whereArgs: [parentFolder],
        orderBy: 'file_name ASC',
      );
    } catch (_) {
      return [];
    }
  }

  static String _formatDate(DateTime dt) {
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }
}
