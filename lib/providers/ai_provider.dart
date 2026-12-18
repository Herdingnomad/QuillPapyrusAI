import 'dart:io';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:quill_papyrus_ai/models/ai_model_config.dart';
import 'package:quill_papyrus_ai/models/ai_skill.dart';
import 'package:quill_papyrus_ai/models/chat.dart';
import 'package:quill_papyrus_ai/services/ai_service.dart';
import 'package:quill_papyrus_ai/services/database_service.dart';
import 'package:quill_papyrus_ai/services/diff_service.dart';
import 'package:quill_papyrus_ai/services/workspace_tool_executor.dart';
import 'package:uuid/uuid.dart';

class AiState {
  final List<ChatMessage> messages;
  final List<Chat> conversations;
  final String? activeChatId;
  final bool isStreaming;
  final String streamingBuffer;
  final AiModelConfig config;
  final bool ragEnabled;
  final bool singleDocumentFocus;
  final bool isModelLoaded;
  final GemmaModelType defaultModelType;
  final String? defaultModelPath;
  final ContextUsage contextUsage;

  const AiState({
    this.messages = const [],
    this.conversations = const [],
    this.activeChatId,
    this.isStreaming = false,
    this.streamingBuffer = '',
    this.config = const AiModelConfig(),
    this.ragEnabled = true,
    this.singleDocumentFocus = false,
    this.isModelLoaded = false,
    this.defaultModelType = GemmaModelType.gemma4E4B,
    this.defaultModelPath,
    this.contextUsage = const ContextUsage(),
  });

  AiState copyWith({
    List<ChatMessage>? messages,
    List<Chat>? conversations,
    String? Function()? activeChatId,
    bool? isStreaming,
    String? streamingBuffer,
    AiModelConfig? config,
    bool? ragEnabled,
    bool? singleDocumentFocus,
    bool? isModelLoaded,
    GemmaModelType? defaultModelType,
    String? defaultModelPath,
    bool clearDefaultModelPath = false,
    ContextUsage? contextUsage,
  }) {
    return AiState(
      messages: messages ?? this.messages,
      conversations: conversations ?? this.conversations,
      activeChatId: activeChatId != null ? activeChatId() : this.activeChatId,
      isStreaming: isStreaming ?? this.isStreaming,
      streamingBuffer: streamingBuffer ?? this.streamingBuffer,
      config: config ?? this.config,
      ragEnabled: ragEnabled ?? this.ragEnabled,
      singleDocumentFocus: singleDocumentFocus ?? this.singleDocumentFocus,
      isModelLoaded: isModelLoaded ?? this.isModelLoaded,
      defaultModelType: defaultModelType ?? this.defaultModelType,
      defaultModelPath: clearDefaultModelPath ? null : (defaultModelPath ?? this.defaultModelPath),
      contextUsage: contextUsage ?? this.contextUsage,
    );
  }
}

final aiServiceProvider = Provider<AiService>((ref) => AiService());

final aiProvider = StateNotifierProvider<AiNotifier, AiState>((ref) {
  return AiNotifier(ref.read(aiServiceProvider));
});

class AiNotifier extends StateNotifier<AiState> {
  final AiService _aiService;
  final DatabaseService _dbService = DatabaseService.instance;
  final Uuid _uuid = const Uuid();

  AiNotifier(this._aiService) : super(const AiState()) {
    initChats();
  }

  Future<void> initChats() async {
    try {
      final chats = await _dbService.getChats();
      if (!mounted) return;
      if (chats.isNotEmpty) {
        final latest = chats.first;
        final messages = await _dbService.getMessages(latest.id);
        if (!mounted) return;
        state = state.copyWith(
          conversations: chats,
          activeChatId: () => latest.id,
          messages: messages,
          isModelLoaded: _aiService.isModelLoaded,
        );
      } else {
        await startNewChat(title: 'New Conversation');
        if (!mounted) return;
      }

      // Restore persisted default model preference from database
      final defaultTypeStr = await _dbService.getSetting('default_model_type');
      if (!mounted) return;
      final savedDefaultPath = await _dbService.getSetting('default_model_path');
      if (!mounted) return;

      GemmaModelType defType = GemmaModelType.gemma4E4B;
      if (defaultTypeStr != null) {
        for (final t in GemmaModelType.values) {
          if (t.name == defaultTypeStr) {
            defType = t;
            break;
          }
        }
      }

      String? customPath = AiService.isValidModelPathForPlatform(savedDefaultPath)
          ? savedDefaultPath
          : null;
      customPath ??= await _aiService.resolveModelPath(AiModelConfig(modelType: defType));
      if (!mounted) return;

      final savedContextSizeStr = await _dbService.getSetting('ai_context_size');
      if (!mounted) return;
      int contextSize = 8192;
      if (savedContextSizeStr != null) {
        contextSize = int.tryParse(savedContextSizeStr) ?? 8192;
      }

      final lmEnabledStr = await _dbService.getSetting('lm_studio_enabled');
      final lmUrlStr = await _dbService.getSetting('lm_studio_base_url');
      final lmKeyStr = await _dbService.getSetting('lm_studio_api_key');
      final lmModelStr = await _dbService.getSetting('lm_studio_model_id');
      if (!mounted) return;

      final restoredConfig = state.config.copyWith(
        modelType: defType,
        customModelPath: customPath,
        contextSize: contextSize,
        useLmStudio: lmEnabledStr == 'true',
        lmStudioBaseUrl: (lmUrlStr != null && lmUrlStr.trim().isNotEmpty)
            ? lmUrlStr.trim()
            : AiModelConfig.defaultLmStudioUrl,
        lmStudioApiKey: lmKeyStr ?? '',
        lmStudioModelId: lmModelStr ?? '',
      );

      state = state.copyWith(
        defaultModelType: defType,
        defaultModelPath: (savedDefaultPath != null && savedDefaultPath.isNotEmpty) ? savedDefaultPath : null,
        config: restoredConfig,
      );
    } catch (_) {
      if (!mounted) return;
      if (state.activeChatId == null) {
        final defaultId = _uuid.v4();
        state = state.copyWith(
          activeChatId: () => defaultId,
          conversations: [
            Chat(id: defaultId, title: 'New Conversation', createdAt: DateTime.now(), updatedAt: DateTime.now())
          ],
        );
      }
    }
  }

  Future<void> startNewChat({String title = 'New Conversation', String? linkedDocUri}) async {
    final newChatId = _uuid.v4();
    final newChat = Chat(
      id: newChatId,
      title: title,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
      linkedDocUri: linkedDocUri,
    );

    try {
      await _dbService.insertChat(newChat);
      final chats = await _dbService.getChats();
      state = state.copyWith(
        conversations: chats.isNotEmpty ? chats : [newChat, ...state.conversations],
        activeChatId: () => newChatId,
        messages: [],
        streamingBuffer: '',
        isStreaming: false,
      );
    } catch (_) {
      state = state.copyWith(
        conversations: [newChat, ...state.conversations],
        activeChatId: () => newChatId,
        messages: [],
        streamingBuffer: '',
        isStreaming: false,
      );
    }
    refreshContextUsage();
  }

  Future<void> switchChat(String chatId) async {
    try {
      final messages = await _dbService.getMessages(chatId);
      state = state.copyWith(
        activeChatId: () => chatId,
        messages: messages,
        streamingBuffer: '',
        isStreaming: false,
      );
    } catch (_) {
      state = state.copyWith(
        activeChatId: () => chatId,
        streamingBuffer: '',
        isStreaming: false,
      );
    }
    refreshContextUsage();
  }

  Future<void> deleteChat(String chatId) async {
    try {
      await _dbService.deleteChat(chatId);
      final chats = await _dbService.getChats();
      if (chats.isNotEmpty) {
        await switchChat(chats.first.id);
        state = state.copyWith(conversations: chats);
      } else {
        await startNewChat();
      }
    } catch (_) {
      await startNewChat();
    }
  }

  void setModelConfig(AiModelConfig config) {
    state = state.copyWith(config: config);
    if (config.customModelPath != null && config.customModelPath!.isNotEmpty) {
      // Automatically persist selected model path so it survives app restarts
      _dbService.setSetting('default_model_type', config.modelType.name);
      _dbService.setSetting('default_model_path', config.customModelPath!);
      state = state.copyWith(
        defaultModelType: config.modelType,
        defaultModelPath: config.customModelPath,
      );
    } else {
      _aiService.resolveModelPath(config).then((path) {
        if (path != null && mounted) {
          state = state.copyWith(config: state.config.copyWith(customModelPath: path));
        }
      });
    }
  }

  Future<void> setDefaultModel({
    required GemmaModelType modelType,
    String? customModelPath,
  }) async {
    await _dbService.setSetting('default_model_type', modelType.name);
    await _dbService.setSetting('default_model_path', customModelPath ?? '');

    String? resolvedPath = customModelPath;
    if (resolvedPath == null || resolvedPath.isEmpty) {
      resolvedPath = await _aiService.resolveModelPath(AiModelConfig(modelType: modelType));
    }

    if (!mounted) return;

    state = state.copyWith(
      defaultModelType: modelType,
      defaultModelPath: (customModelPath != null && customModelPath.isNotEmpty) ? customModelPath : null,
      clearDefaultModelPath: customModelPath == null || customModelPath.isEmpty,
      config: state.config.copyWith(
        modelType: modelType,
        customModelPath: resolvedPath,
      ),
    );
  }

  bool isDefaultModel(GemmaModelType type, {String? customPath}) {
    if (customPath != null && state.defaultModelPath != null && state.defaultModelPath!.isNotEmpty) {
      if (AiService.canonicalizePath(state.defaultModelPath!) ==
          AiService.canonicalizePath(customPath)) {
        return true;
      }
    }
    if (state.defaultModelType == type) {
      if (type == GemmaModelType.customGGUF) {
        if (state.defaultModelPath == null || customPath == null) return false;
        return AiService.canonicalizePath(state.defaultModelPath!) ==
            AiService.canonicalizePath(customPath);
      }
      return true;
    }
    return false;
  }

  Future<({bool ok, List<String> models, String? error})> configureAndConnectLmStudio({
    required bool enabled,
    required String baseUrl,
    required String apiKey,
    String modelId = '',
  }) async {
    final normalizedUrl = AiModelConfig.normalizeLmStudioUrl(baseUrl);
    final updatedConfig = state.config.copyWith(
      useLmStudio: enabled,
      lmStudioBaseUrl: normalizedUrl,
      lmStudioApiKey: apiKey.trim(),
      lmStudioModelId: modelId.trim(),
    );

    await _dbService.setSetting('lm_studio_enabled', enabled.toString());
    await _dbService.setSetting('lm_studio_base_url', normalizedUrl);
    await _dbService.setSetting('lm_studio_api_key', apiKey.trim());
    await _dbService.setSetting('lm_studio_model_id', modelId.trim());

    if (!mounted) {
      return (ok: false, models: const <String>[], error: 'Cancelled');
    }
    state = state.copyWith(config: updatedConfig);

    if (!enabled) {
      await _aiService.unloadModel();
      if (mounted) {
        state = state.copyWith(isModelLoaded: _aiService.isModelLoaded);
      }
      return (ok: true, models: const <String>[], error: null);
    }

    final result = await _aiService.connectLmStudio(updatedConfig);
    if (mounted) {
      final resolvedModel = updatedConfig.lmStudioModelId.isNotEmpty
          ? updatedConfig.lmStudioModelId
          : (result.models.isNotEmpty ? result.models.first : '');
      state = state.copyWith(
        isModelLoaded: result.ok,
        config: updatedConfig.copyWith(lmStudioModelId: resolvedModel),
      );
      if (resolvedModel.isNotEmpty) {
        await _dbService.setSetting('lm_studio_model_id', resolvedModel);
      }
    }
    return result;
  }

  Future<bool> loadModel() async {
    try {
      if (state.config.useLmStudio) {
        final res = await _aiService.connectLmStudio(state.config);
        if (mounted) {
          state = state.copyWith(isModelLoaded: res.ok);
        }
        refreshContextUsage();
        return res.ok;
      }

      String? path = AiService.isValidModelPathForPlatform(state.config.customModelPath)
          ? state.config.customModelPath
          : null;
      path ??= await _aiService.resolveModelPath(state.config);
      if (path != null && path.isNotEmpty) {
        final success = await _aiService.loadNativeModel(path, contextSize: state.config.contextSize);
        state = state.copyWith(
          isModelLoaded: success,
          config: state.config.copyWith(customModelPath: path),
        );
        refreshContextUsage();
        return success;
      }
      return false;
    } catch (_) {
      state = state.copyWith(isModelLoaded: false);
      return false;
    }
  }

  Future<void> setContextSize(int newSize) async {
    state = state.copyWith(config: state.config.copyWith(contextSize: newSize));
    await _dbService.setSetting('ai_context_size', newSize.toString());
    if (state.isModelLoaded) {
      await loadModel();
    }
    refreshContextUsage();
  }

  Future<void> unloadModel() async {
    await _aiService.unloadModel();
    state = state.copyWith(isModelLoaded: false);
  }

  void syncModelStatus() {
    state = state.copyWith(isModelLoaded: _aiService.isModelLoaded);
  }

  void toggleRag() {
    state = state.copyWith(ragEnabled: !state.ragEnabled);
    refreshContextUsage();
  }

  void setSingleDocumentFocus(bool focused) {
    state = state.copyWith(singleDocumentFocus: focused);
    refreshContextUsage();
  }

  void toggleSingleDocumentFocus() {
    state = state.copyWith(singleDocumentFocus: !state.singleDocumentFocus);
    refreshContextUsage();
  }

  void stopGeneration() {
    _aiService.requestCancelGeneration();
  }

  /// Recomputes token usage across system/skills, RAG, and recent chat history.
  Future<void> refreshContextUsage({
    String? skillsSystemPrompt,
    String? activeDocContent,
    String? ragContextOverride,
    List<String>? directoryFiles,
  }) async {
    const baseSystem =
        'You are Quill & Papyrus AI, a private on-device markdown assistant. Always output natural, grammatically correct English with proper spacing between words.';
    final systemText = (skillsSystemPrompt != null && skillsSystemPrompt.isNotEmpty)
        ? '$baseSystem\n\n$skillsSystemPrompt'
        : baseSystem;

    String ragText = '';
    if (state.ragEnabled) {
      if (ragContextOverride != null && ragContextOverride.isNotEmpty) {
        ragText = ragContextOverride;
      } else if (_aiService.lastRagContext.isNotEmpty) {
        ragText = _aiService.lastRagContext;
      } else {
        final buf = StringBuffer();
        if (activeDocContent != null && activeDocContent.isNotEmpty) {
          final docBudget = state.singleDocumentFocus
              ? (state.config.contextSize >= 16384
                  ? 26000
                  : (state.config.contextSize >= 8192 ? 14000 : 6000))
              : (state.config.contextSize >= 8192
                  ? 14000
                  : (state.config.contextSize >= 4096 ? 6500 : 3000));
          buf.writeln(activeDocContent.length > docBudget
              ? activeDocContent.substring(0, docBudget)
              : activeDocContent);
        }
        if (!state.singleDocumentFocus &&
            directoryFiles != null &&
            directoryFiles.isNotEmpty) {
          for (final f in directoryFiles.take(150)) {
            buf.writeln('- $f');
          }
        }
        ragText = buf.toString();
      }
    }

    final recentHistory = state.messages.length > 8
        ? state.messages.sublist(state.messages.length - 8)
        : state.messages;
    final historyText = recentHistory.map((m) => m.content).join('\n');

    final sysRes = await _aiService.countTokens(systemText);
    final ragRes = await _aiService.countTokens(ragText);
    final histRes = await _aiService.countTokens(historyText);

    if (!mounted) return;
    state = state.copyWith(
      contextUsage: ContextUsage(
        systemAndSkillsTokens: sysRes.tokens,
        ragTokens: ragRes.tokens,
        historyTokens: histRes.tokens,
        maxTokens: state.config.contextSize,
        isExact: sysRes.isExact,
      ),
    );
  }

  /// Returns true only when the user explicitly typed a pure transcription request
  /// (e.g. "transcribe", "transcribe this audio") alongside an attached audio clip.
  /// When the text box is empty, spoken audio is treated as a live prompt to follow.
  static bool isPureTranscriptionInstruction(String typedText) {
    final lower = typedText.trim().toLowerCase();
    if (lower.isEmpty) return false;
    return RegExp(
      r'^(please\s+)?transcribe(\s+(this|the))?(\s+(audio|recording|clip|voice(\s+memo|\s+note)?))?[\.\!\?]*$',
    ).hasMatch(lower);
  }

  /// Combines any typed chat instruction with the transcribed spoken audio prompt,
  /// explicitly telling the model that speech-to-text is already complete so it never
  /// asks for an audio file or calls `transcribe_audio` on the already-transcribed prompt.
  static String composeVoicePrompt({
    required String typedText,
    required String transcript,
  }) {
    final cleanTyped = typedText.trim();
    final cleanTranscript = transcript.trim();
    if (cleanTranscript.isEmpty) return cleanTyped;

    final voiceBlock =
        '[The user\'s voice message has ALREADY been transcribed for you below. '
        'Do NOT ask for an audio file or call transcribe_audio—use this text directly as the completed transcription and follow the user\'s request.]\n\n'
        'Voice transcription:\n"$cleanTranscript"';

    if (cleanTyped.isEmpty) return voiceBlock;
    return '$cleanTyped\n\n$voiceBlock';
  }

  Future<void> sendMessage({
    required String text,
    String? displayMessage,
    String? systemPrompt,
    String? currentDocUri,
    String? currentDocContent,
    String? parentFolder,
    List<String>? directoryFiles,
    List<String>? imagePaths,
    String? audioPath,
    String? workspaceRoot,
    String? scopedFolderPath,
    void Function()? onWorkspaceModified,
    OnProposedNoteEdit? onProposedEdit,
  }) async {
    final cleanText = text.trim();
    final hasAudioAttachment = audioPath != null && audioPath.isNotEmpty;
    final hasAttachments =
        (imagePaths != null && imagePaths.isNotEmpty) || hasAudioAttachment;
    if ((cleanText.isEmpty && !hasAttachments) || state.isStreaming) return;

    var effectivePrompt = cleanText.isNotEmpty
        ? cleanText
        : (hasAudioAttachment
            ? AiService.defaultAudioTranscriptionPrompt
            : 'Analyze this image and extract any text or key details into clean Markdown.');
    final shownUserText = (displayMessage != null && displayMessage.trim().isNotEmpty)
        ? displayMessage.trim()
        : effectivePrompt;

    var chatId = state.activeChatId;
    if (chatId == null) {
      chatId = _uuid.v4();
      final title = shownUserText.length > 30 ? '${shownUserText.substring(0, 30)}...' : shownUserText;
      final newChat = Chat(
        id: chatId,
        title: title,
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
        linkedDocUri: currentDocUri,
      );
      state = state.copyWith(
        activeChatId: () => chatId,
        conversations: [newChat, ...state.conversations],
      );
      _dbService.insertChat(newChat);
    } else {
      final currentChat = state.conversations.firstWhere(
        (c) => c.id == chatId,
        orElse: () => Chat(id: chatId!, title: 'New Conversation', createdAt: DateTime.now(), updatedAt: DateTime.now()),
      );

      if (currentChat.title == 'New Conversation' || state.messages.isEmpty) {
        final title = shownUserText.length > 30 ? '${shownUserText.substring(0, 30)}...' : shownUserText;
        final updatedChat = currentChat.copyWith(
          title: title,
          updatedAt: DateTime.now(),
          linkedDocUri: currentDocUri ?? currentChat.linkedDocUri,
        );
        _dbService.updateChat(updatedChat);
      }
    }

    var userMsg = ChatMessage(
      id: _uuid.v4(),
      chatId: chatId,
      sender: MessageSender.user,
      content: shownUserText,
      timestamp: DateTime.now(),
    );

    final previousMessages = List<ChatMessage>.from(state.messages);

    // Update state immediately
    state = state.copyWith(
      messages: [...state.messages, userMsg],
      isStreaming: true,
      streamingBuffer: hasAudioAttachment ? '🎙️ Listening to voice prompt...' : '',
      isModelLoaded: _aiService.isModelLoaded,
    );

    _dbService.insertMessage(userMsg);

    final buffer = StringBuffer();
    String? audioPathForStream = audioPath;

    // Two-stage voice-as-prompt pipeline:
    // 1) Transcribe the spoken audio cleanly with Gemma 4 audio encoder
    // 2) Execute the transcribed words as a full AI Chat prompt with RAG, workspace tools & inline diffs
    if (hasAudioAttachment) {
      try {
        final transcript = await _aiService.transcribeAudio(
          File(audioPath),
          config: state.config,
        );
        final cleanTranscript = transcript.trim();
        if (cleanTranscript.isNotEmpty) {
          final updatedUserContent = shownUserText.contains(cleanTranscript)
              ? shownUserText
              : '$shownUserText\n"$cleanTranscript"';
          userMsg = ChatMessage(
            id: userMsg.id,
            chatId: userMsg.chatId,
            sender: userMsg.sender,
            content: updatedUserContent,
            timestamp: userMsg.timestamp,
          );
          if (mounted) {
            final updatedMsgs = List<ChatMessage>.from(state.messages);
            if (updatedMsgs.isNotEmpty && updatedMsgs.last.id == userMsg.id) {
              updatedMsgs[updatedMsgs.length - 1] = userMsg;
            }
            state = state.copyWith(
              messages: updatedMsgs,
              streamingBuffer: '',
              isModelLoaded: _aiService.isModelLoaded,
            );
          }
          _dbService.insertMessage(userMsg);

          if (isPureTranscriptionInstruction(cleanText)) {
            buffer.write(cleanTranscript);
            audioPathForStream = null;
          } else {
            effectivePrompt = composeVoicePrompt(
              typedText: cleanText,
              transcript: cleanTranscript,
            );
            audioPathForStream = null;
          }
        }
      } catch (e) {
        buffer.write('Unable to transcribe voice prompt: $e');
        audioPathForStream = null;
      }
    }

    if (buffer.isEmpty) {
      final stream = _aiService.generateStream(
        prompt: effectivePrompt,
        systemPrompt: systemPrompt,
        config: state.config,
        ragEnabled: state.ragEnabled,
        singleDocumentFocus: state.singleDocumentFocus,
        currentDocUri: state.ragEnabled ? currentDocUri : null,
        currentDocContent: state.ragEnabled ? currentDocContent : null,
        parentFolder: state.ragEnabled ? parentFolder : null,
        directoryFiles: (state.ragEnabled && !state.singleDocumentFocus) ? directoryFiles : null,
        conversationHistory: previousMessages,
        imagePaths: imagePaths,
        audioPath: audioPathForStream,
        workspaceRoot: state.ragEnabled ? workspaceRoot : null,
        scopedFolderPath: state.ragEnabled ? scopedFolderPath : null,
        onWorkspaceModified: onWorkspaceModified,
        onProposedEdit: onProposedEdit,
      );

      try {
        await for (final token in stream) {
          buffer.write(token);
          state = state.copyWith(
            streamingBuffer: DiffService.repairMissingSpaces(DiffService.cleanSpecialTokens(buffer.toString())),
            isModelLoaded: _aiService.isModelLoaded,
          );
        }
      } catch (e) {
        if (buffer.isEmpty) {
          buffer.write(
            'Unable to generate a response right now. Check that your local model file is selected and loaded in AI settings.',
          );
        }
      }
    }

    final cleanedBuffer = DiffService.trimRepetitionLoop(
      DiffService.cleanSpecialTokens(buffer.toString()).trim(),
    );
    final repairedContent = DiffService.repairMissingSpaces(cleanedBuffer);
    final finalContent = repairedContent.isNotEmpty
        ? repairedContent
        : 'The model returned an empty response. Try rephrasing your prompt or reloading the local model in AI settings.';

    final assistantMsg = ChatMessage(
      id: _uuid.v4(),
      chatId: chatId,
      sender: MessageSender.assistant,
      content: finalContent,
      timestamp: DateTime.now(),
    );

    _dbService.insertMessage(assistantMsg);

    state = state.copyWith(
      messages: [...state.messages, assistantMsg],
      isStreaming: false,
      streamingBuffer: '',
      isModelLoaded: _aiService.isModelLoaded,
    );

    refreshContextUsage(
      skillsSystemPrompt: systemPrompt,
      activeDocContent: currentDocContent,
      ragContextOverride: _aiService.lastRagContext,
      directoryFiles: directoryFiles,
    );
  }

  /// Transcribes speech from an audio file into markdown notes
  Future<String> transcribeAudioFile(File audioFile) async {
    try {
      final result = await _aiService.transcribeAudio(
        audioFile,
        config: state.config,
      );
      if (mounted) {
        state = state.copyWith(isModelLoaded: _aiService.isModelLoaded);
      }
      return result;
    } catch (_) {
      if (mounted) {
        state = state.copyWith(isModelLoaded: _aiService.isModelLoaded);
      }
      rethrow;
    }
  }
}
