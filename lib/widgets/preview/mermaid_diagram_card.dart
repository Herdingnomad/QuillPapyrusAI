import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:mermaid_flutter/mermaid_flutter.dart';
import 'package:quill_papyrus_ai/services/mermaid_service.dart';
import 'package:quill_papyrus_ai/theme/app_typography.dart';
import 'package:quill_papyrus_ai/theme/gruvbox_theme.dart';
import 'package:quill_papyrus_ai/widgets/common/tactile_pressable.dart';

/// Atelier-styled offline Mermaid diagram card used in both Markdown Preview
/// and Live View (`LiveDocumentEditor`). Includes a zoomable lightbox viewer,
/// copy-source action, optional Live View source-edit / remove controls, and a
/// calm syntax-error fallback.
class MermaidDiagramCard extends StatelessWidget {
  final String source;
  final bool isEditingSource;
  final VoidCallback? onToggleEditSource;
  final VoidCallback? onRemove;
  final double maxInlineHeight;

  const MermaidDiagramCard({
    super.key,
    required this.source,
    this.isEditingSource = false,
    this.onToggleEditSource,
    this.onRemove,
    this.maxInlineHeight = 420.0,
  });

  static void showLightbox(BuildContext context, String source) {
    final label = MermaidService.detectDiagramLabel(source);
    final mermaidTheme = MermaidService.themeForAppTheme();

    showDialog<void>(
      context: context,
      builder: (dialogCtx) {
        final size = MediaQuery.sizeOf(dialogCtx);
        return Dialog(
          backgroundColor: GruvboxColors.bg,
          insetPadding: const EdgeInsets.all(20),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: GruvboxColors.hairlineBorder, width: 1.0),
          ),
          clipBehavior: Clip.antiAlias,
          child: SizedBox(
            width: (size.width * 0.88).clamp(320.0, 1280.0),
            height: (size.height * 0.84).clamp(300.0, 900.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  height: 40,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  decoration: BoxDecoration(
                    color: GruvboxColors.bgHard,
                    border: Border(
                      bottom: BorderSide(color: GruvboxColors.subtleDivider, width: 0.75),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.account_tree_outlined, size: 15, color: GruvboxColors.accent),
                      const SizedBox(width: 8),
                      Text(
                        'MERMAID • $label',
                        style: AppTypography.uiLabel(
                          GruvboxColors.fg,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                        ).copyWith(letterSpacing: 0.8),
                      ),
                      const Spacer(),
                      TactilePressable(
                        tooltip: 'Copy Mermaid Markdown',
                        onTap: () {
                          Clipboard.setData(
                            ClipboardData(text: '```mermaid\n${source.trim()}\n```'),
                          );
                          ScaffoldMessenger.of(dialogCtx).showSnackBar(
                            SnackBar(
                              backgroundColor: GruvboxColors.bg1,
                              duration: const Duration(seconds: 1),
                              content: Text(
                                'Copied Mermaid source',
                                style: TextStyle(color: GruvboxColors.green),
                              ),
                            ),
                          );
                        },
                        child: Padding(
                          padding: const EdgeInsets.all(6),
                          child: Icon(Icons.copy_rounded, size: 15, color: GruvboxColors.fgMuted),
                        ),
                      ),
                      const SizedBox(width: 4),
                      TactilePressable(
                        tooltip: 'Close',
                        onTap: () => Navigator.of(dialogCtx).pop(),
                        child: Padding(
                          padding: const EdgeInsets.all(6),
                          child: Icon(Icons.close_rounded, size: 17, color: GruvboxColors.fgMuted),
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: ColoredBox(
                    color: GruvboxColors.bg,
                    child: MermaidView(
                      source: source,
                      theme: mermaidTheme,
                      errorBuilder: (ctx, error) => _MermaidErrorFallback(
                        source: source,
                        error: error,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    final trimmed = source.trim();
    final label = MermaidService.detectDiagramLabel(trimmed);
    final mermaidTheme = MermaidService.themeForAppTheme();

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 10.0),
      decoration: BoxDecoration(
        color: GruvboxColors.bgHard.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(8.0),
        border: Border.all(
          color: isEditingSource
              ? GruvboxColors.accent.withValues(alpha: 0.55)
              : GruvboxColors.subtleDivider,
          width: isEditingSource ? 1.0 : 0.75,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Header strip
          Container(
            height: 30,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: GruvboxColors.bgHard.withValues(alpha: 0.85),
              border: Border(
                bottom: BorderSide(color: GruvboxColors.subtleDivider, width: 0.65),
              ),
            ),
            child: Row(
              children: [
                Icon(Icons.account_tree_outlined, size: 13.5, color: GruvboxColors.accent),
                const SizedBox(width: 6),
                Text(
                  'MERMAID • $label',
                  style: AppTypography.uiLabel(
                    GruvboxColors.fgMuted,
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                  ).copyWith(letterSpacing: 0.8),
                ),
                const Spacer(),
                if (onToggleEditSource != null)
                  TactilePressable(
                    tooltip: isEditingSource ? 'Done Editing Source' : 'Edit Mermaid Source',
                    onTap: onToggleEditSource!,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            isEditingSource ? Icons.check_rounded : Icons.code_rounded,
                            size: 13,
                            color: isEditingSource ? GruvboxColors.accent : GruvboxColors.fgMuted,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            isEditingSource ? 'Done' : 'Source',
                            style: AppTypography.uiLabel(
                              isEditingSource ? GruvboxColors.accent : GruvboxColors.fgMuted,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                TactilePressable(
                  tooltip: 'Copy Mermaid Markdown',
                  onTap: () {
                    Clipboard.setData(
                      ClipboardData(text: '```mermaid\n$trimmed\n```'),
                    );
                    ScaffoldMessenger.of(context).hideCurrentSnackBar();
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        backgroundColor: GruvboxColors.bg1,
                        duration: const Duration(seconds: 1),
                        content: Text(
                          'Copied Mermaid source',
                          style: TextStyle(color: GruvboxColors.green),
                        ),
                      ),
                    );
                  },
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Icon(Icons.copy_rounded, size: 13, color: GruvboxColors.fgMuted),
                  ),
                ),
                TactilePressable(
                  tooltip: 'Inspect / Zoom Diagram',
                  onTap: () => showLightbox(context, trimmed),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Icon(Icons.open_in_full_rounded, size: 13, color: GruvboxColors.fgMuted),
                  ),
                ),
                if (onRemove != null)
                  TactilePressable(
                    tooltip: 'Remove Diagram',
                    onTap: onRemove!,
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(Icons.delete_outline_rounded, size: 13.5, color: GruvboxColors.red),
                    ),
                  ),
              ],
            ),
          ),

          // Rendered diagram canvas
          if (trimmed.isEmpty)
            Padding(
              padding: const EdgeInsets.all(14),
              child: Text(
                'Empty Mermaid diagram block',
                style: AppTypography.uiLabel(GruvboxColors.fgMuted, fontSize: 12),
              ),
            )
          else
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxInlineHeight),
              child: SingleChildScrollView(
                scrollDirection: Axis.vertical,
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.all(14),
                  child: MermaidDiagram(
                    source: trimmed,
                    theme: mermaidTheme,
                    keepLastGoodSceneOnError: true,
                    errorBuilder: (ctx, error) => _MermaidErrorFallback(
                      source: trimmed,
                      error: error,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _MermaidErrorFallback extends StatelessWidget {
  final String source;
  final Object error;

  const _MermaidErrorFallback({
    required this.source,
    required this.error,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(maxWidth: 640),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: GruvboxColors.bg1.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: GruvboxColors.orange.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(Icons.warning_amber_rounded, size: 15, color: GruvboxColors.orange),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Mermaid syntax notice: $error',
                  style: AppTypography.uiLabel(
                    GruvboxColors.orange,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SelectableText(
            source,
            style: AppTypography.codeMono(GruvboxColors.fg, fontSize: 12),
          ),
        ],
      ),
    );
  }
}
