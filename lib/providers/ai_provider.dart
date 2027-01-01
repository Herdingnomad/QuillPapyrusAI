import 'dart:io';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:quill_papyrus_ai/models/ai_model_config.dart';
import 'package:quill_papyrus_ai/models/ai_skill.dart';
import 'package:quill_papyrus_ai/models/chat.dart';
import 'package:quill_papyrus_ai/services/ai_service.dart';
import 'package:quill_papyrus_ai/services/database_service.dart';
import 'package:quill_papyrus_ai/services/diff_service.dart';
import 'package:quill_papyrus_ai/services/secure_secret_service.dart';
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
  final List<SavedEndpointProfile> savedEndpoints;
  final String? backendNotice;
  final int backendNoticeVersion;

  const AiState({
    this.messages = const [],
    this.conversations = const [],
    this.activeChatId,
    this.isStreaming = false,
    this.streamingBuffer = '',
    this.config = const AiModelConfig(),
    this.ragEnabled = false,
    this.singleDocumentFocus = false,
    this.isModelLoaded = false,
    this.defaultModelType = GemmaModelType.gemma4E4B,
    this.defaultModelPath,
    this.contextUsage = const ContextUsage(),
    this.savedEndpoints = const [],
    this.backendNotice,
    this.backendNoticeVersion = 0,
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
    List<SavedEndpointProfile>? savedEndpoints,
    String? backendNotice,
    int? backendNoticeVersion,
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
      savedEndpoints: savedEndpoints ?? this.savedEndpoints,
      backendNotice: backendNotice ?? this.backendNotice,
      backendNoticeVersion: backendNoticeVersion ?? this.backendNoticeVersion,
    );
  }
}

final aiServiceProvider = Provider<AiService>((ref) => AiService());

final aiProvider = StateNotifierProvider<AiNotifier, AiState>((ref) {
  return AiNotifier(ref.read(aiServiceProvider));
});

class AiNotifier extends StateNotifier<AiState> {
  final AiService _aiService;
  final DatabaseService _dbService;
  final SecureSecretService _secretService;
  final Uuid _uuid = const Uuid();

  AiNotifier(
    this._aiService, {
    DatabaseService? dbService,
    SecureSecretService? secretService,
  })  : _dbService = dbService ?? DatabaseService.instance,
        _secretService = secretService ?? SecureSecretService.instance,
        super(const AiState()) {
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
      final savedTempStr = await _dbService.getSetting('ai_temperature');
      final savedBackendModeStr = await _dbService.getSetting('android_backend_mode');
      if (!mounted) return;
      int contextSize = 8192;
      if (savedContextSizeStr != null) {
        contextSize = int.tryParse(savedContextSizeStr) ?? 8192;
      }
      double temperature = state.config.temperature;
      if (savedTempStr != null) {
        final parsedTemp = double.tryParse(savedTempStr);
        if (parsedTemp != null && parsedTemp >= 0.0 && parsedTemp <= 1.5) {
          temperature = parsedTemp;
        }
      }
      AndroidBackendMode backendMode = AndroidBackendMode.auto;
      if (savedBackendModeStr != null) {
        for (final m in AndroidBackendMode.values) {
          if (m.name == savedBackendModeStr) {
            backendMode = m;
            break;
          }
        }
      }

      final lmEnabledStr = await _dbService.getSetting('lm_studio_enabled');
      final lmUrlStr = await _dbService.getSetting('lm_studio_base_url');
      final legacyLmKeyStr = await _dbService.getSetting('lm_studio_api_key');
      final lmModelStr = await _dbService.getSetting('lm_studio_model_id');
      final savedEndpointsJson = await _dbService.getSetting('saved_openai_endpoints');

      // Load active API key from platform secure storage and migrate any legacy plaintext SQLite value.
      var lmKeyStr = await _secretService.read(SecureSecretService.lmStudioApiKey);
      if (legacyLmKeyStr != null && legacyLmKeyStr.trim().isNotEmpty) {
        if (lmKeyStr == null || lmKeyStr.trim().isEmpty) {
          lmKeyStr = legacyLmKeyStr.trim();
          await _secretService.write(SecureSecretService.lmStudioApiKey, lmKeyStr);
        }
        await _dbService.setSetting('lm_studio_api_key', '');
      }

      // Hydrate saved endpoint API keys from secure storage and scrub any legacy plaintext keys from SQLite.
      final rawEndpoints = SavedEndpointProfile.decodeList(savedEndpointsJson);
      final savedEndpoints = <SavedEndpointProfile>[];
      var scrubLegacyEndpointKeys = false;
      for (final profile in rawEndpoints) {
        final secretKey = SecureSecretService.endpointApiKey(profile.id);
        var resolvedKey = await _secretService.read(secretKey) ?? '';
        if (profile.apiKey.trim().isNotEmpty) {
          scrubLegacyEndpointKeys = true;
          if (resolvedKey.trim().isEmpty) {
            resolvedKey = profile.apiKey.trim();
            await _secretService.write(secretKey, resolvedKey);
          }
        }
        savedEndpoints.add(profile.copyWith(apiKey: resolvedKey));
      }
      if (scrubLegacyEndpointKeys) {
        await _persistStrippedEndpoints(savedEndpoints);
      }
      if (!mounted) return;

      final restoredConfig = state.config.copyWith(
        modelType: defType,
        customModelPath: customPath,
        contextSize: contextSize,
        temperature: temperature,
        androidBackendMode: backendMode,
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
        savedEndpoints: savedEndpoints,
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
    _aiService.clearLastServerUsage();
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
    _aiService.clearLastServerUsage();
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
    await _dbService.setSetting('lm_studio_api_key', '');
    await _secretService.write(SecureSecretService.lmStudioApiKey, apiKey.trim());
    await _dbService.setSetting('lm_studio_model_id', modelId.trim());

    if (!mounted) {
      return (ok: false, models: const <String>[], error: 'Cancelled');
    }
    state = state.copyWith(config: updatedConfig);

    if (!enabled) {
      await _aiService.unloadModel();
      if (mounted) {
        state = state.copyWith(isModelLoaded: _aiService.isModelLoaded);
        refreshContextUsage();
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
      refreshContextUsage();
    }
    return result;
  }

  /// Saves (or updates by name/URL) a reusable OpenAI-compatible server profile (e.g. PC 1 / PC 2 over Tailscale).
  Future<SavedEndpointProfile> saveEndpointProfile({
    required String name,
    required String baseUrl,
    String apiKey = '',
    String modelId = '',
  }) async {
    final cleanName = name.trim().isEmpty ? 'Server ${state.savedEndpoints.length + 1}' : name.trim();
    final normalizedUrl = AiModelConfig.normalizeLmStudioUrl(baseUrl);
    final existingIdx = state.savedEndpoints.indexWhere(
      (p) => p.name.toLowerCase() == cleanName.toLowerCase() || p.baseUrl == normalizedUrl,
    );

    final profile = SavedEndpointProfile(
      id: existingIdx >= 0 ? state.savedEndpoints[existingIdx].id : _uuid.v4(),
      name: cleanName,
      baseUrl: normalizedUrl,
      apiKey: apiKey.trim(),
      modelId: modelId.trim(),
    );

    final updated = List<SavedEndpointProfile>.from(state.savedEndpoints);
    if (existingIdx >= 0) {
      updated[existingIdx] = profile;
    } else {
      updated.add(profile);
    }

    await _secretService.write(
      SecureSecretService.endpointApiKey(profile.id),
      profile.apiKey,
    );
    await _persistStrippedEndpoints(updated);
    if (mounted) {
      state = state.copyWith(savedEndpoints: updated);
    }
    return profile;
  }

  /// Removes a saved OpenAI-compatible server profile by ID.
  Future<void> deleteEndpointProfile(String id) async {
    final updated = state.savedEndpoints.where((p) => p.id != id).toList();
    await _secretService.delete(SecureSecretService.endpointApiKey(id));
    await _persistStrippedEndpoints(updated);
    if (mounted) {
      state = state.copyWith(savedEndpoints: updated);
    }
  }

  Future<void> _persistStrippedEndpoints(List<SavedEndpointProfile> profiles) {
    final stripped = profiles.map((p) => p.copyWith(apiKey: '')).toList();
    return _dbService.setSetting(
      'saved_openai_endpoints',
      SavedEndpointProfile.encodeList(stripped),
    );
  }

  /// Activates a saved endpoint profile and immediately tests/connects to it.
  Future<({bool ok, List<String> models, String? error})> selectEndpointProfile(
    SavedEndpointProfile profile,
  ) {
    return configureAndConnectLmStudio(
      enabled: true,
      baseUrl: profile.baseUrl,
      apiKey: profile.apiKey,
      modelId: profile.modelId,
    );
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
        final preferCpu = state.config.androidBackendMode == AndroidBackendMode.forceCpu;
        final success = await _aiService.loadNativeModel(
          path,
          contextSize: state.config.contextSize,
          preferCpu: preferCpu,
        );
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

  Future<void> setTemperature(double temperature) async {
    final clamped = temperature.clamp(0.0, 1.5);
    state = state.copyWith(config: state.config.copyWith(temperature: clamped));
    await _dbService.setSetting('ai_temperature', clamped.toStringAsFixed(2));
  }

  Future<void> setAndroidBackendMode(AndroidBackendMode mode) async {
    state = state.copyWith(config: state.config.copyWith(androidBackendMode: mode));
    await _dbService.setSetting('android_backend_mode', mode.name);
    if (state.isModelLoaded && Platform.isAndroid && !state.config.useLmStudio) {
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
    final systemText = (skillsSystemPrompt != null && skillsSystemPrompt.isNotEmpty)
        ? '${AiService.baseSystemPrompt}\n\n$skillsSystemPrompt'
        : AiService.baseSystemPrompt;

    final effectiveContextSize = (state.config.useLmStudio &&
            _aiService.lmStudioContextLength != null &&
            _aiService.lmStudioContextLength! > 0)
        ? _aiService.lmStudioContextLength!
        : state.config.contextSize;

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
              ? (effectiveContextSize >= 16384
                  ? 26000
                  : (effectiveContextSize >= 8192 ? 14000 : 6000))
              : (effectiveContextSize >= 8192
                  ? 14000
                  : (effectiveContextSize >= 4096 ? 6500 : 3000));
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

    int sysTokens = sysRes.tokens;
    int ragTokens = ragRes.tokens;
    int histTokens = histRes.tokens;
    bool isExact = sysRes.isExact;

    // When connected to a desktop server (LM Studio / LiteRT-LM / llama-server)
    // and the server reported exact token usage on the latest turn, calibrate the
    // meter to the exact server-reported total while preserving relative breakdown.
    final serverTotal = state.config.useLmStudio ? _aiService.lastServerTotalTokens : null;
    if (serverTotal != null && serverTotal > 0 && state.messages.isNotEmpty) {
      final estTotal = sysTokens + ragTokens + histTokens;
      if (estTotal > 0) {
        final scale = serverTotal / estTotal;
        sysTokens = (sysTokens * scale).round();
        ragTokens = (ragTokens * scale).round();
        histTokens = (serverTotal - sysTokens - ragTokens).clamp(0, serverTotal);
      } else {
        histTokens = serverTotal;
      }
      isExact = true;
    }

    state = state.copyWith(
      contextUsage: ContextUsage(
        systemAndSkillsTokens: sysTokens,
        ragTokens: ragTokens,
        historyTokens: histTokens,
        maxTokens: effectiveContextSize,
        isExact: isExact,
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

  /// Combines any typed chat instruction with the transcribed spoken audio prompt.
  /// When the user only spoke a command (no typed text), passes the transcript directly
  /// as a normal prompt so small on-device models execute it instead of echoing it back.
  static String composeVoicePrompt({
    required String typedText,
    required String transcript,
  }) {
    final cleanTyped = typedText.trim();
    final cleanTranscript = transcript.trim();
    if (cleanTranscript.isEmpty) return cleanTyped;
    if (cleanTyped.isEmpty) return cleanTranscript;
    return '$cleanTyped\n\n$cleanTranscript';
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
    OnConfirmWriteTool? onConfirmWrite,
    void Function(String filePath, String fileName)? onFileCreated,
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
    final hasImageAttachment = imagePaths != null && imagePaths.isNotEmpty;
    state = state.copyWith(
      messages: [...state.messages, userMsg],
      isStreaming: true,
      streamingBuffer: hasAudioAttachment
          ? '🎙️ Listening to voice prompt...'
          : (hasImageAttachment ? '🖼️ Analyzing image...' : ''),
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
          literalSpeechOnly: !isPureTranscriptionInstruction(cleanText),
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
      final hasAttachedDocContext =
          !state.ragEnabled && currentDocContent != null && currentDocContent.trim().isNotEmpty;
      final stream = _aiService.generateStream(
        prompt: effectivePrompt,
        systemPrompt: systemPrompt,
        config: state.config,
        ragEnabled: state.ragEnabled || hasAttachedDocContext,
        singleDocumentFocus: hasAttachedDocContext ? true : state.singleDocumentFocus,
        currentDocUri: state.ragEnabled ? currentDocUri : null,
        currentDocContent: (state.ragEnabled || hasAttachedDocContext) ? currentDocContent : null,
        parentFolder: state.ragEnabled ? parentFolder : null,
        directoryFiles: (state.ragEnabled && !state.singleDocumentFocus) ? directoryFiles : null,
        conversationHistory: previousMessages,
        imagePaths: imagePaths,
        audioPath: audioPathForStream,
        workspaceRoot: workspaceRoot,
        scopedFolderPath: state.ragEnabled ? scopedFolderPath : null,
        onWorkspaceModified: onWorkspaceModified,
        onProposedEdit: onProposedEdit,
        onConfirmWrite: onConfirmWrite,
        onFileCreated: onFileCreated,
        onBackendNotice: (notice) {
          if (mounted) {
            state = state.copyWith(
              backendNotice: notice,
              backendNoticeVersion: state.backendNoticeVersion + 1,
            );
          }
        },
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

  /// Suggests a concise, filesystem-safe note title from transcribed text or note content
  Future<String> suggestNoteTitle(String content) async {
    try {
      return await _aiService.suggestNoteTitle(
        content,
        config: state.config,
      );
    } catch (_) {
      return AiService.fallbackTitleFromContent(content);
    }
  }

  /// Formats a raw voice transcript into Markdown checklists/bullets if the speaker
  /// explicitly asked for a list and the audio pass returned literal prose.
  Future<String> formatSpokenListIfRequested(String transcript) async {
    try {
      return await _aiService.formatSpokenListIfRequested(
        transcript,
        config: state.config,
      );
    } catch (_) {
      return transcript;
    }
  }
}
