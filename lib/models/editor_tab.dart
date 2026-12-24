import 'package:equatable/equatable.dart';

class EditorTab with Equatable {
  final String uri;
  final String fileName;
  final String content;
  final String savedContent;
  final int cursorPosition;
  final int scrollOffset;
  final List<String> undoStack;
  final List<String> redoStack;

  const EditorTab({
    required this.uri,
    required this.fileName,
    required this.content,
    required this.savedContent,
    this.cursorPosition = 0,
    this.scrollOffset = 0,
    this.undoStack = const [],
    this.redoStack = const [],
  });

  String get id => uri;
  bool get isPdf => fileName.toLowerCase().endsWith('.pdf');
  bool get isArchive {
    final lower = fileName.toLowerCase();
    return lower.endsWith('.zip') || lower.endsWith('.textpack');
  }
  bool get isAudio {
    final lower = fileName.toLowerCase();
    return lower.endsWith('.wav') ||
        lower.endsWith('.m4a') ||
        lower.endsWith('.aac') ||
        lower.endsWith('.mp3') ||
        lower.endsWith('.ogg') ||
        lower.endsWith('.flac');
  }
  bool get isImage {
    final lower = fileName.toLowerCase();
    return lower.endsWith('.png') ||
        lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.webp') ||
        lower.endsWith('.gif') ||
        lower.endsWith('.bmp') ||
        lower.endsWith('.heic') ||
        lower.endsWith('.heif');
  }
  bool get isBinaryViewer => isPdf || isArchive || isAudio || isImage;
  bool get isDirty => !isBinaryViewer && content != savedContent;
  bool get canUndo => undoStack.isNotEmpty;
  bool get canRedo => redoStack.isNotEmpty;

  EditorTab copyWith({
    String? uri,
    String? fileName,
    String? content,
    String? savedContent,
    int? cursorPosition,
    int? scrollOffset,
    List<String>? undoStack,
    List<String>? redoStack,
  }) {
    return EditorTab(
      uri: uri ?? this.uri,
      fileName: fileName ?? this.fileName,
      content: content ?? this.content,
      savedContent: savedContent ?? this.savedContent,
      cursorPosition: cursorPosition ?? this.cursorPosition,
      scrollOffset: scrollOffset ?? this.scrollOffset,
      undoStack: undoStack ?? this.undoStack,
      redoStack: redoStack ?? this.redoStack,
    );
  }

  @override
  List<Object?> get props => [
        uri,
        fileName,
        content,
        savedContent,
        cursorPosition,
        scrollOffset,
        undoStack,
        redoStack,
      ];
}
