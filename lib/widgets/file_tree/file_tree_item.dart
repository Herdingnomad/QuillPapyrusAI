import 'dart:io';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:quill_papyrus_ai/models/file_node.dart';
import 'package:quill_papyrus_ai/providers/editor_provider.dart';
import 'package:quill_papyrus_ai/providers/pacing_provider.dart';
import 'package:quill_papyrus_ai/providers/theme_provider.dart';
import 'package:quill_papyrus_ai/providers/workspace_provider.dart';
import 'package:quill_papyrus_ai/services/document_scanner_service.dart';
import 'package:quill_papyrus_ai/services/share_service.dart';
import 'package:quill_papyrus_ai/services/textbundle_service.dart';
import 'package:quill_papyrus_ai/theme/app_typography.dart';
import 'package:quill_papyrus_ai/theme/gruvbox_theme.dart';
import 'package:quill_papyrus_ai/widgets/dialogs/compiler_dialog.dart';
import 'package:quill_papyrus_ai/widgets/dialogs/pacing_dialog.dart';

class FileTreeItem extends ConsumerStatefulWidget {
  final FileNode node;
  final int indentLevel;

  const FileTreeItem({
    super.key,
    required this.node,
    required this.indentLevel,
  });

  @override
  ConsumerState<FileTreeItem> createState() => _FileTreeItemState();
}

class _FileTreeItemState extends ConsumerState<FileTreeItem> {
  bool _isDragHovered = false;

  @override
  Widget build(BuildContext context) {
    ref.watch(themeProvider);
    final node = widget.node;
    final indentLevel = widget.indentLevel;

    final editorState = ref.watch(editorProvider);
    final activeFileUri = editorState.activeFileUri;
    final isTextBundle = node.isTextBundle;
    final isDirectory = node.isDirectory && !isTextBundle;
    final isSelected = activeFileUri == node.uri ||
        (isTextBundle &&
            activeFileUri != null &&
            TextBundleService.bundleRootForFile(activeFileUri) == node.uri);
    final secondaryFileUri = editorState.isDualPaneOpen
        ? (editorState.focusedSlot == EditorPaneSlot.primary
            ? editorState.secondaryTab?.uri
            : editorState.primaryTab?.uri)
        : null;
    final isVisibleInOtherSplit = !isSelected &&
        secondaryFileUri != null &&
        (secondaryFileUri == node.uri ||
            (isTextBundle &&
                TextBundleService.bundleRootForFile(secondaryFileUri) == node.uri));
    final isFolderSelected = isDirectory && ref.watch(workspaceProvider).selectedFolderUri == node.uri;
    final isExpanded = isDirectory && ref.watch(workspaceProvider).expandedDirs.contains(node.uri);
    final isMd = node.name.toLowerCase().endsWith('.md');
    final isArchive = node.isArchive;
    final hasUnsavedChanges = ref.watch(editorProvider).tabs.any(
          (t) =>
              (t.uri == node.uri ||
                  (isTextBundle && TextBundleService.bundleRootForFile(t.uri) == node.uri)) &&
              t.isDirty,
        );

    final Widget baseRow = Container(
      margin: const EdgeInsets.symmetric(horizontal: 5.0, vertical: 1.0),
      decoration: BoxDecoration(
        color: _isDragHovered
            ? GruvboxColors.accent.withValues(alpha: 0.2)
            : (isFolderSelected
                ? GruvboxColors.bg1
                : (isSelected ? GruvboxColors.bg1 : Colors.transparent)),
        border: _isDragHovered
            ? Border.all(color: GruvboxColors.accent, width: 1.2)
            : ((isSelected || isFolderSelected)
                ? Border(
                    left: BorderSide(color: GruvboxColors.accent, width: 2.2),
                  )
                : (isVisibleInOtherSplit
                    ? Border(
                        left: BorderSide(
                          color: GruvboxColors.aqua.withValues(alpha: 0.75),
                          width: 2.0,
                        ),
                      )
                    : null)),
        borderRadius: BorderRadius.circular(5.0),
      ),
      padding: const EdgeInsets.symmetric(vertical: 4.0, horizontal: 4.0),
      child: Row(
        children: [
          SizedBox(width: indentLevel * 13.0),
          if (indentLevel > 0)
            Container(
              width: 1,
              height: 18,
              color: GruvboxColors.subtleDivider,
              margin: const EdgeInsets.only(right: 6),
            ),
          if (isDirectory)
            Icon(
              isExpanded ? Icons.keyboard_arrow_down_rounded : Icons.keyboard_arrow_right_rounded,
              color: isFolderSelected ? GruvboxColors.accent : GruvboxColors.fgMuted,
              size: 15,
            ),
          if (!isDirectory) const SizedBox(width: 15),
          Icon(
            isDirectory
                ? (isExpanded ? Icons.folder_open_outlined : Icons.folder_outlined)
                : (isTextBundle
                    ? Icons.inventory_2_outlined
                    : (isArchive
                        ? Icons.folder_zip_outlined
                        : (node.name.toLowerCase().endsWith('.pdf')
                            ? Icons.picture_as_pdf_outlined
                            : (isMd ? Icons.article_outlined : Icons.insert_drive_file_outlined)))),
            color: isDirectory
                ? (isFolderSelected ? GruvboxColors.accent : GruvboxColors.fg2)
                : (isTextBundle
                    ? (isSelected ? GruvboxColors.accent : GruvboxColors.purple)
                    : (isArchive
                        ? (isSelected ? GruvboxColors.accent : GruvboxColors.orange)
                        : (node.name.toLowerCase().endsWith('.pdf')
                            ? GruvboxColors.red.withValues(alpha: 0.85)
                            : (isSelected ? GruvboxColors.accent : GruvboxColors.fgMuted)))),
            size: 14.5,
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              node.name,
              style: AppTypography.uiLabel(
                (isFolderSelected || isSelected) ? GruvboxColors.fg0 : GruvboxColors.fg,
                fontWeight: (isFolderSelected || isSelected) ? FontWeight.w600 : FontWeight.w400,
                fontSize: 12.5,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (isDirectory) ...[
            Builder(
              builder: (ctx) {
                final pacing = ref.watch(pacingProvider);
                final folderTarget = pacing.targetForFolder(node.uri);
                if (folderTarget == null) return const SizedBox.shrink();
                final currentWords = pacing.wordsForFolder(node.uri);
                final pct = (pacing.progressForFolder(node.uri) * 100).toInt();
                final isMet = currentWords >= folderTarget.targetManuscriptWords;
                return Tooltip(
                  message: 'Folder Goal: $currentWords / ${folderTarget.targetManuscriptWords} words ($pct%)',
                  child: InkWell(
                    onTap: () => PacingDialog.show(context, folderUri: node.uri, folderName: node.name),
                    borderRadius: BorderRadius.circular(4),
                    child: Container(
                      margin: const EdgeInsets.only(right: 4),
                      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                      decoration: BoxDecoration(
                        color: isMet ? GruvboxColors.green.withValues(alpha: 0.15) : GruvboxColors.yellow.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(
                          color: isMet ? GruvboxColors.green.withValues(alpha: 0.45) : GruvboxColors.yellow.withValues(alpha: 0.45),
                          width: 0.7,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            isMet ? Icons.check_circle_rounded : Icons.track_changes_rounded,
                            size: 10,
                            color: isMet ? GruvboxColors.green : GruvboxColors.yellow,
                          ),
                          const SizedBox(width: 3),
                          Text(
                            '$currentWords/${folderTarget.targetManuscriptWords}w',
                            style: TextStyle(
                              fontSize: 9.5,
                              fontWeight: FontWeight.w600,
                              color: isMet ? GruvboxColors.green : GruvboxColors.fg2,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ],
          if (hasUnsavedChanges)
            Container(
              margin: const EdgeInsets.only(right: 4),
              width: 5.5,
              height: 5.5,
              decoration: BoxDecoration(
                color: GruvboxColors.orange,
                shape: BoxShape.circle,
              ),
            ),
          Builder(
            builder: (btnCtx) {
              final isTouch = Platform.isAndroid || Platform.isIOS;
              return IconButton(
                icon: Icon(Icons.more_horiz_rounded,
                    size: isTouch ? 18 : 15, color: GruvboxColors.fgMuted.withValues(alpha: 0.78)),
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: BoxConstraints(
                  minWidth: isTouch ? 36 : 26,
                  minHeight: isTouch ? 36 : 26,
                ),
                tooltip: 'Actions',
                onPressed: () => _showContextMenu(btnCtx, ref),
              );
            },
          ),
        ],
      ),
    );

    Widget itemContent = baseRow;

    // If directory, accept drop targets for dragging files into this folder
    if (isDirectory) {
      itemContent = DragTarget<FileNode>(
        onWillAcceptWithDetails: (details) {
          final incoming = details.data;
          if (incoming.uri == node.uri) return false;
          // Cannot drop a folder into its own descendant
          if (node.uri.startsWith(incoming.uri)) return false;
          // Cannot drop if already directly inside this folder
          final parent = p.dirname(incoming.uri);
          if (p.equals(parent, node.uri)) return false;
          return true;
        },
        onAcceptWithDetails: (details) async {
          setState(() {
            _isDragHovered = false;
          });
          final incoming = details.data;
          final success = await ref.read(workspaceProvider.notifier).moveNode(incoming.uri, node.uri);
          if (context.mounted && success) {
            // Auto expand the folder so user sees the dropped item
            ref.read(workspaceProvider.notifier).expandDirectory(node.uri);

            // Update open tab URI if the moved file was open
            final newPath = p.join(node.uri, incoming.name);
            ref.read(editorProvider.notifier).updateFileUri(incoming.uri, newPath);

            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                backgroundColor: GruvboxColors.bg1,
                duration: const Duration(seconds: 2),
                content: Text(
                  'Moved "${incoming.name}" into "${node.name}"',
                  style: TextStyle(color: GruvboxColors.green),
                ),
              ),
            );
          }
        },
        onLeave: (_) {
          setState(() {
            _isDragHovered = false;
          });
        },
        onMove: (_) {
          if (!_isDragHovered) {
            setState(() {
              _isDragHovered = true;
            });
          }
        },
        builder: (context, candidateData, rejectedData) => baseRow,
      );
    }

    final bool isDesktop = !Platform.isAndroid && !Platform.isIOS;

    Widget buildFeedback() {
      return Material(
        color: Colors.transparent,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: GruvboxColors.bg1,
            borderRadius: BorderRadius.circular(4.0),
            border: Border.all(color: GruvboxColors.aqua, width: 1.5),
            boxShadow: const [
              BoxShadow(color: Colors.black54, blurRadius: 8, offset: Offset(0, 3)),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                node.isDirectory ? Icons.folder : Icons.description,
                size: 16,
                color: node.isDirectory ? GruvboxColors.orange : GruvboxColors.blue,
              ),
              const SizedBox(width: 8),
              Text(
                node.name,
                style: TextStyle(
                  color: GruvboxColors.fg,
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  decoration: TextDecoration.none,
                ),
              ),
            ],
          ),
        ),
      );
    }

    final inkWellChild = InkWell(
      onTap: () async {
        if (isDirectory) {
          ref.read(workspaceProvider.notifier).selectFolder(node.uri);
          ref.read(workspaceProvider.notifier).toggleDirectoryExpansion(node.uri);
        } else if (isTextBundle) {
          final mdFile = await TextBundleService.findMarkdownFile(node.uri);
          if (mdFile != null) {
            ref.read(workspaceProvider.notifier).selectFile(mdFile.path);
            await ref.read(editorProvider.notifier).openFile(mdFile.path, node.name);
          }
        } else {
          ref.read(workspaceProvider.notifier).selectFile(node.uri);
          ref.read(editorProvider.notifier).openFile(node.uri, node.name);
        }
      },
      onSecondaryTapDown: (details) {
        _showContextMenu(context, ref, tapPosition: details.globalPosition);
      },
      child: itemContent,
    );

    Widget draggableItem;
    if (isDesktop) {
      draggableItem = Draggable<FileNode>(
        data: node,
        dragAnchorStrategy: pointerDragAnchorStrategy,
        feedback: buildFeedback(),
        childWhenDragging: Opacity(opacity: 0.35, child: itemContent),
        child: inkWellChild,
      );
    } else {
      // Android (including DeX) & iOS: 400ms long-press drag with haptic feedback
      draggableItem = LongPressDraggable<FileNode>(
        data: node,
        delay: const Duration(milliseconds: 400),
        hapticFeedbackOnStart: true,
        dragAnchorStrategy: pointerDragAnchorStrategy,
        feedback: buildFeedback(),
        childWhenDragging: Opacity(opacity: 0.35, child: itemContent),
        child: inkWellChild,
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        draggableItem,
        if (isDirectory && isExpanded)
          ...node.sortedChildren.map((child) => FileTreeItem(
                key: ValueKey(child.uri),
                node: child,
                indentLevel: indentLevel + 1,
              )),
      ],
    );
  }

  List<_FileItemActionSection> _buildContextMenuSections() {
    final isFolder = widget.node.isDirectory && !widget.node.isTextBundle;
    final lowerName = widget.node.name.toLowerCase();
    final isMd = lowerName.endsWith('.md') || lowerName.endsWith('.markdown');
    final isPdf = lowerName.endsWith('.pdf');
    final sections = <_FileItemActionSection>[];

    if (isFolder) {
      sections.add(
        _FileItemActionSection(
          header: 'CREATE',
          actions: [
            _FileItemAction(
              id: 'new_file',
              label: 'New File',
              icon: Icons.note_add_outlined,
              iconColor: GruvboxColors.aqua,
            ),
            _FileItemAction(
              id: 'new_textbundle',
              label: 'New TextBundle Note',
              icon: Icons.inventory_2_outlined,
              iconColor: GruvboxColors.purple,
            ),
            _FileItemAction(
              id: 'new_folder',
              label: 'New Folder',
              icon: Icons.create_new_folder_outlined,
              iconColor: GruvboxColors.yellow,
            ),
          ],
        ),
      );
      sections.add(
        _FileItemActionSection(
          header: 'FOLDER TOOLS',
          actions: [
            _FileItemAction(
              id: 'compile_folder',
              label: 'Compile Folder...',
              icon: Icons.print_outlined,
              iconColor: GruvboxColors.yellow,
            ),
            _FileItemAction(
              id: 'folder_goal',
              label: 'Folder Goal...',
              icon: Icons.track_changes_rounded,
              iconColor: GruvboxColors.yellow,
            ),
            _FileItemAction(
              id: 'scan_to_pdf',
              label: Platform.isWindows ? 'Scan with Windows Camera...' : 'Scan Document to PDF...',
              icon: Icons.document_scanner_outlined,
              iconColor: GruvboxColors.aqua,
            ),
          ],
        ),
      );
    } else {
      final size = MediaQuery.sizeOf(context);
      final canOpenSideBySide = size.width >= 680.0 && size.height >= 480.0;
      final docActions = <_FileItemAction>[
        if (canOpenSideBySide)
          _FileItemAction(
            id: 'open_to_side',
            label: 'Open to the Side',
            icon: Icons.vertical_split_rounded,
            iconColor: GruvboxColors.accent,
          ),
        if (widget.node.isArchive) ...[
          _FileItemAction(
            id: 'open_archive',
            label: 'Open Archive in App',
            icon: Icons.folder_zip_outlined,
            iconColor: GruvboxColors.orange,
          ),
          _FileItemAction(
            id: 'extract_archive',
            label: widget.node.isTextPack ? 'Import as .textbundle' : 'Extract to Workspace',
            icon: Icons.unarchive_outlined,
            iconColor: GruvboxColors.aqua,
          ),
        ],
        if (isPdf)
          _FileItemAction(
            id: 'view_pdf',
            label: 'View PDF in App',
            icon: Icons.picture_as_pdf_outlined,
            iconColor: GruvboxColors.red,
          ),
        if (isMd) ...[
          _FileItemAction(
            id: 'convert_to_textbundle',
            label: 'Convert to .textbundle',
            icon: Icons.inventory_2_outlined,
            iconColor: GruvboxColors.purple,
          ),
          _FileItemAction(
            id: 'print_file',
            label: 'Print File...',
            icon: Icons.print_outlined,
            iconColor: GruvboxColors.aqua,
          ),
        ],
      ];
      if (docActions.isNotEmpty) {
        sections.add(_FileItemActionSection(header: 'DOCUMENT', actions: docActions));
      }

      if (widget.node.isTextBundle) {
        sections.add(
          _FileItemActionSection(
            header: 'SHARE',
            actions: [
              _FileItemAction(
                id: 'share_textpack',
                label: 'Share as .textpack',
                icon: Icons.ios_share_rounded,
                iconColor: GruvboxColors.purple,
              ),
              _FileItemAction(
                id: 'share_textbundle_zip',
                label: 'Share as .zip',
                icon: Icons.folder_zip_outlined,
                iconColor: GruvboxColors.orange,
              ),
              _FileItemAction(
                id: 'share_textbundle_md',
                label: 'Share Markdown (.md)',
                icon: Icons.article_outlined,
                iconColor: GruvboxColors.aqua,
              ),
            ],
          ),
        );
      } else {
        sections.add(
          _FileItemActionSection(
            header: 'SHARE',
            actions: [
              _FileItemAction(
                id: 'share_file',
                label: 'Share File...',
                icon: Icons.share_outlined,
                iconColor: GruvboxColors.aqua,
              ),
            ],
          ),
        );
      }
    }

    sections.add(
      _FileItemActionSection(
        header: 'MANAGE',
        actions: [
          _FileItemAction(
            id: 'move_to',
            label: 'Move to Folder...',
            icon: Icons.drive_file_move_outlined,
            iconColor: GruvboxColors.orange,
          ),
          _FileItemAction(
            id: 'rename',
            label: 'Rename',
            icon: Icons.edit_outlined,
            iconColor: GruvboxColors.blue,
          ),
          _FileItemAction(
            id: 'copy_path',
            label: 'Copy Path',
            icon: Icons.copy_rounded,
            iconColor: GruvboxColors.gray,
          ),
        ],
      ),
    );

    sections.add(
      _FileItemActionSection(
        header: null,
        actions: [
          _FileItemAction(
            id: 'delete',
            label: 'Delete',
            icon: Icons.delete_outline_rounded,
            iconColor: GruvboxColors.red,
            isDestructive: true,
          ),
        ],
      ),
    );

    return sections;
  }

  Future<void> _handleContextMenuAction(String value, WidgetRef ref) async {
    if (!mounted) return;
    if (value == 'new_file') {
      _showCreateDialog(context, ref, isFolder: false);
    } else if (value == 'new_textbundle') {
      _showCreateTextBundleDialog(context, ref);
    } else if (value == 'new_folder') {
      _showCreateDialog(context, ref, isFolder: true);
    } else if (value == 'open_archive') {
      ref.read(editorProvider.notifier).openFile(widget.node.uri, widget.node.name);
    } else if (value == 'extract_archive') {
      _extractArchive(context, ref);
    } else if (value == 'convert_to_textbundle') {
      _convertToTextBundle(context, ref);
    } else if (value == 'compile_folder') {
      CompilerDialog.show(context, initialFolderUri: widget.node.uri);
    } else if (value == 'folder_goal') {
      PacingDialog.show(context, folderUri: widget.node.uri, folderName: widget.node.name);
    } else if (value == 'scan_to_pdf') {
      ref.read(documentScannerServiceProvider).scanAndSave(context, widget.node.uri);
    } else if (value == 'view_pdf') {
      ref.read(editorProvider.notifier).openFile(widget.node.uri, widget.node.name);
    } else if (value == 'print_file') {
      CompilerDialog.show(context, initialFileUri: widget.node.uri, singleFileMode: true);
    } else if (value == 'share_file') {
      _shareNode(context, ref);
    } else if (value == 'share_textpack') {
      _shareNode(context, ref, textBundleFormat: TextBundleShareFormat.textpack);
    } else if (value == 'share_textbundle_zip') {
      _shareNode(context, ref, textBundleFormat: TextBundleShareFormat.zip);
    } else if (value == 'open_to_side') {
      if (widget.node.isTextBundle) {
        final mdFile = await TextBundleService.findMarkdownFile(widget.node.uri);
        if (mdFile != null) {
          await ref
              .read(editorProvider.notifier)
              .openFileInSecondary(mdFile.path, widget.node.name);
        }
      } else {
        await ref
            .read(editorProvider.notifier)
            .openFileInSecondary(widget.node.uri, widget.node.name);
      }
    } else if (value == 'share_textbundle_md') {
      _shareNode(context, ref, textBundleFormat: TextBundleShareFormat.markdown);
    } else if (value == 'move_to') {
      _showMoveToDialog(context, ref);
    } else if (value == 'rename') {
      _showRenameDialog(context, ref);
    } else if (value == 'copy_path') {
      Clipboard.setData(ClipboardData(text: widget.node.uri));
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: GruvboxColors.bg1,
          duration: const Duration(seconds: 1),
          content: Text('Copied path: ${widget.node.name}', style: TextStyle(color: GruvboxColors.green)),
        ),
      );
    } else if (value == 'delete') {
      _showDeleteConfirmation(context, ref);
    }
  }

  void _showContextMenu(BuildContext targetContext, WidgetRef ref, {Offset? tapPosition}) {
    final sections = _buildContextMenuSections();
    final useBottomSheet = MediaQuery.sizeOf(targetContext).width < 650;

    if (useBottomSheet) {
      final isFolder = widget.node.isDirectory && !widget.node.isTextBundle;
      showModalBottomSheet<void>(
        context: targetContext,
        useSafeArea: true,
        backgroundColor: Colors.transparent,
        isScrollControlled: true,
        builder: (modalCtx) => Container(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(modalCtx).height * 0.8,
          ),
          decoration: BoxDecoration(
            color: GruvboxColors.bg1,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(18)),
            border: Border(
              top: BorderSide(color: GruvboxColors.hairlineBorder, width: 1),
              left: BorderSide(color: GruvboxColors.hairlineBorder, width: 1),
              right: BorderSide(color: GruvboxColors.hairlineBorder, width: 1),
            ),
          ),
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
          child: SafeArea(
            top: false,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      margin: const EdgeInsets.only(bottom: 10),
                      decoration: BoxDecoration(
                        color: GruvboxColors.fgMuted.withValues(alpha: 0.4),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  Row(
                    children: [
                      Icon(
                        isFolder
                            ? Icons.folder_outlined
                            : (widget.node.isTextBundle
                                ? Icons.inventory_2_outlined
                                : Icons.article_outlined),
                        size: 18,
                        color: isFolder ? GruvboxColors.accent : GruvboxColors.fg2,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          widget.node.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypography.sectionTitle(GruvboxColors.fg, fontSize: 15),
                        ),
                      ),
                      IconButton(
                        icon: Icon(Icons.close_rounded, size: 18, color: GruvboxColors.fgMuted),
                        onPressed: () => Navigator.of(modalCtx).pop(),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  for (int sIdx = 0; sIdx < sections.length; sIdx++) ...[
                    if (sIdx > 0) Divider(height: 14, color: GruvboxColors.subtleDivider),
                    if (sections[sIdx].header != null)
                      Padding(
                        padding: const EdgeInsets.only(left: 4, top: 2, bottom: 4),
                        child: Text(
                          sections[sIdx].header!,
                          style: AppTypography.uiLabel(
                            GruvboxColors.fgMuted,
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                          ).copyWith(letterSpacing: 1.0),
                        ),
                      ),
                    for (final item in sections[sIdx].actions)
                      InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: () {
                          Navigator.of(modalCtx).pop();
                          _handleContextMenuAction(item.id, ref);
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                          child: Row(
                            children: [
                              Icon(item.icon, size: 17, color: item.iconColor),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  item.label,
                                  style: AppTypography.uiLabel(
                                    item.isDestructive ? GruvboxColors.red : GruvboxColors.fg,
                                    fontSize: 13.5,
                                    fontWeight: item.isDestructive ? FontWeight.w600 : FontWeight.w400,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ],
              ),
            ),
          ),
        ),
      );
      return;
    }

    final RenderBox? overlay = Overlay.of(targetContext).context.findRenderObject() as RenderBox?;
    if (overlay == null) return;

    RelativeRect position;
    if (tapPosition != null) {
      position = RelativeRect.fromRect(
        Rect.fromLTWH(tapPosition.dx, tapPosition.dy, 0, 0),
        Offset.zero & overlay.size,
      );
    } else {
      final RenderBox? buttonBox = targetContext.findRenderObject() as RenderBox?;
      if (buttonBox == null) return;
      final buttonTopLeft = buttonBox.localToGlobal(Offset.zero, ancestor: overlay);
      final buttonBottomRight = buttonBox.localToGlobal(buttonBox.size.bottomRight(Offset.zero), ancestor: overlay);
      position = RelativeRect.fromRect(
        Rect.fromPoints(buttonTopLeft, buttonBottomRight),
        Offset.zero & overlay.size,
      );
    }

    final menuItems = <PopupMenuEntry<String>>[];
    for (int sIdx = 0; sIdx < sections.length; sIdx++) {
      final section = sections[sIdx];
      if (sIdx > 0) {
        menuItems.add(const PopupMenuDivider(height: 8));
      }
      if (section.header != null) {
        menuItems.add(
          PopupMenuItem<String>(
            enabled: false,
            height: 22,
            child: Text(
              section.header!,
              style: AppTypography.uiLabel(
                GruvboxColors.fgMuted,
                fontSize: 10,
                fontWeight: FontWeight.w700,
              ).copyWith(letterSpacing: 0.9),
            ),
          ),
        );
      }
      for (final item in section.actions) {
        menuItems.add(
          PopupMenuItem<String>(
            value: item.id,
            height: 36,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(item.icon, size: 16, color: item.iconColor),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    item.label,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: item.isDestructive ? GruvboxColors.red : GruvboxColors.fg,
                      fontSize: 13,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      }
    }

    showMenu<String>(
      context: targetContext,
      position: position,
      color: GruvboxColors.bg1,
      items: menuItems,
    ).then((value) {
      if (value == null) return;
      _handleContextMenuAction(value, ref);
    });
  }

  void _showMoveToDialog(BuildContext context, WidgetRef ref) {
    final workspaceState = ref.read(workspaceProvider);
    final root = workspaceState.fileTree;
    if (root == null) return;

    // Collect all directories in the workspace
    final List<FileNode> directories = [];
    void collectDirs(FileNode n) {
      if (n.isDirectory && !n.isTextBundle) {
        if (n.uri != widget.node.uri && !n.uri.startsWith(widget.node.uri)) {
          directories.add(n);
        }
        for (final child in n.children) {
          collectDirs(child);
        }
      }
    }

    collectDirs(root);

    showDialog(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: GruvboxColors.bg1,
        title: Text('Move ${widget.node.name} to...', style: TextStyle(color: GruvboxColors.fg)),
        content: SizedBox(
          width: double.maxFinite,
          child: directories.isEmpty
              ? Text('No other directories available.', style: TextStyle(color: GruvboxColors.gray))
              : ListView.builder(
                  shrinkWrap: true,
                  itemCount: directories.length,
                  itemBuilder: (ctx, index) {
                    final dir = directories[index];
                    return ListTile(
                      leading: Icon(Icons.folder, color: GruvboxColors.yellow, size: 20),
                      title: Text(
                        dir.path.isEmpty ? '${dir.name} (Root)' : dir.path,
                        style: TextStyle(color: GruvboxColors.fg, fontSize: 13),
                      ),
                      onTap: () async {
                        Navigator.pop(dialogCtx);
                        final success = await ref.read(workspaceProvider.notifier).moveNode(widget.node.uri, dir.uri);
                        if (context.mounted && success) {
                          ref.read(workspaceProvider.notifier).expandDirectory(dir.uri);
                          final newPath = p.join(dir.uri, widget.node.name);
                          ref.read(editorProvider.notifier).updateFileUri(widget.node.uri, newPath);
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              backgroundColor: GruvboxColors.bg1,
                              content: Text(
                                'Moved ${widget.node.name} to ${dir.name}',
                                style: TextStyle(color: GruvboxColors.green),
                              ),
                            ),
                          );
                        }
                      },
                    );
                  },
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx),
            child: Text('Cancel', style: TextStyle(color: GruvboxColors.gray)),
          ),
        ],
      ),
    );
  }

  void _showCreateDialog(BuildContext context, WidgetRef ref, {required bool isFolder}) {
    final controller = TextEditingController(text: isFolder ? '' : 'NewDocument.md');
    showDialog(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: GruvboxColors.bg1,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              isFolder ? 'Create Folder' : 'Create New File',
              style: TextStyle(color: GruvboxColors.fg),
            ),
            const SizedBox(height: 2),
            Text(
              'in ${widget.node.name}',
              style: TextStyle(color: GruvboxColors.gray, fontSize: 11),
            ),
          ],
        ),
        content: TextField(
          controller: controller,
          autofocus: true,
          style: TextStyle(color: GruvboxColors.fg),
          decoration: InputDecoration(
            hintText: isFolder ? 'Folder name' : 'File name (.md)',
            hintStyle: TextStyle(color: GruvboxColors.gray),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx),
            child: Text('Cancel', style: TextStyle(color: GruvboxColors.gray)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: GruvboxColors.aqua,
              foregroundColor: GruvboxColors.bgHard,
            ),
            onPressed: () async {
              final name = controller.text.trim();
              if (name.isNotEmpty) {
                if (isFolder) {
                  await ref.read(workspaceProvider.notifier).createDirectory(widget.node.uri, name);
                } else {
                  final newUri = await ref.read(workspaceProvider.notifier).createFile(widget.node.uri, name);
                  if (newUri != null) {
                    ref.read(editorProvider.notifier).openFile(newUri, name);
                  }
                }
                ref.read(workspaceProvider.notifier).expandDirectory(widget.node.uri);
                ref.read(workspaceProvider.notifier).selectFolder(widget.node.uri);
              }
              if (dialogCtx.mounted) {
                Navigator.pop(dialogCtx);
              }
            },
            child: const Text('Create'),
          ),
        ],
      ),
    );
  }

  void _showRenameDialog(BuildContext context, WidgetRef ref) {
    final controller = TextEditingController(text: widget.node.name);
    showDialog(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: GruvboxColors.bg1,
        title: Text('Rename', style: TextStyle(color: GruvboxColors.fg)),
        content: TextField(
          controller: controller,
          autofocus: true,
          style: TextStyle(color: GruvboxColors.fg),
          decoration: InputDecoration(
            hintText: 'New name',
            hintStyle: TextStyle(color: GruvboxColors.gray),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx),
            child: Text('Cancel', style: TextStyle(color: GruvboxColors.gray)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: GruvboxColors.blue,
              foregroundColor: GruvboxColors.bgHard,
            ),
            onPressed: () {
              final newName = controller.text.trim();
              if (newName.isNotEmpty && newName != widget.node.name) {
                ref.read(workspaceProvider.notifier).renameNode(widget.node.uri, newName);
              }
              Navigator.pop(dialogCtx);
            },
            child: const Text('Rename'),
          ),
        ],
      ),
    );
  }

  void _showDeleteConfirmation(BuildContext context, WidgetRef ref) {
    showDialog(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: GruvboxColors.bg1,
        title: Text('Delete', style: TextStyle(color: GruvboxColors.fg)),
        content: Text(
          'Are you sure you want to delete ${widget.node.name}?',
          style: TextStyle(color: GruvboxColors.fg),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx),
            child: Text('Cancel', style: TextStyle(color: GruvboxColors.gray)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: GruvboxColors.red,
              foregroundColor: GruvboxColors.bgHard,
            ),
            onPressed: () {
              ref.read(workspaceProvider.notifier).deleteNode(widget.node.uri);
              Navigator.pop(dialogCtx);
            },
            child: const Text('Delete'),
          ),
        ],
      ),
    );
  }

  Future<void> _showCreateTextBundleDialog(BuildContext context, WidgetRef ref) async {
    final controller = TextEditingController();
    final title = await showDialog<String>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: GruvboxColors.bg1,
        title: Text('New TextBundle Note', style: TextStyle(color: GruvboxColors.fg0, fontSize: 15)),
        content: TextField(
          controller: controller,
          autofocus: true,
          style: TextStyle(color: GruvboxColors.fg0, fontSize: 13),
          decoration: InputDecoration(
            hintText: 'Note title (creates .textbundle)',
            hintStyle: TextStyle(color: GruvboxColors.gray),
          ),
          onSubmitted: (val) => Navigator.pop(dialogCtx, val.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx),
            child: Text('Cancel', style: TextStyle(color: GruvboxColors.gray)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: GruvboxColors.purple,
              foregroundColor: GruvboxColors.bgHard,
            ),
            onPressed: () => Navigator.pop(dialogCtx, controller.text.trim()),
            child: const Text('Create'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (title == null || title.isEmpty) return;

    try {
      final mdFile = await TextBundleService.createTextBundle(
        parentDir: widget.node.uri,
        title: title,
      );
      await ref.read(workspaceProvider.notifier).refreshWorkspace();
      await ref.read(editorProvider.notifier).openFile(mdFile.path, p.basename(mdFile.parent.path));
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: GruvboxColors.bg2,
            content: Text('Failed to create TextBundle: $e', style: TextStyle(color: GruvboxColors.red)),
          ),
        );
      }
    }
  }

  Future<void> _convertToTextBundle(BuildContext context, WidgetRef ref) async {
    try {
      final editorNotifier = ref.read(editorProvider.notifier);
      await editorNotifier.flushPendingWrites();

      final workspaceRoot = ref.read(workspaceProvider).rootUri;
      final oldUri = widget.node.uri;
      final wasOpen = ref.read(editorProvider).tabs.any((t) => t.uri == oldUri || p.equals(t.uri, oldUri));
      final mdFile = await TextBundleService.convertMarkdownToTextBundle(
        mdFilePath: oldUri,
        workspaceRoot: workspaceRoot,
      );
      final bundleName = p.basename(mdFile.parent.path);

      if (wasOpen) {
        editorNotifier.updateFileUri(oldUri, mdFile.path, newFileName: bundleName);
        await editorNotifier.reloadFile(mdFile.path);
      } else {
        await editorNotifier.openFile(mdFile.path, bundleName);
      }

      await ref.read(workspaceProvider.notifier).refreshWorkspace();
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: GruvboxColors.bg2,
            content: Text(
              'Converted to $bundleName with bundled assets',
              style: TextStyle(color: GruvboxColors.green),
            ),
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: GruvboxColors.bg2,
            content: Text('Conversion failed: $e', style: TextStyle(color: GruvboxColors.red)),
          ),
        );
      }
    }
  }

  Future<void> _extractArchive(BuildContext context, WidgetRef ref) async {
    try {
      final destDir = p.dirname(widget.node.uri);
      if (widget.node.isTextPack) {
        final bundleDir = await TextBundleService.extractTextPackToWorkspace(
          archivePath: widget.node.uri,
          destinationDir: destDir,
        );
        await ref.read(workspaceProvider.notifier).refreshWorkspace();
        final mdFile = await TextBundleService.findMarkdownFile(bundleDir.path);
        if (mdFile != null) {
          await ref.read(editorProvider.notifier).openFile(mdFile.path, p.basename(bundleDir.path));
        }
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              backgroundColor: GruvboxColors.bg2,
              content: Text(
                'Imported ${p.basename(bundleDir.path)}',
                style: TextStyle(color: GruvboxColors.green),
              ),
            ),
          );
        }
      } else {
        final outDir = await TextBundleService.extractZipToDirectory(
          zipPath: widget.node.uri,
          destinationDir: destDir,
        );
        await ref.read(workspaceProvider.notifier).refreshWorkspace();
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              backgroundColor: GruvboxColors.bg2,
              content: Text(
                'Extracted to ${p.basename(outDir.path)}/',
                style: TextStyle(color: GruvboxColors.green),
              ),
            ),
          );
        }
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: GruvboxColors.bg2,
            content: Text('Extract failed: $e', style: TextStyle(color: GruvboxColors.red)),
          ),
        );
      }
    }
  }

  Future<void> _shareNode(
    BuildContext context,
    WidgetRef ref, {
    TextBundleShareFormat? textBundleFormat,
  }) async {
    // Flush any unsaved edits for this file/bundle before sharing so the
    // recipient always receives the latest version on disk.
    final isTextBundle = widget.node.isTextBundle;
    final hasDirty = ref.read(editorProvider).tabs.any(
          (t) =>
              t.isDirty &&
              (t.uri == widget.node.uri ||
                  (isTextBundle &&
                      TextBundleService.bundleRootForFile(t.uri) == widget.node.uri)),
        );
    if (hasDirty) {
      await ref.read(editorProvider.notifier).saveAllFiles();
    }

    final ShareResult result;
    if (isTextBundle) {
      result = await ShareService.shareTextBundle(
        bundleDirPath: widget.node.uri,
        format: textBundleFormat ?? TextBundleShareFormat.textpack,
      );
    } else {
      result = await ShareService.shareFile(filePath: widget.node.uri);
    }

    if (!context.mounted) return;
    if (!result.success || !Platform.isAndroid) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: GruvboxColors.bg1,
          duration: const Duration(seconds: 2),
          content: Text(
            result.message,
            style: TextStyle(
              color: result.success ? GruvboxColors.green : GruvboxColors.red,
            ),
          ),
        ),
      );
    }
  }
}

class _FileItemAction {
  final String id;
  final String label;
  final IconData icon;
  final Color iconColor;
  final bool isDestructive;

  const _FileItemAction({
    required this.id,
    required this.label,
    required this.icon,
    required this.iconColor,
    this.isDestructive = false,
  });
}

class _FileItemActionSection {
  final String? header;
  final List<_FileItemAction> actions;

  const _FileItemActionSection({
    required this.header,
    required this.actions,
  });
}
