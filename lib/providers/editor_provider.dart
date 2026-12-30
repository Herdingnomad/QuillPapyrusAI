import 'dart:async';
import 'dart:io';
import 'package:equatable/equatable.dart';
import 'package:flutter/material.dart' show Color, TextRange;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:quill_papyrus_ai/models/editor_tab.dart';
import 'package:quill_papyrus_ai/models/file_node.dart';
import 'package:quill_papyrus_ai/services/database_service.dart';
import 'package:quill_papyrus_ai/services/frontmatter_service.dart';
import 'package:quill_papyrus_ai/services/saf_storage_service.dart';
import 'package:path/path.dart' as p;
import 'package:quill_papyrus_ai/services/skill_service.dart';
import 'package:quill_papyrus_ai/services/textbundle_service.dart';
import 'package:quill_papyrus_ai/services/widget_service.dart';
import 'package:quill_papyrus_ai/providers/skill_provider.dart';
import 'package:quill_papyrus_ai/providers/workspace_provider.dart';

/// Available modes for the editor view
enum EditorViewMode { live, source, split, preview }

/// Pane slot inside the editor workspace for single-pane or side-by-side dual editing
enum EditorPaneSlot { primary, secondary }

/// Alias for backwards compatibility if referenced
typedef ViewMode = EditorViewMode;

/// State object representing the editor tabs and view configuration
class EditorState with Equatable {
  final List<EditorTab> tabs;
  final int activeTabIndex;
  final String? primaryTabUri;
  final String? secondaryTabUri;
  final EditorPaneSlot focusedSlot;
  final EditorViewMode viewMode;
  final EditorViewMode secondaryViewMode;
  final int cursorLine;
  final int cursorColumn;
  final TextRange? activeHighlightRange;
  final Color? activeHighlightColor;
  final bool isReplacementHighlight;
  final int highlightVersion;
  final EditorPaneSlot? activeHighlightSlot;
  final String? lastSaveError;

  const EditorState({
    this.tabs = const [],
    this.activeTabIndex = -1,
    this.primaryTabUri,
    this.secondaryTabUri,
    this.focusedSlot = EditorPaneSlot.primary,
    this.viewMode = EditorViewMode.live,
    this.secondaryViewMode = EditorViewMode.live,
    this.cursorLine = 1,
    this.cursorColumn = 1,
    this.activeHighlightRange,
    this.activeHighlightColor,
    this.isReplacementHighlight = false,
    this.highlightVersion = 0,
    this.activeHighlightSlot,
    this.lastSaveError,
  });

  EditorTab? get activeTab =>
      (activeTabIndex >= 0 && activeTabIndex < tabs.length) ? tabs[activeTabIndex] : null;

  EditorTab? get primaryTab {
    if (primaryTabUri != null) {
      for (final t in tabs) {
        if (t.uri == primaryTabUri) return t;
      }
    }
    return activeTab;
  }

  EditorTab? get secondaryTab {
    if (secondaryTabUri == null) return null;
    for (final t in tabs) {
      if (t.uri == secondaryTabUri) return t;
    }
    return null;
  }

  bool get isDualPaneOpen => secondaryTabUri != null && secondaryTab != null;

  EditorTab? tabForSlot(EditorPaneSlot slot) =>
      slot == EditorPaneSlot.secondary ? secondaryTab : primaryTab;

  EditorViewMode viewModeForSlot(EditorPaneSlot slot) =>
      slot == EditorPaneSlot.secondary ? secondaryViewMode : viewMode;

  EditorViewMode get focusedViewMode =>
      (isDualPaneOpen && focusedSlot == EditorPaneSlot.secondary)
          ? secondaryViewMode
          : viewMode;

  EditorPaneSlot? slotForUri(String uri) {
    if (primaryTab?.uri == uri) return EditorPaneSlot.primary;
    if (isDualPaneOpen && secondaryTab?.uri == uri) return EditorPaneSlot.secondary;
    return null;
  }

  List<EditorTab> get openTabs => tabs;

  String? get activeFileUri => activeTab?.uri;

  int get wordCount {
    final content = activeTab?.content;
    if (content == null || content.trim().isEmpty) return 0;
    return content.trim().split(RegExp(r'\s+')).length;
  }

  EditorState copyWith({
    List<EditorTab>? tabs,
    int? activeTabIndex,
    String? primaryTabUri,
    bool clearPrimaryTabUri = false,
    String? secondaryTabUri,
    bool clearSecondaryTabUri = false,
    EditorPaneSlot? focusedSlot,
    EditorViewMode? viewMode,
    EditorViewMode? secondaryViewMode,
    int? cursorLine,
    int? cursorColumn,
    TextRange? activeHighlightRange,
    bool clearHighlightRange = false,
    Color? activeHighlightColor,
    bool isReplacementHighlight = false,
    bool? overrideIsReplacementHighlight,
    int? highlightVersion,
    EditorPaneSlot? activeHighlightSlot,
    bool clearHighlightSlot = false,
    String? lastSaveError,
    bool clearSaveError = false,
  }) {
    return EditorState(
      tabs: tabs ?? this.tabs,
      activeTabIndex: activeTabIndex ?? this.activeTabIndex,
      primaryTabUri: clearPrimaryTabUri ? null : (primaryTabUri ?? this.primaryTabUri),
      secondaryTabUri: clearSecondaryTabUri ? null : (secondaryTabUri ?? this.secondaryTabUri),
      focusedSlot: focusedSlot ?? this.focusedSlot,
      viewMode: viewMode ?? this.viewMode,
      secondaryViewMode: secondaryViewMode ?? this.secondaryViewMode,
      cursorLine: cursorLine ?? this.cursorLine,
      cursorColumn: cursorColumn ?? this.cursorColumn,
      activeHighlightRange: clearHighlightRange
          ? null
          : (activeHighlightRange ?? this.activeHighlightRange),
      activeHighlightColor: clearHighlightRange
          ? null
          : (activeHighlightColor ?? this.activeHighlightColor),
      isReplacementHighlight: clearHighlightRange
          ? false
          : (overrideIsReplacementHighlight ?? this.isReplacementHighlight),
      highlightVersion: highlightVersion ?? this.highlightVersion,
      activeHighlightSlot: clearHighlightSlot || clearHighlightRange
          ? null
          : (activeHighlightSlot ?? this.activeHighlightSlot),
      lastSaveError: clearSaveError ? null : (lastSaveError ?? this.lastSaveError),
    );
  }

  @override
  List<Object?> get props => [
        tabs,
        activeTabIndex,
        primaryTabUri,
        secondaryTabUri,
        focusedSlot,
        viewMode,
        secondaryViewMode,
        cursorLine,
        cursorColumn,
        activeHighlightRange,
        activeHighlightColor,
        isReplacementHighlight,
        highlightVersion,
        activeHighlightSlot,
        lastSaveError,
      ];
}

/// Main editor provider for managing tabs and content
final editorProvider = StateNotifierProvider<EditorNotifier, EditorState>((ref) {
  return EditorNotifier(
    ref.read(safStorageServiceProvider),
    onFileSaved: (uri, content) {
      final workspaceNotifier = ref.read(workspaceProvider.notifier);
      workspaceNotifier.updateFileMetadata(uri, content);
      unawaited(workspaceNotifier.reindexFile(uri, content));
      final bundleRoot = TextBundleService.bundleRootForFile(uri);
      final fileName = bundleRoot != null ? p.basename(bundleRoot) : p.basename(uri);
      ref.read(widgetServiceProvider).updateWidgetData(
            title: fileName,
            snippet: WidgetService.extractCleanSnippet(content),
            filePath: uri,
          );
      if (SkillService.isSkillFilePath(uri)) {
        ref.read(skillProvider.notifier).refreshSkills();
      }
    },
  );
});

/// Notifier for managing open editor tabs, their content, and saving files
class EditorNotifier extends StateNotifier<EditorState> {
  final SafStorageService _storage;
  final void Function(String uri, String content)? onFileSaved;

  static const Duration hotExitDebounceDuration = Duration(milliseconds: 150);
  static const Duration writeBackDebounceDuration = Duration(milliseconds: 1500);

  final Map<String, Timer> _hotExitTimers = {};
  final Map<String, Timer> _writeBackTimers = {};

  EditorNotifier(this._storage, {this.onFileSaved}) : super(const EditorState());

  void _scheduleHotExitDraft(String uri, String content, int cursorPosition) {
    _hotExitTimers[uri]?.cancel();
    _hotExitTimers[uri] = Timer(hotExitDebounceDuration, () async {
      _hotExitTimers.remove(uri);
      await DatabaseService.instance.upsertDraft(uri, content, cursorPosition: cursorPosition);
    });
  }

  void _scheduleDebouncedWriteBack(String uri) {
    _writeBackTimers[uri]?.cancel();
    _writeBackTimers[uri] = Timer(writeBackDebounceDuration, () async {
      _writeBackTimers.remove(uri);
      await _performAtomicWriteBack(uri);
    });
  }

  /// Safely marks [savedText] as the persisted `savedContent` for [uri] WITHOUT
  /// overwriting any newer keystrokes typed while the async disk write was in flight.
  Future<void> _markContentSaved(
    String uri,
    String savedText, {
    bool rescheduleIfDirty = true,
  }) async {
    final preIndex = state.tabs.indexWhere((t) => t.uri == uri);
    if (preIndex == -1) return;

    if (state.tabs[preIndex].content == savedText) {
      await DatabaseService.instance.deleteDraft(uri);
    }

    final postIndex = state.tabs.indexWhere((t) => t.uri == uri);
    if (postIndex == -1) return;

    final liveTab = state.tabs[postIndex];
    final newTabs = List<EditorTab>.from(state.tabs);
    newTabs[postIndex] = liveTab.copyWith(savedContent: savedText);
    state = state.copyWith(tabs: newTabs);

    if (rescheduleIfDirty && liveTab.content != savedText) {
      _scheduleDebouncedWriteBack(uri);
    }
  }

  Future<void> _performAtomicWriteBack(String uri) async {
    final index = state.tabs.indexWhere((t) => t.uri == uri);
    if (index == -1) return;
    final tab = state.tabs[index];
    if (tab.isBinaryViewer || tab.content == tab.savedContent) {
      await DatabaseService.instance.deleteDraft(uri);
      return;
    }

    final contentToSave = tab.content;
    try {
      await _storage.writeFile(tab.uri, contentToSave);
      await _markContentSaved(tab.uri, contentToSave);
      if (state.lastSaveError != null) {
        state = state.copyWith(clearSaveError: true);
      }
      onFileSaved?.call(tab.uri, contentToSave);
    } catch (e) {
      state = state.copyWith(lastSaveError: 'Failed to save ${tab.fileName}: $e');
    }
  }

  /// Flushes all pending write-backs and hot-exit drafts to disk immediately
  Future<void> flushPendingWrites() async {
    for (final timer in _hotExitTimers.values) {
      timer.cancel();
    }
    _hotExitTimers.clear();

    for (final timer in _writeBackTimers.values) {
      timer.cancel();
    }
    _writeBackTimers.clear();

    final snapshot = List<EditorTab>.from(state.tabs);
    for (final tab in snapshot) {
      if (!tab.isBinaryViewer && tab.content != tab.savedContent) {
        final contentToSave = tab.content;
        try {
          await _storage.writeFile(tab.uri, contentToSave);
          await _markContentSaved(tab.uri, contentToSave, rescheduleIfDirty: false);
          onFileSaved?.call(tab.uri, contentToSave);
        } catch (_) {}
      }
    }
  }

  /// Reads content via SAF, checks for uncommitted Hot Exit draft, adds tab or switches to existing tab
  Future<void> openFile(
    String uri,
    String fileName, {
    EditorPaneSlot? targetSlot,
  }) async {
    var resolvedUri = uri;
    var resolvedName = fileName;
    if (TextBundleService.isTextBundlePath(uri) && Directory(uri).existsSync()) {
      final mdFile = await TextBundleService.findMarkdownFile(uri);
      if (mdFile != null) {
        resolvedUri = mdFile.path;
        resolvedName = p.basename(uri);
      }
    }

    final index = state.tabs.indexWhere((tab) => tab.uri == resolvedUri || p.equals(tab.uri, resolvedUri));
    if (index != -1) {
      if (targetSlot == EditorPaneSlot.secondary) {
        openTabInSlot(index, EditorPaneSlot.secondary);
      } else {
        switchTab(index, slot: targetSlot);
      }
      return;
    }

    final lowerName = resolvedName.toLowerCase();
    final isBinary = lowerName.endsWith('.pdf') ||
        lowerName.endsWith('.zip') ||
        lowerName.endsWith('.textpack') ||
        lowerName.endsWith('.wav') ||
        lowerName.endsWith('.m4a') ||
        lowerName.endsWith('.aac') ||
        lowerName.endsWith('.mp3') ||
        lowerName.endsWith('.ogg') ||
        lowerName.endsWith('.flac') ||
        lowerName.endsWith('.png') ||
        lowerName.endsWith('.jpg') ||
        lowerName.endsWith('.jpeg') ||
        lowerName.endsWith('.webp') ||
        lowerName.endsWith('.gif') ||
        lowerName.endsWith('.bmp') ||
        lowerName.endsWith('.heic') ||
        lowerName.endsWith('.heif');

    EditorTab tabToAdd;
    try {
      final diskContent = isBinary ? resolvedUri : await _storage.readFile(resolvedUri);
      String initialContent = diskContent;
      String savedContent = diskContent;
      int cursor = 0;

      if (!isBinary) {
        final draft = await DatabaseService.instance.getDraft(resolvedUri);
        if (draft != null) {
          final draftContent = draft['content'] as String?;
          if (draftContent != null && draftContent != diskContent) {
            initialContent = draftContent;
            cursor = (draft['cursor_position'] as int?) ?? 0;
            // savedContent remains diskContent so tab shows unsaved dirty dot
          } else {
            await DatabaseService.instance.deleteDraft(resolvedUri);
          }
        }
      }

      tabToAdd = EditorTab(
        uri: resolvedUri,
        fileName: resolvedName,
        content: initialContent,
        savedContent: savedContent,
        cursorPosition: cursor,
      );
    } catch (e) {
      // Create empty tab on error
      tabToAdd = EditorTab(
        uri: resolvedUri,
        fileName: resolvedName,
        content: isBinary ? resolvedUri : '',
        savedContent: isBinary ? resolvedUri : '',
      );
    }

    final newTabs = [...state.tabs, tabToAdd];
    final newIndex = newTabs.length - 1;
    final openInSecondary = (targetSlot == EditorPaneSlot.secondary && state.tabs.isNotEmpty) ||
        (targetSlot == null && state.isDualPaneOpen && state.focusedSlot == EditorPaneSlot.secondary);

    if (openInSecondary) {
      final existingPrimaryUri = state.primaryTab?.uri ?? state.tabs.first.uri;
      final normalizedPrimaryView =
          state.viewMode == EditorViewMode.split ? EditorViewMode.live : state.viewMode;
      final normalizedSecondaryView =
          state.secondaryViewMode == EditorViewMode.split
              ? EditorViewMode.live
              : state.secondaryViewMode;
      state = state.copyWith(
        tabs: newTabs,
        activeTabIndex: newIndex,
        primaryTabUri: existingPrimaryUri,
        secondaryTabUri: tabToAdd.uri,
        focusedSlot: EditorPaneSlot.secondary,
        viewMode: normalizedPrimaryView,
        secondaryViewMode: normalizedSecondaryView,
      );
    } else {
      state = state.copyWith(
        tabs: newTabs,
        activeTabIndex: newIndex,
        primaryTabUri: tabToAdd.uri,
        focusedSlot: EditorPaneSlot.primary,
      );
    }
  }

  /// Opens a file directly into the side-by-side secondary editor pane.
  Future<void> openFileInSecondary(String uri, String fileName) {
    return openFile(uri, fileName, targetSlot: EditorPaneSlot.secondary);
  }

  /// Assigns an already-open tab at [index] to [slot].
  /// Keeps two distinct documents side-by-side: if the tab is currently displayed
  /// in the opposite slot, focuses or swaps gracefully instead of duplicating it.
  void openTabInSlot(int index, EditorPaneSlot slot) {
    if (index < 0 || index >= state.tabs.length) return;
    final targetTab = state.tabs[index];

    if (slot == EditorPaneSlot.secondary) {
      final currentPrimary = state.primaryTab;
      if (currentPrimary == null) {
        state = state.copyWith(
          activeTabIndex: index,
          primaryTabUri: targetTab.uri,
          clearSecondaryTabUri: true,
          focusedSlot: EditorPaneSlot.primary,
        );
        return;
      }
      if (currentPrimary.uri == targetTab.uri) {
        // Same file is already in primary: if dual-pane is open, swap panes; else just focus primary.
        if (state.isDualPaneOpen) {
          swapPanes();
        } else {
          setFocusedSlot(EditorPaneSlot.primary);
        }
        return;
      }
      final normalizedPrimaryView =
          state.viewMode == EditorViewMode.split ? EditorViewMode.live : state.viewMode;
      final normalizedSecondaryView =
          state.secondaryViewMode == EditorViewMode.split
              ? EditorViewMode.live
              : state.secondaryViewMode;
      state = state.copyWith(
        activeTabIndex: index,
        primaryTabUri: currentPrimary.uri,
        secondaryTabUri: targetTab.uri,
        focusedSlot: EditorPaneSlot.secondary,
        viewMode: normalizedPrimaryView,
        secondaryViewMode: normalizedSecondaryView,
      );
      return;
    }

    // Assigning to primary slot
    if (state.isDualPaneOpen && state.secondaryTabUri == targetTab.uri) {
      swapPanes();
      return;
    }
    state = state.copyWith(
      activeTabIndex: index,
      primaryTabUri: targetTab.uri,
      focusedSlot: EditorPaneSlot.primary,
    );
  }

  /// Toggles side-by-side dual-pane mode. When opening, picks the next open tab
  /// that differs from the primary document. Returns whether dual-pane is now open.
  bool toggleDualPaneWithNextTab() {
    if (state.isDualPaneOpen) {
      closeSecondaryPane();
      return false;
    }
    if (state.tabs.length < 2) return false;
    final primaryUri = state.primaryTab?.uri;
    final primaryIdx = primaryUri != null
        ? state.tabs.indexWhere((t) => t.uri == primaryUri)
        : state.activeTabIndex;
    final candidateIdx = primaryIdx >= 0
        ? (primaryIdx + 1) % state.tabs.length
        : 1;
    if (state.tabs[candidateIdx].uri == primaryUri) return false;
    openTabInSlot(candidateIdx, EditorPaneSlot.secondary);
    return true;
  }

  /// Switches keyboard & studio focus between primary and secondary panes.
  void setFocusedSlot(EditorPaneSlot slot) {
    if (slot == EditorPaneSlot.secondary && !state.isDualPaneOpen) {
      return;
    }
    final targetTab = state.tabForSlot(slot);
    if (targetTab == null) return;
    final targetIdx = state.tabs.indexWhere((t) => t.uri == targetTab.uri);
    if (targetIdx == -1) return;
    if (state.focusedSlot == slot && state.activeTabIndex == targetIdx) return;
    state = state.copyWith(
      focusedSlot: slot,
      activeTabIndex: targetIdx,
    );
  }

  /// Swaps the documents and view modes between the left (primary) and right (secondary) panes.
  void swapPanes() {
    if (!state.isDualPaneOpen) return;
    final oldPrimaryUri = state.primaryTab?.uri;
    final oldSecondaryUri = state.secondaryTab?.uri;
    if (oldPrimaryUri == null || oldSecondaryUri == null) return;

    final nextFocusedUri =
        state.focusedSlot == EditorPaneSlot.primary ? oldSecondaryUri : oldPrimaryUri;
    final nextActiveIdx = state.tabs.indexWhere((t) => t.uri == nextFocusedUri);

    state = state.copyWith(
      primaryTabUri: oldSecondaryUri,
      secondaryTabUri: oldPrimaryUri,
      viewMode: state.secondaryViewMode,
      secondaryViewMode: state.viewMode,
      activeTabIndex: nextActiveIdx >= 0 ? nextActiveIdx : state.activeTabIndex,
    );
  }

  /// Exits dual-pane split while keeping the secondary document open as a background tab.
  void closeSecondaryPane() {
    if (!state.isDualPaneOpen) return;
    final primaryUri = state.primaryTab?.uri;
    final primaryIdx = primaryUri != null
        ? state.tabs.indexWhere((t) => t.uri == primaryUri)
        : (state.tabs.isNotEmpty ? 0 : -1);
    state = state.copyWith(
      clearSecondaryTabUri: true,
      focusedSlot: EditorPaneSlot.primary,
      activeTabIndex: primaryIdx >= 0 ? primaryIdx : (state.tabs.isNotEmpty ? 0 : -1),
    );
  }

  /// Reloads the file content from disk for a specific URI if open
  Future<void> reloadFile(String uri) async {
    final index = state.tabs.indexWhere((tab) => tab.uri == uri);
    if (index == -1) return;
    if (state.tabs[index].isBinaryViewer) return;
    try {
      final content = await _storage.readFile(uri);
      final updatedTab = state.tabs[index].copyWith(
        content: content,
        savedContent: content,
      );
      final newTabs = List<EditorTab>.from(state.tabs);
      newTabs[index] = updatedTab;
      state = state.copyWith(tabs: newTabs);
    } catch (_) {}
  }

  /// Reloads the currently active tab from disk
  Future<void> reloadCurrentTab() async {
    final active = state.activeTab;
    if (active != null) {
      await reloadFile(active.uri);
    }
  }

  /// Computes the changed `(offset, length)` span in [next] relative to [previous].
  static ({int offset, int length}) computeChangedSpan(String previous, String next) {
    int prefix = 0;
    final minLen = previous.length < next.length ? previous.length : next.length;
    while (prefix < minLen && previous.codeUnitAt(prefix) == next.codeUnitAt(prefix)) {
      prefix++;
    }

    int suffix = 0;
    while (suffix < (previous.length - prefix) &&
        suffix < (next.length - prefix) &&
        previous.codeUnitAt(previous.length - 1 - suffix) ==
            next.codeUnitAt(next.length - 1 - suffix)) {
      suffix++;
    }

    final changedLength = (next.length - prefix - suffix).clamp(0, next.length - prefix);
    return (offset: prefix, length: changedLength);
  }

  /// Reloads all open non-PDF tabs whose on-disk content changed externally (e.g. via AI tools).
  /// Preserves the prior content on the tab's undo stack and highlights the changed span on the active tab.
  Future<void> reloadModifiedTabsFromDisk() async {
    bool changed = false;
    TextRange? activeChangeRange;
    final newTabs = List<EditorTab>.from(state.tabs);
    for (int i = 0; i < newTabs.length; i++) {
      final tab = newTabs[i];
      if (tab.isBinaryViewer) continue;
      try {
        final diskContent = await _storage.readFile(tab.uri);
        if (diskContent != tab.savedContent) {
          var nextUndo = [...tab.undoStack, tab.content];
          if (nextUndo.length > 50) {
            nextUndo = nextUndo.sublist(nextUndo.length - 50);
          }
          newTabs[i] = tab.copyWith(
            content: diskContent,
            savedContent: diskContent,
            undoStack: nextUndo,
            redoStack: const [],
          );
          if (i == state.activeTabIndex) {
            final span = computeChangedSpan(tab.content, diskContent);
            if (span.length > 0) {
              activeChangeRange = TextRange(
                start: span.offset,
                end: span.offset + span.length,
              );
            }
          }
          await DatabaseService.instance.deleteDraft(tab.uri);
          changed = true;
        }
      } catch (_) {}
    }
    if (changed) {
      if (activeChangeRange != null) {
        state = state.copyWith(
          tabs: newTabs,
          activeHighlightRange: activeChangeRange,
          overrideIsReplacementHighlight: true,
          highlightVersion: state.highlightVersion + 1,
          activeHighlightSlot: state.focusedSlot,
        );
      } else {
        state = state.copyWith(tabs: newTabs);
      }
    }
  }

  /// Convenience method for opening a FileNode
  Future<void> openFileNode(FileNode node) async {
    await openFile(node.uri, node.name);
  }

  /// Removes the tab at index or with tabId, flushes changes if dirty, and adjusts activeTabIndex gracefully
  Future<void> closeTab(dynamic target) async {
    int index = -1;
    if (target is int) {
      index = target;
    } else if (target is String) {
      index = state.tabs.indexWhere((t) => t.uri == target || t.id == target);
    }

    if (index < 0 || index >= state.tabs.length) {
      return;
    }

    final tabToClose = state.tabs[index];
    _hotExitTimers[tabToClose.uri]?.cancel();
    _hotExitTimers.remove(tabToClose.uri);
    _writeBackTimers[tabToClose.uri]?.cancel();
    _writeBackTimers.remove(tabToClose.uri);

    // Update in-memory state synchronously for instant UI responsiveness
    final newTabs = List<EditorTab>.from(state.tabs)..removeAt(index);
    final closedUri = tabToClose.uri;
    final wasDual = state.isDualPaneOpen;
    final wasPrimary = state.primaryTab?.uri == closedUri;
    final wasSecondary = state.secondaryTabUri == closedUri;

    String? nextPrimaryUri = state.primaryTab?.uri;
    String? nextSecondaryUri = state.secondaryTabUri;
    EditorPaneSlot nextFocused = state.focusedSlot;
    EditorViewMode nextPrimaryView = state.viewMode;
    int newIndex = state.activeTabIndex;

    if (newTabs.isEmpty) {
      newIndex = -1;
      nextPrimaryUri = null;
      nextSecondaryUri = null;
      nextFocused = EditorPaneSlot.primary;
    } else if (wasDual && wasSecondary) {
      // Closing the secondary file exits split and keeps focus on primary
      nextSecondaryUri = null;
      nextFocused = EditorPaneSlot.primary;
      newIndex = nextPrimaryUri != null
          ? newTabs.indexWhere((t) => t.uri == nextPrimaryUri)
          : 0;
      if (newIndex < 0) {
        newIndex = 0;
        nextPrimaryUri = newTabs[0].uri;
      }
    } else if (wasDual && wasPrimary) {
      // Closing the primary file promotes secondary to primary and exits split
      nextPrimaryUri = nextSecondaryUri;
      nextSecondaryUri = null;
      nextPrimaryView = state.secondaryViewMode;
      nextFocused = EditorPaneSlot.primary;
      newIndex = nextPrimaryUri != null
          ? newTabs.indexWhere((t) => t.uri == nextPrimaryUri)
          : 0;
      if (newIndex < 0) {
        newIndex = 0;
        nextPrimaryUri = newTabs[0].uri;
      }
    } else {
      if (newIndex >= index) {
        newIndex = (newIndex - 1).clamp(0, newTabs.length - 1);
      } else if (newIndex >= newTabs.length) {
        newIndex = newTabs.length - 1;
      }
      if (!wasDual) {
        nextPrimaryUri = newTabs[newIndex].uri;
      } else {
        // Closed a background tab while dual-pane is open; re-sync activeTabIndex to focused slot
        final focusedUri = nextFocused == EditorPaneSlot.secondary
            ? nextSecondaryUri
            : nextPrimaryUri;
        final syncedIdx = focusedUri != null
            ? newTabs.indexWhere((t) => t.uri == focusedUri)
            : -1;
        if (syncedIdx >= 0) {
          newIndex = syncedIdx;
        }
      }
    }

    state = state.copyWith(
      tabs: newTabs,
      activeTabIndex: newIndex,
      primaryTabUri: nextPrimaryUri,
      clearPrimaryTabUri: nextPrimaryUri == null,
      secondaryTabUri: nextSecondaryUri,
      clearSecondaryTabUri: nextSecondaryUri == null,
      focusedSlot: nextFocused,
      viewMode: nextPrimaryView,
    );

    // If tab had unsaved changes, flush to disk asynchronously
    if (!tabToClose.isPdf && tabToClose.content != tabToClose.savedContent) {
      try {
        await _storage.writeFile(tabToClose.uri, tabToClose.content);
        await DatabaseService.instance.deleteDraft(tabToClose.uri);
        onFileSaved?.call(tabToClose.uri, tabToClose.content);
      } catch (_) {}
    } else {
      await DatabaseService.instance.deleteDraft(tabToClose.uri);
    }
  }

  /// Closes the currently active tab
  Future<void> closeActiveTab() {
    if (state.activeTabIndex >= 0 && state.activeTabIndex < state.tabs.length) {
      return closeTab(state.activeTabIndex);
    }
    return Future.value();
  }

  /// Cycles to the next open tab (wrapping around)
  void nextTab() {
    if (state.tabs.length <= 1) return;
    final nextIndex = (state.activeTabIndex + 1) % state.tabs.length;
    switchTab(nextIndex);
  }

  /// Cycles to the previous open tab (wrapping around)
  void previousTab() {
    if (state.tabs.length <= 1) return;
    final prevIndex = (state.activeTabIndex - 1 + state.tabs.length) % state.tabs.length;
    switchTab(prevIndex);
  }

  /// Closes all tabs except the specified index (flushing dirty tabs to disk)
  Future<void> closeOtherTabs(int keepIndex) async {
    if (keepIndex < 0 || keepIndex >= state.tabs.length) return;
    final toClose = <EditorTab>[];
    for (int i = 0; i < state.tabs.length; i++) {
      if (i != keepIndex) toClose.add(state.tabs[i]);
    }
    final keptTab = state.tabs[keepIndex];
    for (final tab in toClose) {
      _hotExitTimers[tab.uri]?.cancel();
      _hotExitTimers.remove(tab.uri);
      _writeBackTimers[tab.uri]?.cancel();
      _writeBackTimers.remove(tab.uri);
    }
    state = state.copyWith(
      tabs: [keptTab],
      activeTabIndex: 0,
      primaryTabUri: keptTab.uri,
      clearSecondaryTabUri: true,
      focusedSlot: EditorPaneSlot.primary,
    );
    for (final tab in toClose) {
      if (!tab.isBinaryViewer && tab.content != tab.savedContent) {
        try {
          await _storage.writeFile(tab.uri, tab.content);
          await DatabaseService.instance.deleteDraft(tab.uri);
          onFileSaved?.call(tab.uri, tab.content);
        } catch (e) {
          state = state.copyWith(lastSaveError: 'Failed to save ${tab.fileName}: $e');
        }
      } else {
        await DatabaseService.instance.deleteDraft(tab.uri);
      }
    }
  }

  /// Closes all tabs to the right of the specified index (flushing dirty tabs to disk)
  Future<void> closeTabsToTheRight(int fromIndex) async {
    if (fromIndex < 0 || fromIndex >= state.tabs.length - 1) return;
    final toClose = state.tabs.sublist(fromIndex + 1);
    final newTabs = state.tabs.sublist(0, fromIndex + 1);
    final newActive = state.activeTabIndex > fromIndex ? fromIndex : state.activeTabIndex;
    for (final tab in toClose) {
      _hotExitTimers[tab.uri]?.cancel();
      _hotExitTimers.remove(tab.uri);
      _writeBackTimers[tab.uri]?.cancel();
      _writeBackTimers.remove(tab.uri);
    }
    final remainingUris = newTabs.map((t) => t.uri).toSet();
    final keepPrimary = state.primaryTab?.uri != null && remainingUris.contains(state.primaryTab!.uri)
        ? state.primaryTab!.uri
        : newTabs[newActive].uri;
    final keepSecondary =
        state.secondaryTabUri != null && remainingUris.contains(state.secondaryTabUri)
            ? state.secondaryTabUri
            : null;
    final nextFocused =
        keepSecondary == null ? EditorPaneSlot.primary : state.focusedSlot;
    final syncedActive = nextFocused == EditorPaneSlot.secondary && keepSecondary != null
        ? newTabs.indexWhere((t) => t.uri == keepSecondary)
        : newTabs.indexWhere((t) => t.uri == keepPrimary);

    state = state.copyWith(
      tabs: newTabs,
      activeTabIndex: syncedActive >= 0 ? syncedActive : newActive,
      primaryTabUri: keepPrimary,
      secondaryTabUri: keepSecondary,
      clearSecondaryTabUri: keepSecondary == null,
      focusedSlot: nextFocused,
    );
    for (final tab in toClose) {
      if (!tab.isBinaryViewer && tab.content != tab.savedContent) {
        try {
          await _storage.writeFile(tab.uri, tab.content);
          await DatabaseService.instance.deleteDraft(tab.uri);
          onFileSaved?.call(tab.uri, tab.content);
        } catch (e) {
          state = state.copyWith(lastSaveError: 'Failed to save ${tab.fileName}: $e');
        }
      } else {
        await DatabaseService.instance.deleteDraft(tab.uri);
      }
    }
  }

  /// Sets the currently active tab by index or tabId (scoped to [slot] or focused slot in dual-pane)
  void switchTab(dynamic target, {EditorPaneSlot? slot}) {
    int index = -1;
    if (target is int) {
      index = target;
    } else if (target is String) {
      index = state.tabs.indexWhere((t) => t.uri == target || t.id == target);
    }

    if (index < 0 || index >= state.tabs.length) return;
    final targetTab = state.tabs[index];

    if (!state.isDualPaneOpen) {
      state = state.copyWith(
        activeTabIndex: index,
        primaryTabUri: targetTab.uri,
        focusedSlot: EditorPaneSlot.primary,
      );
      return;
    }

    final effectiveSlot = slot ?? state.focusedSlot;
    // If the requested file is already open in the opposite pane, just focus that pane
    if (effectiveSlot == EditorPaneSlot.primary && state.secondaryTabUri == targetTab.uri) {
      setFocusedSlot(EditorPaneSlot.secondary);
      return;
    }
    if (effectiveSlot == EditorPaneSlot.secondary && state.primaryTab?.uri == targetTab.uri) {
      setFocusedSlot(EditorPaneSlot.primary);
      return;
    }

    if (effectiveSlot == EditorPaneSlot.secondary) {
      state = state.copyWith(
        activeTabIndex: index,
        secondaryTabUri: targetTab.uri,
        focusedSlot: EditorPaneSlot.secondary,
      );
    } else {
      state = state.copyWith(
        activeTabIndex: index,
        primaryTabUri: targetTab.uri,
        focusedSlot: EditorPaneSlot.primary,
      );
    }
  }

  /// Updates the content of the currently active tab
  void updateActiveTabContent(String content, {bool recordUndo = true}) =>
      updateContent(content, recordUndo: recordUndo);

  /// Saves the active tab to disk
  Future<void> saveCurrentTab() => saveActiveFile();

  /// Updates the content of a specific tab by URI (safe for dual-pane simultaneous editing)
  void updateContentForUri(String uri, String content, {bool recordUndo = true}) {
    final index = state.tabs.indexWhere((t) => t.uri == uri);
    if (index < 0 || index >= state.tabs.length) return;

    final newTabs = List<EditorTab>.from(state.tabs);
    final targetTab = newTabs[index];

    if (targetTab.content == content) return;

    List<String> newUndoStack = targetTab.undoStack;
    if (recordUndo) {
      newUndoStack = [...targetTab.undoStack, targetTab.content];
      if (newUndoStack.length > 50) {
        newUndoStack = newUndoStack.sublist(newUndoStack.length - 50);
      }
    }

    newTabs[index] = targetTab.copyWith(
      content: content,
      undoStack: newUndoStack,
      redoStack: recordUndo ? const [] : targetTab.redoStack,
    );

    state = state.copyWith(tabs: newTabs);

    // Two-tier persistence engine:
    // Tier 1: Micro-debounced instant Hot Exit snapshot to SQLite (150ms)
    // Tier 2: Debounced atomic write-back to disk (1500ms)
    if (!targetTab.isBinaryViewer) {
      _scheduleHotExitDraft(targetTab.uri, content, targetTab.cursorPosition);
      _scheduleDebouncedWriteBack(targetTab.uri);
    }
  }

  /// Updates the content of the currently active tab
  void updateContent(String content, {bool recordUndo = true}) {
    final activeTab = state.activeTab;
    if (activeTab == null) return;
    updateContentForUri(activeTab.uri, content, recordUndo: recordUndo);
  }

  /// Undoes the last change for a specific tab URI
  void undoForUri(String uri) {
    final index = state.tabs.indexWhere((t) => t.uri == uri);
    if (index < 0 || index >= state.tabs.length) return;

    final newTabs = List<EditorTab>.from(state.tabs);
    final targetTab = newTabs[index];

    if (targetTab.undoStack.isEmpty) return;

    final previousContent = targetTab.undoStack.last;
    final newUndoStack = List<String>.from(targetTab.undoStack)..removeLast();
    final newRedoStack = [...targetTab.redoStack, targetTab.content];

    newTabs[index] = targetTab.copyWith(
      content: previousContent,
      undoStack: newUndoStack,
      redoStack: newRedoStack,
    );

    state = state.copyWith(
      tabs: newTabs,
      clearHighlightRange: true,
    );
    _scheduleDebouncedWriteBack(targetTab.uri);
  }

  /// Undoes the last change in the currently active tab
  void undo() {
    final activeTab = state.activeTab;
    if (activeTab == null) return;
    undoForUri(activeTab.uri);
  }

  /// Redoes the last undone change for a specific tab URI
  void redoForUri(String uri) {
    final index = state.tabs.indexWhere((t) => t.uri == uri);
    if (index < 0 || index >= state.tabs.length) return;

    final newTabs = List<EditorTab>.from(state.tabs);
    final targetTab = newTabs[index];

    if (targetTab.redoStack.isEmpty) return;

    final nextContent = targetTab.redoStack.last;
    final newRedoStack = List<String>.from(targetTab.redoStack)..removeLast();
    final newUndoStack = [...targetTab.undoStack, targetTab.content];

    newTabs[index] = targetTab.copyWith(
      content: nextContent,
      undoStack: newUndoStack,
      redoStack: newRedoStack,
    );

    state = state.copyWith(
      tabs: newTabs,
      clearHighlightRange: true,
    );
    _scheduleDebouncedWriteBack(targetTab.uri);
  }

  /// Redoes the last undone change in the currently active tab
  void redo() {
    final activeTab = state.activeTab;
    if (activeTab == null) return;
    redoForUri(activeTab.uri);
  }

  /// Updates cursor line and column
  void updateCursor(int line, int column) {
    state = state.copyWith(cursorLine: line, cursorColumn: column);
  }

  /// Updates cursor line and column only when [slot] is the currently focused pane
  void updateCursorForSlot(EditorPaneSlot slot, int line, int column) {
    if (state.isDualPaneOpen && slot != state.focusedSlot) return;
    updateCursor(line, column);
  }

  /// Updates the cursor position for the currently active tab
  void updateCursorPosition(int position) {
    if (state.activeTabIndex < 0 || state.activeTabIndex >= state.tabs.length) {
      return;
    }

    final newTabs = List<EditorTab>.from(state.tabs);
    final activeTab = newTabs[state.activeTabIndex];

    newTabs[state.activeTabIndex] = activeTab.copyWith(cursorPosition: position);

    state = state.copyWith(tabs: newTabs);
  }

  /// Sets a target range to highlight and focus in the editor canvas
  void highlightRange({
    required int offset,
    required int length,
    Color? color,
    bool isReplacement = false,
    EditorPaneSlot? targetSlot,
  }) {
    state = state.copyWith(
      activeHighlightRange: TextRange(start: offset, end: offset + length),
      activeHighlightColor: color,
      overrideIsReplacementHighlight: isReplacement,
      highlightVersion: state.highlightVersion + 1,
      activeHighlightSlot: targetSlot ?? state.focusedSlot,
    );
  }

  /// Clears any active highlight range
  void clearHighlight() {
    state = state.copyWith(
      clearHighlightRange: true,
      clearHighlightSlot: true,
    );
  }

  /// Writes content via SAF for a specific tab URI
  Future<void> saveFileByUri(String uri) async {
    final index = state.tabs.indexWhere((t) => t.uri == uri);
    if (index < 0 || index >= state.tabs.length) return;

    final targetTab = state.tabs[index];
    if (targetTab.isBinaryViewer || targetTab.content == targetTab.savedContent) {
      await DatabaseService.instance.deleteDraft(targetTab.uri);
      return;
    }

    final contentToSave = targetTab.content;
    try {
      _hotExitTimers[targetTab.uri]?.cancel();
      _hotExitTimers.remove(targetTab.uri);
      _writeBackTimers[targetTab.uri]?.cancel();
      _writeBackTimers.remove(targetTab.uri);

      await _storage.writeFile(targetTab.uri, contentToSave);
      await _markContentSaved(targetTab.uri, contentToSave);
      onFileSaved?.call(targetTab.uri, contentToSave);
    } catch (_) {}
  }

  /// Writes content via SAF for the active tab and updates savedContent state
  Future<void> saveActiveFile() async {
    final activeTab = state.activeTab;
    if (activeTab == null) return;
    await saveFileByUri(activeTab.uri);
  }

  /// Saves all dirty tabs
  Future<void> saveAllFiles() async {
    final snapshot = List<EditorTab>.from(state.tabs);
    for (final tab in snapshot) {
      if (!tab.isBinaryViewer && tab.content != tab.savedContent) {
        final contentToSave = tab.content;
        try {
          _hotExitTimers[tab.uri]?.cancel();
          _hotExitTimers.remove(tab.uri);
          _writeBackTimers[tab.uri]?.cancel();
          _writeBackTimers.remove(tab.uri);

          await _storage.writeFile(tab.uri, contentToSave);
          await _markContentSaved(tab.uri, contentToSave);
          onFileSaved?.call(tab.uri, contentToSave);
        } catch (_) {}
      }
    }
  }

  /// Toggles live/source/split/preview view mode for a specific slot
  void setViewModeForSlot(EditorPaneSlot slot, EditorViewMode mode) {
    final normalizedMode =
        (state.isDualPaneOpen && mode == EditorViewMode.split) ? EditorViewMode.live : mode;
    if (slot == EditorPaneSlot.secondary) {
      state = state.copyWith(secondaryViewMode: normalizedMode);
    } else {
      state = state.copyWith(viewMode: normalizedMode);
    }
  }

  /// Toggles live/source/split/preview view mode on the currently focused pane
  void setViewMode(EditorViewMode mode) {
    setViewModeForSlot(
      state.isDualPaneOpen ? state.focusedSlot : EditorPaneSlot.primary,
      mode,
    );
  }

  /// Inserts or updates full structured YAML frontmatter at line 1 of the active document
  void insertFrontMatterInActiveFile({
    String? title,
    DateTime? date,
    String? dayOfWeek,
    String? mood,
    List<String>? tags,
    List<String>? topics,
    String? status,
  }) {
    if (state.activeTabIndex < 0 || state.activeTabIndex >= state.tabs.length) {
      return;
    }

    final activeTab = state.tabs[state.activeTabIndex];
    final defaultTitle = title ?? activeTab.fileName.replaceAll(
      RegExp(r'\.(textbundle|markdown|md)$', caseSensitive: false),
      '',
    );

    final updatedContent = FrontMatterService.insertOrUpdateFullFrontMatter(
      activeTab.content,
      title: defaultTitle,
      date: date,
      dayOfWeek: dayOfWeek,
      mood: mood,
      tags: tags,
      topics: topics,
      status: status,
    );

    updateContent(updatedContent);
    onFileSaved?.call(activeTab.uri, updatedContent);
  }

  /// Toggles a tag in the currently open file's YAML frontmatter.
  /// Returns whether the tag is now attached (true/false), or null if no file is open.
  bool? toggleTagInActiveFile(String tag) {
    if (state.activeTabIndex < 0 || state.activeTabIndex >= state.tabs.length) {
      return null;
    }

    final activeTab = state.tabs[state.activeTabIndex];
    final updatedContent = FrontMatterService.toggleTag(activeTab.content, tag);
    updateContent(updatedContent);
    final isNowActive = FrontMatterService.hasTag(updatedContent, tag);
    onFileSaved?.call(activeTab.uri, updatedContent);
    return isNowActive;
  }

  /// Checks if active file has given tag
  bool activeFileHasTag(String tag) {
    if (state.activeTabIndex < 0 || state.activeTabIndex >= state.tabs.length) {
      return false;
    }
    final activeTab = state.tabs[state.activeTabIndex];
    return FrontMatterService.hasTag(activeTab.content, tag);
  }

  /// Toggles a topic in the currently open file's YAML frontmatter.
  /// Returns whether the topic is now attached (true/false), or null if no file is open.
  bool? toggleTopicInActiveFile(String topic) {
    if (state.activeTabIndex < 0 || state.activeTabIndex >= state.tabs.length) {
      return null;
    }

    final activeTab = state.tabs[state.activeTabIndex];
    final updatedContent = FrontMatterService.toggleTopic(activeTab.content, topic);
    updateContent(updatedContent);
    final isNowActive = FrontMatterService.hasTopic(updatedContent, topic);
    onFileSaved?.call(activeTab.uri, updatedContent);
    return isNowActive;
  }

  /// Checks if active file has given topic
  bool activeFileHasTopic(String topic) {
    if (state.activeTabIndex < 0 || state.activeTabIndex >= state.tabs.length) {
      return false;
    }
    final activeTab = state.tabs[state.activeTabIndex];
    return FrontMatterService.hasTopic(activeTab.content, topic);
  }

  /// Handle drag reorder of tabs
  void reorderTab(int oldIndex, int newIndex) {
    if (oldIndex < 0 ||
        oldIndex >= state.tabs.length ||
        newIndex < 0 ||
        newIndex > state.tabs.length) {
      return;
    }

    final newTabs = List<EditorTab>.from(state.tabs);
    final tab = newTabs.removeAt(oldIndex);

    if (newIndex > oldIndex) {
      newIndex -= 1;
    }

    newTabs.insert(newIndex, tab);

    int activeIndex = state.activeTabIndex;
    if (activeIndex == oldIndex) {
      activeIndex = newIndex;
    } else if (activeIndex > oldIndex && activeIndex <= newIndex) {
      activeIndex -= 1;
    } else if (activeIndex < oldIndex && activeIndex >= newIndex) {
      activeIndex += 1;
    }

    state = state.copyWith(tabs: newTabs, activeTabIndex: activeIndex);
  }

  /// Updates the URI and fileName of an open tab when a file is moved or renamed
  void updateFileUri(String oldUri, String newUri, {String? newFileName}) {
    final index = state.tabs.indexWhere((t) => t.uri == oldUri);
    if (index != -1) {
      final oldTab = state.tabs[index];
      final fileName = newFileName ?? p.basename(newUri);
      final newTabs = List<EditorTab>.from(state.tabs);
      newTabs[index] = oldTab.copyWith(
        uri: newUri,
        fileName: fileName,
      );
      state = state.copyWith(
        tabs: newTabs,
        primaryTabUri: state.primaryTabUri == oldUri ? newUri : state.primaryTabUri,
        secondaryTabUri: state.secondaryTabUri == oldUri ? newUri : state.secondaryTabUri,
      );
    }
  }

  @override
  void dispose() {
    for (final timer in _hotExitTimers.values) {
      timer.cancel();
    }
    _hotExitTimers.clear();
    for (final timer in _writeBackTimers.values) {
      timer.cancel();
    }
    _writeBackTimers.clear();
    super.dispose();
  }
}
