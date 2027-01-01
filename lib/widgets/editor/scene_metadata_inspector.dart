import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:quill_papyrus_ai/models/manuscript_metadata.dart';
import 'package:quill_papyrus_ai/providers/editor_provider.dart';
import 'package:quill_papyrus_ai/providers/theme_provider.dart';
import 'package:quill_papyrus_ai/theme/gruvbox_theme.dart';

class SceneMetadataInspector extends ConsumerStatefulWidget {
  const SceneMetadataInspector({super.key});

  @override
  ConsumerState<SceneMetadataInspector> createState() => _SceneMetadataInspectorState();
}

class _SceneMetadataInspectorState extends ConsumerState<SceneMetadataInspector> {
  late TextEditingController _titleController;
  late TextEditingController _povController;
  late TextEditingController _timelineController;
  late TextEditingController _targetController;
  late TextEditingController _synopsisController;
  late FocusNode _titleFocus;
  late FocusNode _povFocus;
  late FocusNode _timelineFocus;
  late FocusNode _targetFocus;
  late FocusNode _synopsisFocus;
  SceneDraftStatus _status = SceneDraftStatus.draft;

  String? _loadedUri;
  String? _lastSyncedContent;

  @override
  void initState() {
    super.initState();
    _titleController = TextEditingController();
    _povController = TextEditingController();
    _timelineController = TextEditingController();
    _targetController = TextEditingController();
    _synopsisController = TextEditingController();
    _titleFocus = FocusNode();
    _povFocus = FocusNode();
    _timelineFocus = FocusNode();
    _targetFocus = FocusNode();
    _synopsisFocus = FocusNode();
  }

  @override
  void dispose() {
    _titleController.dispose();
    _povController.dispose();
    _timelineController.dispose();
    _targetController.dispose();
    _synopsisController.dispose();
    _titleFocus.dispose();
    _povFocus.dispose();
    _timelineFocus.dispose();
    _targetFocus.dispose();
    _synopsisFocus.dispose();
    super.dispose();
  }

  void _syncFromActiveDoc() {
    final activeTab = ref.read(editorProvider).activeTab;
    if (activeTab == null) return;

    final uriChanged = activeTab.uri != _loadedUri;
    final contentChanged = activeTab.content != _lastSyncedContent;
    if (uriChanged || contentChanged) {
      _loadedUri = activeTab.uri;
      _lastSyncedContent = activeTab.content;
      final meta = ManuscriptMetadata.extractFromMarkdown(activeTab.content, fallbackTitle: activeTab.fileName);
      if (uriChanged || !_titleFocus.hasFocus) _titleController.text = meta.title;
      if (uriChanged || !_povFocus.hasFocus) _povController.text = meta.pov ?? '';
      if (uriChanged || !_timelineFocus.hasFocus) _timelineController.text = meta.timeline ?? '';
      if (uriChanged || !_targetFocus.hasFocus) {
        _targetController.text = meta.targetWords != null ? meta.targetWords.toString() : '';
      }
      if (uriChanged || !_synopsisFocus.hasFocus) _synopsisController.text = meta.synopsis ?? '';
      _status = meta.status;
    }
  }

  void _applyMetadata() {
    final activeTab = ref.read(editorProvider).activeTab;
    if (activeTab == null) return;

    final existing = ManuscriptMetadata.extractFromMarkdown(activeTab.content, fallbackTitle: activeTab.fileName);
    final updated = existing.copyWith(
      title: _titleController.text.trim().isNotEmpty ? _titleController.text.trim() : activeTab.fileName,
      pov: _povController.text.trim().isNotEmpty ? _povController.text.trim() : null,
      timeline: _timelineController.text.trim().isNotEmpty ? _timelineController.text.trim() : null,
      status: _status,
      targetWords: int.tryParse(_targetController.text.trim()),
      synopsis: _synopsisController.text.trim().isNotEmpty ? _synopsisController.text.trim() : null,
      clearSynopsis: _synopsisController.text.trim().isEmpty,
    );

    final newContent = updated.applyToMarkdown(activeTab.content);
    _lastSyncedContent = newContent;
    ref.read(editorProvider.notifier).updateContent(newContent);
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(themeProvider);
    _syncFromActiveDoc();
    final activeTab = ref.watch(editorProvider).activeTab;

    if (activeTab == null) {
      return Center(
        child: Text(
          'Open a file to inspect metadata',
          style: TextStyle(color: GruvboxColors.gray, fontSize: 13),
        ),
      );
    }

    return Container(
      color: GruvboxColors.bg,
      padding: const EdgeInsets.all(12.0),
      child: ListView(
        children: [
          Row(
            children: [
              Icon(Icons.tune, color: GruvboxColors.yellow, size: 18),
              const SizedBox(width: 6),
              Text(
                'Document Metadata',
                style: TextStyle(
                  color: GruvboxColors.fg0,
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Title
          _buildField(
            label: 'Title',
            controller: _titleController,
            focusNode: _titleFocus,
            hint: 'e.g. Project Overview',
            onChanged: (_) => _applyMetadata(),
          ),

          // Category / Owner
          _buildField(
            label: 'POV / Context',
            controller: _povController,
            focusNode: _povFocus,
            hint: 'e.g. Character POV, Personal, Work',
            onChanged: (_) => _applyMetadata(),
          ),

          // Timeline / Calendar Date
          _buildField(
            label: 'Date / Timeline',
            controller: _timelineController,
            focusNode: _timelineFocus,
            hint: 'e.g. 2026-11-26',
            onChanged: (_) => _applyMetadata(),
          ),

          // Draft Status
          const SizedBox(height: 8),
          Text(
            'Draft Status',
            style: TextStyle(color: GruvboxColors.fgMuted, fontSize: 11, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 4),
          Row(
            children: SceneDraftStatus.values.map((s) {
              final isSelected = s == _status;
              Color color;
              switch (s) {
                case SceneDraftStatus.idea:
                  color = GruvboxColors.fgMuted;
                  break;
                case SceneDraftStatus.draft:
                  color = GruvboxColors.accent;
                  break;
                case SceneDraftStatus.revised:
                  color = GruvboxColors.orange;
                  break;
                case SceneDraftStatus.polished:
                  color = GruvboxColors.green;
                  break;
              }

              return Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2.0),
                  child: InkWell(
                    onTap: () {
                      setState(() => _status = s);
                      _applyMetadata();
                    },
                    borderRadius: BorderRadius.circular(4),
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      decoration: BoxDecoration(
                        color: isSelected ? color.withValues(alpha: 0.25) : GruvboxColors.bg1,
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(
                          color: isSelected ? color : GruvboxColors.bg3,
                          width: isSelected ? 1.5 : 1,
                        ),
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        s.label,
                        style: TextStyle(
                          color: isSelected ? color : GruvboxColors.gray,
                          fontSize: 10,
                          fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }).toList(),
          ),

          // Target Word Count
          const SizedBox(height: 12),
          _buildField(
            label: 'Target Word Count',
            controller: _targetController,
            focusNode: _targetFocus,
            hint: 'e.g. 2500',
            keyboardType: TextInputType.number,
            onChanged: (_) => _applyMetadata(),
          ),

          // Summary
          const SizedBox(height: 8),
          Text(
            'Summary',
            style: TextStyle(color: GruvboxColors.fgMuted, fontSize: 11, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 4),
          Container(
            height: 90,
            decoration: BoxDecoration(
              color: GruvboxColors.bg1,
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: GruvboxColors.bg3),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: TextField(
              controller: _synopsisController,
              focusNode: _synopsisFocus,
              maxLines: null,
              expands: true,
              style: TextStyle(color: GruvboxColors.fg, fontSize: 12),
              cursorColor: GruvboxColors.accent,
              decoration: InputDecoration(
                isDense: true,
                hintText: 'Brief summary or synopsis...',
                hintStyle: TextStyle(color: GruvboxColors.fgMuted, fontSize: 12),
                border: InputBorder.none,
              ),
              onChanged: (_) => _applyMetadata(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildField({
    required String label,
    required TextEditingController controller,
    FocusNode? focusNode,
    required String hint,
    TextInputType? keyboardType,
    required ValueChanged<String> onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(color: GruvboxColors.fgMuted, fontSize: 11, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 4),
          Container(
            constraints: const BoxConstraints(minHeight: 36),
            decoration: BoxDecoration(
              color: GruvboxColors.bg1,
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: GruvboxColors.bg3),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 8),
            alignment: Alignment.center,
            child: TextField(
              controller: controller,
              focusNode: focusNode,
              keyboardType: keyboardType,
              style: TextStyle(color: GruvboxColors.fg, fontSize: 12),
              cursorColor: GruvboxColors.accent,
              decoration: InputDecoration(
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(vertical: 8),
                hintText: hint,
                hintStyle: TextStyle(color: GruvboxColors.fgMuted, fontSize: 11),
                border: InputBorder.none,
              ),
              onChanged: onChanged,
            ),
          ),
        ],
      ),
    );
  }
}
