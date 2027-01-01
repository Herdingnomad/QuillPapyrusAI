import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:quill_papyrus_ai/models/diff_model.dart';
import 'package:quill_papyrus_ai/providers/editor_provider.dart';

class DiffState {
  final InlineDiffProposal? proposal;
  final bool isApplying;

  const DiffState({
    this.proposal,
    this.isApplying = false,
  });

  bool get hasActiveDiff => proposal != null;

  DiffState copyWith({
    InlineDiffProposal? Function()? proposal,
    bool? isApplying,
  }) {
    return DiffState(
      proposal: proposal != null ? proposal() : this.proposal,
      isApplying: isApplying ?? this.isApplying,
    );
  }
}

final diffProvider = StateNotifierProvider<DiffNotifier, DiffState>((ref) {
  return DiffNotifier(ref);
});

class DiffNotifier extends StateNotifier<DiffState> {
  final Ref _ref;

  DiffNotifier(this._ref) : super(const DiffState());

  void showProposal(InlineDiffProposal proposal) {
    state = state.copyWith(proposal: () => proposal);
  }

  void clearProposal() {
    state = state.copyWith(proposal: () => null);
  }

  bool _ensureTargetTabActive(InlineDiffProposal proposal) {
    final targetUri = proposal.targetDocUri;
    if (targetUri == null) return _ref.read(editorProvider).activeTab != null;

    final editor = _ref.read(editorProvider);
    if (editor.activeTab?.uri == targetUri) return true;

    // If the target file is already visible in one of the dual panes, focus that pane
    // rather than replacing the focused pane's document.
    final visibleSlot = editor.slotForUri(targetUri);
    if (visibleSlot != null) {
      _ref.read(editorProvider.notifier).setFocusedSlot(visibleSlot);
      return true;
    }

    final idx = editor.tabs.indexWhere((t) => t.uri == targetUri);
    if (idx == -1) return false;

    _ref.read(editorProvider.notifier).switchTab(idx);
    return true;
  }

  void acceptDiff() {
    final proposal = state.proposal;
    if (proposal == null) return;

    if (!_ensureTargetTabActive(proposal)) {
      clearProposal();
      return;
    }

    final editor = _ref.read(editorProvider);
    final activeTab = editor.activeTab;
    if (activeTab == null) return;

    final content = activeTab.content;
    if (proposal.selectionStart >= 0 &&
        proposal.selectionStart <= proposal.selectionEnd &&
        proposal.selectionEnd <= content.length) {
      final updatedContent = content.replaceRange(
        proposal.selectionStart,
        proposal.selectionEnd,
        proposal.proposedText,
      );
      _ref.read(editorProvider.notifier).updateContentForUri(activeTab.uri, updatedContent);
      if (proposal.proposedText.isNotEmpty) {
        _ref.read(editorProvider.notifier).highlightRange(
          offset: proposal.selectionStart,
          length: proposal.proposedText.length,
          isReplacement: true,
          targetSlot: _ref.read(editorProvider).slotForUri(activeTab.uri),
        );
      }
    } else {
      // Fallback: replace target substring if range shifted
      final fallbackIdx = content.indexOf(proposal.originalText);
      final updatedContent = content.replaceFirst(proposal.originalText, proposal.proposedText);
      _ref.read(editorProvider.notifier).updateContentForUri(activeTab.uri, updatedContent);
      if (fallbackIdx != -1 && proposal.proposedText.isNotEmpty) {
        _ref.read(editorProvider.notifier).highlightRange(
          offset: fallbackIdx,
          length: proposal.proposedText.length,
          isReplacement: true,
          targetSlot: _ref.read(editorProvider).slotForUri(activeTab.uri),
        );
      }
    }

    clearProposal();
  }

  void rejectDiff() {
    clearProposal();
  }

  /// Inserts the proposed content directly below the target/selection without replacing original text
  void insertProposedBelow() {
    final proposal = state.proposal;
    if (proposal == null) return;

    if (!_ensureTargetTabActive(proposal)) {
      clearProposal();
      return;
    }

    final editor = _ref.read(editorProvider);
    final activeTab = editor.activeTab;
    if (activeTab == null) return;

    final content = activeTab.content;
    final insertPos = proposal.selectionEnd.clamp(0, content.length);
    final needsLeadingNewline = insertPos > 0 && !content.substring(0, insertPos).endsWith('\n');
    final prefix = needsLeadingNewline ? '\n\n' : '\n';
    final insertion = '$prefix${proposal.proposedText}\n';

    final updatedContent = content.replaceRange(insertPos, insertPos, insertion);
    _ref.read(editorProvider.notifier).updateContentForUri(activeTab.uri, updatedContent);

    clearProposal();
  }
}
