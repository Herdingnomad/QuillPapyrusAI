import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:quill_papyrus_ai/models/sync_models.dart';
import 'package:quill_papyrus_ai/services/database_service.dart';

class SyncService {
  SyncService._();
  static final SyncService instance = SyncService._();

  static const String primaryAndroidSyncPath = '/storage/emulated/0/Autosync/Journal-Log';
  static const String fallbackAndroidSyncPath = '/storage/emulated/0/Documents/Journal-Log';
  static const String defaultAndroidSyncPath = primaryAndroidSyncPath;

  String? _customSyncPath;
  StreamSubscription<FileSystemEvent>? _watcherSub;
  Timer? _debounceTimer;
  final Map<String, DateTime> _recentInternalWrites = {};
  bool _isSyncing = false;

  /// Records an internal save from Quill & Papyrus to prevent file watcher loops
  void notifyInternalWrite(String path) {
    final now = DateTime.now();
    _recentInternalWrites.removeWhere((_, ts) => now.difference(ts) > const Duration(seconds: 3));
    try {
      _recentInternalWrites[p.canonicalize(path)] = now;
    } catch (_) {
      _recentInternalWrites[path] = now;
    }
  }

  static String _resolvedDefaultWindowsSyncPath() {
    final oneDrive = Platform.environment['OneDrive'] ?? Platform.environment['OneDriveConsumer'];
    if (oneDrive != null && oneDrive.isNotEmpty) {
      final autosync = p.join(oneDrive, 'Autosync', 'Journal-Log');
      if (Directory(autosync).existsSync()) return autosync;
      final docs = p.join(oneDrive, 'Documents', 'Journal-Log');
      if (Directory(docs).existsSync()) return docs;
      return autosync;
    }
    final userProfile = Platform.environment['USERPROFILE'];
    if (userProfile != null && userProfile.isNotEmpty) {
      return p.join(userProfile, 'OneDrive', 'Autosync', 'Journal-Log');
    }
    return p.join(Directory.current.path, 'Journal-Log');
  }

  String get effectiveSyncPath {
    if (_customSyncPath != null && _customSyncPath!.isNotEmpty) {
      return _customSyncPath!;
    }
    if (Platform.isWindows) {
      return _resolvedDefaultWindowsSyncPath();
    } else if (Platform.isLinux) {
      final home = Platform.environment['HOME'] ?? '';
      if (home.isNotEmpty) {
        final docsPath = '$home/Documents/QuillPapyrus/Journal-Log';
        if (Directory(docsPath).existsSync()) return docsPath;
        return '$home/Documents/Journal-Log';
      }
      return '/tmp/Journal-Log';
    } else {
      if (Directory(primaryAndroidSyncPath).existsSync()) {
        return primaryAndroidSyncPath;
      }
      if (Directory(fallbackAndroidSyncPath).existsSync()) {
        return fallbackAndroidSyncPath;
      }
      return primaryAndroidSyncPath;
    }
  }

  /// Discovers existing known sync directories on the host device
  List<String> getDiscoveredSyncPaths() {
    final paths = <String>[];
    if (Platform.isAndroid) {
      if (Directory(primaryAndroidSyncPath).existsSync()) paths.add(primaryAndroidSyncPath);
      if (Directory(fallbackAndroidSyncPath).existsSync()) paths.add(fallbackAndroidSyncPath);
    } else if (Platform.isWindows) {
      final oneDrive = Platform.environment['OneDrive'] ?? Platform.environment['OneDriveConsumer'];
      final userProfile = Platform.environment['USERPROFILE'];
      final candidates = <String>{
        if (oneDrive != null && oneDrive.isNotEmpty) ...[
          p.join(oneDrive, 'Autosync', 'Journal-Log'),
          p.join(oneDrive, 'Documents', 'Journal-Log'),
        ],
        if (userProfile != null && userProfile.isNotEmpty) ...[
          p.join(userProfile, 'OneDrive', 'Autosync', 'Journal-Log'),
          p.join(userProfile, 'OneDrive', 'Documents', 'Journal-Log'),
          p.join(userProfile, 'Documents', 'QuillPapyrus', 'Journal-Log'),
          p.join(userProfile, 'Documents', 'Journal-Log'),
        ],
      };
      for (final c in candidates) {
        if (Directory(c).existsSync()) paths.add(c);
      }
    } else if (Platform.isLinux) {
      final home = Platform.environment['HOME'] ?? '';
      if (home.isNotEmpty) {
        for (final candidate in [
          '$home/Documents/QuillPapyrus/Journal-Log',
          '$home/Documents/Journal-Log',
          '$home/Journal-Log',
        ]) {
          if (Directory(candidate).existsSync()) paths.add(candidate);
        }
      }
    }
    return paths;
  }

  bool get isSyncPathAvailable {
    try {
      final dir = Directory(effectiveSyncPath);
      return dir.existsSync();
    } catch (_) {
      return false;
    }
  }

  void setCustomSyncPath(String? path) {
    _customSyncPath = path;
  }

  /// Calculates SHA-256 hash of a string
  String computeHash(String content) {
    return sha256.convert(utf8.encode(content)).toString();
  }

  /// Calculates SHA-256 hash of raw bytes (safe for both text and binary assets)
  String computeBytesHash(List<int> bytes) {
    return sha256.convert(bytes).toString();
  }

  /// Writes bytes atomically without deleting the target file beforehand
  Future<void> writeBytesAtomic(String filePath, List<int> bytes) async {
    notifyInternalWrite(filePath);
    final file = File(filePath);
    final parent = file.parent;
    if (!await parent.exists()) {
      await parent.create(recursive: true);
    }

    final tempFile = File('$filePath.quill_tmp_${DateTime.now().microsecondsSinceEpoch}');
    try {
      await tempFile.writeAsBytes(bytes, flush: true);
      try {
        await tempFile.rename(filePath);
      } catch (_) {
        // Fallback for filesystems (like Windows) where rename over an existing file fails
        await tempFile.copy(filePath);
        try {
          await tempFile.delete();
        } catch (_) {}
      }
    } catch (_) {
      try {
        await file.writeAsBytes(bytes, flush: true);
      } finally {
        if (await tempFile.exists()) {
          try {
            await tempFile.delete();
          } catch (_) {}
        }
      }
    }
  }

  /// Writes text file atomically using temporary swap to prevent OneDrive sync corruption
  Future<void> writeAtomic(String filePath, String content) async {
    await writeBytesAtomic(filePath, utf8.encode(content));
  }

  /// Performs full bidirectional reconciliation between workspace and sync folder
  Future<SyncResult> performSync({
    required String localWorkspacePath,
    void Function(String message)? onProgress,
  }) async {
    final now = DateTime.now();
    if (_isSyncing) {
      return SyncResult(success: true, filesChecked: 0, filesSynced: 0, timestamp: now);
    }
    _isSyncing = true;
    try {
      return await _performSyncInternal(
        localWorkspacePath: localWorkspacePath,
        now: now,
        onProgress: onProgress,
      );
    } finally {
      _isSyncing = false;
    }
  }

  Future<SyncResult> _performSyncInternal({
    required String localWorkspacePath,
    required DateTime now,
    void Function(String message)? onProgress,
  }) async {
    final syncDir = Directory(effectiveSyncPath);
    final localDir = Directory(localWorkspacePath);

    if (!await syncDir.exists()) {
      try {
        await syncDir.create(recursive: true);
      } catch (e) {
        return SyncResult(
          success: false,
          errorMessage: 'Sync target directory does not exist and could not be created: $e',
          timestamp: now,
        );
      }
    }

    if (!await localDir.exists()) {
      return SyncResult(
        success: false,
        errorMessage: 'Local workspace directory does not exist: $localWorkspacePath',
        timestamp: now,
      );
    }

    // If local workspace is the sync directory itself, update manifest and return
    final isSameFolder = p.canonicalize(syncDir.path) == p.canonicalize(localDir.path);
    if (isSameFolder) {
      return await _scanAndIndexFolder(syncDir.path);
    }

    final manifest = await DatabaseService.instance.getSyncManifest();
    final List<SyncConflict> conflicts = [];
    int checkedCount = 0;
    int syncedCount = 0;

    try {
      // 1. Gather all local workspace files (text & binary assets)
      final localFiles = await _gatherFiles(localDir);
      // 2. Gather all sync folder files
      final remoteFiles = await _gatherFiles(syncDir);

      final allRelativePaths = {...localFiles.keys, ...remoteFiles.keys};
      checkedCount = allRelativePaths.length;

      for (final relPath in allRelativePaths) {
        final localFile = localFiles[relPath];
        final remoteFile = remoteFiles[relPath];
        final entry = manifest[relPath];

        if (localFile != null && remoteFile != null) {
          final localBytes = await localFile.readAsBytes();
          final remoteBytes = await remoteFile.readAsBytes();
          final localHash = computeBytesHash(localBytes);
          final remoteHash = computeBytesHash(remoteBytes);

          if (localHash == remoteHash) {
            await _updateManifest(relPath, localHash, localFile);
            continue;
          }

          if (entry != null) {
            final baseHash = entry.sha256Hash;
            final localChanged = localHash != baseHash;
            final remoteChanged = remoteHash != baseHash;

            if (localChanged && !remoteChanged) {
              await writeBytesAtomic(remoteFile.path, localBytes);
              await _updateManifest(relPath, localHash, localFile);
              syncedCount++;
            } else if (!localChanged && remoteChanged) {
              await writeBytesAtomic(localFile.path, remoteBytes);
              await _updateManifest(relPath, remoteHash, remoteFile);
              syncedCount++;
            } else if (localChanged && remoteChanged) {
              // Both changed offline! Non-destructive conflict handling
              final timestampStr = '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}_${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}';
              final conflictFileName = '${p.withoutExtension(relPath)}.conflict.$timestampStr${p.extension(relPath)}';
              final conflictFilePath = p.join(localDir.path, conflictFileName);

              await writeBytesAtomic(conflictFilePath, remoteBytes);
              // Update manifest to localHash so subsequent syncs don't infinitely respawn conflict files
              await _updateManifest(relPath, localHash, localFile);
              conflicts.add(SyncConflict(
                relativePath: relPath,
                localUri: localFile.path,
                conflictUri: conflictFilePath,
                timestamp: now,
              ));
            }
          } else {
            final localStat = await localFile.stat();
            final remoteStat = await remoteFile.stat();
            if (localStat.modified.isAfter(remoteStat.modified)) {
              await writeBytesAtomic(remoteFile.path, localBytes);
              await _updateManifest(relPath, localHash, localFile);
            } else {
              await writeBytesAtomic(localFile.path, remoteBytes);
              await _updateManifest(relPath, remoteHash, remoteFile);
            }
            syncedCount++;
          }
        } else if (localFile != null && remoteFile == null) {
          final bytes = await localFile.readAsBytes();
          final localHash = computeBytesHash(bytes);
          if (entry != null && localHash == entry.sha256Hash) {
            // Previously synced file was deleted on remote and unchanged locally -> propagate deletion
            notifyInternalWrite(localFile.path);
            await localFile.delete();
            await DatabaseService.instance.removeSyncManifestEntry(relPath);
            syncedCount++;
          } else {
            // Brand-new local file or modified locally after remote delete -> push to remote
            final targetPath = p.join(syncDir.path, relPath);
            await writeBytesAtomic(targetPath, bytes);
            await _updateManifest(relPath, localHash, localFile);
            syncedCount++;
          }
        } else if (localFile == null && remoteFile != null) {
          final bytes = await remoteFile.readAsBytes();
          final remoteHash = computeBytesHash(bytes);
          if (entry != null && remoteHash == entry.sha256Hash) {
            // Previously synced file was deleted locally and unchanged on remote -> propagate deletion
            notifyInternalWrite(remoteFile.path);
            await remoteFile.delete();
            await DatabaseService.instance.removeSyncManifestEntry(relPath);
            syncedCount++;
          } else {
            // Brand-new remote file or modified remotely after local delete -> pull to local
            final targetPath = p.join(localDir.path, relPath);
            await writeBytesAtomic(targetPath, bytes);
            await _updateManifest(relPath, remoteHash, remoteFile);
            syncedCount++;
          }
        }
      }

      return SyncResult(
        success: true,
        filesChecked: checkedCount,
        filesSynced: syncedCount,
        conflicts: conflicts,
        timestamp: now,
      );
    } catch (e) {
      return SyncResult(
        success: false,
        filesChecked: checkedCount,
        filesSynced: syncedCount,
        conflicts: conflicts,
        errorMessage: e.toString(),
        timestamp: now,
      );
    }
  }

  Future<SyncResult> _scanAndIndexFolder(String folderPath) async {
    final now = DateTime.now();
    final dir = Directory(folderPath);
    final files = await _gatherFiles(dir);

    for (final entry in files.entries) {
      try {
        final bytes = await entry.value.readAsBytes();
        final hash = computeBytesHash(bytes);
        await _updateManifest(entry.key, hash, entry.value);
      } catch (_) {}
    }

    return SyncResult(
      success: true,
      filesChecked: files.length,
      filesSynced: 0,
      timestamp: now,
    );
  }

  /// Safely copies any newer or missing files (text or binary assets) from source to destination directory
  Future<int> reconcileFolders({required String sourcePath, required String targetPath}) async {
    final srcDir = Directory(sourcePath);
    final dstDir = Directory(targetPath);
    if (!await srcDir.exists() || !await dstDir.exists()) return 0;

    int mergedCount = 0;
    final srcFiles = await _gatherFiles(srcDir);
    final dstFiles = await _gatherFiles(dstDir);

    for (final entry in srcFiles.entries) {
      final rel = entry.key;
      final srcFile = entry.value;
      final dstFile = dstFiles[rel];

      try {
        if (dstFile == null) {
          final targetFilePath = p.join(dstDir.path, rel);
          final bytes = await srcFile.readAsBytes();
          await writeBytesAtomic(targetFilePath, bytes);
          mergedCount++;
        } else {
          final srcStat = await srcFile.stat();
          final dstStat = await dstFile.stat();
          if (srcStat.modified.isAfter(dstStat.modified)) {
            final srcBytes = await srcFile.readAsBytes();
            final dstBytes = await dstFile.readAsBytes();
            if (computeBytesHash(srcBytes) != computeBytesHash(dstBytes)) {
              await writeBytesAtomic(dstFile.path, srcBytes);
              mergedCount++;
            }
          }
        }
      } catch (_) {}
    }
    return mergedCount;
  }

  Future<void> _updateManifest(String relPath, String hash, File file) async {
    final stat = await file.stat();
    await DatabaseService.instance.updateSyncManifestEntry(SyncManifestEntry(
      relativePath: relPath,
      sha256Hash: hash,
      lastModified: stat.modified.millisecondsSinceEpoch,
      fileSize: stat.size,
      syncTimestamp: DateTime.now().millisecondsSinceEpoch,
    ));
  }

  Future<Map<String, File>> _gatherFiles(Directory root) async {
    final Map<String, File> result = {};
    if (!await root.exists()) return result;

    await for (final entity in root.list(recursive: true, followLinks: false)) {
      if (entity is File) {
        final relPath = p.relative(entity.path, from: root.path).replaceAll(r'\', '/');
        final segments = relPath.split('/');
        final name = segments.last;
        final nameLower = name.toLowerCase();
        // Exclude hidden directories/files (except .skills), models/, temp files, and model binaries
        final hasHiddenOrModelAncestor = segments.any((seg) {
          final lower = seg.toLowerCase();
          return (seg.startsWith('.') && lower != '.skills') || lower == 'models';
        });
        if (hasHiddenOrModelAncestor ||
            name.contains('.quill_tmp_') ||
            nameLower.endsWith('.gguf') ||
            nameLower.endsWith('.litertlm') ||
            nameLower.endsWith('.task') ||
            nameLower.endsWith('.bin')) {
          continue;
        }
        result[relPath] = entity;
      }
    }
    return result;
  }

  /// Starts live file system watcher on the sync folder with 400ms debouncing
  void startWatcher({required VoidCallback onChange}) {
    stopWatcher();
    final dir = Directory(effectiveSyncPath);
    if (!dir.existsSync()) return;

    try {
      _watcherSub = dir.watch(recursive: true).listen((event) {
        final baseName = p.basename(event.path);
        if (baseName.startsWith('.') || baseName.contains('.quill_tmp_')) return;

        // Ignore events triggered by our own internal editor saves to prevent left panel jumping
        final now = DateTime.now();
        _recentInternalWrites.removeWhere((_, ts) => now.difference(ts) > const Duration(milliseconds: 1500));
        String canonicalEventPath = event.path;
        try {
          canonicalEventPath = p.canonicalize(event.path);
        } catch (_) {}
        if (_recentInternalWrites.containsKey(canonicalEventPath)) {
          return;
        }

        _debounceTimer?.cancel();
        _debounceTimer = Timer(const Duration(milliseconds: 400), () {
          onChange();
        });
      });
    } catch (_) {}
  }

  void stopWatcher() {
    _debounceTimer?.cancel();
    _watcherSub?.cancel();
    _watcherSub = null;
  }
}
