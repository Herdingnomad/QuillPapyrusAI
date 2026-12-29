import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:quill_papyrus_ai/models/file_node.dart';
import 'package:quill_papyrus_ai/services/sync_service.dart';

class SafStorageService {
  static const MethodChannel _channel = MethodChannel('com.jessiejensen.quill_papyrus_ai/storage_permissions');

  /// Checks if Android has All Files Access (MANAGE_EXTERNAL_STORAGE)
  Future<bool> hasStoragePermission() async {
    if (!Platform.isAndroid) return true;
    try {
      final bool? granted = await _channel.invokeMethod<bool>('hasStoragePermission');
      return granted ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Requests Android All Files Access settings page
  Future<void> requestStoragePermission() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('requestStoragePermission');
    } catch (_) {}
  }

  /// Normalizes paths returned by Android SAF/FilePickers (e.g. content://, primary:...)
  String normalizePath(String rawPath) {
    var path = rawPath.trim();

    final looksLikeSafUri =
        path.startsWith('content://') || path.startsWith('file://') || path.contains('primary:');
    if (looksLikeSafUri) {
      try {
        path = Uri.decodeFull(path);
      } catch (_) {}
    }

    // Handle raw content URIs pointing to document trees (check /document/ first so
    // tree/primary:.../document/primary:... resolves the document, not the tree prefix)
    if (path.startsWith('content://')) {
      final docMatch = RegExp(r'/document/([^?]+)').firstMatch(path);
      if (docMatch != null) {
        var docId = docMatch.group(1)!;
        if (docId.startsWith('primary:')) {
          docId = docId.substring('primary:'.length).replaceAll(RegExp(r'^/+'), '');
          return '/storage/emulated/0/$docId';
        }
      }
      final treeMatch = RegExp(r'/tree/([^?]+)').firstMatch(path);
      if (treeMatch != null) {
        var treeId = treeMatch.group(1)!;
        if (treeId.startsWith('primary:')) {
          treeId = treeId.substring('primary:'.length).replaceAll(RegExp(r'^/+'), '');
          return '/storage/emulated/0/$treeId';
        }
      }
    }

    if (path.contains('tree/primary:')) {
      final sub = path.substring(path.indexOf('tree/primary:') + 'tree/primary:'.length);
      final cleanSub = sub.replaceAll(RegExp(r'^/+'), '');
      return '/storage/emulated/0/$cleanSub';
    }

    // Handle primary storage prefix
    if (path.contains('primary:')) {
      final sub = path.substring(path.indexOf('primary:') + 'primary:'.length);
      final cleanSub = sub.replaceAll(RegExp(r'^/+'), '');
      return '/storage/emulated/0/$cleanSub';
    }

    return path;
  }

  /// Prompts the user with a system folder picker to select any folder on internal or external storage.
  /// If cancelled or on error, falls back to the persistent default internal storage workspace.
  Future<String?> pickDirectory({bool forcePicker = false}) async {
    // Check permission first on Android
    if (Platform.isAndroid) {
      final hasPerm = await hasStoragePermission();
      if (!hasPerm) {
        await requestStoragePermission();
      }
    }

    try {
      final selectedPath = await FilePickerPlatform.instance.getDirectoryPath(
        dialogTitle: 'Select Workspace Folder',
      );

      if (selectedPath != null && selectedPath.isNotEmpty) {
        final normalized = normalizePath(selectedPath);
        final dir = Directory(normalized);
        if (!await dir.exists()) {
          try {
            await dir.create(recursive: true);
          } catch (_) {}
        }
        return normalized;
      } else if (forcePicker) {
        return null;
      }
    } catch (_) {
      // Fallback if picker fails or unavailable (e.g. headless tests)
      return await getDefaultWorkspacePath();
    }

    // Default persistent internal storage folder
    return await getDefaultWorkspacePath();
  }

  /// Gets or creates the default persistent workspace in internal storage
  Future<String> getDefaultWorkspacePath() async {
    Directory targetDir;

    if (Platform.isAndroid) {
      final autosyncDir = Directory('/storage/emulated/0/Autosync/Journal-Log');
      if (autosyncDir.existsSync()) {
        return autosyncDir.path;
      }
      final docsJournal = Directory('/storage/emulated/0/Documents/Journal-Log');
      if (docsJournal.existsSync()) {
        return docsJournal.path;
      }

      // Prefer standard accessible Documents folder on Android device
      final androidDocs = Directory('/storage/emulated/0/Documents/QuillPapyrus');
      try {
        if (!await androidDocs.exists()) {
          await androidDocs.create(recursive: true);
        }
        targetDir = androidDocs;
      } catch (_) {
        // Fallback to app documents
        final appDoc = await getApplicationDocumentsDirectory();
        targetDir = Directory(p.join(appDoc.path, 'QuillPapyrus'));
        if (!await targetDir.exists()) {
          await targetDir.create(recursive: true);
        }
      }
    } else {
      try {
        final appDoc = await getApplicationDocumentsDirectory();
        targetDir = Directory(p.join(appDoc.path, 'QuillPapyrus'));
        if (!await targetDir.exists()) {
          await targetDir.create(recursive: true);
        }
      } catch (_) {
        targetDir = Directory.systemTemp.createTempSync('quill_papyrus_ws_');
      }
    }

    // Populate initial welcome note if empty
    try {
      final entries = await targetDir.list().toList();
      if (entries.isEmpty) {
        await _createInitialNotes(targetDir.path);
      }
    } catch (_) {}

    return targetDir.path;
  }

  Future<void> _createInitialNotes(String rootPath) async {
    try {
      final welcomeFile = File(p.join(rootPath, 'Welcome.md'));
      await welcomeFile.writeAsString('''---
title: Welcome to Quill & Papyrus AI
tags: [getting-started, notes]
date: 2026-08-26
---

# Welcome to Quill & Papyrus AI :sparkles:

Quill & Papyrus AI is an on-device, offline-first Markdown IDE for Android.

## Features
- **Gruvbox Dark** theme
- Adaptive 3-pane layout for foldable devices
- Full GFM Markdown preview with [[Notes|wikilinks]]
- Front-matter and tag extraction
- On-device local AI assistant

## Quick Tasks
- [x] Create project
- [x] Implement Gruvbox theme
- [x] Implement 3-pane layout
- [ ] Test on emulator
''', flush: true);

      final notesDir = Directory(p.join(rootPath, 'notes'));
      await notesDir.create(recursive: true);
      final notesFile = File(p.join(notesDir.path, 'Notes.md'));
      await notesFile.writeAsString('''---
title: Sample Notes
tags: [sample, ideas]
---

# Sample Notes :memo:

This is a linked document via [[Welcome|Welcome File]].

Enjoy writing with Quill & Papyrus!
''', flush: true);
    } catch (_) {}
  }

  Future<List<FileNode>> listDirectory(String uri, {String? rootPath}) async {
    final cleanPath = normalizePath(uri);
    final effectiveRoot = rootPath != null ? normalizePath(rootPath) : cleanPath;
    final directory = Directory(cleanPath);
    if (!await directory.exists()) return [];

    final List<FileNode> nodes = [];
    try {
      final entities = await directory.list(followLinks: false).toList();

      for (var entity in entities) {
        // Skip hidden files/directories (except .skills) and dedicated models folder
        final name = p.basename(entity.path);
        final lower = name.toLowerCase();
        if ((name.startsWith('.') && lower != '.skills') ||
            lower == 'models' ||
            lower.endsWith('.gguf') ||
            lower.endsWith('.litertlm') ||
            lower.endsWith('.task') ||
            lower.endsWith('.bin')) {
          continue;
        }

        try {
          final isDir = entity is Directory;
          final stat = await entity.stat();

          nodes.add(FileNode(
            uri: entity.path,
            name: name,
            path: p.relative(entity.path, from: effectiveRoot).replaceAll(r'\', '/'),
            isDirectory: isDir,
            lastModified: stat.modified,
            sizeBytes: isDir ? null : stat.size,
            children: isDir ? await listDirectory(entity.path, rootPath: effectiveRoot) : [],
          ));
        } catch (_) {}
      }
    } catch (e) {
      // If permission is required on Android, attempt to notify
      return [];
    }
    return nodes;
  }

  Future<String> readFile(String uri) async {
    final cleanPath = normalizePath(uri);
    final file = File(cleanPath);
    if (await file.exists()) {
      return await file.readAsString();
    }
    return '';
  }

  Future<void> writeFile(String uri, String content) async {
    final cleanPath = normalizePath(uri);
    SyncService.instance.notifyInternalWrite(cleanPath);
    final file = File(cleanPath);
    if (!await file.parent.exists()) {
      await file.parent.create(recursive: true);
    }

    // Atomic write-back: write to temp file then atomic rename/replace to prevent corruption
    final tempPath = '$cleanPath.quill_tmp_${DateTime.now().microsecondsSinceEpoch}';
    final tempFile = File(tempPath);
    try {
      await tempFile.writeAsString(content, flush: true);
      try {
        await tempFile.rename(cleanPath);
      } catch (_) {
        // Fallback for filesystems (like Windows) where rename over existing file requires copy
        await tempFile.copy(cleanPath);
        try {
          await tempFile.delete();
        } catch (_) {}
      }
    } catch (_) {
      try {
        await file.writeAsString(content, flush: true);
      } finally {
        if (await tempFile.exists()) {
          try {
            await tempFile.delete();
          } catch (_) {}
        }
      }
    }
  }

  Future<void> writeBytes(String uri, List<int> bytes) async {
    final cleanPath = normalizePath(uri);
    final file = File(cleanPath);
    if (!await file.parent.exists()) {
      await file.parent.create(recursive: true);
    }
    await file.writeAsBytes(bytes, flush: true);
  }

  Future<String> createFile(String directoryUri, String fileName) async {
    final cleanDirPath = normalizePath(directoryUri);
    final newFilePath = p.join(cleanDirPath, fileName);
    final file = File(newFilePath);
    if (!await file.parent.exists()) {
      await file.parent.create(recursive: true);
    }
    await file.create(recursive: true);
    return newFilePath;
  }

  Future<String> createDirectory(String parentUri, String dirName) async {
    final cleanDirPath = normalizePath(parentUri);
    final newDirPath = p.join(cleanDirPath, dirName);
    final dir = Directory(newDirPath);
    await dir.create(recursive: true);
    return newDirPath;
  }

  Future<void> deleteFile(String uri) async {
    await deleteNode(uri);
  }

  Future<void> deleteNode(String uri) async {
    final cleanPath = normalizePath(uri);
    final file = File(cleanPath);
    if (await file.exists()) {
      await file.delete();
      return;
    }
    final dir = Directory(cleanPath);
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  }

  Future<String?> renameFile(String uri, String newName) async {
    return await renameNode(uri, newName);
  }

  Future<String?> renameNode(String uri, String newName) async {
    final cleanPath = normalizePath(uri);
    final file = File(cleanPath);
    if (await file.exists()) {
      final newPath = p.join(p.dirname(cleanPath), newName);
      final isCaseOnlyRename = cleanPath.toLowerCase() == newPath.toLowerCase() && cleanPath != newPath;
      if (!isCaseOnlyRename && (await File(newPath).exists() || await Directory(newPath).exists())) {
        return null;
      }
      await file.rename(newPath);
      return newPath;
    }
    final dir = Directory(cleanPath);
    if (await dir.exists()) {
      final newPath = p.join(p.dirname(cleanPath), newName);
      final isCaseOnlyRename = cleanPath.toLowerCase() == newPath.toLowerCase() && cleanPath != newPath;
      if (!isCaseOnlyRename && (await File(newPath).exists() || await Directory(newPath).exists())) {
        return null;
      }
      await dir.rename(newPath);
      return newPath;
    }
    return null;
  }

  /// Moves a file or folder into target destination directory
  Future<String?> moveNode(String sourceUri, String targetDirUri) async {
    final cleanSource = normalizePath(sourceUri);
    final cleanTarget = normalizePath(targetDirUri);

    final name = p.basename(cleanSource);
    final newPath = p.join(cleanTarget, name);
    if (p.equals(cleanSource, newPath)) return cleanSource;

    try {
      final file = File(cleanSource);
      final exists = await file.exists();
      if (exists) {
        if (await File(newPath).exists() || await Directory(newPath).exists()) {
          return null;
        }
        for (int attempt = 0; attempt < 5; attempt++) {
          try {
            await file.rename(newPath);
            return newPath;
          } catch (e) {
            try {
              await file.copy(newPath);
              await file.delete();
              return newPath;
            } catch (_) {
              if (attempt < 4) {
                await Future.delayed(const Duration(milliseconds: 100));
              }
            }
          }
        }
        return null;
      }
      final dir = Directory(cleanSource);
      if (await dir.exists()) {
        // Prevent infinite recursion / data loss when moving a directory into itself or a descendant
        final canonSource = p.canonicalize(cleanSource);
        final canonTarget = p.canonicalize(cleanTarget);
        if (p.equals(canonSource, canonTarget) || p.isWithin(canonSource, canonTarget)) {
          return null;
        }
        if (await File(newPath).exists() || await Directory(newPath).exists()) {
          return null;
        }
        for (int attempt = 0; attempt < 5; attempt++) {
          try {
            await dir.rename(newPath);
            return newPath;
          } catch (_) {
            try {
              await _copyDirectory(dir, Directory(newPath));
              await dir.delete(recursive: true);
              return newPath;
            } catch (_) {
              if (attempt < 4) {
                await Future.delayed(const Duration(milliseconds: 100));
              }
            }
          }
        }
        return null;
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  Future<void> _copyDirectory(Directory source, Directory destination) async {
    await destination.create(recursive: true);
    await for (final entity in source.list(recursive: false)) {
      final newPath = p.join(destination.path, p.basename(entity.path));
      if (entity is Directory) {
        await _copyDirectory(entity, Directory(newPath));
      } else if (entity is File) {
        await entity.copy(newPath);
      }
    }
  }

  Future<FileNode> buildFileTree(String rootUri) async {
    final cleanPath = normalizePath(rootUri);
    final name = p.basename(cleanPath);
    final children = await listDirectory(cleanPath, rootPath: cleanPath);

    return FileNode(
      uri: cleanPath,
      name: name.isEmpty ? 'Workspace' : name,
      path: '',
      isDirectory: true,
      children: children,
    );
  }

  Future<FileNode> getDirectoryTree(String rootUri) async {
    return await buildFileTree(rootUri);
  }
}
