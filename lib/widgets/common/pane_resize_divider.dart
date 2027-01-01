import 'package:material_ui/material_ui.dart';
import 'package:quill_papyrus_ai/theme/app_motion.dart';
import 'package:quill_papyrus_ai/theme/gruvbox_theme.dart';

/// Quiet architectural seam between horizontal panes. Sits almost invisible at rest
/// as a warm tone-step hairline, revealing a crisp burnished capsule on hover or drag.
class PaneResizeDivider extends StatefulWidget {
  final bool isDragging;
  final void Function(DragStartDetails) onDragStart;
  final void Function(DragUpdateDetails) onDragUpdate;
  final void Function(DragEndDetails) onDragEnd;
  final VoidCallback onDragCancel;
  final VoidCallback onDoubleTap;
  final String tooltip;

  const PaneResizeDivider({
    super.key,
    required this.isDragging,
    required this.onDragStart,
    required this.onDragUpdate,
    required this.onDragEnd,
    required this.onDragCancel,
    required this.onDoubleTap,
    this.tooltip = 'Drag to adjust width • Double-click to reset',
  });

  @override
  State<PaneResizeDivider> createState() => _PaneResizeDividerState();
}

class _PaneResizeDividerState extends State<PaneResizeDivider> {
  bool _isHovered = false;

  @override
  Widget build(BuildContext context) {
    Theme.of(context);
    final active = _isHovered || widget.isDragging;

    return MouseRegion(
      cursor: SystemMouseCursors.resizeLeftRight,
      onEnter: (_) => setState(() => _isHovered = true),
      onExit: (_) => setState(() => _isHovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onDoubleTap: widget.onDoubleTap,
        onHorizontalDragStart: widget.onDragStart,
        onHorizontalDragUpdate: widget.onDragUpdate,
        onHorizontalDragEnd: widget.onDragEnd,
        onHorizontalDragCancel: widget.onDragCancel,
        child: Tooltip(
          message: widget.tooltip,
          waitDuration: const Duration(milliseconds: 650),
          child: SizedBox(
            width: 10.0,
            child: Stack(
              alignment: Alignment.center,
              children: [
                AnimatedContainer(
                  duration: const Duration(milliseconds: 140),
                  curve: AppMotion.snappyEaseOut,
                  width: active ? 2.0 : 0.75,
                  color: active ? GruvboxColors.accent : GruvboxColors.subtleDivider,
                ),
                AnimatedOpacity(
                  duration: const Duration(milliseconds: 140),
                  opacity: active ? 1.0 : 0.0,
                  child: Container(
                    width: 4.0,
                    height: 32.0,
                    decoration: BoxDecoration(
                      color: GruvboxColors.accent,
                      borderRadius: BorderRadius.circular(2.0),
                    ),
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
