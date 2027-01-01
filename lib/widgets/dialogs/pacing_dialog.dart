import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:quill_papyrus_ai/models/file_node.dart';
import 'package:quill_papyrus_ai/models/pacing_quota.dart';
import 'package:quill_papyrus_ai/providers/pacing_provider.dart';
import 'package:quill_papyrus_ai/providers/workspace_provider.dart';
import 'package:quill_papyrus_ai/theme/gruvbox_theme.dart';

class PacingDialog extends ConsumerStatefulWidget {
  final String? initialFolderUri;
  final String? initialFolderName;

  const PacingDialog({
    super.key,
    this.initialFolderUri,
    this.initialFolderName,
  });

  static Future<void> show(
    BuildContext context, {
    String? folderUri,
    String? folderName,
  }) {
    return showDialog(
      context: context,
      barrierColor: Colors.black54,
      builder: (context) => PacingDialog(
        initialFolderUri: folderUri,
        initialFolderName: folderName,
      ),
    );
  }

  @override
  ConsumerState<PacingDialog> createState() => _PacingDialogState();
}

class _PacingDialogState extends ConsumerState<PacingDialog> {
  late String _selectedScope; // 'manuscript' or folderUri
  late TextEditingController _targetWordsController;
  late TextEditingController _dailyWordsController;

  @override
  void initState() {
    super.initState();
    _selectedScope = widget.initialFolderUri ?? 'manuscript';
    final pacing = ref.read(pacingProvider);

    if (_selectedScope == 'manuscript') {
      _targetWordsController = TextEditingController(
        text: pacing.target.targetManuscriptWords.toString(),
      );
      _dailyWordsController = TextEditingController(
        text: pacing.target.targetDailyWords.toString(),
      );
    } else {
      final folderTarget = pacing.folderTargets[_selectedScope];
      _targetWordsController = TextEditingController(
        text: (folderTarget?.targetManuscriptWords ?? 3000).toString(),
      );
      _dailyWordsController = TextEditingController(
        text: (folderTarget?.targetDailyWords ?? 500).toString(),
      );
    }
  }

  @override
  void dispose() {
    _targetWordsController.dispose();
    _dailyWordsController.dispose();
    super.dispose();
  }

  void _onScopeChanged(String newScope) {
    setState(() {
      _selectedScope = newScope;
      final pacing = ref.read(pacingProvider);
      if (newScope == 'manuscript') {
        _targetWordsController.text = pacing.target.targetManuscriptWords.toString();
        _dailyWordsController.text = pacing.target.targetDailyWords.toString();
      } else {
        final folderTarget = pacing.folderTargets[newScope];
        _targetWordsController.text = (folderTarget?.targetManuscriptWords ?? 3000).toString();
        _dailyWordsController.text = (folderTarget?.targetDailyWords ?? 500).toString();
      }
    });
  }

  Future<void> _saveTargets() async {
    final targetWords = int.tryParse(_targetWordsController.text.replaceAll(',', '').trim()) ?? 3000;
    final dailyWords = int.tryParse(_dailyWordsController.text.replaceAll(',', '').trim()) ?? 500;

    if (_selectedScope == 'manuscript') {
      await ref.read(pacingProvider.notifier).updateTarget(
            manuscriptWords: targetWords,
            dailyWords: dailyWords,
          );
    } else {
      await ref.read(pacingProvider.notifier).setFolderTarget(
            folderUri: _selectedScope,
            targetWords: targetWords,
            dailyWords: dailyWords,
          );
    }

    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _removeFolderGoal() async {
    if (_selectedScope != 'manuscript') {
      await ref.read(pacingProvider.notifier).removeFolderTarget(_selectedScope);
      if (mounted) Navigator.of(context).pop();
    }
  }

  List<FileNode> _getAllFolders(FileNode? root) {
    if (root == null) return [];
    final List<FileNode> folders = [];
    void collect(FileNode node) {
      if (node.isDirectory) {
        folders.add(node);
        for (final child in node.children) {
          collect(child);
        }
      }
    }

    collect(root);
    return folders;
  }

  @override
  Widget build(BuildContext context) {
    final pacing = ref.watch(pacingProvider);
    final workspace = ref.watch(workspaceProvider);
    final allFolders = _getAllFolders(workspace.fileTree);
    final isFolder = _selectedScope != 'manuscript';

    // Metrics calculation
    final currentTarget = isFolder
        ? (pacing.folderTargets[_selectedScope] ??
            ManuscriptTarget(id: _selectedScope, targetManuscriptWords: 3000, updatedAt: DateTime.now()))
        : pacing.target;

    final currentWords = isFolder
        ? pacing.wordsForFolder(_selectedScope)
        : pacing.totalManuscriptWords;

    final progressFraction = currentTarget.progressFraction(currentWords);
    final readingHours = currentTarget.estimatedReadingHours(currentWords);

    String scopeTitle = 'Entire Workspace';
    if (isFolder) {
      final matching = allFolders.where((f) => f.uri == _selectedScope).firstOrNull;
      scopeTitle = matching != null ? matching.name : widget.initialFolderName ?? p.basename(_selectedScope);
    }

    final isCompact = MediaQuery.sizeOf(context).width < 620;
    final metricCards = [
      _buildMetricCard(
        title: isFolder ? 'Folder Words' : 'Total Words',
        value: '$currentWords words',
        subvalue: '${(progressFraction * 100).toStringAsFixed(1)}% of goal',
        color: progressFraction >= 1.0 ? GruvboxColors.green : GruvboxColors.aqua,
        progress: progressFraction,
      ),
      _buildMetricCard(
        title: "Today's Net Gain",
        value: '${pacing.todayNetWords} words',
        subvalue: '${(pacing.dailyProgress * 100).toStringAsFixed(1)}% of daily quota',
        color: pacing.dailyProgress >= 1.0 ? GruvboxColors.green : GruvboxColors.yellow,
        progress: pacing.dailyProgress,
      ),
      _buildMetricCard(
        title: 'Estimated Reading',
        value: '${readingHours.toStringAsFixed(1)} hrs',
        subvalue: 'At 250 wpm',
        color: GruvboxColors.purple,
        progress: 1.0,
      ),
    ];

    final dialogBody = SafeArea(
      child: Padding(
        padding: EdgeInsets.all(isCompact ? 14.0 : 18.0),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              // Header
              Row(
                children: [
                  Icon(Icons.track_changes_rounded, color: GruvboxColors.accent, size: 22),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Word Goals & Folder Targets',
                      style: TextStyle(
                        color: GruvboxColors.fg0,
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close dialog',
                    icon: Icon(Icons.close, color: GruvboxColors.fgMuted, size: 20),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 12),

              // Scope Selector Dropdown
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                decoration: BoxDecoration(
                  color: GruvboxColors.bg1,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: GruvboxColors.bg3),
                ),
                child: Row(
                  children: [
                    Icon(
                      isFolder ? Icons.folder_outlined : Icons.auto_stories,
                      size: 16,
                      color: isFolder ? GruvboxColors.accent : GruvboxColors.aqua,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      'Scope:',
                      style: TextStyle(color: GruvboxColors.fgMuted, fontSize: 12, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          value: _selectedScope,
                          isExpanded: true,
                          dropdownColor: GruvboxColors.bg1,
                          style: TextStyle(color: GruvboxColors.fg, fontSize: 13),
                          onChanged: (val) {
                            if (val != null) _onScopeChanged(val);
                          },
                          items: [
                            DropdownMenuItem<String>(
                              value: 'manuscript',
                              child: Text('Overall Workspace (${pacing.totalManuscriptWords} words)', overflow: TextOverflow.ellipsis),
                            ),
                            ...allFolders.map((folder) {
                              final words = pacing.wordsForFolder(folder.uri);
                              final hasGoal = pacing.folderTargets.containsKey(folder.uri);
                              final goalTxt = hasGoal ? ' • Target: ${pacing.folderTargets[folder.uri]!.targetManuscriptWords}w' : '';
                              return DropdownMenuItem<String>(
                                value: folder.uri,
                                child: Text('${folder.name} ($words words$goalTxt)', overflow: TextOverflow.ellipsis),
                              );
                            }),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),

              // Overview Cards (Stacked on phone, Row on wide screens)
              if (isCompact)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (int i = 0; i < metricCards.length; i++) ...[
                      if (i > 0) const SizedBox(height: 8),
                      metricCards[i],
                    ],
                  ],
                )
              else
                Row(
                  children: [
                    Expanded(child: metricCards[0]),
                    const SizedBox(width: 10),
                    Expanded(child: metricCards[1]),
                    const SizedBox(width: 10),
                    Expanded(child: metricCards[2]),
                  ],
                ),
              const SizedBox(height: 14),

              // Target Inputs for Selected Scope
              Wrap(
                spacing: 10,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.end,
                children: [
                  SizedBox(
                    width: isCompact ? double.infinity : 200,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          isFolder ? 'Folder Target ($scopeTitle)' : 'Workspace Target Words',
                          style: TextStyle(color: GruvboxColors.fgMuted, fontSize: 11.5),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 4),
                        Container(
                          height: 38,
                          decoration: BoxDecoration(
                            color: GruvboxColors.bg1,
                            borderRadius: BorderRadius.circular(4),
                            border: Border.all(color: GruvboxColors.bg3),
                          ),
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          alignment: Alignment.center,
                          child: TextField(
                            controller: _targetWordsController,
                            keyboardType: TextInputType.number,
                            style: TextStyle(color: GruvboxColors.fg, fontSize: 13),
                            cursorColor: GruvboxColors.accent,
                            decoration: const InputDecoration(isDense: true, border: InputBorder.none),
                          ),
                        ),
                      ],
                    ),
                  ),
                  SizedBox(
                    width: isCompact ? double.infinity : 185,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Daily Session Target', style: TextStyle(color: GruvboxColors.fgMuted, fontSize: 11.5)),
                        const SizedBox(height: 4),
                        Container(
                          height: 38,
                          decoration: BoxDecoration(
                            color: GruvboxColors.bg1,
                            borderRadius: BorderRadius.circular(4),
                            border: Border.all(color: GruvboxColors.bg3),
                          ),
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          alignment: Alignment.center,
                          child: TextField(
                            controller: _dailyWordsController,
                            keyboardType: TextInputType.number,
                            style: TextStyle(color: GruvboxColors.fg, fontSize: 13),
                            cursorColor: GruvboxColors.accent,
                            decoration: const InputDecoration(isDense: true, border: InputBorder.none),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: GruvboxColors.accent,
                          foregroundColor: GruvboxColors.bgHard,
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        ),
                        onPressed: _saveTargets,
                        child: Text(isFolder ? 'Set Folder Goal' : 'Save Goals'),
                      ),
                      if (isFolder && pacing.folderTargets.containsKey(_selectedScope)) ...[
                        const SizedBox(width: 6),
                        OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: GruvboxColors.red,
                            side: BorderSide(color: GruvboxColors.red.withValues(alpha: 0.5)),
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                          ),
                          onPressed: _removeFolderGoal,
                          child: const Text('Clear'),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 14),

              // Folder Goals Breakdown
              if (pacing.folderTargets.isNotEmpty) ...[
                Text(
                  'Active Folder Goals',
                  style: TextStyle(color: GruvboxColors.gray, fontSize: 12, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 6),
                Container(
                  constraints: const BoxConstraints(maxHeight: 110),
                  decoration: BoxDecoration(
                    color: GruvboxColors.bg1,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: GruvboxColors.bg3),
                  ),
                  child: ListView(
                    shrinkWrap: true,
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    children: pacing.folderTargets.entries.map((entry) {
                      final fUri = entry.key;
                      final fTarget = entry.value;
                      final words = pacing.wordsForFolder(fUri);
                      final pct = (pacing.progressForFolder(fUri) * 100).toInt();
                      final isMet = words >= fTarget.targetManuscriptWords;
                      final fNode = allFolders.where((f) => f.uri == fUri).firstOrNull;
                      final name = fNode?.name ?? p.basename(fUri);

                      return InkWell(
                        onTap: () => _onScopeChanged(fUri),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 6.0),
                          child: Row(
                            children: [
                              Icon(
                                isMet ? Icons.check_circle_rounded : Icons.track_changes_rounded,
                                size: 14,
                                color: isMet ? GruvboxColors.green : GruvboxColors.yellow,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  name,
                                  style: TextStyle(color: GruvboxColors.fg, fontSize: 12, fontWeight: FontWeight.w500),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              Text(
                                '$words / ${fTarget.targetManuscriptWords} words ($pct%)',
                                style: TextStyle(
                                  color: isMet ? GruvboxColors.green : GruvboxColors.gray,
                                  fontSize: 11.5,
                                  fontFamily: 'monospace',
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ),
                const SizedBox(height: 12),
              ],

              // Recent History
              Text(
                'Recent Activity (Daily Net Words)',
                style: TextStyle(color: GruvboxColors.gray, fontSize: 12, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 6),
              SizedBox(
                height: 170,
                child: Container(
                  decoration: BoxDecoration(
                    color: GruvboxColors.bg1,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: GruvboxColors.bg3),
                  ),
                  child: pacing.recentHistory.isEmpty
                      ? Center(
                          child: Text(
                            'Add notes today to track your daily word count logs!',
                            style: TextStyle(color: GruvboxColors.gray, fontSize: 12),
                          ),
                        )
                      : ListView.separated(
                          itemCount: pacing.recentHistory.length,
                          separatorBuilder: (ctx, i) => Divider(color: GruvboxColors.bg2, height: 1),
                          itemBuilder: (context, index) {
                            final session = pacing.recentHistory[index];
                            final isMet = session.netWords >= currentTarget.targetDailyWords;

                            return Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 7.0),
                              child: Row(
                                children: [
                                  Icon(
                                    isMet ? Icons.check_circle : Icons.radio_button_unchecked,
                                    size: 15,
                                    color: isMet ? GruvboxColors.green : GruvboxColors.yellow,
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    session.date,
                                    style: TextStyle(
                                      color: GruvboxColors.fg,
                                      fontSize: 12,
                                      fontFamily: 'monospace',
                                    ),
                                  ),
                                  const Spacer(),
                                  Text(
                                    '+${session.wordsWritten} / -${session.wordsDeleted}',
                                    style: TextStyle(color: GruvboxColors.gray, fontSize: 11),
                                  ),
                                  const SizedBox(width: 12),
                                  Text(
                                    'Net: ${session.netWords} words',
                                    style: TextStyle(
                                      color: session.netWords >= 0 ? GruvboxColors.green : GruvboxColors.red,
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    if (isCompact) {
      return Dialog.fullscreen(
        backgroundColor: GruvboxColors.bg,
        child: dialogBody,
      );
    }

    return Dialog(
      backgroundColor: GruvboxColors.bg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: GruvboxColors.bg3),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640, maxHeight: 620),
        child: dialogBody,
      ),
    );
  }

  Widget _buildMetricCard({
    required String title,
    required String value,
    required String subvalue,
    required Color color,
    required double progress,
  }) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: GruvboxColors.bg1,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: GruvboxColors.bg3),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: TextStyle(color: GruvboxColors.fgMuted, fontSize: 11)),
          const SizedBox(height: 4),
          Text(
            value,
            style: TextStyle(
              color: color,
              fontSize: 15,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 4),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: progress.clamp(0.0, 1.0),
              minHeight: 4,
              backgroundColor: GruvboxColors.bg2,
              valueColor: AlwaysStoppedAnimation<Color>(color),
            ),
          ),
          const SizedBox(height: 4),
          Text(subvalue, style: TextStyle(color: GruvboxColors.fgMuted, fontSize: 10.5)),
        ],
      ),
    );
  }
}
