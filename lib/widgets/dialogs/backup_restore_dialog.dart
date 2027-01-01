import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:quill_papyrus_ai/providers/ai_provider.dart';
import 'package:quill_papyrus_ai/providers/layout_provider.dart';
import 'package:quill_papyrus_ai/providers/pacing_provider.dart';
import 'package:quill_papyrus_ai/providers/sync_provider.dart';
import 'package:quill_papyrus_ai/providers/template_provider.dart';
import 'package:quill_papyrus_ai/providers/theme_provider.dart';
import 'package:quill_papyrus_ai/providers/workspace_provider.dart';
import 'package:quill_papyrus_ai/services/backup_service.dart';
import 'package:quill_papyrus_ai/theme/app_typography.dart';
import 'package:quill_papyrus_ai/theme/gruvbox_theme.dart';
import 'package:quill_papyrus_ai/widgets/dialogs/native_picker_launcher_dialog.dart';

/// Modal dialog for backing up and restoring App Settings, AI Chats,
/// Custom Themes, Document Templates, and Pacing Goals/History.
///
/// Server API keys are strictly excluded from all backup and restore operations.
class BackupRestoreDialog extends ConsumerStatefulWidget {
  final int initialTabIndex;
  final BackupService? backupService;

  const BackupRestoreDialog({
    super.key,
    this.initialTabIndex = 0,
    this.backupService,
  });

  static Future<void> show(
    BuildContext context, {
    int initialTabIndex = 0,
    BackupService? backupService,
  }) {
    return showDialog<void>(
      context: context,
      barrierColor: Colors.black54,
      builder: (_) => BackupRestoreDialog(
        initialTabIndex: initialTabIndex,
        backupService: backupService,
      ),
    );
  }

  @override
  ConsumerState<BackupRestoreDialog> createState() => _BackupRestoreDialogState();
}

class _BackupRestoreDialogState extends ConsumerState<BackupRestoreDialog> {
  late int _activeTab; // 0 = Backup, 1 = Restore
  BackupSummary? _localSummary;
  List<DiscoveredBackupFile> _vaultBackups = const [];
  bool _isLoadingSummary = true;
  bool _isBusy = false;

  // Backup selections
  BackupOptions _backupOptions = const BackupOptions();
  BackupExportResult? _lastExportResult;
  String? _backupError;

  // Restore selections
  String? _selectedBackupPath;
  AppBackupBundle? _loadedBundle;
  BackupOptions _restoreOptions = const BackupOptions();
  BackupRestoreMode _restoreMode = BackupRestoreMode.merge;
  BackupRestoreResult? _lastRestoreResult;
  String? _restoreError;

  BackupService get _service => widget.backupService ?? BackupService.instance;

  @override
  void initState() {
    super.initState();
    _activeTab = widget.initialTabIndex.clamp(0, 1);
    _refreshLocalData();
  }

  Future<void> _refreshLocalData() async {
    setState(() => _isLoadingSummary = true);
    try {
      final workspaceRoot = ref.read(workspaceProvider).rootUri;
      final summary = await _service.getLocalDataSummary();
      final vaultBackups = await _service.listVaultBackups(workspaceRoot);
      if (!mounted) return;
      setState(() {
        _localSummary = summary;
        _vaultBackups = vaultBackups;
        _isLoadingSummary = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _isLoadingSummary = false);
    }
  }

  Future<void> _exportToFolder(String directoryPath) async {
    if (!_backupOptions.hasAnySelected) return;
    setState(() {
      _isBusy = true;
      _backupError = null;
      _lastExportResult = null;
    });
    try {
      final result = await _service.exportToDirectory(
        directoryPath,
        _backupOptions,
      );
      if (!mounted) return;
      setState(() {
        _lastExportResult = result;
        _isBusy = false;
      });
      await _refreshLocalData();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _backupError = 'Backup failed: $e';
        _isBusy = false;
      });
    }
  }

  Future<void> _handleSaveToWorkspaceBackups() async {
    final workspaceRoot = ref.read(workspaceProvider).rootUri;
    if (workspaceRoot == null || workspaceRoot.trim().isEmpty) return;
    await _exportToFolder(BackupService.vaultBackupDirectory(workspaceRoot));
  }

  Future<void> _handleChooseExportFolder() async {
    final picked = await NativePickerLauncherDialog.showDirectoryPicker(
      context,
      title: 'Choose Backup Folder',
      subtitle: 'Select where to save your settings & AI chats backup file.',
      icon: Icons.folder_open_outlined,
      iconColor: GruvboxColors.aqua,
      actionButtonLabel: 'Open System Folder Picker',
      onLaunchPicker: () =>
          ref.read(safStorageServiceProvider).pickDirectory(forcePicker: true),
    );
    if (picked == null || picked.trim().isEmpty || !mounted) return;
    await _exportToFolder(picked);
  }

  Future<void> _inspectBackupPath(String filePath) async {
    setState(() {
      _isBusy = true;
      _restoreError = null;
      _lastRestoreResult = null;
    });
    try {
      final bundle = await _service.inspectBackupFile(filePath);
      if (!mounted) return;
      setState(() {
        _selectedBackupPath = filePath;
        _loadedBundle = bundle;
        _restoreOptions = BackupOptions(
          includeSettings: bundle.hasSettings,
          includeAiChats: bundle.hasAiChats,
          includeCustomThemes: bundle.hasCustomThemes,
          includeTemplates: bundle.hasTemplates,
          includePacing: bundle.hasPacing,
        );
        _isBusy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _selectedBackupPath = filePath;
        _loadedBundle = null;
        _restoreError = e is FormatException ? e.message : 'Could not read backup: $e';
        _isBusy = false;
      });
    }
  }

  Future<void> _handleBrowseBackupFile() async {
    final pickedPaths = await NativePickerLauncherDialog.showFilePicker(
      context,
      title: 'Select Backup File',
      subtitle: 'Choose a Quill & Papyrus AI backup (.json) file to inspect.',
      icon: Icons.restore_page_outlined,
      iconColor: GruvboxColors.aqua,
      actionButtonLabel: 'Open System File Picker',
      onLaunchPicker: () async {
        final result = await FilePickerPlatform.instance.pickFiles(
          dialogTitle: 'Select Backup File (.json)',
          type: FileType.custom,
          allowedExtensions: const ['json'],
        );
        if (result.isNotEmpty && result.first.path != null) {
          return [result.first.path!];
        }
        return null;
      },
    );
    if (pickedPaths == null || pickedPaths.isEmpty || !mounted) return;
    await _inspectBackupPath(pickedPaths.first);
  }

  Future<void> _handleRestore() async {
    final bundle = _loadedBundle;
    if (bundle == null || !_restoreOptions.hasAnySelected) return;

    if (_restoreMode == BackupRestoreMode.replace) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: GruvboxColors.bg1,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: GruvboxColors.orange.withValues(alpha: 0.6)),
          ),
          title: Row(
            children: [
              Icon(Icons.warning_amber_rounded, color: GruvboxColors.orange, size: 22),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Replace Existing Data?',
                  style: AppTypography.sectionTitle(GruvboxColors.fg0, fontSize: 15),
                ),
              ),
            ],
          ),
          content: Text(
            'Replace mode clears the selected local categories before restoring from this backup. '
            'Your Markdown files in the workspace and saved API keys in OS secure storage are not affected.',
            style: AppTypography.uiLabel(GruvboxColors.fg, fontSize: 12.5),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text('Cancel', style: TextStyle(color: GruvboxColors.fgMuted)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: GruvboxColors.orange,
                foregroundColor: GruvboxColors.bgHard,
              ),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Replace & Restore'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }

    setState(() {
      _isBusy = true;
      _restoreError = null;
      _lastRestoreResult = null;
    });

    try {
      final result = await _service.restoreBundle(
        bundle,
        _restoreOptions,
        mode: _restoreMode,
      );

      // Reload live Riverpod state so restored settings, themes, templates,
      // pacing goals, and AI chats appear immediately without restarting.
      if (_restoreOptions.includeSettings) {
        await ref.read(layoutProvider.notifier).reloadFromDatabase();
        await ref.read(syncProvider.notifier).reloadSavedSyncFolder();
      }
      if (_restoreOptions.includeCustomThemes || _restoreOptions.includeSettings) {
        await ref.read(themeProvider.notifier).loadThemes(syncCloud: false);
        await ref.read(themeProvider.notifier).exportThemesToCloud();
      }
      if (_restoreOptions.includeTemplates || _restoreOptions.includeSettings) {
        await ref.read(templateProvider.notifier).loadTemplates();
      }
      if (_restoreOptions.includePacing) {
        await ref.read(pacingProvider.notifier).loadPacingData();
      }
      if (_restoreOptions.includeAiChats || _restoreOptions.includeSettings) {
        await ref.read(aiProvider.notifier).initChats();
      }

      if (!mounted) return;
      setState(() {
        _lastRestoreResult = result;
        _isBusy = false;
      });
      await _refreshLocalData();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _restoreError = 'Restore failed: $e';
        _isBusy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final workspaceRoot = ref.watch(workspaceProvider).rootUri;
    final hasWorkspace = workspaceRoot != null && workspaceRoot.trim().isNotEmpty;

    return Dialog(
      backgroundColor: GruvboxColors.bg,
      insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 20),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: GruvboxColors.bg3, width: 1.1),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 580, maxHeight: 680),
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Header
              Row(
                children: [
                  Icon(
                    Icons.settings_backup_restore_rounded,
                    color: GruvboxColors.aqua,
                    size: 22,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Backup & Restore',
                          style: AppTypography.sectionTitle(
                            GruvboxColors.fg0,
                            fontSize: 16,
                          ),
                        ),
                        Text(
                          'Export or restore app settings, AI chats, themes, templates & pacing',
                          style: AppTypography.uiLabel(
                            GruvboxColors.fgMuted,
                            fontSize: 11.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: Icon(Icons.close_rounded, color: GruvboxColors.fgMuted, size: 20),
                    onPressed: _isBusy ? null : () => Navigator.of(context).pop(),
                    tooltip: 'Close',
                  ),
                ],
              ),
              const SizedBox(height: 12),

              // Mode Switcher (Backup / Restore)
              Container(
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  color: GruvboxColors.bgHard,
                  borderRadius: BorderRadius.circular(9),
                  border: Border.all(color: GruvboxColors.subtleDivider),
                ),
                child: Row(
                  children: [
                    _buildTabPill(
                      index: 0,
                      label: 'Backup',
                      icon: Icons.upload_file_rounded,
                    ),
                    _buildTabPill(
                      index: 1,
                      label: 'Restore',
                      icon: Icons.download_rounded,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),

              // Privacy Callout (API Keys strictly excluded)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: GruvboxColors.bg1,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: GruvboxColors.aqua.withValues(alpha: 0.3),
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.shield_outlined, size: 16, color: GruvboxColors.aqua),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Server API keys stay in OS secure storage and are never included in backups or modified during restore.',
                        style: AppTypography.uiLabel(
                          GruvboxColors.fgMuted,
                          fontSize: 11.5,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),

              // Scrollable Tab Body
              Flexible(
                child: SingleChildScrollView(
                  child: _activeTab == 0
                      ? _buildBackupTab(hasWorkspace: hasWorkspace)
                      : _buildRestoreTab(),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTabPill({
    required int index,
    required String label,
    required IconData icon,
  }) {
    final selected = _activeTab == index;
    return Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(7),
        onTap: _isBusy ? null : () => setState(() => _activeTab = index),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: selected ? GruvboxColors.bg2 : Colors.transparent,
            borderRadius: BorderRadius.circular(7),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 16,
                color: selected ? GruvboxColors.accent : GruvboxColors.fgMuted,
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: AppTypography.uiLabel(
                  selected ? GruvboxColors.fg0 : GruvboxColors.fgMuted,
                  fontSize: 12.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBackupTab({required bool hasWorkspace}) {
    final summary = _localSummary;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_isLoadingSummary && summary == null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Center(
              child: CircularProgressIndicator(
                strokeWidth: 2.2,
                color: GruvboxColors.aqua,
              ),
            ),
          )
        else ...[
          Text(
            'Select Data to Back Up',
            style: AppTypography.uiLabel(
              GruvboxColors.fg0,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          _buildCategoryTile(
            title: 'App Settings',
            subtitle:
                '${summary?.settingsCount ?? 0} keys (layout, typography, AI defaults & server profiles)',
            icon: Icons.tune_rounded,
            iconColor: GruvboxColors.aqua,
            value: _backupOptions.includeSettings,
            onChanged: (v) => setState(
              () => _backupOptions = _backupOptions.copyWith(includeSettings: v),
            ),
          ),
          _buildCategoryTile(
            title: 'AI Chats',
            subtitle:
                '${summary?.chatCount ?? 0} conversations • ${summary?.messageCount ?? 0} messages',
            icon: Icons.forum_outlined,
            iconColor: GruvboxColors.yellow,
            value: _backupOptions.includeAiChats,
            onChanged: (v) => setState(
              () => _backupOptions = _backupOptions.copyWith(includeAiChats: v),
            ),
          ),
          _buildCategoryTile(
            title: 'Custom Themes',
            subtitle: '${summary?.customThemeCount ?? 0} custom themes',
            icon: Icons.palette_outlined,
            iconColor: GruvboxColors.purple,
            value: _backupOptions.includeCustomThemes,
            onChanged: (v) => setState(
              () => _backupOptions = _backupOptions.copyWith(includeCustomThemes: v),
            ),
          ),
          _buildCategoryTile(
            title: 'Document Templates',
            subtitle: '${summary?.templateCount ?? 0} templates',
            icon: Icons.style_outlined,
            iconColor: GruvboxColors.green,
            value: _backupOptions.includeTemplates,
            onChanged: (v) => setState(
              () => _backupOptions = _backupOptions.copyWith(includeTemplates: v),
            ),
          ),
          _buildCategoryTile(
            title: 'Pacing Goals & Writing History',
            subtitle:
                '${summary?.manuscriptTargetCount ?? 0} targets • ${summary?.writingSessionCount ?? 0} sessions',
            icon: Icons.track_changes_rounded,
            iconColor: GruvboxColors.orange,
            value: _backupOptions.includePacing,
            onChanged: (v) => setState(
              () => _backupOptions = _backupOptions.copyWith(includePacing: v),
            ),
          ),
          const SizedBox(height: 14),

          // Action buttons
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              if (hasWorkspace)
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: GruvboxColors.aqua,
                    foregroundColor: GruvboxColors.bgHard,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                  ),
                  icon: _isBusy
                      ? SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: GruvboxColors.bgHard,
                          ),
                        )
                      : const Icon(Icons.save_alt_rounded, size: 17),
                  label: const Text('Save to Workspace (.quill/backups)'),
                  onPressed: (_isBusy || !_backupOptions.hasAnySelected)
                      ? null
                      : _handleSaveToWorkspaceBackups,
                ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: GruvboxColors.fg,
                  side: BorderSide(color: GruvboxColors.bg3),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                ),
                icon: Icon(Icons.folder_open_outlined, size: 17, color: GruvboxColors.yellow),
                label: const Text('Choose Backup Folder...'),
                onPressed: (_isBusy || !_backupOptions.hasAnySelected)
                    ? null
                    : _handleChooseExportFolder,
              ),
            ],
          ),
        ],

        if (_backupError != null) ...[
          const SizedBox(height: 12),
          _buildNoticeCard(
            color: GruvboxColors.red,
            icon: Icons.error_outline_rounded,
            title: 'Backup Error',
            body: _backupError!,
          ),
        ],

        if (_lastExportResult != null) ...[
          const SizedBox(height: 12),
          _buildNoticeCard(
            color: GruvboxColors.green,
            icon: Icons.check_circle_outline_rounded,
            title: 'Backup Created (${_formatBytes(_lastExportResult!.byteLength)})',
            body: _lastExportResult!.filePath,
            trailing: IconButton(
              icon: Icon(Icons.copy_rounded, size: 16, color: GruvboxColors.fgMuted),
              tooltip: 'Copy Backup Path',
              onPressed: () {
                Clipboard.setData(ClipboardData(text: _lastExportResult!.filePath));
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    backgroundColor: GruvboxColors.bg1,
                    content: Text(
                      'Backup path copied to clipboard',
                      style: TextStyle(color: GruvboxColors.green),
                    ),
                    duration: const Duration(seconds: 2),
                  ),
                );
              },
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildRestoreTab() {
    final bundle = _loadedBundle;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            foregroundColor: GruvboxColors.fg,
            side: BorderSide(color: GruvboxColors.aqua.withValues(alpha: 0.6)),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          ),
          icon: Icon(Icons.file_open_outlined, size: 17, color: GruvboxColors.aqua),
          label: const Text('Browse Backup File (.json)...'),
          onPressed: _isBusy ? null : _handleBrowseBackupFile,
        ),

        if (_vaultBackups.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(
            'Recent Workspace Backups (.quill/backups)',
            style: AppTypography.uiLabel(
              GruvboxColors.fgMuted,
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          for (final file in _vaultBackups.take(4))
            Container(
              margin: const EdgeInsets.only(bottom: 6),
              decoration: BoxDecoration(
                color: _selectedBackupPath == file.filePath
                    ? GruvboxColors.bg2
                    : GruvboxColors.bg1,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: _selectedBackupPath == file.filePath
                      ? GruvboxColors.aqua
                      : GruvboxColors.subtleDivider,
                ),
              ),
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: _isBusy ? null : () => _inspectBackupPath(file.filePath),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  child: Row(
                    children: [
                      Icon(Icons.description_outlined, size: 16, color: GruvboxColors.yellow),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              file.fileName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTypography.uiLabel(
                                GruvboxColors.fg,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              '${_formatDateTime(file.modifiedAt)}  •  ${_formatBytes(file.sizeBytes)}',
                              style: AppTypography.uiLabel(
                                GruvboxColors.fgMuted,
                                fontSize: 10.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Text(
                        _selectedBackupPath == file.filePath ? 'Loaded' : 'Inspect',
                        style: AppTypography.uiLabel(
                          _selectedBackupPath == file.filePath
                              ? GruvboxColors.green
                              : GruvboxColors.aqua,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],

        if (_restoreError != null) ...[
          const SizedBox(height: 12),
          _buildNoticeCard(
            color: GruvboxColors.red,
            icon: Icons.error_outline_rounded,
            title: 'Could Not Load Backup',
            body: _restoreError!,
          ),
        ],

        if (bundle != null) ...[
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: GruvboxColors.bg1,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: GruvboxColors.bg3),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.inventory_2_outlined, size: 16, color: GruvboxColors.aqua),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        _selectedBackupPath != null
                            ? p.basename(_selectedBackupPath!)
                            : 'Backup Preview',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.uiLabel(
                          GruvboxColors.fg0,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  'Exported ${_formatDateTime(bundle.exportedAt.toLocal())}  •  Source: ${bundle.platform}  •  v${bundle.schemaVersion}',
                  style: AppTypography.uiLabel(GruvboxColors.fgMuted, fontSize: 11),
                ),
                const SizedBox(height: 10),
                _buildCategoryTile(
                  title: 'App Settings',
                  subtitle: bundle.hasSettings
                      ? '${bundle.summary.settingsCount} settings'
                      : 'Not included in this backup',
                  icon: Icons.tune_rounded,
                  iconColor: GruvboxColors.aqua,
                  value: bundle.hasSettings && _restoreOptions.includeSettings,
                  enabled: bundle.hasSettings,
                  onChanged: (v) => setState(
                    () => _restoreOptions = _restoreOptions.copyWith(includeSettings: v),
                  ),
                ),
                _buildCategoryTile(
                  title: 'AI Chats',
                  subtitle: bundle.hasAiChats
                      ? '${bundle.summary.chatCount} conversations • ${bundle.summary.messageCount} messages'
                      : 'Not included in this backup',
                  icon: Icons.forum_outlined,
                  iconColor: GruvboxColors.yellow,
                  value: bundle.hasAiChats && _restoreOptions.includeAiChats,
                  enabled: bundle.hasAiChats,
                  onChanged: (v) => setState(
                    () => _restoreOptions = _restoreOptions.copyWith(includeAiChats: v),
                  ),
                ),
                _buildCategoryTile(
                  title: 'Custom Themes',
                  subtitle: bundle.hasCustomThemes
                      ? '${bundle.summary.customThemeCount} custom themes'
                      : 'Not included in this backup',
                  icon: Icons.palette_outlined,
                  iconColor: GruvboxColors.purple,
                  value: bundle.hasCustomThemes && _restoreOptions.includeCustomThemes,
                  enabled: bundle.hasCustomThemes,
                  onChanged: (v) => setState(
                    () => _restoreOptions = _restoreOptions.copyWith(includeCustomThemes: v),
                  ),
                ),
                _buildCategoryTile(
                  title: 'Document Templates',
                  subtitle: bundle.hasTemplates
                      ? '${bundle.summary.templateCount} templates'
                      : 'Not included in this backup',
                  icon: Icons.style_outlined,
                  iconColor: GruvboxColors.green,
                  value: bundle.hasTemplates && _restoreOptions.includeTemplates,
                  enabled: bundle.hasTemplates,
                  onChanged: (v) => setState(
                    () => _restoreOptions = _restoreOptions.copyWith(includeTemplates: v),
                  ),
                ),
                _buildCategoryTile(
                  title: 'Pacing Goals & Writing History',
                  subtitle: bundle.hasPacing
                      ? '${bundle.summary.manuscriptTargetCount} targets • ${bundle.summary.writingSessionCount} sessions'
                      : 'Not included in this backup',
                  icon: Icons.track_changes_rounded,
                  iconColor: GruvboxColors.orange,
                  value: bundle.hasPacing && _restoreOptions.includePacing,
                  enabled: bundle.hasPacing,
                  onChanged: (v) => setState(
                    () => _restoreOptions = _restoreOptions.copyWith(includePacing: v),
                  ),
                ),
                const SizedBox(height: 10),

                // Restore mode selector
                Text(
                  'Restore Mode',
                  style: AppTypography.uiLabel(
                    GruvboxColors.fg0,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    _buildRestoreModeOption(
                      mode: BackupRestoreMode.merge,
                      title: 'Merge',
                      subtitle: 'Keep existing & add/update',
                    ),
                    const SizedBox(width: 8),
                    _buildRestoreModeOption(
                      mode: BackupRestoreMode.replace,
                      title: 'Replace',
                      subtitle: 'Clear selected first',
                    ),
                  ],
                ),
                const SizedBox(height: 12),

                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _restoreMode == BackupRestoreMode.replace
                          ? GruvboxColors.orange
                          : GruvboxColors.green,
                      foregroundColor: GruvboxColors.bgHard,
                      padding: const EdgeInsets.symmetric(vertical: 11),
                    ),
                    icon: _isBusy
                        ? SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: GruvboxColors.bgHard,
                            ),
                          )
                        : const Icon(Icons.restore_rounded, size: 17),
                    label: Text(
                      _restoreMode == BackupRestoreMode.replace
                          ? 'Replace & Restore Selected'
                          : 'Merge & Restore Selected',
                    ),
                    onPressed: (_isBusy || !_restoreOptions.hasAnySelected)
                        ? null
                        : _handleRestore,
                  ),
                ),
              ],
            ),
          ),
        ],

        if (_lastRestoreResult != null) ...[
          const SizedBox(height: 12),
          _buildNoticeCard(
            color: GruvboxColors.green,
            icon: Icons.check_circle_outline_rounded,
            title: 'Restore Complete',
            body: _formatRestoreResult(_lastRestoreResult!),
          ),
        ],
      ],
    );
  }

  Widget _buildRestoreModeOption({
    required BackupRestoreMode mode,
    required String title,
    required String subtitle,
  }) {
    final selected = _restoreMode == mode;
    final activeColor =
        mode == BackupRestoreMode.replace ? GruvboxColors.orange : GruvboxColors.green;
    return Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: _isBusy ? null : () => setState(() => _restoreMode = mode),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: selected ? activeColor.withValues(alpha: 0.14) : GruvboxColors.bg,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: selected ? activeColor : GruvboxColors.subtleDivider,
              width: selected ? 1.2 : 0.8,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: AppTypography.uiLabel(
                  selected ? activeColor : GruvboxColors.fg,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                subtitle,
                style: AppTypography.uiLabel(
                  GruvboxColors.fgMuted,
                  fontSize: 10.5,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCategoryTile({
    required String title,
    required String subtitle,
    required IconData icon,
    required Color iconColor,
    required bool value,
    required ValueChanged<bool> onChanged,
    bool enabled = true,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: enabled ? GruvboxColors.bg1 : GruvboxColors.bgHard.withValues(alpha: 0.5),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(
            color: value && enabled
                ? iconColor.withValues(alpha: 0.4)
                : GruvboxColors.subtleDivider,
            width: 0.8,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: CheckboxListTile(
          value: value,
          onChanged: (!enabled || _isBusy)
              ? null
              : (next) => onChanged(next ?? false),
          activeColor: iconColor,
          checkColor: GruvboxColors.bgHard,
          dense: true,
          visualDensity: VisualDensity.compact,
          contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
          secondary: Icon(
            icon,
            size: 18,
            color: enabled ? iconColor : GruvboxColors.fgMuted.withValues(alpha: 0.4),
          ),
          title: Text(
            title,
            style: AppTypography.uiLabel(
              enabled ? GruvboxColors.fg : GruvboxColors.fgMuted,
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          subtitle: Text(
            subtitle,
            style: AppTypography.uiLabel(
              GruvboxColors.fgMuted,
              fontSize: 11,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildNoticeCard({
    required Color color,
    required IconData icon,
    required String title,
    required String body,
    Widget? trailing,
  }) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: AppTypography.uiLabel(
                    color,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  body,
                  style: AppTypography.uiLabel(GruvboxColors.fg, fontSize: 11.5),
                ),
              ],
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }

  String _formatRestoreResult(BackupRestoreResult result) {
    final parts = <String>[
      if (result.settingsRestored > 0) '${result.settingsRestored} settings',
      if (result.chatsRestored > 0)
        '${result.chatsRestored} chats (${result.messagesRestored} msgs)',
      if (result.customThemesRestored > 0) '${result.customThemesRestored} themes',
      if (result.templatesRestored > 0) '${result.templatesRestored} templates',
      if (result.manuscriptTargetsRestored > 0 || result.writingSessionsRestored > 0)
        '${result.manuscriptTargetsRestored} targets, ${result.writingSessionsRestored} sessions',
    ];
    final summaryLine = parts.isEmpty
        ? 'No items needed updating.'
        : 'Restored ${parts.join(', ')}.';
    if (result.skippedLocalPaths.isEmpty) {
      return summaryLine;
    }
    return '$summaryLine\nSkipped ${result.skippedLocalPaths.length} device-specific path(s) that do not exist on this device.';
  }

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  static String _formatDateTime(DateTime dt) {
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    return '$y-$m-$d $hh:$mm';
  }
}
