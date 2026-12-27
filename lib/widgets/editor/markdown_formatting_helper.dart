import 'dart:io' show Platform;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Reusable markdown formatting utilities for editing operations.
class MarkdownFormattingHelper {
  /// Wraps current selection or inserts prefix and suffix at cursor.
  static void wrapSelection(TextEditingController controller, String prefix, String suffix) {
    final text = controller.text;
    final selection = controller.selection;

    if (selection.isValid && !selection.isCollapsed) {
      final selectedText = text.substring(selection.start, selection.end);
      final newText = text.replaceRange(selection.start, selection.end, '$prefix$selectedText$suffix');

      controller.value = TextEditingValue(
        text: newText,
        selection: TextSelection.collapsed(offset: selection.start + prefix.length + selectedText.length),
      );
    } else {
      final offset = selection.isValid ? selection.start : text.length;
      final newText = text.replaceRange(offset, offset, '$prefix$suffix');

      controller.value = TextEditingValue(
        text: newText,
        selection: TextSelection.collapsed(offset: offset + prefix.length),
      );
    }
  }

  /// Inserts a prefix at the start of the current line (e.g. '> ', '- ', '1. ').
  static void prefixLine(TextEditingController controller, String prefix) {
    final text = controller.text;
    final selection = controller.selection;
    final offset = selection.isValid ? selection.start : text.length;

    int lineStart = offset;
    while (lineStart > 0 && text[lineStart - 1] != '\n') {
      lineStart--;
    }

    final newText = text.replaceRange(lineStart, lineStart, prefix);

    controller.value = TextEditingValue(
      text: newText,
      selection: TextSelection.collapsed(offset: offset + prefix.length),
    );
  }

  /// Cycles heading level (# -> ## -> ### -> plain text).
  static void cycleHeading(TextEditingController controller) {
    final text = controller.text;
    final selection = controller.selection;
    final offset = selection.isValid ? selection.start : text.length;

    int lineStart = offset;
    while (lineStart > 0 && text[lineStart - 1] != '\n') {
      lineStart--;
    }

    final currentLine = text.substring(lineStart);
    if (currentLine.startsWith('### ')) {
      final newText = text.replaceRange(lineStart, lineStart + 4, '');
      controller.value = TextEditingValue(
        text: newText,
        selection: TextSelection.collapsed(offset: (offset - 4).clamp(0, newText.length)),
      );
    } else if (currentLine.startsWith('## ')) {
      final newText = text.replaceRange(lineStart, lineStart + 3, '### ');
      controller.value = TextEditingValue(
        text: newText,
        selection: TextSelection.collapsed(offset: offset + 1),
      );
    } else if (currentLine.startsWith('# ')) {
      final newText = text.replaceRange(lineStart, lineStart + 2, '## ');
      controller.value = TextEditingValue(
        text: newText,
        selection: TextSelection.collapsed(offset: offset + 1),
      );
    } else {
      final newText = text.replaceRange(lineStart, lineStart, '# ');
      controller.value = TextEditingValue(
        text: newText,
        selection: TextSelection.collapsed(offset: offset + 2),
      );
    }
  }

  /// Toggles checklist item state (- [ ] -> - [x] -> none -> - [ ]).
  static void toggleCheckbox(TextEditingController controller) {
    final text = controller.text;
    final selection = controller.selection;
    final offset = selection.isValid ? selection.baseOffset : text.length;
    final lineStart = offset > 0 ? text.lastIndexOf('\n', offset - 1) + 1 : 0;
    final lineEndIdx = text.indexOf('\n', offset);
    final lineEnd = lineEndIdx == -1 ? text.length : lineEndIdx;
    final line = text.substring(lineStart, lineEnd);

    String newLine;
    if (line.startsWith('- [ ] ')) {
      newLine = line.replaceFirst('- [ ] ', '- [x] ');
    } else if (line.startsWith('- [x] ')) {
      newLine = line.replaceFirst('- [x] ', '');
    } else if (line.startsWith('- ')) {
      newLine = line.replaceFirst('- ', '- [ ] ');
    } else {
      newLine = '- [ ] $line';
    }

    final newText = text.replaceRange(lineStart, lineEnd, newLine);
    controller.value = TextEditingValue(
      text: newText,
      selection: TextSelection.collapsed(offset: lineStart + newLine.length),
    );
  }

  /// Inserts a markdown snippet at cursor offset.
  static void insertSnippet(TextEditingController controller, String snippet) {
    final text = controller.text;
    final selection = controller.selection;
    final offset = selection.isValid ? selection.start : text.length;

    final newText = text.replaceRange(offset, offset, snippet);
    controller.value = TextEditingValue(
      text: newText,
      selection: TextSelection.collapsed(offset: offset + snippet.length),
    );
  }

  /// Handles physical/hardware keyboard Enter (`KEYCODE_ENTER` / `KEYCODE_NUMPAD_ENTER`)
  /// on Android (especially Samsung DeX and external Bluetooth/USB keyboards), where
  /// Android's InputConnection can drop the Enter key instead of inserting `\n`.
  static KeyEventResult handleAndroidHardwareEnter(
    TextEditingController controller,
    KeyEvent event, {
    bool? isAndroidOverride,
  }) {
    final isAndroid = isAndroidOverride ?? Platform.isAndroid;
    if (!isAndroid) return KeyEventResult.ignored;

    final isEnter = event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter;
    if (!isEnter) return KeyEventResult.ignored;

    final pressed = HardwareKeyboard.instance.logicalKeysPressed;
    final hasShortcutModifier =
        pressed.contains(LogicalKeyboardKey.controlLeft) ||
            pressed.contains(LogicalKeyboardKey.controlRight) ||
            pressed.contains(LogicalKeyboardKey.altLeft) ||
            pressed.contains(LogicalKeyboardKey.altRight) ||
            pressed.contains(LogicalKeyboardKey.metaLeft) ||
            pressed.contains(LogicalKeyboardKey.metaRight);
    if (hasShortcutModifier) return KeyEventResult.ignored;

    // Allow active IME composition (e.g., CJK input) to commit on Enter.
    final value = controller.value;
    if (value.composing.isValid && !value.composing.isCollapsed) {
      return KeyEventResult.ignored;
    }

    if (event is KeyDownEvent || event is KeyRepeatEvent) {
      final text = value.text;
      final sel = value.selection;
      final int start =
          sel.isValid ? sel.start.clamp(0, text.length) : text.length;
      final int end =
          sel.isValid ? sel.end.clamp(0, text.length) : text.length;
      final newText = text.replaceRange(start, end, '\n');
      controller.value = TextEditingValue(
        text: newText,
        selection: TextSelection.collapsed(offset: start + 1),
        composing: TextRange.empty,
      );
      return KeyEventResult.handled;
    }

    // Consume matching KeyUpEvent so Samsung DeX / Android IME does not
    // trigger a stray editor action on key release.
    if (event is KeyUpEvent) {
      return KeyEventResult.handled;
    }

    return KeyEventResult.ignored;
  }
}
