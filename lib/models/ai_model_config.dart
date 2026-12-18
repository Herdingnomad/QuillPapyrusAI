import 'dart:io';
import 'package:equatable/equatable.dart';

enum GemmaModelType {
  gemma4E4B,
  gemma4E2B,
  customGGUF,
}

extension GemmaModelTypeExtension on GemmaModelType {
  String get displayName {
    switch (this) {
      case GemmaModelType.gemma4E4B:
        return 'Standard Model (4B Balanced)';
      case GemmaModelType.gemma4E2B:
        return 'Lightweight Model (2B Fast)';
      case GemmaModelType.customGGUF:
        return Platform.isAndroid
            ? 'Custom Local Model (.litertlm)'
            : 'Custom Local Model (.gguf)';
    }
  }

  String get shortName {
    switch (this) {
      case GemmaModelType.gemma4E4B:
        return 'AI Model';
      case GemmaModelType.gemma4E2B:
        return 'Compact AI';
      case GemmaModelType.customGGUF:
        return Platform.isAndroid ? 'Custom LiteRT' : 'Custom GGUF';
    }
  }

  int get recommendedContextSize {
    switch (this) {
      case GemmaModelType.gemma4E4B:
        return 8192;
      case GemmaModelType.gemma4E2B:
        return 8192;
      case GemmaModelType.customGGUF:
        return 8192;
    }
  }

  int get maxRecommendedContextSize {
    switch (this) {
      case GemmaModelType.gemma4E4B:
        return 8192;
      case GemmaModelType.gemma4E2B:
        return 16384;
      case GemmaModelType.customGGUF:
        return 16384;
    }
  }

  String get contextLabel {
    switch (this) {
      case GemmaModelType.gemma4E4B:
        return 'Up to 8K tokens';
      case GemmaModelType.gemma4E2B:
        return 'Up to 16K tokens';
      case GemmaModelType.customGGUF:
        return '4K–16K tokens';
    }
  }
}

class AiModelConfig with Equatable {
  final GemmaModelType modelType;
  final double temperature;
  final double topP;
  final int maxTokens;
  final int contextSize;
  final String? customModelPath;
  final bool useLmStudio;
  final String lmStudioBaseUrl;
  final String lmStudioApiKey;
  final String lmStudioModelId;

  static const String defaultLmStudioUrl = 'http://127.0.0.1:1234';

  const AiModelConfig({
    this.modelType = GemmaModelType.gemma4E4B,
    this.temperature = 0.7,
    this.topP = 0.9,
    this.maxTokens = 2048,
    this.contextSize = 8192,
    this.customModelPath,
    this.useLmStudio = false,
    this.lmStudioBaseUrl = defaultLmStudioUrl,
    this.lmStudioApiKey = '',
    this.lmStudioModelId = '',
  });

  /// Normalizes a user-entered LM Studio IP / host / URL (e.g. `192.168.1.50`,
  /// `192.168.1.50:1234`, `http://localhost:1234/v1`) into `http(s)://host:port`.
  static String normalizeLmStudioUrl(String raw) {
    var trimmed = raw.trim();
    if (trimmed.isEmpty) return defaultLmStudioUrl;
    if (!trimmed.startsWith('http://') && !trimmed.startsWith('https://')) {
      trimmed = 'http://$trimmed';
    }
    trimmed = trimmed.replaceAll(RegExp(r'/+$'), '');
    if (trimmed.endsWith('/v1/chat/completions')) {
      trimmed = trimmed.substring(0, trimmed.length - '/v1/chat/completions'.length);
    } else if (trimmed.endsWith('/v1/models')) {
      trimmed = trimmed.substring(0, trimmed.length - '/v1/models'.length);
    } else if (trimmed.endsWith('/v1')) {
      trimmed = trimmed.substring(0, trimmed.length - '/v1'.length);
    }
    final parsed = Uri.tryParse(trimmed);
    if (parsed != null && parsed.host.isNotEmpty) {
      final hasExplicitPort = parsed.hasPort;
      final port = hasExplicitPort ? parsed.port : 1234;
      final host = parsed.host.contains(':') && !parsed.host.startsWith('[')
          ? '[${parsed.host}]'
          : parsed.host;
      return '${parsed.scheme}://$host:$port';
    }
    return trimmed;
  }

  AiModelConfig copyWith({
    GemmaModelType? modelType,
    double? temperature,
    double? topP,
    int? maxTokens,
    int? contextSize,
    String? customModelPath,
    bool? useLmStudio,
    String? lmStudioBaseUrl,
    String? lmStudioApiKey,
    String? lmStudioModelId,
  }) {
    return AiModelConfig(
      modelType: modelType ?? this.modelType,
      temperature: temperature ?? this.temperature,
      topP: topP ?? this.topP,
      maxTokens: maxTokens ?? this.maxTokens,
      contextSize: contextSize ?? this.contextSize,
      customModelPath: customModelPath ?? this.customModelPath,
      useLmStudio: useLmStudio ?? this.useLmStudio,
      lmStudioBaseUrl: lmStudioBaseUrl ?? this.lmStudioBaseUrl,
      lmStudioApiKey: lmStudioApiKey ?? this.lmStudioApiKey,
      lmStudioModelId: lmStudioModelId ?? this.lmStudioModelId,
    );
  }

  @override
  List<Object?> get props => [
        modelType,
        temperature,
        topP,
        maxTokens,
        contextSize,
        customModelPath,
        useLmStudio,
        lmStudioBaseUrl,
        lmStudioApiKey,
        lmStudioModelId,
      ];
}
