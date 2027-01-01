import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:quill_papyrus_ai/models/file_node.dart';
import 'package:quill_papyrus_ai/providers/editor_provider.dart';
import 'package:quill_papyrus_ai/providers/layout_provider.dart';
import 'package:quill_papyrus_ai/providers/workspace_provider.dart';
import 'package:quill_papyrus_ai/services/quick_note_service.dart';
import 'package:quill_papyrus_ai/theme/app_materials.dart';
import 'package:quill_papyrus_ai/theme/app_motion.dart';
import 'package:quill_papyrus_ai/theme/app_typography.dart';
import 'package:quill_papyrus_ai/theme/gruvbox_theme.dart';
import 'package:quill_papyrus_ai/widgets/common/tactile_pressable.dart';
import 'package:quill_papyrus_ai/widgets/dialogs/compiler_dialog.dart';
import 'package:quill_papyrus_ai/widgets/dialogs/global_search_dialog.dart';
import 'package:quill_papyrus_ai/widgets/dialogs/pacing_dialog.dart';
import 'package:quill_papyrus_ai/widgets/dialogs/template_manager_dialog.dart';
import 'package:quill_papyrus_ai/widgets/dialogs/theme_manager_dialog.dart';
import 'package:quill_papyrus_ai/widgets/editor/sync_settings_dialog.dart';

class _PaletteCommand {
  final String title;
  final String shortcut;
  final IconData icon;
  final VoidCallback action;

  const _PaletteCommand({
    required this.title,
    required this.shortcut,
    required this.icon,
    required this.action,
  });
}

class QuickOpenDialog extends ConsumerStatefulWidget {
  final String initialQuery;

  const QuickOpenDialog({super.key, this.initialQuery = ''});

  static Future<void> show(BuildContext context, {String initialQuery = ''}) {
    return showGeneralDialog(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'QuickOpen',
      barrierColor: Colors.black54,
      transitionDuration: AppMotion.commandPaletteEnter,
      pageBuilder: (context, anim1, anim2) => QuickOpenDialog(initialQuery: initialQuery),
      transitionBuilder: (context, anim1, anim2, child) {
        final curveValue = AppMotion.snappyEaseOut.transform(anim1.value);
        return Transform.scale(
          scale: 0.985 + (0.015 * curveValue),
          child: Opacity(
            opacity: anim1.value.clamp(0.0, 1.0),
            child: child,
          ),
        );
      },
    );
  }

  @override
  ConsumerState<QuickOpenDialog> createState() => _QuickOpenDialogState();
}

class _QuickOpenDialogState extends ConsumerState<QuickOpenDialog> {
  final TextEditingController _searchController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final FocusNode _focusNode = FocusNode();
  int _selectedIndex = 0;
  List<FileNode> _allFiles = [];
  List<FileNode> _filteredFiles = [];
  List<_PaletteCommand> _filteredCommands = [];
  String? _rootUri;

  bool get _isCommandMode => _searchController.text.trimLeft().startsWith('>');

  @override
  void initState() {
    super.initState();
    _rootUri = ref.read(workspaceProvider).rootUri;
    _extractFiles();
    if (widget.initialQuery.isNotEmpty) {
      _searchController.text = widget.initialQuery;
    }
    _searchController.addListener(_onSearchChanged);
    _onSearchChanged();
  }

  List<_PaletteCommand> _buildCommands(BuildContext ctx) {
    return [
      _PaletteCommand(
        title: 'Search Workspace Text',
        shortcut: 'Ctrl+Shift+F',
        icon: Icons.manage_search_rounded,
        action: () => GlobalSearchDialog.show(ctx),
      ),
      _PaletteCommand(
        title: 'New Quick Note',
        shortcut: 'Ctrl+N',
        icon: Icons.note_add_outlined,
        action: () => ref.read(quickNoteServiceProvider).createQuickNote(),
      ),
      _PaletteCommand(
        title: 'Toggle Zen Mode',
        shortcut: 'F11',
        icon: Icons.crop_free_rounded,
        action: () => ref.read(layoutProvider.notifier).toggleZenMode(),
      ),
      _PaletteCommand(
        title: 'Toggle File Explorer',
        shortcut: 'Ctrl+Shift+E',
        icon: Icons.folder_outlined,
        action: () => ref.read(layoutProvider.notifier).toggleLeftPane(),
      ),
      _PaletteCommand(
        title: 'Toggle Studio & AI Assistant',
        shortcut: 'Ctrl+J',
        icon: Icons.auto_awesome_outlined,
        action: () => ref.read(layoutProvider.notifier).toggleRightPane(),
      ),
      _PaletteCommand(
        title: 'Word Goals & Pacing',
        shortcut: '',
        icon: Icons.track_changes_rounded,
        action: () => PacingDialog.show(ctx),
      ),
      _PaletteCommand(
        title: 'Export Document (PDF / HTML / Markdown)',
        shortcut: '',
        icon: Icons.menu_book_outlined,
        action: () => CompilerDialog.show(ctx),
      ),
      _PaletteCommand(
        title: 'Color Themes & Paper Grain',
        shortcut: '',
        icon: Icons.palette_outlined,
        action: () => showThemeManagerDialog(ctx, ref),
      ),
      _PaletteCommand(
        title: 'Cycle Paper Grain Intensity',
        shortcut: '',
        icon: Icons.texture_rounded,
        action: () => ref.read(layoutProvider.notifier).cyclePaperGrain(),
      ),
      _PaletteCommand(
        title: 'Templates Library',
        shortcut: '',
        icon: Icons.dashboard_customize_outlined,
        action: () => showTemplateManagerDialog(ctx, ref),
      ),
      _PaletteCommand(
        title: 'Folder Sync Settings',
        shortcut: '',
        icon: Icons.sync_rounded,
        action: () => SyncSettingsDialog.show(ctx),
      ),
    ];
  }

  String _relativePath(FileNode file) {
    if (_rootUri != null && file.path.startsWith(_rootUri!)) {
      final rel = p.relative(file.path, from: _rootUri!);
      return rel == '.' ? file.name : rel;
    }
    return file.name;
  }

  void _scrollToSelected() {
    if (!_scrollController.hasClients) return;
    const itemExtent = 46.0;
    final target = (_selectedIndex * itemExtent - 90.0).clamp(
      0.0,
      _scrollController.position.maxScrollExtent,
    );
    _scrollController.animateTo(
      target,
      duration: const Duration(milliseconds: 120),
      curve: Curves.easeOut,
    );
  }

  void _onSearchChanged() {
    final raw = _searchController.text.trim();
    final query = raw.toLowerCase();
    setState(() {
      if (query.startsWith('>')) {
        final cmdQuery = query.substring(1).trim();
        final allCmds = _buildCommands(context);
        _filteredCommands = cmdQuery.isEmpty
            ? allCmds
            : allCmds.where((c) => c.title.toLowerCase().contains(cmdQuery)).toList();
      } else if (query.isEmpty) {
        _filteredFiles = List.from(_allFiles);
      } else {
        _filteredFiles = _allFiles.where((file) {
          final name = file.name.toLowerCase();
          final rel = _relativePath(file).toLowerCase();
          return name.contains(query) || rel.contains(query);
        }).toList();
      }
      _selectedIndex = 0;
    });
  }

  void _activateSelected() {
    if (_isCommandMode) {
      if (_filteredCommands.isNotEmpty && _selectedIndex < _filteredCommands.length) {
        final cmd = _filteredCommands[_selectedIndex];
        Navigator.of(context).pop();
        cmd.action();
      }
    } else if (_filteredFiles.isNotEmpty && _selectedIndex < _filteredFiles.length) {
      _openFile(_filteredFiles[_selectedIndex]);
    } else if (_searchController.text.trim().isNotEmpty) {
      Navigator.of(context).pop();
      GlobalSearchDialog.show(context);
    }
  }

  void _openFile(FileNode node) {
    ref.read(editorProvider.notifier).openFile(node.uri, node.name);
    Navigator.of(context).pop();
  }

  @override
  void dispose() {
    _searchController.dispose();
    _scrollController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _extractFiles() {
    final tree = ref.read(workspaceProvider).fileTree;
    if (tree == null) return;

    final List<FileNode> files = [];
    void collect(FileNode node) {
      if (!node.isDirectory) {
        files.add(node);
      } else {
        for (final child in node.children) {
          collect(child);
        }
      }
    }

    collect(tree);
    _allFiles = files;
    _filteredFiles = List.from(files);
  }

  @override
  Widget build(BuildContext context) {
    final itemCount = _isCommandMode ? _filteredCommands.length : _filteredFiles.length;

    return Focus(
      autofocus: true,
      onKeyEvent: (node, event) {
        if (event is! KeyDownEvent) return KeyEventResult.ignored;

        if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
          if (itemCount > 0) {
            setState(() {
              _selectedIndex = (_selectedIndex + 1) % itemCount;
            });
            _scrollToSelected();
          }
          return KeyEventResult.handled;
        } else if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
          if (itemCount > 0) {
            setState(() {
              _selectedIndex = (_selectedIndex - 1 + itemCount) % itemCount;
            });
            _scrollToSelected();
          }
          return KeyEventResult.handled;
        } else if (event.logicalKey == LogicalKeyboardKey.enter) {
          _activateSelected();
          return KeyEventResult.handled;
        } else if (event.logicalKey == LogicalKeyboardKey.escape) {
          Navigator.of(context).pop();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Dialog(
        backgroundColor: Colors.transparent,
        alignment: Alignment.topCenter,
        insetPadding: const EdgeInsets.only(top: 80, left: 24, right: 24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 620, maxHeight: 460),
          child: FrostedChrome(
            backgroundColor: GruvboxColors.bgGlassElevated,
            blur: 24.0,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: GruvboxColors.hairlineBorder, width: 1.0),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Top Search Bar
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    border: Border(bottom: BorderSide(color: GruvboxColors.subtleDivider, width: 0.75)),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.search_rounded, color: GruvboxColors.accent, size: 19),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: _searchController,
                          focusNode: _focusNode,
                          autofocus: true,
                          onSubmitted: (_) => _activateSelected(),
                          style: AppTypography.uiLabel(GruvboxColors.fg, fontSize: 14),
                          decoration: InputDecoration(
                            hintText: 'Jump to file, or type > for commands...',
                            hintStyle: AppTypography.uiLabel(GruvboxColors.fgMuted, fontSize: 13),
                            isDense: true,
                            border: InputBorder.none,
                          ),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: GruvboxColors.bg1,
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(color: GruvboxColors.subtleDivider),
                        ),
                        child: Text(
                          'ESC',
                          style: AppTypography.codeMono(
                            GruvboxColors.fgMuted,
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                            height: 1.2,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                // Results List (Commands or Files)
                Flexible(
                  child: _isCommandMode
                      ? (_filteredCommands.isEmpty
                          ? Padding(
                              padding: const EdgeInsets.symmetric(vertical: 32),
                              child: Text('No matching commands', style: TextStyle(color: GruvboxColors.fgMuted, fontSize: 13)),
                            )
                          : ListView.builder(
                              controller: _scrollController,
                              shrinkWrap: true,
                              padding: const EdgeInsets.symmetric(vertical: 4),
                              itemCount: _filteredCommands.length,
                              itemBuilder: (context, index) {
                                final cmd = _filteredCommands[index];
                                final isSelected = index == _selectedIndex;
                                return TactilePressable(
                                  pressedScale: 0.98,
                                  onTap: () {
                                    Navigator.of(context).pop();
                                    cmd.action();
                                  },
                                  child: Container(
                                    decoration: BoxDecoration(
                                      color: isSelected
                                          ? GruvboxColors.bg1.withValues(alpha: 0.85)
                                          : Colors.transparent,
                                      border: Border(
                                        left: BorderSide(
                                          color: isSelected ? GruvboxColors.accent : Colors.transparent,
                                          width: 2.5,
                                        ),
                                      ),
                                    ),
                                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                                    child: Row(
                                      children: [
                                        Icon(cmd.icon, size: 16, color: isSelected ? GruvboxColors.accent : GruvboxColors.fgMuted),
                                        const SizedBox(width: 10),
                                        Expanded(
                                          child: Text(
                                            cmd.title,
                                            style: AppTypography.uiLabel(GruvboxColors.fg, fontSize: 13, fontWeight: FontWeight.w500),
                                          ),
                                        ),
                                        if (cmd.shortcut.isNotEmpty)
                                          Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                            decoration: BoxDecoration(
                                              color: GruvboxColors.bg2,
                                              borderRadius: BorderRadius.circular(4),
                                            ),
                                            child: Text(
                                              cmd.shortcut,
                                              style: AppTypography.tabularMetric(GruvboxColors.fgMuted, fontSize: 10.5),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                );
                              },
                            ))
                      : (_filteredFiles.isEmpty
                          ? Padding(
                              padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.find_in_page_outlined, color: GruvboxColors.fgMuted, size: 34),
                                  const SizedBox(height: 8),
                                  Text(
                                    'No matching files found',
                                    style: TextStyle(color: GruvboxColors.fgMuted, fontSize: 13),
                                  ),
                                  if (_searchController.text.trim().isNotEmpty) ...[
                                    const SizedBox(height: 12),
                                    OutlinedButton.icon(
                                      style: OutlinedButton.styleFrom(
                                        foregroundColor: GruvboxColors.accent,
                                        side: BorderSide(color: GruvboxColors.accent.withValues(alpha: 0.5)),
                                      ),
                                      icon: const Icon(Icons.manage_search_rounded, size: 16),
                                      label: Text('Search vault text for "${_searchController.text.trim()}"'),
                                      onPressed: () {
                                        Navigator.of(context).pop();
                                        GlobalSearchDialog.show(context);
                                      },
                                    ),
                                  ],
                                ],
                              ),
                            )
                          : ListView.builder(
                              controller: _scrollController,
                              shrinkWrap: true,
                              padding: const EdgeInsets.symmetric(vertical: 4),
                              itemCount: _filteredFiles.length,
                              itemBuilder: (context, index) {
                                final file = _filteredFiles[index];
                                final isSelected = index == _selectedIndex;

                                return TactilePressable(
                                  pressedScale: 0.98,
                                  onTap: () => _openFile(file),
                                  child: MouseRegion(
                                    onEnter: (_) {
                                      if (_selectedIndex != index) {
                                        setState(() {
                                          _selectedIndex = index;
                                        });
                                      }
                                    },
                                    child: Container(
                                      decoration: BoxDecoration(
                                        color: isSelected
                                            ? GruvboxColors.bg1.withValues(alpha: 0.85)
                                            : Colors.transparent,
                                        border: Border(
                                          left: BorderSide(
                                            color: isSelected
                                                ? GruvboxColors.accent
                                                : Colors.transparent,
                                            width: 2.5,
                                          ),
                                        ),
                                      ),
                                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                                      child: Row(
                                        children: [
                                          Icon(
                                            file.name.endsWith('.md')
                                                ? Icons.article_outlined
                                                : Icons.insert_drive_file_outlined,
                                        size: 15,
                                        color: isSelected
                                            ? GruvboxColors.accent
                                            : GruvboxColors.fgMuted,
                                      ),
                                      const SizedBox(width: 10),
                                      Flexible(
                                        child: Text(
                                          file.name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: AppTypography.uiLabel(
                                            isSelected ? GruvboxColors.fg0 : GruvboxColors.fg,
                                            fontWeight:
                                                isSelected ? FontWeight.w600 : FontWeight.w400,
                                            fontSize: 13,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          _relativePath(file),
                                          overflow: TextOverflow.ellipsis,
                                          textAlign: TextAlign.right,
                                          style: AppTypography.uiLabel(
                                            GruvboxColors.fgMuted,
                                            fontSize: 11,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        )),
                ),

                // Footer hint bar
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                  decoration: BoxDecoration(
                    color: GruvboxColors.bg,
                    borderRadius: const BorderRadius.only(
                      bottomLeft: Radius.circular(10),
                      bottomRight: Radius.circular(10),
                    ),
                    border: Border(top: BorderSide(color: GruvboxColors.subtleDivider, width: 0.75)),
                  ),
                  child: Row(
                    children: [
                      Text(
                        _isCommandMode
                            ? '${_filteredCommands.length} command${_filteredCommands.length == 1 ? '' : 's'}'
                            : '${_filteredFiles.length} file${_filteredFiles.length == 1 ? '' : 's'}',
                        style: TextStyle(color: GruvboxColors.fgMuted, fontSize: 11),
                      ),
                      const Spacer(),
                      Text(
                        '↑↓ to navigate   ↵ to select   esc to cancel',
                        style: TextStyle(color: GruvboxColors.gray, fontSize: 11),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
