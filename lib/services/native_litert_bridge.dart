import 'dart:async';
import 'package:flutter/services.dart';

/// Direct Dart bridge to our native Android `LiteRtLmBridge` (calling `litertlm-android:0.21.0`
/// with explicit `maxNumTokens`, `visionBackend`, `audioBackend`, and `ThinkingConfig`).
class NativeLiteRtBridge {
  static const MethodChannel _methodChannel =
      MethodChannel('com.jessiejensen.quill_papyrus_ai/litert_lm');
  static const EventChannel _eventChannel =
      EventChannel('com.jessiejensen.quill_papyrus_ai/litert_lm_stream');

  Future<String> createEngine({
    required String modelPath,
    String backend = 'gpu',
    String? visionBackend,
    String? audioBackend,
    int? maxNumTokens,
    String? cacheDir,
  }) async {
    final id = await _methodChannel.invokeMethod<String>('createEngine', {
      'modelPath': modelPath,
      'backend': backend,
      'visionBackend': ?visionBackend,
      'audioBackend': ?audioBackend,
      'maxNumTokens': ?maxNumTokens,
      'cacheDir': ?cacheDir,
    });
    if (id == null || id.isEmpty) {
      throw StateError('Failed to create LiteRT-LM engine');
    }
    return id;
  }

  Future<void> disposeEngine(String engineId) async {
    await _methodChannel.invokeMethod('disposeEngine', {'engineId': engineId});
  }

  Future<String> createConversation({
    required String engineId,
    String? systemInstruction,
    List<Map<String, String>>? initialMessages,
    double temperature = 0.55,
    double topP = 0.95,
    int topK = 64,
  }) async {
    final id = await _methodChannel.invokeMethod<String>('createConversation', {
      'engineId': engineId,
      'config': {
        if (systemInstruction != null && systemInstruction.isNotEmpty)
          'systemInstruction': systemInstruction,
        if (initialMessages != null && initialMessages.isNotEmpty)
          'initialMessages': initialMessages,
        'samplerConfig': {
          'temperature': temperature,
          'topP': topP,
          'topK': topK,
        },
      },
    });
    if (id == null || id.isEmpty) {
      throw StateError('Failed to create LiteRT-LM conversation');
    }
    return id;
  }

  static StreamSubscription<dynamic>? _sharedSub;
  static final Map<String, StreamController<String>> _activeStreams = {};

  static void _ensureSharedListener() {
    if (_sharedSub != null) return;
    _sharedSub = _eventChannel.receiveBroadcastStream().listen(
      (event) {
        if (event is Map) {
          final eventConvId = event['conversationId']?.toString();
          if (eventConvId == null) return;
          final controller = _activeStreams[eventConvId];
          if (controller == null) return;
          final isDone = event['done'] == true;
          final errorMsg = event['error']?.toString();
          final text = event['text']?.toString() ?? '';
          if (errorMsg != null && errorMsg.isNotEmpty) {
            _activeStreams.remove(eventConvId);
            if (!controller.isClosed) {
              controller.addError(StateError(errorMsg));
              controller.close();
            }
            _maybeCleanupSharedListener();
            return;
          }
          if (text.isNotEmpty && !controller.isClosed) {
            controller.add(text);
          }
          if (isDone) {
            _activeStreams.remove(eventConvId);
            if (!controller.isClosed) controller.close();
            _maybeCleanupSharedListener();
          }
        }
      },
      onError: (Object err, StackTrace st) {
        final controllers = _activeStreams.values.toList();
        _activeStreams.clear();
        for (final controller in controllers) {
          if (!controller.isClosed) {
            controller.addError(err, st);
            controller.close();
          }
        }
        _maybeCleanupSharedListener();
      },
      onDone: () {
        final controllers = _activeStreams.values.toList();
        _activeStreams.clear();
        for (final controller in controllers) {
          if (!controller.isClosed) controller.close();
        }
        _sharedSub = null;
      },
    );
  }

  static void _maybeCleanupSharedListener() {
    if (_activeStreams.isEmpty) {
      _sharedSub?.cancel();
      _sharedSub = null;
    }
  }

  Future<void> disposeConversation(String conversationId) async {
    final active = _activeStreams.remove(conversationId);
    if (active != null && !active.isClosed) {
      await active.close();
    }
    _maybeCleanupSharedListener();
    await _methodChannel.invokeMethod(
      'disposeConversation',
      {'conversationId': conversationId},
    );
  }

  Future<String> sendMessage({
    required String conversationId,
    required List<Map<String, dynamic>> contents,
    bool enableThinking = false,
  }) async {
    final result = await _methodChannel.invokeMethod<Map>('sendMessage', {
      'conversationId': conversationId,
      'contents': contents,
      'enableThinking': enableThinking,
    });
    return (result?['text'] as String?) ?? '';
  }

  Stream<String> sendMessageStream({
    required String conversationId,
    required List<Map<String, dynamic>> contents,
    bool enableThinking = false,
  }) {
    final prev = _activeStreams.remove(conversationId);
    if (prev != null && !prev.isClosed) {
      prev.close();
    }

    final controller = StreamController<String>();
    _activeStreams[conversationId] = controller;
    _ensureSharedListener();

    _methodChannel.invokeMethod('startMessageStream', {
      'conversationId': conversationId,
      'contents': contents,
      'enableThinking': enableThinking,
    }).catchError((Object err, StackTrace st) {
      _activeStreams.remove(conversationId);
      if (!controller.isClosed) {
        controller.addError(err, st);
        controller.close();
      }
      _maybeCleanupSharedListener();
    });

    controller.onCancel = () {
      _activeStreams.remove(conversationId);
      _maybeCleanupSharedListener();
      _methodChannel
          .invokeMethod('cancelMessageStream', {'conversationId': conversationId})
          .catchError((_) {});
    };

    return controller.stream;
  }
}
