import 'package:equatable/equatable.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:quill_papyrus_ai/services/database_service.dart';
import 'package:quill_papyrus_ai/theme/app_typography.dart';

/// User-selectable paper-grain surface intensity for the editor canvas.
enum PaperGrainIntensity {
  off('off', 'Off', 0.0),
  subtle('subtle', 'Subtle', 0.06),
  medium('medium', 'Medium', 0.12),
  classic('classic', 'Classic', 0.20);

  final String id;
  final String label;
  final double value;

  const PaperGrainIntensity(this.id, this.label, this.value);

  static PaperGrainIntensity fromId(String? id) {
    for (final v in values) {
      if (v.id == id) return v;
    }
    return PaperGrainIntensity.medium;
  }
}

class LayoutState with Equatable {
  final bool isLeftPaneVisible;
  final bool isRightPaneVisible;
  final double leftPaneWidth;
  final double rightPaneWidth;
  final bool isZenMode;
  final bool isReadableLineLength;
  final EditorFontFamily editorFont;
  final PaperGrainIntensity paperGrain;
  final double dualPaneSplitRatio;

  const LayoutState({
    this.isLeftPaneVisible = true,
    this.isRightPaneVisible = false,
    this.leftPaneWidth = LayoutNotifier.defaultLeftWidth,
    this.rightPaneWidth = LayoutNotifier.defaultRightWidth,
    this.isZenMode = false,
    this.isReadableLineLength = false,
    this.editorFont = EditorFontFamily.literaryProse,
    this.paperGrain = PaperGrainIntensity.medium,
    this.dualPaneSplitRatio = LayoutNotifier.defaultDualPaneSplitRatio,
  });

  bool get isFocusMode => !isLeftPaneVisible && !isRightPaneVisible && !isZenMode;

  LayoutState copyWith({
    bool? isLeftPaneVisible,
    bool? isRightPaneVisible,
    double? leftPaneWidth,
    double? rightPaneWidth,
    bool? isZenMode,
    bool? isReadableLineLength,
    EditorFontFamily? editorFont,
    PaperGrainIntensity? paperGrain,
    double? dualPaneSplitRatio,
  }) {
    return LayoutState(
      isLeftPaneVisible: isLeftPaneVisible ?? this.isLeftPaneVisible,
      isRightPaneVisible: isRightPaneVisible ?? this.isRightPaneVisible,
      leftPaneWidth: leftPaneWidth ?? this.leftPaneWidth,
      rightPaneWidth: rightPaneWidth ?? this.rightPaneWidth,
      isZenMode: isZenMode ?? this.isZenMode,
      isReadableLineLength: isReadableLineLength ?? this.isReadableLineLength,
      editorFont: editorFont ?? this.editorFont,
      paperGrain: paperGrain ?? this.paperGrain,
      dualPaneSplitRatio: dualPaneSplitRatio ?? this.dualPaneSplitRatio,
    );
  }

  @override
  List<Object?> get props => [
        isLeftPaneVisible,
        isRightPaneVisible,
        leftPaneWidth,
        rightPaneWidth,
        isZenMode,
        isReadableLineLength,
        editorFont,
        paperGrain,
        dualPaneSplitRatio,
      ];
}

class LayoutNotifier extends StateNotifier<LayoutState> {
  static const double defaultLeftWidth = 240.0;
  static const double defaultRightWidth = 300.0;
  static const double minLeftWidth = 140.0;
  static const double maxLeftWidth = 640.0;
  static const double minRightWidth = 180.0;
  static const double maxRightWidth = 760.0;
  static const double defaultDualPaneSplitRatio = 0.5;
  static const double minDualPaneSplitRatio = 0.25;
  static const double maxDualPaneSplitRatio = 0.75;

  bool _preZenLeftVisible = true;
  bool _preZenRightVisible = false;
  bool _hasSavedDualSidebarState = false;
  bool _preDualLeftVisible = true;
  bool _preDualRightVisible = false;

  LayoutNotifier() : super(const LayoutState()) {
    _loadPersistedSettings();
  }

  /// Reloads persisted layout & typography preferences from SQLite (e.g. after backup restore).
  Future<void> reloadFromDatabase() => _loadPersistedSettings();

  Future<void> _loadPersistedSettings() async {
    try {
      final leftWidthStr = await DatabaseService.instance.getSetting('left_pane_width');
      final rightWidthStr = await DatabaseService.instance.getSetting('right_pane_width');
      final readableStr = await DatabaseService.instance.getSetting('readable_line_length');
      final fontStr = await DatabaseService.instance.getSetting('editor_font_family');
      final grainStr = await DatabaseService.instance.getSetting('paper_grain_intensity');
      final splitRatioStr = await DatabaseService.instance.getSetting('dual_pane_split_ratio');

      double? leftW = leftWidthStr != null ? double.tryParse(leftWidthStr) : null;
      double? rightW = rightWidthStr != null ? double.tryParse(rightWidthStr) : null;

      // Migrate legacy fractional widths to fixed pixel widths so sidebars don't bloat on wide windows
      if (leftW == null) {
        final legacyLeftStr = await DatabaseService.instance.getSetting('left_pane_fraction');
        final legacyLeft = legacyLeftStr != null ? double.tryParse(legacyLeftStr) : null;
        if (legacyLeft != null) {
          leftW = (legacyLeft * 1100.0).clamp(minLeftWidth, 420.0);
        }
      }
      if (rightW == null) {
        final legacyRightStr = await DatabaseService.instance.getSetting('right_pane_fraction');
        final legacyRight = legacyRightStr != null ? double.tryParse(legacyRightStr) : null;
        if (legacyRight != null) {
          rightW = (legacyRight * 1100.0).clamp(minRightWidth, 480.0);
        }
      }

      final bool? persistedReadable = readableStr == null ? null : (readableStr == 'true');
      final persistedFont = fontStr != null ? EditorFontFamily.fromId(fontStr) : null;
      final persistedGrain = grainStr != null ? PaperGrainIntensity.fromId(grainStr) : null;
      final persistedSplitRatio =
          splitRatioStr != null ? double.tryParse(splitRatioStr) : null;

      if (leftW != null ||
          rightW != null ||
          persistedReadable != null ||
          persistedFont != null ||
          persistedGrain != null ||
          persistedSplitRatio != null) {
        state = state.copyWith(
          leftPaneWidth: leftW?.clamp(minLeftWidth, maxLeftWidth),
          rightPaneWidth: rightW?.clamp(minRightWidth, maxRightWidth),
          isReadableLineLength: persistedReadable,
          editorFont: persistedFont,
          paperGrain: persistedGrain,
          dualPaneSplitRatio:
              persistedSplitRatio?.clamp(minDualPaneSplitRatio, maxDualPaneSplitRatio),
        );
      }
    } catch (_) {}
  }

  Future<void> persistPaneWidths() async {
    try {
      await DatabaseService.instance.setSetting('left_pane_width', state.leftPaneWidth.toString());
      await DatabaseService.instance.setSetting('right_pane_width', state.rightPaneWidth.toString());
    } catch (_) {}
  }

  Future<void> _persistReadableLineLength(bool enabled) async {
    try {
      await DatabaseService.instance.setSetting('readable_line_length', enabled.toString());
    } catch (_) {}
  }

  Future<void> setEditorFont(EditorFontFamily font) async {
    state = state.copyWith(editorFont: font);
    try {
      await DatabaseService.instance.setSetting('editor_font_family', font.id);
    } catch (_) {}
  }

  Future<void> cycleEditorFont() async {
    const all = EditorFontFamily.values;
    final nextIdx = (all.indexOf(state.editorFont) + 1) % all.length;
    await setEditorFont(all[nextIdx]);
  }

  void toggleLeftPane() {
    _hasSavedDualSidebarState = false;
    state = state.copyWith(isLeftPaneVisible: !state.isLeftPaneVisible);
  }

  void toggleRightPane() {
    _hasSavedDualSidebarState = false;
    state = state.copyWith(isRightPaneVisible: !state.isRightPaneVisible);
  }

  void setLeftPaneVisible(bool visible) {
    _hasSavedDualSidebarState = false;
    state = state.copyWith(isLeftPaneVisible: visible);
  }

  void setRightPaneVisible(bool visible) {
    _hasSavedDualSidebarState = false;
    state = state.copyWith(isRightPaneVisible: visible);
  }

  /// Automatically collapses open sidebars when entering dual-pane split on
  /// medium-width screens (680–1100dp), saving prior visibility so it restores on exit.
  void collapseSidebarsForDualPane() {
    if (state.isZenMode) return;
    if (!state.isLeftPaneVisible && !state.isRightPaneVisible) return;
    if (!_hasSavedDualSidebarState) {
      _preDualLeftVisible = state.isLeftPaneVisible;
      _preDualRightVisible = state.isRightPaneVisible;
      _hasSavedDualSidebarState = true;
    }
    state = state.copyWith(
      isLeftPaneVisible: false,
      isRightPaneVisible: false,
    );
  }

  /// Restores sidebars that were automatically collapsed for dual-pane split,
  /// unless the user manually toggled them or entered Zen Mode.
  void restoreSidebarsAfterDualPane() {
    if (!_hasSavedDualSidebarState) return;
    _hasSavedDualSidebarState = false;
    if (state.isZenMode) return;
    state = state.copyWith(
      isLeftPaneVisible: _preDualLeftVisible,
      isRightPaneVisible: _preDualRightVisible,
    );
  }

  void updateDualPaneSplitRatio(double ratio) {
    final clamped = ratio.clamp(minDualPaneSplitRatio, maxDualPaneSplitRatio);
    state = state.copyWith(dualPaneSplitRatio: clamped);
  }

  Future<void> persistDualPaneSplitRatio() async {
    try {
      await DatabaseService.instance.setSetting(
        'dual_pane_split_ratio',
        state.dualPaneSplitRatio.toString(),
      );
    } catch (_) {}
  }

  void resetDualPaneSplitRatio() {
    state = state.copyWith(dualPaneSplitRatio: defaultDualPaneSplitRatio);
    persistDualPaneSplitRatio();
  }

  void toggleReadableLineLength() {
    final next = !state.isReadableLineLength;
    state = state.copyWith(isReadableLineLength: next);
    _persistReadableLineLength(next);
  }

  void setReadableLineLength(bool enabled) {
    state = state.copyWith(isReadableLineLength: enabled);
    _persistReadableLineLength(enabled);
  }

  Future<void> setPaperGrain(PaperGrainIntensity intensity) async {
    state = state.copyWith(paperGrain: intensity);
    try {
      await DatabaseService.instance.setSetting('paper_grain_intensity', intensity.id);
    } catch (_) {}
  }

  Future<void> cyclePaperGrain() async {
    const all = PaperGrainIntensity.values;
    final nextIdx = (all.indexOf(state.paperGrain) + 1) % all.length;
    await setPaperGrain(all[nextIdx]);
  }

  void toggleFocusMode() {
    if (state.isFocusMode || state.isZenMode) {
      state = state.copyWith(
        isLeftPaneVisible: _preZenLeftVisible,
        isRightPaneVisible: _preZenRightVisible,
        isZenMode: false,
      );
    } else {
      _preZenLeftVisible = state.isLeftPaneVisible;
      _preZenRightVisible = state.isRightPaneVisible;
      state = state.copyWith(
        isLeftPaneVisible: false,
        isRightPaneVisible: false,
        isZenMode: false,
      );
    }
  }

  void toggleZenMode() {
    if (state.isZenMode) {
      state = state.copyWith(
        isZenMode: false,
        isLeftPaneVisible: _preZenLeftVisible,
        isRightPaneVisible: _preZenRightVisible,
      );
    } else {
      _preZenLeftVisible = state.isLeftPaneVisible;
      _preZenRightVisible = state.isRightPaneVisible;
      state = state.copyWith(
        isZenMode: true,
        isLeftPaneVisible: false,
        isRightPaneVisible: false,
      );
    }
  }

  void exitZenMode() {
    if (state.isZenMode) {
      state = state.copyWith(
        isZenMode: false,
        isLeftPaneVisible: _preZenLeftVisible,
        isRightPaneVisible: _preZenRightVisible,
      );
    }
  }

  void updateLeftWidth(double widthPx) {
    final clamped = widthPx.clamp(minLeftWidth, maxLeftWidth);
    state = state.copyWith(leftPaneWidth: clamped);
  }

  void updateRightWidth(double widthPx) {
    final clamped = widthPx.clamp(minRightWidth, maxRightWidth);
    state = state.copyWith(rightPaneWidth: clamped);
  }

  void resetLeftWidth() {
    state = state.copyWith(leftPaneWidth: defaultLeftWidth);
    persistPaneWidths();
  }

  void resetRightWidth() {
    state = state.copyWith(rightPaneWidth: defaultRightWidth);
    persistPaneWidths();
  }
}

final layoutProvider = StateNotifierProvider<LayoutNotifier, LayoutState>((ref) {
  return LayoutNotifier();
});
