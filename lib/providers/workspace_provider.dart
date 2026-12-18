import 'dart:async';
import 'dart:io';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:quill_papyrus_ai/models/file_node.dart';
import 'package:quill_papyrus_ai/models/workspace_state.dart';
import 'package:quill_papyrus_ai/providers/editor_provider.dart';
import 'package:quill_papyrus_ai/providers/theme_provider.dart';
import 'package:quill_papyrus_ai/services/database_service.dart';
import 'package:quill_papyrus_ai/services/frontmatter_service.dart';
import 'package:quill_papyrus_ai/services/indexer_service.dart';
import 'package:quill_papyrus_ai/services/saf_storage_service.dart';
import 'package:quill_papyrus_ai/services/textbundle_service.dart';

/// Service provider for SafStorageService (singleton)
final safStorageServiceProvider = Provider<SafStorageService>((ref) => SafStorageService());

/// Main workspace state notifier
final workspaceProvider = StateNotifierProvider<WorkspaceNotifier, WorkspaceState>((ref) {
  return WorkspaceNotifier(ref.read(safStorageServiceProvider), ref);
});

/// Manages workspace state including file tree and directory expansion
class WorkspaceNotifier extends StateNotifier<WorkspaceState> {
  final SafStorageService _storage;
  final Ref? _ref;
  final IndexerService _indexer = IndexerService();

  WorkspaceNotifier(this._storage, [this._ref]) : super(const WorkspaceState());

  /// Loads workspace from a specific directory URI
  Future<void> loadWorkspace(String uri) async {
    state = state.copyWith(
      status: WorkspaceStatus.loading,
      errorMessage: null,
    );
    try {
      final tree = await _storage.buildFileTree(uri);
      final meta = await _indexWorkspaceMetadata(tree);
      unawaited(_indexer.indexWorkspace(tree, _storage));
      try {
        await DatabaseService.instance.setSetting('last_opened_workspace_uri', uri);
      } catch (_) {}
      state = state.copyWith(
        status: WorkspaceStatus.loaded,
        rootUri: uri,
        rootName: tree.name,
        fileTree: tree,
        expandedDirs: {tree.uri},
        tags: meta.tags,
        tagIndex: meta.tagIndex,
        topics: meta.topics,
        topicIndex: meta.topicIndex,
      );
      try {
        await _ref?.read(themeProvider.notifier).syncFromCloud(targetFolderPath: uri);
      } catch (_) {}
    } catch (e) {
      state = state.copyWith(
        status: WorkspaceStatus.error,
        errorMessage: e.toString(),
      );
    }
  }

  /// Automatically initializes and loads the persistent internal storage workspace
  Future<void> loadDefaultWorkspace() async {
    try {
      final lastUri = await DatabaseService.instance.getSetting('last_opened_workspace_uri');
      if (lastUri != null && lastUri.isNotEmpty && Directory(lastUri).existsSync()) {
        await loadWorkspace(lastUri);
        return;
      }
    } catch (_) {}

    final defaultPath = await _storage.getDefaultWorkspacePath();
    await loadWorkspace(defaultPath);
  }

  /// Calls directory picker and loads the workspace tree
  Future<void> pickAndLoadWorkspace() async {
    state = state.copyWith(
      status: WorkspaceStatus.loading,
      errorMessage: null,
    );
    try {
      final rootUri = await _storage.pickDirectory(forcePicker: true);
      if (rootUri != null) {
        await loadWorkspace(rootUri);
      } else {
        state = state.copyWith(status: state.fileTree != null ? WorkspaceStatus.loaded : WorkspaceStatus.initial);
      }
    } catch (e) {
      state = state.copyWith(
        status: WorkspaceStatus.error,
        errorMessage: e.toString(),
      );
    }
  }

  /// Re-scans the current workspace root directory
  Future<void> refreshWorkspace({bool showLoading = false}) async {
    if (state.rootUri == null) return;
    if (state.fileTree == null || showLoading) {
      state = state.copyWith(
        status: WorkspaceStatus.loading,
        errorMessage: null,
      );
    }
    try {
      final tree = await _storage.buildFileTree(state.rootUri!);
      final meta = await _indexWorkspaceMetadata(tree);
      unawaited(_indexer.indexWorkspace(tree, _storage));
      // Merge with any custom added tags & topics
      final mergedTags = {...state.tags, ...meta.tags}.toList()..sort();
      final mergedTopics = {...state.topics, ...meta.topics}.toList()..sort();
      state = state.copyWith(
        status: WorkspaceStatus.loaded,
        fileTree: tree,
        rootName: tree.name,
        tags: mergedTags,
        tagIndex: meta.tagIndex,
        topics: mergedTopics,
        topicIndex: meta.topicIndex,
      );
    } catch (e) {
      state = state.copyWith(
        status: WorkspaceStatus.error,
        errorMessage: e.toString(),
      );
    }
  }

  /// Adds a tag to the workspace
  void addWorkspaceTag(String tag) {
    final clean = tag.trim().replaceAll('#', '');
    if (clean.isEmpty) return;
    if (!state.tags.contains(clean)) {
      final updated = [...state.tags, clean]..sort();
      state = state.copyWith(tags: updated);
    }
  }

  /// Helper to rewrite tags or topics in affected markdown files on disk & open tabs
  Future<void> _rewriteFrontmatterList({
    required List<String> affectedUris,
    required bool isTag,
    required String oldValue,
    String? newValue,
  }) async {
    for (final fileUri in affectedUris) {
      try {
        final content = await _storage.readFile(fileUri);
        final fm = FrontMatterService.parse(content);
        if (fm == null) continue;
        final list = List<String>.from(isTag ? fm.tags : fm.topics);
        list.removeWhere((item) => item.toLowerCase() == oldValue.toLowerCase());
        if (newValue != null && newValue.isNotEmpty && !list.contains(newValue)) {
          list.add(newValue);
        }
        final updatedFm = FrontMatterData(
          title: fm.title,
          date: fm.date,
          dayOfWeek: fm.dayOfWeek,
          mood: fm.mood,
          status: fm.status,
          tags: isTag ? list : fm.tags,
          topics: isTag ? fm.topics : list,
        );
        final updatedContent = FrontMatterService.addOrUpdateFrontMatter(content, updatedFm);
        if (updatedContent != content) {
          await _storage.writeFile(fileUri, updatedContent);
          _ref?.read(editorProvider.notifier).reloadFile(fileUri);
        }
      } catch (_) {
        // Skip unreadable or binary entries
      }
    }
  }

  /// Removes a tag from the workspace (and persists removal to affected .md files)
  void deleteWorkspaceTag(String tag) {
    final clean = tag.trim().replaceAll('#', '');
    final affected = List<String>.from(state.tagIndex[clean] ?? const []);
    final updated = List<String>.from(state.tags)..remove(clean);
    final updatedIndex = Map<String, List<String>>.from(state.tagIndex)..remove(clean);
    state = state.copyWith(tags: updated, tagIndex: updatedIndex);
    if (affected.isNotEmpty) {
      unawaited(_rewriteFrontmatterList(affectedUris: affected, isTag: true, oldValue: clean));
    }
  }

  /// Renames a tag in the workspace (and persists rename to affected .md files)
  void updateWorkspaceTag(String oldTag, String newTag) {
    final cleanOld = oldTag.trim().replaceAll('#', '');
    final cleanNew = newTag.trim().replaceAll('#', '');
    if (cleanNew.isEmpty) return;
    final affected = List<String>.from(state.tagIndex[cleanOld] ?? const []);
    final updated = List<String>.from(state.tags)..remove(cleanOld);
    if (!updated.contains(cleanNew)) {
      updated.add(cleanNew);
    }
    updated.sort();
    final updatedIndex = Map<String, List<String>>.from(state.tagIndex);
    final files = updatedIndex.remove(cleanOld) ?? [];
    updatedIndex[cleanNew] = {...(updatedIndex[cleanNew] ?? const <String>[]), ...files}.toList();
    state = state.copyWith(tags: updated, tagIndex: updatedIndex);
    if (affected.isNotEmpty) {
      unawaited(_rewriteFrontmatterList(affectedUris: affected, isTag: true, oldValue: cleanOld, newValue: cleanNew));
    }
  }

  /// Adds a topic to the workspace
  void addWorkspaceTopic(String topic) {
    final clean = topic.trim().replaceAll('@', '');
    if (clean.isEmpty) return;
    if (!state.topics.contains(clean)) {
      final updated = [...state.topics, clean]..sort();
      state = state.copyWith(topics: updated);
    }
  }

  /// Removes a topic from the workspace (and persists removal to affected .md files)
  void deleteWorkspaceTopic(String topic) {
    final clean = topic.trim().replaceAll('@', '');
    final affected = List<String>.from(state.topicIndex[clean] ?? const []);
    final updated = List<String>.from(state.topics)..remove(clean);
    final updatedIndex = Map<String, List<String>>.from(state.topicIndex)..remove(clean);
    state = state.copyWith(topics: updated, topicIndex: updatedIndex);
    if (affected.isNotEmpty) {
      unawaited(_rewriteFrontmatterList(affectedUris: affected, isTag: false, oldValue: clean));
    }
  }

  /// Renames a topic in the workspace (and persists rename to affected .md files)
  void updateWorkspaceTopic(String oldTopic, String newTopic) {
    final cleanOld = oldTopic.trim().replaceAll('@', '');
    final cleanNew = newTopic.trim().replaceAll('@', '');
    if (cleanNew.isEmpty) return;
    final affected = List<String>.from(state.topicIndex[cleanOld] ?? const []);
    final updated = List<String>.from(state.topics)..remove(cleanOld);
    if (!updated.contains(cleanNew)) {
      updated.add(cleanNew);
    }
    updated.sort();
    final updatedIndex = Map<String, List<String>>.from(state.topicIndex);
    final files = updatedIndex.remove(cleanOld) ?? [];
    updatedIndex[cleanNew] = {...(updatedIndex[cleanNew] ?? const <String>[]), ...files}.toList();
    state = state.copyWith(topics: updated, topicIndex: updatedIndex);
    if (affected.isNotEmpty) {
      unawaited(_rewriteFrontmatterList(affectedUris: affected, isTag: false, oldValue: cleanOld, newValue: cleanNew));
    }
  }

  /// Toggles a directory's expanded state in the tree view
  void toggleDirectoryExpansion(String uri) {
    final expandedDirs = Set<String>.from(state.expandedDirs);
    if (expandedDirs.contains(uri)) {
      expandedDirs.remove(uri);
    } else {
      expandedDirs.add(uri);
    }
    state = state.copyWith(expandedDirs: expandedDirs);
  }

  /// Ensures a directory is expanded in the tree view
  void expandDirectory(String uri) {
    if (!state.expandedDirs.contains(uri)) {
      final expandedDirs = Set<String>.from(state.expandedDirs)..add(uri);
      state = state.copyWith(expandedDirs: expandedDirs);
    }
  }

  /// Selects a file in the workspace
  void selectFile(String uri) {
    state = state.copyWith(selectedFileUri: uri);
  }

  /// Selects a folder in the workspace
  void selectFolder(String? uri) {
    state = state.copyWith(selectedFolderUri: uri);
  }

  /// Clears the currently selected folder
  void clearSelectedFolder() {
    state = state.copyWith(clearSelectedFolder: true);
  }

  /// Creates a new file and refreshes the workspace
  Future<String?> createFile(String dirUri, String name) async {
    try {
      final newUri = await _storage.createFile(dirUri, name);
      expandDirectory(dirUri);
      await refreshWorkspace();
      return newUri;
    } catch (e) {
      state = state.copyWith(
        status: state.fileTree != null ? WorkspaceStatus.loaded : WorkspaceStatus.error,
        errorMessage: e.toString(),
      );
      return null;
    }
  }

  /// Creates a new directory and refreshes the workspace
  Future<String?> createDirectory(String parentUri, String name) async {
    try {
      final newUri = await _storage.createDirectory(parentUri, name);
      expandDirectory(parentUri);
      await refreshWorkspace();
      return newUri;
    } catch (e) {
      state = state.copyWith(
        status: state.fileTree != null ? WorkspaceStatus.loaded : WorkspaceStatus.error,
        errorMessage: e.toString(),
      );
      return null;
    }
  }

  /// Deletes a file or directory and refreshes the workspace
  Future<void> deleteNode(String uri) async {
    try {
      await _storage.deleteNode(uri);
      unawaited(_indexer.removeFile(uri));
      if (state.selectedFolderUri == uri) {
        state = state.copyWith(clearSelectedFolder: true);
      }
      if (state.selectedFileUri == uri) {
        state = state.copyWith(selectedFileUri: null);
      }
      final editor = _ref?.read(editorProvider);
      if (editor != null) {
        final toClose = editor.tabs
            .where((t) => t.uri == uri || t.uri.startsWith('$uri/') || t.uri.startsWith('$uri\\'))
            .map((t) => t.uri)
            .toList();
        for (final tabUri in toClose) {
          _ref?.read(editorProvider.notifier).closeTab(tabUri);
        }
      }
      await refreshWorkspace();
    } catch (e) {
      state = state.copyWith(
        status: state.fileTree != null ? WorkspaceStatus.loaded : WorkspaceStatus.error,
        errorMessage: e.toString(),
      );
    }
  }

  /// Moves a file or directory into a target directory and refreshes
  Future<bool> moveNode(String sourceUri, String targetDirUri) async {
    try {
      final res = await _storage.moveNode(sourceUri, targetDirUri);
      if (res != null) {
        expandDirectory(targetDirUri);
        _ref?.read(editorProvider.notifier).updateFileUri(sourceUri, res);
        await refreshWorkspace();
        return true;
      }
      return false;
    } catch (e) {
      state = state.copyWith(
        status: state.fileTree != null ? WorkspaceStatus.loaded : WorkspaceStatus.error,
        errorMessage: e.toString(),
      );
      return false;
    }
  }

  /// Renames a file or directory and refreshes the workspace
  Future<void> renameNode(String uri, String newName) async {
    try {
      final newUri = await _storage.renameNode(uri, newName);
      if (newUri != null) {
        _ref?.read(editorProvider.notifier).updateFileUri(uri, newUri, newFileName: newName);
      }
      await refreshWorkspace();
    } catch (e) {
      state = state.copyWith(
        status: state.fileTree != null ? WorkspaceStatus.loaded : WorkspaceStatus.error,
        errorMessage: e.toString(),
      );
    }
  }

  /// Creates a daily journal entry with full pre-filled YAML frontmatter
  Future<String?> createDailyJournalEntry({String? customTitle}) async {
    if (state.rootUri == null) return null;
    final now = DateTime.now();
    final dateStr =
        "${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}";
    final fileName = 'Journal Entry - $dateStr.md';
    final title = customTitle ?? 'Journal Entry - $dateStr';

    final frontMatter = FrontMatterService.generateFullFrontMatter(
      title: title,
      date: now,
    );

    try {
      final newUri = await _storage.createFile(state.rootUri!, fileName);
      await _storage.writeFile(newUri, '$frontMatter\n# $title\n\n');
      await refreshWorkspace();
      return newUri;
    } catch (e) {
      state = state.copyWith(
        status: WorkspaceStatus.error,
        errorMessage: e.toString(),
      );
      return null;
    }
  }

  /// Creates a daily journal entry as a `.textbundle` package with full pre-filled YAML frontmatter
  Future<({String mdFilePath, String bundleName})?> createDailyJournalTextBundle({
    String? customTitle,
    String? parentDir,
  }) async {
    final targetDir = parentDir ?? state.selectedFolderUri ?? state.rootUri;
    if (targetDir == null) return null;
    final now = DateTime.now();
    final dateStr =
        "${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}";
    final title = customTitle ?? 'Journal Entry - $dateStr';

    final frontMatter = FrontMatterService.generateFullFrontMatter(
      title: title,
      date: now,
    );

    try {
      final mdFile = await TextBundleService.createTextBundle(
        parentDir: targetDir,
        title: title,
        initialContent: '$frontMatter\n# $title\n\n',
      );
      await refreshWorkspace();
      return (
        mdFilePath: mdFile.path,
        bundleName: p.basename(mdFile.parent.path),
      );
    } catch (e) {
      state = state.copyWith(
        status: WorkspaceStatus.error,
        errorMessage: e.toString(),
      );
      return null;
    }
  }

  /// Incremental update of tags and topics when a file is saved or edited
  void updateFileMetadata(String uri, String content) {
    final frontMatter = FrontMatterService.parse(content);
    final newTags = frontMatter?.tags ?? [];
    final newTopics = frontMatter?.topics ?? [];

    final updatedTagIndex = <String, Set<String>>{};
    state.tagIndex.forEach((k, v) {
      final s = v.toSet()..remove(uri);
      if (s.isNotEmpty) {
        updatedTagIndex[k] = s;
      }
    });
    for (final tag in newTags) {
      final clean = tag.trim().replaceAll('#', '');
      if (clean.isNotEmpty) {
        updatedTagIndex.putIfAbsent(clean, () => <String>{}).add(uri);
      }
    }

    final updatedTopicIndex = <String, Set<String>>{};
    state.topicIndex.forEach((k, v) {
      final s = v.toSet()..remove(uri);
      if (s.isNotEmpty) {
        updatedTopicIndex[k] = s;
      }
    });
    for (final topic in newTopics) {
      final clean = topic.trim().replaceAll('@', '');
      if (clean.isNotEmpty) {
        updatedTopicIndex.putIfAbsent(clean, () => <String>{}).add(uri);
      }
    }

    final mergedTags = {...state.tags, ...updatedTagIndex.keys}.toList()..sort();
    final mergedTopics = {...state.topics, ...updatedTopicIndex.keys}.toList()..sort();
    final newTagIndex = updatedTagIndex.map((k, v) => MapEntry(k, v.toList()));
    final newTopicIndex = updatedTopicIndex.map((k, v) => MapEntry(k, v.toList()));

    // Skip redundant state emission if tags and topics haven't changed
    if (_areListsEqual(state.tags, mergedTags) &&
        _areListsEqual(state.topics, mergedTopics) &&
        _areIndicesEqual(state.tagIndex, newTagIndex) &&
        _areIndicesEqual(state.topicIndex, newTopicIndex)) {
      return;
    }

    state = state.copyWith(
      tags: mergedTags,
      tagIndex: newTagIndex,
      topics: mergedTopics,
      topicIndex: newTopicIndex,
    );
  }

  static bool _areListsEqual(List<String> a, List<String> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static bool _areIndicesEqual(Map<String, List<String>> a, Map<String, List<String>> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      final bVal = b[entry.key];
      if (bVal == null || !_areListsEqual(entry.value, bVal)) return false;
    }
    return true;
  }

  Future<_WorkspaceMetadataIndex> _indexWorkspaceMetadata(FileNode root) async {
    final Map<String, Set<String>> tagMap = {};
    final Map<String, Set<String>> topicMap = {};

    Future<void> scanNode(FileNode node) async {
      if (node.isDirectory) {
        for (final child in node.children) {
          await scanNode(child);
        }
      } else if (node.name.toLowerCase().endsWith('.md')) {
        try {
          final content = await _storage.readFile(node.uri);
          final frontMatter = FrontMatterService.parse(content);
          if (frontMatter != null) {
            for (final tag in frontMatter.tags) {
              final clean = tag.trim().replaceAll('#', '');
              if (clean.isNotEmpty) {
                tagMap.putIfAbsent(clean, () => <String>{}).add(node.uri);
              }
            }
            for (final topic in frontMatter.topics) {
              final clean = topic.trim().replaceAll('@', '');
              if (clean.isNotEmpty) {
                topicMap.putIfAbsent(clean, () => <String>{}).add(node.uri);
              }
            }
          }
        } catch (_) {}
      }
    }

    await scanNode(root);

    final tags = tagMap.keys.toList()..sort();
    final topics = topicMap.keys.toList()..sort();
    final tagIndex = tagMap.map((k, v) => MapEntry(k, v.toList()));
    final topicIndex = topicMap.map((k, v) => MapEntry(k, v.toList()));

    return _WorkspaceMetadataIndex(
      tags: tags,
      tagIndex: tagIndex,
      topics: topics,
      topicIndex: topicIndex,
    );
  }
}

class _WorkspaceMetadataIndex {
  final List<String> tags;
  final Map<String, List<String>> tagIndex;
  final List<String> topics;
  final Map<String, List<String>> topicIndex;

  _WorkspaceMetadataIndex({
    required this.tags,
    required this.tagIndex,
    required this.topics,
    required this.topicIndex,
  });
}
