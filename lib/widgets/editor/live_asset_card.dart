import 'dart:io';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:quill_papyrus_ai/providers/editor_provider.dart';
import 'package:quill_papyrus_ai/providers/workspace_provider.dart';
import 'package:quill_papyrus_ai/services/asset_resolver_service.dart';
import 'package:quill_papyrus_ai/services/textbundle_service.dart';
import 'package:quill_papyrus_ai/theme/app_typography.dart';
import 'package:quill_papyrus_ai/theme/gruvbox_theme.dart';
import 'package:quill_papyrus_ai/widgets/dialogs/media_lightbox_dialog.dart';
import 'package:quill_papyrus_ai/widgets/editor/live_asset_parser.dart';
import 'package:quill_papyrus_ai/widgets/preview/audio_player_card.dart';

/// Renders a linked or embedded local asset (photo, voice recording, PDF,
/// archive, or linked document) directly inline inside the Live View editor.
class LiveAssetCard extends ConsumerWidget {
  final LinkedAssetRef asset;
  final String? currentDocUri;
  final VoidCallback? onToggleEditSource;
  final VoidCallback? onRemoveAsset;
  final bool isEditingSource;

  const LiveAssetCard({
    super.key,
    required this.asset,
    required this.currentDocUri,
    this.onToggleEditSource,
    this.onRemoveAsset,
    this.isEditingSource = false,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final workspaceState = ref.watch(workspaceProvider);
    final resolvedPath = AssetResolverService.resolvePath(
      rawPath: asset.rawPath,
      currentDocUri: currentDocUri,
      workspaceRoot: workspaceState.rootUri,
      workspaceTree: workspaceState.fileTree,
    );

    final bool isAudio = resolvedPath != null && AssetResolverService.isAudio(resolvedPath);
    final bool isImage = resolvedPath != null && AssetResolverService.isImage(resolvedPath);
    final bool isTextBundle =
        resolvedPath != null && TextBundleService.isTextBundlePath(resolvedPath);
    final bool fileExists = resolvedPath != null &&
        (isTextBundle ? Directory(resolvedPath).existsSync() : File(resolvedPath).existsSync());

    if (isAudio && fileExists) {
      return _wrapWithActions(
        context: context,
        child: AudioPlayerCard(
          audioPath: resolvedPath,
          title: asset.label,
        ),
      );
    }

    if (isImage && fileExists) {
      return _buildPhotoCard(context, resolvedPath);
    }

    if (fileExists) {
      return _buildLinkedFileCard(context, ref, resolvedPath, isTextBundle: isTextBundle);
    }

    return _buildMissingAssetCard(context);
  }

  Widget _buildPhotoCard(BuildContext context, String resolvedPath) {
    final file = File(resolvedPath);

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8.0),
      alignment: Alignment.centerLeft,
      child: GestureDetector(
        onTap: () {
          MediaLightboxDialog.show(
            context,
            imagePath: resolvedPath,
            title: asset.label,
          );
        },
        child: Container(
          width: asset.customWidth,
          constraints: const BoxConstraints(maxHeight: 380),
          decoration: BoxDecoration(
            color: GruvboxColors.bg1,
            borderRadius: BorderRadius.circular(8.0),
            border: Border.all(color: GruvboxColors.subtleDivider),
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            children: [
              Image.file(
                file,
                fit: BoxFit.contain,
                errorBuilder: (ctx, err, stack) => _buildMissingAssetCard(context),
              ),
              Positioned(
                bottom: 6,
                right: 6,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.72),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.zoom_in_rounded, size: 12, color: GruvboxColors.fg),
                      const SizedBox(width: 4),
                      Text(
                        asset.label,
                        style: AppTypography.uiLabel(GruvboxColors.fg, fontSize: 10.5),
                      ),
                    ],
                  ),
                ),
              ),
              if (onToggleEditSource != null || onRemoveAsset != null)
                Positioned(
                  top: 6,
                  right: 6,
                  child: _buildOverlayActionPill(),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLinkedFileCard(
    BuildContext context,
    WidgetRef ref,
    String resolvedPath, {
    required bool isTextBundle,
  }) {
    final lower = resolvedPath.toLowerCase();
    final IconData icon;
    final Color iconColor;
    final String kindBadge;

    if (lower.endsWith('.pdf')) {
      icon = Icons.picture_as_pdf_outlined;
      iconColor = GruvboxColors.red;
      kindBadge = 'PDF';
    } else if (lower.endsWith('.zip') || lower.endsWith('.textpack')) {
      icon = Icons.folder_zip_outlined;
      iconColor = GruvboxColors.orange;
      kindBadge = 'ARCHIVE';
    } else if (isTextBundle) {
      icon = Icons.inventory_2_outlined;
      iconColor = GruvboxColors.purple;
      kindBadge = 'BUNDLE';
    } else if (lower.endsWith('.md') || lower.endsWith('.markdown') || lower.endsWith('.txt')) {
      icon = Icons.article_outlined;
      iconColor = GruvboxColors.accent;
      kindBadge = 'NOTE';
    } else {
      icon = Icons.attach_file_rounded;
      iconColor = GruvboxColors.aqua;
      final ext = p.extension(resolvedPath).replaceFirst('.', '').toUpperCase();
      kindBadge = ext.isNotEmpty ? ext : 'FILE';
    }

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6.0),
      decoration: BoxDecoration(
        color: GruvboxColors.bg1.withValues(alpha: 0.75),
        borderRadius: BorderRadius.circular(8.0),
        border: Border.all(color: GruvboxColors.subtleDivider, width: 0.85),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(8.0),
          onTap: () async {
            if (isTextBundle) {
              final mdFile = await TextBundleService.findMarkdownFile(resolvedPath);
              if (mdFile != null) {
                await ref
                    .read(editorProvider.notifier)
                    .openFile(mdFile.path, p.basename(resolvedPath));
              }
              return;
            }
            await ref
                .read(editorProvider.notifier)
                .openFile(resolvedPath, p.basename(resolvedPath));
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 9.0),
            child: Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: iconColor.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: iconColor.withValues(alpha: 0.32)),
                  ),
                  alignment: Alignment.center,
                  child: Icon(icon, size: 18, color: iconColor),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        asset.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.uiLabel(
                          GruvboxColors.fg,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        asset.rawPath,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.uiLabel(
                          GruvboxColors.fgMuted,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: GruvboxColors.bgHard.withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(color: GruvboxColors.subtleDivider, width: 0.65),
                  ),
                  child: Text(
                    kindBadge,
                    style: AppTypography.tabularMetric(
                      GruvboxColors.fgMuted,
                      fontSize: 9.5,
                    ),
                  ),
                ),
                if (onToggleEditSource != null || onRemoveAsset != null) ...[
                  const SizedBox(width: 6),
                  _buildInlineActionButtons(),
                ],
                const SizedBox(width: 4),
                Icon(Icons.open_in_new_rounded, size: 14, color: GruvboxColors.fgMuted),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMissingAssetCard(BuildContext context) {
    final bool looksAudio = AssetResolverService.isAudio(asset.rawPath);
    final bool looksImage = AssetResolverService.isImage(asset.rawPath);

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6.0),
      padding: const EdgeInsets.symmetric(horizontal: 11.0, vertical: 8.0),
      decoration: BoxDecoration(
        color: GruvboxColors.bg1.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(8.0),
        border: Border.all(color: GruvboxColors.red.withValues(alpha: 0.45), width: 0.8),
      ),
      child: Row(
        children: [
          Icon(
            looksAudio
                ? Icons.audio_file_outlined
                : (looksImage ? Icons.broken_image_outlined : Icons.link_off_rounded),
            size: 18,
            color: GruvboxColors.red,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Asset not found: ${asset.rawPath}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.uiLabel(GruvboxColors.fgMuted, fontSize: 12),
            ),
          ),
          if (onToggleEditSource != null || onRemoveAsset != null) ...[
            const SizedBox(width: 6),
            _buildInlineActionButtons(),
          ],
        ],
      ),
    );
  }

  Widget _wrapWithActions({
    required BuildContext context,
    required Widget child,
  }) {
    if (onToggleEditSource == null && onRemoveAsset == null) {
      return child;
    }
    return Stack(
      children: [
        child,
        Positioned(
          top: 12,
          right: 8,
          child: _buildOverlayActionPill(),
        ),
      ],
    );
  }

  Widget _buildOverlayActionPill() {
    return Container(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.68),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (onToggleEditSource != null)
            IconButton(
              icon: Icon(
                isEditingSource ? Icons.check_rounded : Icons.code_rounded,
                size: 14,
                color: isEditingSource ? GruvboxColors.green : GruvboxColors.fg,
              ),
              tooltip: isEditingSource ? 'Done Editing Link' : 'Edit Asset Link',
              padding: const EdgeInsets.all(5),
              constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
              onPressed: onToggleEditSource,
            ),
          if (onRemoveAsset != null)
            IconButton(
              icon: Icon(Icons.close_rounded, size: 14, color: GruvboxColors.fgMuted),
              tooltip: 'Remove Asset Link',
              padding: const EdgeInsets.all(5),
              constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
              onPressed: onRemoveAsset,
            ),
        ],
      ),
    );
  }

  Widget _buildInlineActionButtons() {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (onToggleEditSource != null)
          IconButton(
            icon: Icon(
              isEditingSource ? Icons.check_rounded : Icons.code_rounded,
              size: 14,
              color: isEditingSource ? GruvboxColors.green : GruvboxColors.fgMuted,
            ),
            tooltip: isEditingSource ? 'Done Editing Link' : 'Edit Asset Link',
            padding: const EdgeInsets.all(4),
            constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
            onPressed: onToggleEditSource,
          ),
        if (onRemoveAsset != null)
          IconButton(
            icon: Icon(Icons.close_rounded, size: 14, color: GruvboxColors.fgMuted),
            tooltip: 'Remove Asset Link',
            padding: const EdgeInsets.all(4),
            constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
            onPressed: onRemoveAsset,
          ),
      ],
    );
  }
}
