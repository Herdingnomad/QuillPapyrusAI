import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:quill_papyrus_ai/providers/layout_provider.dart';
import 'package:quill_papyrus_ai/providers/tag_provider.dart';
import 'package:quill_papyrus_ai/services/frontmatter_service.dart';
import 'package:quill_papyrus_ai/theme/app_typography.dart';
import 'package:quill_papyrus_ai/theme/gruvbox_theme.dart';

enum _FrontMatterEditMode { preview, structured, rawYaml }

/// Renders YAML frontmatter in Live View with the exact same Atelier card
/// aesthetics as Preview View, while supporting in-place structured editing
/// (title, date, mood, status, tags, topics) and raw YAML source editing.
class LiveFrontMatterCard extends ConsumerStatefulWidget {
  final FrontMatterData data;
  final String rawBlock;
  final ValueChanged<FrontMatterData> onStructuredChanged;
  final ValueChanged<String> onRawBlockChanged;

  const LiveFrontMatterCard({
    super.key,
    required this.data,
    required this.rawBlock,
    required this.onStructuredChanged,
    required this.onRawBlockChanged,
  });

  @override
  ConsumerState<LiveFrontMatterCard> createState() => _LiveFrontMatterCardState();
}

class _LiveFrontMatterCardState extends ConsumerState<LiveFrontMatterCard> {
  _FrontMatterEditMode _mode = _FrontMatterEditMode.preview;

  late TextEditingController _titleCtrl;
  late TextEditingController _dateCtrl;
  late TextEditingController _dayOfWeekCtrl;
  late TextEditingController _moodCtrl;
  late TextEditingController _statusCtrl;
  late TextEditingController _newTagCtrl;
  late TextEditingController _newTopicCtrl;
  late TextEditingController _rawCtrl;

  List<String> _tags = [];
  List<String> _topics = [];

  static const List<String> _weekdays = [
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
    'Sunday',
  ];

  @override
  void initState() {
    super.initState();
    _titleCtrl = TextEditingController();
    _dateCtrl = TextEditingController();
    _dayOfWeekCtrl = TextEditingController();
    _moodCtrl = TextEditingController();
    _statusCtrl = TextEditingController();
    _newTagCtrl = TextEditingController();
    _newTopicCtrl = TextEditingController();
    _rawCtrl = TextEditingController(text: widget.rawBlock);
    _syncControllersFromWidget();
  }

  @override
  void didUpdateWidget(covariant LiveFrontMatterCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.rawBlock != widget.rawBlock) {
      if (_mode == _FrontMatterEditMode.preview) {
        _syncControllersFromWidget();
      } else if (_mode == _FrontMatterEditMode.rawYaml && _rawCtrl.text != widget.rawBlock) {
        _rawCtrl.text = widget.rawBlock;
      }
    }
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _dateCtrl.dispose();
    _dayOfWeekCtrl.dispose();
    _moodCtrl.dispose();
    _statusCtrl.dispose();
    _newTagCtrl.dispose();
    _newTopicCtrl.dispose();
    _rawCtrl.dispose();
    super.dispose();
  }

  String _formatDate(DateTime d) {
    return '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  void _syncControllersFromWidget() {
    final d = widget.data;
    _titleCtrl.text = d.title ?? '';
    _dateCtrl.text = d.date != null ? _formatDate(d.date!) : '';
    _dayOfWeekCtrl.text = d.dayOfWeek ?? '';
    _moodCtrl.text = d.mood ?? '';
    _statusCtrl.text = d.status ?? '';
    _tags = List<String>.from(d.tags);
    _topics = List<String>.from(d.topics);
    _rawCtrl.text = widget.rawBlock;
  }

  void _emitStructuredUpdate() {
    final titleText = _titleCtrl.text.trim();
    final dateText = _dateCtrl.text.trim();
    final parsedDate = dateText.isNotEmpty ? DateTime.tryParse(dateText) : null;
    final dowText = _dayOfWeekCtrl.text.trim();
    final moodText = _moodCtrl.text.trim();
    final statusText = _statusCtrl.text.trim();

    widget.onStructuredChanged(
      FrontMatterData(
        title: titleText.isNotEmpty ? titleText : null,
        date: parsedDate,
        dayOfWeek: dowText.isNotEmpty ? dowText : null,
        mood: moodText.isNotEmpty ? moodText : null,
        status: statusText.isNotEmpty ? statusText : null,
        tags: List<String>.from(_tags),
        topics: List<String>.from(_topics),
        customFields: widget.data.customFields,
      ),
    );
  }

  void _addTagFromInput() {
    final raw = _newTagCtrl.text.trim().replaceAll('#', '');
    if (raw.isEmpty) return;
    if (!_tags.contains(raw)) {
      setState(() {
        _tags.add(raw);
      });
      _emitStructuredUpdate();
    }
    _newTagCtrl.clear();
  }

  void _addTopicFromInput() {
    final raw = _newTopicCtrl.text.trim().replaceAll('@', '');
    if (raw.isEmpty) return;
    if (!_topics.contains(raw)) {
      setState(() {
        _topics.add(raw);
      });
      _emitStructuredUpdate();
    }
    _newTopicCtrl.clear();
  }

  Future<void> _pickDate() async {
    final initial = DateTime.tryParse(_dateCtrl.text.trim()) ?? widget.data.date ?? DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(1900),
      lastDate: DateTime(2150),
    );
    if (picked != null && mounted) {
      setState(() {
        _dateCtrl.text = _formatDate(picked);
        _dayOfWeekCtrl.text = _weekdays[picked.weekday - 1];
      });
      _emitStructuredUpdate();
    }
  }

  void _enterMode(_FrontMatterEditMode nextMode) {
    if (_mode == _FrontMatterEditMode.structured && nextMode == _FrontMatterEditMode.preview) {
      if (_newTagCtrl.text.trim().isNotEmpty) {
        _addTagFromInput();
      }
      if (_newTopicCtrl.text.trim().isNotEmpty) {
        _addTopicFromInput();
      }
    }
    setState(() {
      if (nextMode == _FrontMatterEditMode.structured || nextMode == _FrontMatterEditMode.rawYaml) {
        _syncControllersFromWidget();
      }
      _mode = nextMode;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 14.0),
      padding: const EdgeInsets.all(14.0),
      decoration: BoxDecoration(
        color: GruvboxColors.bgHard.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(8.0),
        border: Border.all(
          color: _mode == _FrontMatterEditMode.preview
              ? GruvboxColors.subtleDivider
              : GruvboxColors.accent.withValues(alpha: 0.5),
          width: _mode == _FrontMatterEditMode.preview ? 0.75 : 1.0,
        ),
      ),
      child: switch (_mode) {
        _FrontMatterEditMode.preview => _buildPreviewState(context),
        _FrontMatterEditMode.structured => _buildStructuredEditState(context),
        _FrontMatterEditMode.rawYaml => _buildRawYamlEditState(context),
      },
    );
  }

  Widget _buildPreviewState(BuildContext context) {
    final data = widget.data;
    final extraEntries = data.customFields.entries.where((e) {
      const standard = {
        'title',
        'date',
        'day_of_week',
        'dayOfWeek',
        'mood',
        'tags',
        'topics',
        'status',
      };
      return !standard.contains(e.key) && e.value != null && e.value.toString().trim().isNotEmpty;
    }).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _enterMode(_FrontMatterEditMode.structured),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (data.title != null && data.title!.trim().isNotEmpty) ...[
                      Text(
                        data.title!,
                        style: AppTypography.sectionTitle(
                          GruvboxColors.fg0,
                          fontSize: 18,
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],
                    Wrap(
                      spacing: 12.0,
                      runSpacing: 6.0,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (data.date != null || data.dayOfWeek != null)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.calendar_today_outlined,
                                  size: 12.5, color: GruvboxColors.fgMuted),
                              const SizedBox(width: 5),
                              Text(
                                '${data.date != null ? _formatDate(data.date!) : ""}${data.dayOfWeek != null ? " (${data.dayOfWeek})" : ""}',
                                style: AppTypography.tabularMetric(
                                  GruvboxColors.fgMuted,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                        if (data.mood != null && data.mood!.trim().isNotEmpty)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.lens_blur_rounded, size: 13, color: GruvboxColors.accent),
                              const SizedBox(width: 4),
                              Text(
                                data.mood!,
                                style: AppTypography.uiLabel(GruvboxColors.fgMuted, fontSize: 11),
                              ),
                            ],
                          ),
                        if (data.status != null && data.status!.trim().isNotEmpty)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: (data.status!.toLowerCase().contains('complete')
                                      ? GruvboxColors.green
                                      : GruvboxColors.accent)
                                  .withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(
                                color: (data.status!.toLowerCase().contains('complete')
                                        ? GruvboxColors.green
                                        : GruvboxColors.accent)
                                    .withValues(alpha: 0.45),
                                width: 0.65,
                              ),
                            ),
                            child: Text(
                              data.status!.toUpperCase(),
                              style: AppTypography.uiLabel(
                                data.status!.toLowerCase().contains('complete')
                                    ? GruvboxColors.green
                                    : GruvboxColors.accent,
                                fontSize: 9.5,
                                fontWeight: FontWeight.w700,
                              ).copyWith(letterSpacing: 0.6),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            // Subtle edit controls
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: Icon(Icons.edit_outlined, size: 15, color: GruvboxColors.fgMuted),
                  tooltip: 'Edit Metadata',
                  padding: const EdgeInsets.all(4),
                  constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                  onPressed: () => _enterMode(_FrontMatterEditMode.structured),
                ),
                IconButton(
                  icon: Icon(Icons.code_rounded, size: 15, color: GruvboxColors.fgMuted),
                  tooltip: 'Edit Raw YAML',
                  padding: const EdgeInsets.all(4),
                  constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                  onPressed: () => _enterMode(_FrontMatterEditMode.rawYaml),
                ),
              ],
            ),
          ],
        ),
        if (extraEntries.isNotEmpty) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 10,
            runSpacing: 4,
            children: extraEntries.map((entry) {
              return Text(
                '${entry.key}: ${entry.value}',
                style: AppTypography.uiLabel(GruvboxColors.fgMuted, fontSize: 11),
              );
            }).toList(),
          ),
        ],
        if (data.tags.isNotEmpty || data.topics.isNotEmpty) ...[
          const SizedBox(height: 10),
          Divider(color: GruvboxColors.subtleDivider, height: 1),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6.0,
            runSpacing: 4.0,
            children: [
              ...data.tags.map(
                (tag) => ActionChip(
                  visualDensity: VisualDensity.compact,
                  labelPadding: const EdgeInsets.symmetric(horizontal: 5),
                  padding: EdgeInsets.zero,
                  label: Text(
                    '#$tag',
                    style: AppTypography.uiLabel(GruvboxColors.accent, fontSize: 10.5),
                  ),
                  backgroundColor: GruvboxColors.bg1,
                  side: BorderSide(color: GruvboxColors.subtleDivider, width: 0.75),
                  onPressed: () {
                    ref.read(activeTagFilterProvider.notifier).state = tag;
                    ref.read(layoutProvider.notifier).setLeftPaneVisible(true);
                  },
                ),
              ),
              ...data.topics.map(
                (topic) => ActionChip(
                  visualDensity: VisualDensity.compact,
                  labelPadding: const EdgeInsets.symmetric(horizontal: 5),
                  padding: EdgeInsets.zero,
                  label: Text(
                    '@$topic',
                    style: AppTypography.uiLabel(GruvboxColors.fg2, fontSize: 10.5),
                  ),
                  backgroundColor: GruvboxColors.bg1,
                  side: BorderSide(color: GruvboxColors.subtleDivider, width: 0.75),
                  onPressed: () {
                    ref.read(activeTopicFilterProvider.notifier).state = topic;
                    ref.read(layoutProvider.notifier).setLeftPaneVisible(true);
                  },
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  InputDecoration _fieldDecoration(String label, {Widget? suffixIcon}) {
    return InputDecoration(
      labelText: label,
      labelStyle: AppTypography.uiLabel(GruvboxColors.fgMuted, fontSize: 11),
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      filled: true,
      fillColor: GruvboxColors.bg.withValues(alpha: 0.7),
      suffixIcon: suffixIcon,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(6),
        borderSide: BorderSide(color: GruvboxColors.subtleDivider, width: 0.75),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(6),
        borderSide: BorderSide(color: GruvboxColors.subtleDivider, width: 0.75),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(6),
        borderSide: BorderSide(color: GruvboxColors.accent, width: 1.0),
      ),
    );
  }

  Widget _buildStructuredEditState(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              'DOCUMENT METADATA',
              style: AppTypography.uiLabel(
                GruvboxColors.accent,
                fontSize: 10,
                fontWeight: FontWeight.w700,
              ).copyWith(letterSpacing: 1.1),
            ),
            const Spacer(),
            TextButton.icon(
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                foregroundColor: GruvboxColors.fgMuted,
              ),
              icon: const Icon(Icons.code_rounded, size: 14),
              label: const Text('YAML', style: TextStyle(fontSize: 11)),
              onPressed: () => _enterMode(_FrontMatterEditMode.rawYaml),
            ),
            const SizedBox(width: 4),
            FilledButton.tonalIcon(
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                backgroundColor: GruvboxColors.accent.withValues(alpha: 0.18),
                foregroundColor: GruvboxColors.accent,
              ),
              icon: const Icon(Icons.check_rounded, size: 14),
              label: const Text('Done', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600)),
              onPressed: () => _enterMode(_FrontMatterEditMode.preview),
            ),
          ],
        ),
        const SizedBox(height: 10),
        TextField(
          key: const ValueKey('fm_title_field'),
          controller: _titleCtrl,
          style: AppTypography.sectionTitle(GruvboxColors.fg0, fontSize: 16),
          cursorColor: GruvboxColors.accent,
          decoration: _fieldDecoration('Title'),
          onChanged: (_) => _emitStructuredUpdate(),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              flex: 3,
              child: TextField(
                key: const ValueKey('fm_date_field'),
                controller: _dateCtrl,
                style: AppTypography.tabularMetric(GruvboxColors.fg, fontSize: 12.5),
                cursorColor: GruvboxColors.accent,
                decoration: _fieldDecoration(
                  'Date (YYYY-MM-DD)',
                  suffixIcon: IconButton(
                    icon: Icon(Icons.calendar_today_outlined,
                        size: 14, color: GruvboxColors.accent),
                    tooltip: 'Pick Date',
                    onPressed: _pickDate,
                  ),
                ),
                onChanged: (_) => _emitStructuredUpdate(),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 2,
              child: TextField(
                controller: _dayOfWeekCtrl,
                style: AppTypography.uiLabel(GruvboxColors.fg, fontSize: 12.5),
                cursorColor: GruvboxColors.accent,
                decoration: _fieldDecoration('Day'),
                onChanged: (_) => _emitStructuredUpdate(),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: TextField(
                key: const ValueKey('fm_mood_field'),
                controller: _moodCtrl,
                style: AppTypography.uiLabel(GruvboxColors.fg, fontSize: 12.5),
                cursorColor: GruvboxColors.accent,
                decoration: _fieldDecoration('Mood'),
                onChanged: (_) => _emitStructuredUpdate(),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                key: const ValueKey('fm_status_field'),
                controller: _statusCtrl,
                style: AppTypography.uiLabel(GruvboxColors.fg, fontSize: 12.5),
                cursorColor: GruvboxColors.accent,
                decoration: _fieldDecoration('Status'),
                onChanged: (_) => _emitStructuredUpdate(),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          children: ['draft', 'in_progress', 'complete'].map((preset) {
            final isSelected = _statusCtrl.text.trim().toLowerCase() == preset;
            return ChoiceChip(
              visualDensity: VisualDensity.compact,
              label: Text(
                preset.toUpperCase(),
                style: AppTypography.uiLabel(
                  isSelected ? GruvboxColors.bgHard : GruvboxColors.fgMuted,
                  fontSize: 9.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              selected: isSelected,
              selectedColor: preset == 'complete' ? GruvboxColors.green : GruvboxColors.accent,
              backgroundColor: GruvboxColors.bg1,
              side: BorderSide(color: GruvboxColors.subtleDivider, width: 0.65),
              onSelected: (_) {
                setState(() {
                  _statusCtrl.text = preset;
                });
                _emitStructuredUpdate();
              },
            );
          }).toList(),
        ),
        const SizedBox(height: 10),
        Divider(color: GruvboxColors.subtleDivider, height: 1),
        const SizedBox(height: 8),
        // Tags editor
        Wrap(
          spacing: 6,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ..._tags.map(
              (tag) => InputChip(
                visualDensity: VisualDensity.compact,
                label: Text(
                  '#$tag',
                  style: AppTypography.uiLabel(GruvboxColors.accent, fontSize: 10.5),
                ),
                backgroundColor: GruvboxColors.bg1,
                side: BorderSide(color: GruvboxColors.subtleDivider, width: 0.75),
                deleteIconColor: GruvboxColors.fgMuted,
                onDeleted: () {
                  setState(() {
                    _tags.remove(tag);
                  });
                  _emitStructuredUpdate();
                },
              ),
            ),
            SizedBox(
              width: 120,
              child: TextField(
                key: const ValueKey('fm_add_tag_field'),
                controller: _newTagCtrl,
                style: AppTypography.uiLabel(GruvboxColors.fg, fontSize: 11.5),
                cursorColor: GruvboxColors.accent,
                decoration: InputDecoration(
                  hintText: '+ Add #tag',
                  hintStyle: AppTypography.uiLabel(GruvboxColors.fgMuted, fontSize: 11),
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide(color: GruvboxColors.subtleDivider, width: 0.75),
                  ),
                ),
                onSubmitted: (_) => _addTagFromInput(),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        // Topics editor
        Wrap(
          spacing: 6,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ..._topics.map(
              (topic) => InputChip(
                visualDensity: VisualDensity.compact,
                label: Text(
                  '@$topic',
                  style: AppTypography.uiLabel(GruvboxColors.fg2, fontSize: 10.5),
                ),
                backgroundColor: GruvboxColors.bg1,
                side: BorderSide(color: GruvboxColors.subtleDivider, width: 0.75),
                deleteIconColor: GruvboxColors.fgMuted,
                onDeleted: () {
                  setState(() {
                    _topics.remove(topic);
                  });
                  _emitStructuredUpdate();
                },
              ),
            ),
            SizedBox(
              width: 125,
              child: TextField(
                key: const ValueKey('fm_add_topic_field'),
                controller: _newTopicCtrl,
                style: AppTypography.uiLabel(GruvboxColors.fg, fontSize: 11.5),
                cursorColor: GruvboxColors.accent,
                decoration: InputDecoration(
                  hintText: '+ Add @topic',
                  hintStyle: AppTypography.uiLabel(GruvboxColors.fgMuted, fontSize: 11),
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide(color: GruvboxColors.subtleDivider, width: 0.75),
                  ),
                ),
                onSubmitted: (_) => _addTopicFromInput(),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildRawYamlEditState(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              'RAW YAML FRONTMATTER',
              style: AppTypography.uiLabel(
                GruvboxColors.accent,
                fontSize: 10,
                fontWeight: FontWeight.w700,
              ).copyWith(letterSpacing: 1.1),
            ),
            const Spacer(),
            TextButton.icon(
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                foregroundColor: GruvboxColors.fgMuted,
              ),
              icon: const Icon(Icons.edit_outlined, size: 14),
              label: const Text('Fields', style: TextStyle(fontSize: 11)),
              onPressed: () => _enterMode(_FrontMatterEditMode.structured),
            ),
            const SizedBox(width: 4),
            FilledButton.tonalIcon(
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                backgroundColor: GruvboxColors.accent.withValues(alpha: 0.18),
                foregroundColor: GruvboxColors.accent,
              ),
              icon: const Icon(Icons.check_rounded, size: 14),
              label: const Text('Done', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600)),
              onPressed: () => _enterMode(_FrontMatterEditMode.preview),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: GruvboxColors.bg.withValues(alpha: 0.8),
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: GruvboxColors.subtleDivider, width: 0.75),
          ),
          child: TextField(
            key: const ValueKey('fm_raw_yaml_field'),
            controller: _rawCtrl,
            maxLines: null,
            style: AppTypography.codeMono(GruvboxColors.fg, fontSize: 12.5, height: 1.5),
            cursorColor: GruvboxColors.accent,
            decoration: const InputDecoration(
              border: InputBorder.none,
              isDense: true,
              contentPadding: EdgeInsets.zero,
            ),
            onChanged: widget.onRawBlockChanged,
          ),
        ),
      ],
    );
  }
}
