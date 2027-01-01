import 'dart:typed_data';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:quill_papyrus_ai/providers/editor_provider.dart';
import 'package:quill_papyrus_ai/providers/workspace_provider.dart';
import 'package:quill_papyrus_ai/services/textbundle_service.dart';
import 'package:quill_papyrus_ai/theme/gruvbox_theme.dart';

/// In-app viewer for `.zip` and `.textpack` archives.
/// Allows browsing archive entries, previewing text/Markdown/images in-memory,
/// importing `.textpack` bundles directly into the workspace, or extracting `.zip` archives.
class ArchiveViewerWidget extends ConsumerStatefulWidget {
  final String filePath;
  final String documentName;

  const ArchiveViewerWidget({
    super.key,
    required this.filePath,
    required this.documentName,
  });

  @override
  ConsumerState<ArchiveViewerWidget> createState() => _ArchiveViewerWidgetState();
}

class _ArchiveViewerWidgetState extends ConsumerState<ArchiveViewerWidget> {
  List<ArchiveEntryInfo> _entries = const [];
  bool _isLoading = true;
  bool _isExtracting = false;
  String? _error;

  ArchiveEntryInfo? _selectedEntry;
  String? _previewText;
  Uint8List? _previewImageBytes;
  bool _loadingPreview = false;

  @override
  void initState() {
    super.initState();
    _loadArchive();
  }

  @override
  void didUpdateWidget(covariant ArchiveViewerWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.filePath != widget.filePath) {
      _loadArchive();
    }
  }

  Future<void> _loadArchive() async {
    setState(() {
      _isLoading = true;
      _error = null;
      _selectedEntry = null;
      _previewText = null;
      _previewImageBytes = null;
    });

    try {
      final entries = await TextBundleService.listArchiveEntries(widget.filePath);
      if (!mounted) return;
      setState(() {
        _entries = entries;
        _isLoading = false;
      });

      // Auto-select the primary Markdown file if one exists (e.g., text.markdown in a .textpack)
      final firstMd = entries.where((e) => !e.isDirectory && e.isMarkdown).firstOrNull;
      if (firstMd != null) {
        _selectEntry(firstMd);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Failed to open archive: $e';
        _isLoading = false;
      });
    }
  }

  Future<void> _selectEntry(ArchiveEntryInfo entry) async {
    if (entry.isDirectory) return;
    setState(() {
      _selectedEntry = entry;
      _previewText = null;
      _previewImageBytes = null;
      _loadingPreview = true;
    });

    try {
      if (entry.isImage) {
        final bytes = await TextBundleService.readBytesEntryFromArchive(widget.filePath, entry.name);
        if (!mounted) return;
        setState(() {
          _previewImageBytes = bytes;
          _loadingPreview = false;
        });
      } else if (entry.isTextPreviewable) {
        final text = await TextBundleService.readTextEntryFromArchive(widget.filePath, entry.name);
        if (!mounted) return;
        setState(() {
          _previewText = text ?? '';
          _loadingPreview = false;
        });
      } else {
        setState(() => _loadingPreview = false);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _previewText = 'Error reading entry: $e';
        _loadingPreview = false;
      });
    }
  }

  Future<void> _importAsTextBundle() async {
    final destDir = _resolveDestinationDir();
    if (destDir == null) return;
    setState(() => _isExtracting = true);
    try {
      final bundleDir = await TextBundleService.extractTextPackToWorkspace(
        archivePath: widget.filePath,
        destinationDir: destDir,
      );
      await ref.read(workspaceProvider.notifier).refreshWorkspace();
      final mdFile = await TextBundleService.findMarkdownFile(bundleDir.path);
      if (mdFile != null) {
        await ref.read(editorProvider.notifier).openFile(mdFile.path, p.basename(bundleDir.path));
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: GruvboxColors.bg2,
            content: Text(
              'Imported ${p.basename(bundleDir.path)} into workspace',
              style: TextStyle(color: GruvboxColors.green),
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: GruvboxColors.bg2,
            content: Text('Import failed: $e', style: TextStyle(color: GruvboxColors.red)),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isExtracting = false);
    }
  }

  Future<void> _extractArchive() async {
    final destDir = _resolveDestinationDir();
    if (destDir == null) return;
    setState(() => _isExtracting = true);
    try {
      final outDir = await TextBundleService.extractZipToDirectory(
        zipPath: widget.filePath,
        destinationDir: destDir,
      );
      await ref.read(workspaceProvider.notifier).refreshWorkspace();
      if (mounted) {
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
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: GruvboxColors.bg2,
            content: Text('Extraction failed: $e', style: TextStyle(color: GruvboxColors.red)),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isExtracting = false);
    }
  }

  String? _resolveDestinationDir() {
    final workspaceRoot = ref.read(workspaceProvider).rootUri;
    final parent = p.dirname(widget.filePath);
    if (workspaceRoot != null && workspaceRoot.isNotEmpty && p.isWithin(workspaceRoot, widget.filePath)) {
      return parent;
    }
    return workspaceRoot?.isNotEmpty == true ? workspaceRoot : parent;
  }

  String _formatSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final isBundleArchive = TextBundleService.isTextPackPath(widget.filePath) ||
        TextBundleService.archiveContainsTextBundle(_entries);
    final fileEntries = _entries.where((e) => !e.isDirectory).toList();
    final totalBytes = fileEntries.fold<int>(0, (sum, e) => sum + e.size);

    return Container(
      color: GruvboxColors.bg,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header bar
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: GruvboxColors.bg1,
              border: Border(bottom: BorderSide(color: GruvboxColors.bg3)),
            ),
            child: Wrap(
              spacing: 10,
              runSpacing: 8,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      isBundleArchive ? Icons.inventory_2_outlined : Icons.folder_zip_outlined,
                      color: isBundleArchive ? GruvboxColors.purple : GruvboxColors.orange,
                      size: 20,
                    ),
                    const SizedBox(width: 8),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.documentName,
                          style: TextStyle(
                            color: GruvboxColors.fg0,
                            fontSize: 13.5,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Text(
                          '${fileEntries.length} file(s) • ${_formatSize(totalBytes)}',
                          style: TextStyle(color: GruvboxColors.fgMuted, fontSize: 11),
                        ),
                      ],
                    ),
                  ],
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    if (isBundleArchive)
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: GruvboxColors.accent,
                          foregroundColor: GruvboxColors.bgHard,
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        ),
                        icon: const Icon(Icons.unarchive_outlined, size: 16),
                        label: const Text('Import & Open .textbundle', style: TextStyle(fontSize: 12)),
                        onPressed: _isExtracting ? null : _importAsTextBundle,
                      ),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: GruvboxColors.aqua,
                        side: BorderSide(color: GruvboxColors.aqua.withValues(alpha: 0.5)),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      ),
                      icon: const Icon(Icons.drive_folder_upload_outlined, size: 16),
                      label: const Text('Extract to Workspace', style: TextStyle(fontSize: 12)),
                      onPressed: _isExtracting ? null : _extractArchive,
                    ),
                  ],
                ),
              ],
            ),
          ),

          if (_isExtracting)
            LinearProgressIndicator(
              minHeight: 2,
              backgroundColor: GruvboxColors.bg2,
              color: GruvboxColors.accent,
            ),

          Expanded(
            child: _isLoading
                ? Center(child: CircularProgressIndicator(color: GruvboxColors.accent))
                : _error != null
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(_error!, style: TextStyle(color: GruvboxColors.red)),
                        ),
                      )
                    : LayoutBuilder(
                        builder: (context, constraints) {
                          final isWide = constraints.maxWidth >= 620;
                          final listWidget = _buildEntryList(fileEntries);
                          final previewWidget = _buildPreviewPane();

                          if (isWide) {
                            return Row(
                              children: [
                                SizedBox(width: 260, child: listWidget),
                                VerticalDivider(width: 1, color: GruvboxColors.bg3),
                                Expanded(child: previewWidget),
                              ],
                            );
                          }
                          return Column(
                            children: [
                              SizedBox(height: constraints.maxHeight * 0.4, child: listWidget),
                              Divider(height: 1, color: GruvboxColors.bg3),
                              Expanded(child: previewWidget),
                            ],
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }

  Widget _buildEntryList(List<ArchiveEntryInfo> fileEntries) {
    if (fileEntries.isEmpty) {
      return Center(
        child: Text('Archive is empty', style: TextStyle(color: GruvboxColors.fgMuted, fontSize: 12)),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 6),
      itemCount: fileEntries.length,
      itemBuilder: (context, index) {
        final entry = fileEntries[index];
        final isSelected = _selectedEntry?.name == entry.name;
        final IconData icon;
        final Color iconColor;
        if (entry.isMarkdown) {
          icon = Icons.article_outlined;
          iconColor = GruvboxColors.aqua;
        } else if (entry.isImage) {
          icon = Icons.image_outlined;
          iconColor = GruvboxColors.green;
        } else if (entry.isPdf) {
          icon = Icons.picture_as_pdf_outlined;
          iconColor = GruvboxColors.red;
        } else if (entry.isJson) {
          icon = Icons.data_object;
          iconColor = GruvboxColors.yellow;
        } else {
          icon = Icons.insert_drive_file_outlined;
          iconColor = GruvboxColors.fgMuted;
        }

        return InkWell(
          onTap: () => _selectEntry(entry),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            color: isSelected ? GruvboxColors.accent.withValues(alpha: 0.14) : Colors.transparent,
            child: Row(
              children: [
                Icon(icon, size: 15, color: iconColor),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.baseName,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: isSelected ? GruvboxColors.fg0 : GruvboxColors.fg,
                          fontSize: 12,
                          fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
                        ),
                      ),
                      Text(
                        entry.name,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: GruvboxColors.gray, fontSize: 10),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  _formatSize(entry.size),
                  style: TextStyle(color: GruvboxColors.fgMuted, fontSize: 10),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildPreviewPane() {
    if (_selectedEntry == null) {
      return Center(
        child: Text(
          'Select a file in the archive to preview',
          style: TextStyle(color: GruvboxColors.fgMuted, fontSize: 12.5),
        ),
      );
    }

    if (_loadingPreview) {
      return Center(child: CircularProgressIndicator(color: GruvboxColors.accent));
    }

    if (_previewImageBytes != null) {
      return InteractiveViewer(
        minScale: 0.5,
        maxScale: 4.0,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Image.memory(_previewImageBytes!, fit: BoxFit.contain),
          ),
        ),
      );
    }

    if (_previewText != null) {
      return SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: SelectableText(
          _previewText!,
          style: TextStyle(
            color: GruvboxColors.fg,
            fontSize: 13,
            height: 1.5,
            fontFamily: _selectedEntry!.isJson ? 'JetBrainsMono' : null,
          ),
        ),
      );
    }

    return Center(
      child: Text(
        'Binary file (${_formatSize(_selectedEntry!.size)}) — extract archive to open.',
        style: TextStyle(color: GruvboxColors.fgMuted, fontSize: 12),
      ),
    );
  }
}
