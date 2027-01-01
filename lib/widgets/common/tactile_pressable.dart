import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:quill_papyrus_ai/theme/app_motion.dart';
import 'package:quill_papyrus_ai/theme/gruvbox_theme.dart';

/// Tactile, keyboard-accessible pressable widget with subtle scale feedback,
/// pointer hover cursor, focus ring, and button semantics.
class TactilePressable extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final VoidCallback? onSecondaryTap;
  final double pressedScale;
  final String? tooltip;
  final String? semanticLabel;
  final bool? selected;
  final HitTestBehavior behavior;

  const TactilePressable({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.onSecondaryTap,
    this.pressedScale = 0.965,
    this.tooltip,
    this.semanticLabel,
    this.selected,
    this.behavior = HitTestBehavior.opaque,
  });

  @override
  State<TactilePressable> createState() => _TactilePressableState();
}

class _TactilePressableState extends State<TactilePressable> {
  bool _isPressed = false;
  bool _isFocused = false;

  bool get _isInteractive =>
      widget.onTap != null || widget.onLongPress != null || widget.onSecondaryTap != null;

  void _handleTapDown(TapDownDetails _) {
    if (!_isInteractive) return;
    setState(() => _isPressed = true);
    if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
      HapticFeedback.selectionClick();
    }
  }

  void _handleTapUp(TapUpDetails _) {
    if (_isPressed) setState(() => _isPressed = false);
  }

  void _handleTapCancel() {
    if (_isPressed) setState(() => _isPressed = false);
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;

    Widget core = AnimatedScale(
      scale: (_isPressed && !reduceMotion) ? widget.pressedScale : 1.0,
      duration: reduceMotion ? Duration.zero : AppMotion.pressFeedback,
      curve: AppMotion.snappyEaseOut,
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(6),
          border: _isFocused
              ? Border.all(color: GruvboxColors.accent, width: 1.5)
              : null,
        ),
        child: GestureDetector(
          behavior: widget.behavior,
          onTapDown: _handleTapDown,
          onTapUp: _handleTapUp,
          onTapCancel: _handleTapCancel,
          onTap: widget.onTap,
          onLongPress: widget.onLongPress,
          onSecondaryTap: widget.onSecondaryTap,
          child: widget.child,
        ),
      ),
    );

    if (_isInteractive) {
      core = FocusableActionDetector(
        mouseCursor: SystemMouseCursors.click,
        onShowFocusHighlight: (focused) {
          if (_isFocused != focused) {
            setState(() => _isFocused = focused);
          }
        },
        shortcuts: const <ShortcutActivator, Intent>{
          SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
        },
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onTap?.call();
              return null;
            },
          ),
        },
        child: Semantics(
          button: true,
          enabled: true,
          selected: widget.selected,
          label: widget.semanticLabel ?? widget.tooltip,
          child: core,
        ),
      );
    }

    if (widget.tooltip != null && widget.tooltip!.isNotEmpty) {
      return Tooltip(
        message: widget.tooltip!,
        waitDuration: AppMotion.tooltipDelay,
        child: core,
      );
    }
    return core;
  }
}
