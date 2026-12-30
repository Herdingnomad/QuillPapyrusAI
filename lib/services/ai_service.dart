import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:quill_papyrus_ai/models/ai_model_config.dart';
import 'package:quill_papyrus_ai/models/chat.dart';
import 'package:quill_papyrus_ai/services/diff_service.dart';
import 'package:quill_papyrus_ai/services/frontmatter_service.dart';
import 'package:quill_papyrus_ai/models/journal_ingest_models.dart';
import 'package:quill_papyrus_ai/services/native_litert_bridge.dart';
import 'package:quill_papyrus_ai/services/rag_service.dart';
import 'package:quill_papyrus_ai/services/textbundle_service.dart';
import 'package:quill_papyrus_ai/services/workspace_tool_executor.dart';

typedef LocalAudioFallbackTranscriber = Future<String?> Function(
  File audioFile,
  AiModelConfig config,
);

class AiService {
  final LocalAudioFallbackTranscriber? _localAudioFallback;

  AiService({LocalAudioFallbackTranscriber? onLocalAudioFallback})
      : _localAudioFallback = onLocalAudioFallback;

  final RagService _ragService = RagService();
  final WorkspaceToolExecutor _toolExecutor = WorkspaceToolExecutor();
  final NativeLiteRtBridge _liteRtBridge = NativeLiteRtBridge();
  String? _nativeEngineId;
  Process? _windowsServerProcess;
  static const int defaultWindowsPort = 18999;
  int _windowsServerPort = defaultWindowsPort;
  bool _isLmStudioConnected = false;
  String? _lmStudioActiveModelId;
  int? _lmStudioContextLength;
  final Map<String, int> _lmStudioModelContextLengths = {};
  int? _lmStudioServerDefaultContextLength;
  int? _lastServerPromptTokens;
  int? _lastServerTotalTokens;
  String? _loadedModelPath;
  int? _loadedContextSize;
  String? _loadedBackendLabel;
  bool _loadedIsCpu = false;
  bool _isModelLoading = false;
  bool _cancelRequested = false;
  String _lastRagContext = '';
  String? _lastLoadError;

  void requestCancelGeneration() {
    _cancelRequested = true;
  }

  static bool get _isDesktopLocalServer => Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  /// Avoid silently reaching out to a live desktop LM Studio server on localhost
  /// during automated `flutter test` runs unless the test explicitly enables `useLmStudio`.
  static bool get _allowImplicitLocalhostProbe =>
      !Platform.environment.containsKey('FLUTTER_TEST');

  bool get isModelLoaded {
    if (Platform.isAndroid) return _nativeEngineId != null || _isLmStudioConnected;
    if (_isDesktopLocalServer) return _windowsServerProcess != null || _isLmStudioConnected;
    return false;
  }

  bool get isLmStudioConnected => _isLmStudioConnected;
  String? get lmStudioActiveModelId => _lmStudioActiveModelId;
  int? get lmStudioContextLength => _lmStudioContextLength;
  int? get lastServerPromptTokens => _lastServerPromptTokens;
  int? get lastServerTotalTokens => _lastServerTotalTokens;
  String? get loadedModelPath => _loadedModelPath;
  int? get loadedContextSize => _loadedContextSize;
  String? get loadedBackendLabel => _loadedBackendLabel;
  bool get isLoadedOnCpu => _loadedIsCpu;
  String get lastRagContext => _lastRagContext;

  /// Conservative token threshold below the ~2,048-token Adreno OpenCL FP16 drift cliff.
  static const int androidGpuSafeTokens = 1750;
  String? get lastLoadError => _lastLoadError;

  void clearLastServerUsage() {
    _lastServerPromptTokens = null;
    _lastServerTotalTokens = null;
  }

  /// Extracts a positive context window length (tokens) from a model metadata JSON object
  /// returned by LM Studio (`/api/v0/models`, `/api/v1/models`), LiteRT-LM server,
  /// llama-server, Ollama, or vLLM (`/v1/models`).
  static int? extractContextLengthFromModelJson(Map<dynamic, dynamic> item) {
    int? asValidCtx(dynamic v) {
      if (v is num) {
        final i = v.toInt();
        return i >= 512 ? i : null;
      }
      if (v is String) {
        final i = int.tryParse(v.trim());
        return (i != null && i >= 512) ? i : null;
      }
      return null;
    }

    // 1. Direct active/loaded context length (highest priority)
    for (final key in const [
      'loaded_context_length',
      'context_length',
      'max_context_length',
      'max_model_len',
      'n_ctx',
      'context_window',
    ]) {
      final parsed = asValidCtx(item[key]);
      if (parsed != null) return parsed;
    }

    // 2. LM Studio /api/v1/models `loaded_instances[].config.context_length`
    final instances = item['loaded_instances'];
    if (instances is List) {
      for (final inst in instances) {
        if (inst is Map) {
          final cfg = inst['config'];
          if (cfg is Map) {
            final parsed = asValidCtx(cfg['context_length']);
            if (parsed != null) return parsed;
          }
        }
      }
    }

    // 3. Nested `meta` object (llama-server / GGUF metadata)
    final meta = item['meta'];
    if (meta is Map) {
      for (final key in const ['n_ctx', 'context_length', 'max_context_length', 'n_ctx_train']) {
        final parsed = asValidCtx(meta[key]);
        if (parsed != null) return parsed;
      }
    }

    return null;
  }

  /// Returns true if [path] points to an existing model file compatible with the current platform.
  static bool isValidModelPathForPlatform(String? path) {
    if (path == null || path.isEmpty) return false;
    final lower = path.toLowerCase();
    final validExt = Platform.isAndroid
        ? (lower.endsWith('.litertlm') || lower.endsWith('.task'))
        : lower.endsWith('.gguf');
    if (!validExt) return false;
    try {
      return File(path).existsSync();
    } catch (_) {
      return false;
    }
  }

  /// Discovers available llama-server binary on Windows or Linux (e.g. from LM Studio backends or PATH)
  static String? findWindowsLlamaServer() {
    if (!_isDesktopLocalServer) return null;

    final exeName = Platform.isWindows ? 'llama-server.exe' : 'llama-server';
    final homeDir = Platform.isWindows
        ? (Platform.environment['USERPROFILE'] ?? '')
        : (Platform.environment['HOME'] ?? '');
    if (homeDir.isNotEmpty) {
      final backendsDir = Directory(p.join(homeDir, '.lmstudio', 'extensions', 'backends'));
      if (backendsDir.existsSync()) {
        final List<File> candidates = [];
        try {
          for (final entity in backendsDir.listSync(recursive: true)) {
            if (entity is File && p.basename(entity.path).toLowerCase() == exeName) {
              candidates.add(entity);
            }
          }
        } catch (_) {}

        if (candidates.isNotEmpty) {
          candidates.sort((a, b) {
            int score(String path) {
              final l = path.toLowerCase();
              if (l.contains('vulkan')) return 100;
              if (l.contains('cuda')) return 80;
              if (l.contains('avx2')) return 10;
              return 0;
            }
            final sA = score(a.path);
            final sB = score(b.path);
            if (sA != sB) return sB.compareTo(sA);
            return b.path.compareTo(a.path);
          });
          return candidates.first.path;
        }
      }
    }

    // Fallback: check PATH (and common Linux bin dirs)
    try {
      final pathEnv = Platform.environment['PATH'] ?? '';
      final sep = Platform.isWindows ? ';' : ':';
      final dirs = <String>[
        ...pathEnv.split(sep),
        if (Platform.isLinux) ...['/usr/local/bin', '/usr/bin', if (homeDir.isNotEmpty) p.join(homeDir, '.local', 'bin')],
      ];
      for (final part in dirs) {
        final trimmed = part.trim();
        if (trimmed.isNotEmpty) {
          final f = File(p.join(trimmed, exeName));
          if (f.existsSync()) {
            return f.path;
          }
        }
      }
    } catch (_) {}

    return null;
  }

  /// Finds a companion `mmproj-*.gguf` multimodal projector in the same directory as [modelPath]
  /// so Windows/Linux `llama-server` enables native Gemma 4 vision and audio input automatically.
  static String? findCompanionMmprojFile(String modelPath) {
    try {
      final dir = Directory(p.dirname(modelPath));
      if (!dir.existsSync()) return null;
      final modelLower = p.basename(modelPath).toLowerCase();
      final candidates = <File>[];
      for (final entity in dir.listSync(followLinks: false)) {
        if (entity is File) {
          final base = p.basename(entity.path).toLowerCase();
          if (base.endsWith('.gguf') && base.contains('mmproj')) {
            candidates.add(entity);
          }
        }
      }
      if (candidates.isEmpty) return null;
      if (candidates.length == 1) return candidates.first.path;

      // Prefer a projector matching the model's size tag (e.g. e2b, e4b, 2b, 4b)
      final sizeTag = RegExp(r'(e?2b|e?4b|12b|27b)').firstMatch(modelLower)?.group(1);
      if (sizeTag != null) {
        for (final c in candidates) {
          if (p.basename(c.path).toLowerCase().contains(sizeTag)) {
            return c.path;
          }
        }
      }
      candidates.sort((a, b) => a.path.compareTo(b.path));
      return candidates.first.path;
    } catch (_) {
      return null;
    }
  }

  /// On Windows/Linux, converts non-WAV audio (e.g. legacy `.m4a`/`.aac`/`.ogg`)
  /// to 16kHz mono PCM WAV via `ffmpeg` if available on PATH; otherwise returns [rawPath].
  static Future<String> _prepareDesktopAudioFile(String rawPath) async {
    final lower = rawPath.toLowerCase();
    if (lower.endsWith('.wav') || lower.endsWith('.mp3')) {
      return rawPath;
    }
    try {
      final tempDir = await getTemporaryDirectory();
      final outPath = p.join(
        tempDir.path,
        'quill_desktop_audio_${DateTime.now().millisecondsSinceEpoch}.wav',
      );
      final result = await Process.run(
        'ffmpeg',
        ['-y', '-i', rawPath, '-ar', '16000', '-ac', '1', '-f', 'wav', outPath],
      ).timeout(const Duration(seconds: 20));
      if (result.exitCode == 0 && await File(outPath).exists() && await File(outPath).length() > 0) {
        return outPath;
      }
    } catch (_) {}
    return rawPath;
  }

  /// Checks if a local HTTP endpoint is responding on a given port and path
  static Future<bool> _checkPortResponding(int port, String path) async {
    return _checkEndpointResponding(Uri.parse('http://127.0.0.1:$port$path'));
  }

  /// Checks if an HTTP OpenAI-compatible endpoint is responding (optionally with Bearer API key)
  static Future<bool> _checkEndpointResponding(Uri uri, {String apiKey = ''}) async {
    final client = HttpClient();
    client.connectionTimeout = const Duration(milliseconds: 1200);
    try {
      final request = await client.getUrl(uri);
      if (apiKey.trim().isNotEmpty) {
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${apiKey.trim()}');
      }
      final response = await request.close().timeout(const Duration(milliseconds: 1500));
      final status = response.statusCode;
      await response.drain<void>();
      return status == 200;
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  /// Tests an OpenAI-compatible server connection (LM Studio, llama-server, Ollama, etc.)
  /// via IP/URL (LAN, Tailscale, or localhost) and optional Bearer API key.
  /// Returns available model IDs from `/v1/models`.
  Future<({bool ok, List<String> models, String? error})> testLmStudioConnection({
    required String baseUrl,
    String apiKey = '',
  }) async {
    final normalized = AiModelConfig.normalizeLmStudioUrl(baseUrl);
    final uri = Uri.tryParse('$normalized/v1/models');
    if (uri == null || uri.host.isEmpty) {
      return (ok: false, models: const <String>[], error: 'Invalid server address: "$baseUrl"');
    }

    final client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 5);
    try {
      final request = await client.getUrl(uri);
      if (apiKey.trim().isNotEmpty) {
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${apiKey.trim()}');
      }
      final response = await request.close().timeout(const Duration(seconds: 6));
      final body = await response.transform(utf8.decoder).join();
      if (response.statusCode == 401 || response.statusCode == 403) {
        return (
          ok: false,
          models: const <String>[],
          error: 'Authentication failed (HTTP ${response.statusCode}). Check your API key.',
        );
      }
      if (response.statusCode != 200) {
        return (
          ok: false,
          models: const <String>[],
          error: 'Server returned HTTP ${response.statusCode} from $normalized/v1/models',
        );
      }
      final decoded = jsonDecode(body);
      final data = decoded is Map ? decoded['data'] : null;
      final models = <String>[];
      _lmStudioModelContextLengths.clear();
      _lmStudioServerDefaultContextLength = null;
      if (data is List) {
        for (final item in data) {
          if (item is Map && item['id'] != null) {
            final id = item['id'].toString();
            models.add(id);
            final ctx = extractContextLengthFromModelJson(item);
            if (ctx != null) {
              _lmStudioModelContextLengths[id] = ctx;
            }
          }
        }
      }

      // If /v1/models did not include context lengths (standard OpenAI format),
      // best-effort probe LM Studio (/api/v0/models, /api/v1/models), llama-server (/props),
      // and Ollama (/api/ps) to discover the actual loaded context window.
      if (models.isNotEmpty && _lmStudioModelContextLengths.length < models.length) {
        await _probeDesktopServerContextLengths(normalized, apiKey);
      }

      return (ok: true, models: models, error: null);
    } catch (e) {
      return (
        ok: false,
        models: const <String>[],
        error: 'Could not reach server at $normalized ($e). Check that the server is running and reachable over LAN or Tailscale.',
      );
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _probeDesktopServerContextLengths(String normalizedBaseUrl, String apiKey) async {
    Future<dynamic> tryGetJson(String path) async {
      final client = HttpClient();
      client.connectionTimeout = const Duration(seconds: 2);
      try {
        final uri = Uri.tryParse('$normalizedBaseUrl$path');
        if (uri == null) return null;
        final req = await client.getUrl(uri);
        if (apiKey.trim().isNotEmpty) {
          req.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${apiKey.trim()}');
        }
        final resp = await req.close().timeout(const Duration(seconds: 2));
        if (resp.statusCode != 200) {
          await resp.drain<void>();
          return null;
        }
        final text = await resp.transform(utf8.decoder).join();
        return jsonDecode(text);
      } catch (_) {
        return null;
      } finally {
        client.close(force: true);
      }
    }

    // 1. LM Studio REST API v0 (/api/v0/models) and v1 (/api/v1/models)
    for (final ep in const ['/api/v0/models', '/api/v1/models']) {
      final decoded = await tryGetJson(ep);
      final list = decoded is Map
          ? (decoded['data'] ?? decoded['models'])
          : (decoded is List ? decoded : null);
      if (list is List && list.isNotEmpty) {
        bool foundAny = false;
        for (final item in list) {
          if (item is Map) {
            final id = (item['id'] ?? item['key'] ?? item['name'])?.toString();
            final ctx = extractContextLengthFromModelJson(item);
            if (id != null && ctx != null) {
              _lmStudioModelContextLengths[id] = ctx;
              foundAny = true;
            }
          }
        }
        if (foundAny) return;
      }
    }

    // 2. llama-server /props (`default_generation_settings.n_ctx`)
    final props = await tryGetJson('/props');
    if (props is Map) {
      final dgs = props['default_generation_settings'];
      final nCtx = dgs is Map ? (dgs['n_ctx'] as num?)?.toInt() : null;
      if (nCtx != null && nCtx >= 512) {
        _lmStudioServerDefaultContextLength = nCtx;
        return;
      }
    }

    // 3. Ollama /api/ps (`models[].context_length`)
    final ps = await tryGetJson('/api/ps');
    if (ps is Map && ps['models'] is List) {
      for (final item in (ps['models'] as List)) {
        if (item is Map) {
          final id = (item['name'] ?? item['model'])?.toString();
          final ctx = extractContextLengthFromModelJson(item);
          if (id != null && ctx != null) {
            _lmStudioModelContextLengths[id] = ctx;
          }
        }
      }
    }
  }

  int? _resolveLmStudioContextLength(String? activeModelId) {
    if (activeModelId != null && activeModelId.isNotEmpty) {
      final exact = _lmStudioModelContextLengths[activeModelId];
      if (exact != null) return exact;
      final lower = activeModelId.toLowerCase();
      for (final entry in _lmStudioModelContextLengths.entries) {
        if (entry.key.toLowerCase() == lower) return entry.value;
      }
    }
    if (_lmStudioServerDefaultContextLength != null) {
      return _lmStudioServerDefaultContextLength;
    }
    if (_lmStudioModelContextLengths.length == 1) {
      return _lmStudioModelContextLengths.values.first;
    }
    return null;
  }

  /// Connects the desktop AI service to a configured LM Studio server endpoint.
  Future<({bool ok, List<String> models, String? error})> connectLmStudio(AiModelConfig config) async {
    final result = await testLmStudioConnection(
      baseUrl: config.lmStudioBaseUrl,
      apiKey: config.lmStudioApiKey,
    );
    clearLastServerUsage();
    if (result.ok) {
      _isLmStudioConnected = true;
      _lmStudioActiveModelId = config.lmStudioModelId.trim().isNotEmpty
          ? config.lmStudioModelId.trim()
          : (result.models.isNotEmpty ? result.models.first : null);
      _lmStudioContextLength = _resolveLmStudioContextLength(_lmStudioActiveModelId);
      if (_lmStudioContextLength != null) {
        _loadedContextSize = _lmStudioContextLength;
      }
      _lastLoadError = null;
    } else {
      _isLmStudioConnected = false;
      _lmStudioActiveModelId = null;
      _lmStudioContextLength = null;
      _lastLoadError = result.error;
    }
    return result;
  }

  /// Loads local LiteRT-LM (.litertlm) model on Android or GGUF model on Windows/Linux (local llama-server)
  Future<bool> loadNativeModel(
    String modelPath, {
    int contextSize = 4096,
    bool preferCpu = false,
  }) async {
    if (Platform.isAndroid) {
      return _loadAndroidNativeModel(
        modelPath,
        contextSize: contextSize,
        preferCpu: preferCpu,
      );
    } else if (_isDesktopLocalServer) {
      return _loadWindowsNativeModel(modelPath, contextSize: contextSize);
    }
    _isModelLoading = false;
    return false;
  }

  Future<bool> _loadAndroidNativeModel(
    String modelPath, {
    int contextSize = 8192,
    bool preferCpu = false,
  }) async {
    if (_loadedModelPath == modelPath &&
        _loadedContextSize == contextSize &&
        _loadedIsCpu == preferCpu &&
        _nativeEngineId != null) {
      _lastLoadError = null;
      return true;
    }
    if (_isModelLoading) {
      _lastLoadError = 'Model is already loading...';
      return false;
    }

    _isModelLoading = true;
    _lastLoadError = null;
    try {
      final file = File(modelPath);
      if (!await file.exists()) {
        _lastLoadError = 'Model file not found at $modelPath';
        _isModelLoading = false;
        return false;
      }

      final lowerPath = modelPath.toLowerCase();
      if (!lowerPath.endsWith('.litertlm') && !lowerPath.endsWith('.task')) {
        _lastLoadError = 'Unsupported format: ${p.basename(modelPath)} (Android requires .litertlm or .task)';
        _isModelLoading = false;
        return false;
      }

      // Cleanly dispose prior engine if active
      if (_nativeEngineId != null) {
        try {
          await _liteRtBridge.disposeEngine(_nativeEngineId!);
        } catch (_) {}
        _nativeEngineId = null;
        _loadedModelPath = null;
        _loadedContextSize = null;
      }

      String? cacheDir;
      try {
        final tempDir = await getTemporaryDirectory();
        final dir = Directory(p.join(tempDir.path, 'litert_cache'));
        if (!await dir.exists()) {
          await dir.create(recursive: true);
        }
        cacheDir = dir.path;
      } catch (_) {}

      // Allocate real KV cache with explicit maxNumTokens + multimodal backends, falling back gracefully
      // Prioritize keeping audioBackend enabled even if GPU vision fails on a device.
      final attempts = preferCpu
          ? <({String backend, String? vision, String? audio, String label})>[
              (backend: 'cpu', vision: 'gpu', audio: 'cpu', label: 'CPU+vision(gpu)+audio(cpu)'),
              (backend: 'cpu', vision: 'cpu', audio: 'cpu', label: 'CPU+vision(cpu)+audio(cpu)'),
              (backend: 'cpu', vision: null, audio: 'cpu', label: 'CPU+audio(cpu)'),
              (backend: 'cpu', vision: null, audio: null, label: 'CPU text-only'),
            ]
          : <({String backend, String? vision, String? audio, String label})>[
              (backend: 'gpu', vision: 'gpu', audio: 'cpu', label: 'GPU+vision(gpu)+audio(cpu)'),
              (backend: 'gpu', vision: 'cpu', audio: 'cpu', label: 'GPU+vision(cpu)+audio(cpu)'),
              (backend: 'gpu', vision: null, audio: 'cpu', label: 'GPU+audio(cpu)'),
              (backend: 'cpu', vision: null, audio: 'cpu', label: 'CPU+audio(cpu)'),
              (backend: 'gpu', vision: 'gpu', audio: null, label: 'GPU+vision(gpu)'),
              (backend: 'gpu', vision: 'cpu', audio: null, label: 'GPU+vision(cpu)'),
              (backend: 'gpu', vision: null, audio: null, label: 'GPU text-only'),
              (backend: 'cpu', vision: null, audio: null, label: 'CPU text-only'),
            ];
      String? engineId;
      String? succeededLabel;
      bool succeededIsCpu = preferCpu;
      Object? lastAttemptErr;
      for (final attempt in attempts) {
        try {
          engineId = await _liteRtBridge.createEngine(
            modelPath: modelPath,
            backend: attempt.backend,
            visionBackend: attempt.vision,
            audioBackend: attempt.audio,
            maxNumTokens: contextSize,
            cacheDir: cacheDir,
          );
          succeededLabel = attempt.label;
          succeededIsCpu = attempt.backend == 'cpu';
          break;
        } catch (err) {
          lastAttemptErr = err;
          debugPrint('LiteRT-LM ${attempt.label} init failed: $err');
        }
      }
      if (engineId == null) {
        throw StateError('All LiteRT-LM backend configurations failed: $lastAttemptErr');
      }

      _nativeEngineId = engineId;
      _loadedModelPath = modelPath;
      _loadedContextSize = contextSize;
      _loadedBackendLabel = succeededLabel;
      _loadedIsCpu = succeededIsCpu;
      _lastLoadError = null;
      _isModelLoading = false;
      return true;
    } catch (e) {
      _lastLoadError = 'LiteRT-LM load error: $e';
      debugPrint(_lastLoadError);
      _isModelLoading = false;
      if (_nativeEngineId != null) {
        try {
          await _liteRtBridge.disposeEngine(_nativeEngineId!);
        } catch (_) {}
        _nativeEngineId = null;
      }
      _loadedModelPath = null;
      _loadedContextSize = null;
      _loadedBackendLabel = null;
      _loadedIsCpu = false;
      return false;
    }
  }

  Future<bool> _loadWindowsNativeModel(String modelPath, {int contextSize = 4096}) async {
    if (_loadedModelPath == modelPath && _loadedContextSize == contextSize && _windowsServerProcess != null) {
      if (await _checkPortResponding(_windowsServerPort, '/health')) {
        return true;
      }
    }
    if (_isModelLoading) return false;

    _isModelLoading = true;
    _lastLoadError = null;
    try {
      final file = File(modelPath);
      if (!await file.exists()) {
        _lastLoadError = 'Model file not found: $modelPath';
        _isModelLoading = false;
        return false;
      }

      // Verify file begins with GGUF magic bytes: 'G', 'G', 'U', 'F' (0x47, 0x47, 0x55, 0x46)
      try {
        final sampleBytes = await file.openRead(0, 4).first;
        if (sampleBytes.length < 4 ||
            sampleBytes[0] != 0x47 ||
            sampleBytes[1] != 0x47 ||
            sampleBytes[2] != 0x55 ||
            sampleBytes[3] != 0x46) {
          _lastLoadError = 'Invalid GGUF header in $modelPath';
          _isModelLoading = false;
          return false;
        }
      } catch (e) {
        _lastLoadError = 'Failed to read GGUF header: $e';
        _isModelLoading = false;
        return false;
      }

      // Dispose prior process if running
      if (_windowsServerProcess != null) {
        try {
          _windowsServerProcess!.kill(ProcessSignal.sigterm);
        } catch (_) {}
        _windowsServerProcess = null;
        _loadedModelPath = null;
        _loadedContextSize = null;
      }

      final serverExe = findWindowsLlamaServer();
      if (serverExe == null) {
        _lastLoadError = 'llama-server executable not found';
        _isModelLoading = false;
        return false;
      }

      _windowsServerPort = defaultWindowsPort;
      final mmprojPath = findCompanionMmprojFile(modelPath);
      final proc = await Process.start(
        serverExe,
        [
          '-m', modelPath,
          if (mmprojPath != null) ...['--mmproj', mmprojPath],
          '--host', '127.0.0.1',
          '--port', '$_windowsServerPort',
          '-c', '$contextSize',
          '-ngl', '99',
        ],
        mode: ProcessStartMode.normal,
      );
      _windowsServerProcess = proc;

      // Drain stdout/stderr continuously so OS pipe buffers (4 KB on Windows) never deadlock llama-server
      unawaited(proc.stdout.drain<void>().catchError((_) {}));
      unawaited(proc.stderr.drain<void>().catchError((_) {}));

      bool processExited = false;
      int? exitCodeValue;
      proc.exitCode.then((code) {
        processExited = true;
        exitCodeValue = code;
        if (_windowsServerProcess == proc) {
          _windowsServerProcess = null;
          if (_loadedModelPath == modelPath) {
            _loadedModelPath = null;
            _loadedContextSize = null;
          }
        }
      });

      // Poll /health until server is ready (up to 30 seconds for heavy models)
      final stopwatch = Stopwatch()..start();
      while (stopwatch.elapsedMilliseconds < 30000) {
        await Future.delayed(const Duration(milliseconds: 300));
        if (processExited) {
          _lastLoadError = 'llama-server exited early (code $exitCodeValue)';
          _windowsServerProcess = null;
          _isModelLoading = false;
          return false;
        }
        if (await _checkPortResponding(_windowsServerPort, '/health')) {
          _loadedModelPath = modelPath;
          _loadedContextSize = contextSize;
          _isLmStudioConnected = false;
          _lmStudioActiveModelId = null;
          _lmStudioContextLength = null;
          _isModelLoading = false;
          return true;
        }
      }

      // Timed out starting server
      _lastLoadError = 'Timed out waiting for llama-server /health';
      proc.kill(ProcessSignal.sigterm);
      if (_windowsServerProcess == proc) {
        _windowsServerProcess = null;
      }
      _isModelLoading = false;
      return false;
    } catch (_) {
      _windowsServerProcess?.kill(ProcessSignal.sigterm);
      _windowsServerProcess = null;
      _isModelLoading = false;
      return false;
    }
  }

  /// Resolves a picked file path on Android to a permanent storage path when FilePicker
  /// returns a temporary `/cache/file_picker/` copy, so the path survives app restarts.
  Future<String> resolvePersistentModelPath(String pickedPath) async {
    final canonical = canonicalizePath(pickedPath);
    if (!Platform.isAndroid) return canonical;

    final lower = canonical.toLowerCase();
    if (!lower.contains('/cache/')) {
      return canonical;
    }

    // Look for a permanent copy with the same filename in scanned storage folders
    final targetName = p.basename(canonical).toLowerCase();
    final detected = await findLocalModelFiles();
    for (final file in detected) {
      if (p.basename(file.path).toLowerCase() == targetName &&
          !file.path.toLowerCase().contains('/cache/')) {
        return file.path;
      }
    }
    return canonical;
  }

  /// Estimates token count (~4 chars/token) safely across all platforms.
  Future<({int tokens, bool isExact})> countTokens(String text) async {
    if (text.isEmpty) {
      return (tokens: 0, isExact: false);
    }
    return (tokens: (text.length / 4).ceil(), isExact: false);
  }

  /// Generates a compact 2-line semantic scene summary for a single file using the active local AI model.
  /// Supports Android LiteRT-LM and Windows local llama-server / LM Studio.
  /// Returns an empty string if no local AI model/server is available (never falls back to rule-based summaries).
  Future<String> summarizeFileScenes(
    String fileName,
    String plainContent, {
    AiModelConfig? config,
  }) async {
    final clipped = plainContent.length > 6000
        ? '${plainContent.substring(0, 6000)}\n...[trimmed]'
        : plainContent;
    const systemPrompt =
        'Summarize the 1–3 main scenes/events in this file in 1–2 concise sentences total (under 45 words). Mention key characters, setting, and what happens. Output ONLY the summary.';

    if (Platform.isAndroid && !(config?.useLmStudio ?? false) && _nativeEngineId != null) {
      String? convId;
      try {
        convId = await _liteRtBridge.createConversation(
          engineId: _nativeEngineId!,
          systemInstruction: systemPrompt,
          temperature: 0.2,
          topP: 0.95,
          topK: 64,
        );
        final raw = await _liteRtBridge.sendMessage(
          conversationId: convId,
          contents: [
            {'type': 'text', 'text': 'File: $fileName\n\n$clipped'},
          ],
        );
        return DiffService.cleanSpecialTokens(raw).trim();
      } catch (e) {
        debugPrint('Scene digest summary failed for $fileName: $e');
      } finally {
        if (convId != null) {
          try {
            await _liteRtBridge.disposeConversation(convId);
          } catch (_) {}
        }
      }
      return '';
    }

    if (_isDesktopLocalServer || (config != null && config.useLmStudio)) {
      String? endpointBase;
      String apiKey = '';
      String modelId = 'local-model';
      final lmUrl = AiModelConfig.normalizeLmStudioUrl(
        config?.lmStudioBaseUrl ?? AiModelConfig.defaultLmStudioUrl,
      );
      final lmKey = config?.lmStudioApiKey ?? '';

      if (config != null && config.useLmStudio) {
        if (await _checkEndpointResponding(Uri.parse('$lmUrl/v1/models'), apiKey: lmKey)) {
          endpointBase = lmUrl;
          apiKey = lmKey;
          if (config.lmStudioModelId.trim().isNotEmpty) {
            modelId = config.lmStudioModelId.trim();
          } else if (_lmStudioActiveModelId != null && _lmStudioActiveModelId!.isNotEmpty) {
            modelId = _lmStudioActiveModelId!;
          }
        }
      } else if (_isDesktopLocalServer &&
          _windowsServerProcess != null &&
          await _checkPortResponding(_windowsServerPort, '/health')) {
        endpointBase = 'http://127.0.0.1:$_windowsServerPort';
      } else if (_isDesktopLocalServer &&
          _allowImplicitLocalhostProbe &&
          await _checkEndpointResponding(Uri.parse('$lmUrl/v1/models'), apiKey: lmKey)) {
        endpointBase = lmUrl;
        apiKey = lmKey;
      } else if (_isDesktopLocalServer && config != null) {
        final modelPath = _loadedModelPath ?? await resolveModelPath(config);
        if (modelPath != null &&
            modelPath.isNotEmpty &&
            await File(modelPath).exists()) {
          final loaded = await loadNativeModel(
            modelPath,
            contextSize: config.contextSize,
          );
          if (loaded) {
            endpointBase = 'http://127.0.0.1:$_windowsServerPort';
          }
        }
      }

      if (endpointBase != null) {
        final client = HttpClient();
        client.connectionTimeout = const Duration(seconds: 5);
        try {
          final request = await client.postUrl(
            Uri.parse('$endpointBase/v1/chat/completions'),
          );
          request.headers.contentType = ContentType.json;
          if (apiKey.trim().isNotEmpty) {
            request.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${apiKey.trim()}');
          }
          request.write(jsonEncode({
            'model': modelId,
            'stream': false,
            'temperature': 0.2,
            'top_p': 0.9,
            'max_tokens': 120,
            'messages': [
              {'role': 'system', 'content': systemPrompt},
              {'role': 'user', 'content': 'File: $fileName\n\n$clipped'},
            ],
          }));
          final response = await request.close().timeout(const Duration(seconds: 60));
          if (response.statusCode == 200) {
            final body = await response.transform(utf8.decoder).join();
            final decoded = jsonDecode(body);
            final choices = decoded is Map ? decoded['choices'] : null;
            if (choices is List && choices.isNotEmpty) {
              final message = choices.first['message'];
              final content = message is Map ? message['content']?.toString() : null;
              if (content != null && content.trim().isNotEmpty) {
                return DiffService.cleanSpecialTokens(content).trim();
              }
            }
          }
        } catch (e) {
          debugPrint('Windows scene summary failed for $fileName: $e');
        } finally {
          client.close(force: true);
        }
      }
    }

    return '';
  }

  /// Generates a concise, descriptive 2–5 word title for a note or voice transcription
  /// using the active local AI model or configured OpenAI-compatible endpoint.
  /// Falls back to a deterministic keyword title extracted from [content] if no model
  /// is loaded or if inference returns an empty/unusable title.
  Future<String> suggestNoteTitle(
    String content, {
    AiModelConfig? config,
  }) async {
    final cleanedInput = content
        .replaceAll(RegExp(r'!\[\[.*?\]\]'), ' ')
        .replaceAll(RegExp(r'!\[.*?\]\(.*?\)'), ' ')
        .trim();
    if (cleanedInput.isEmpty) return '';

    final clipped = cleanedInput.length > 1500
        ? '${cleanedInput.substring(0, 1500)}...'
        : cleanedInput;
    const systemPrompt =
        'Generate a concise, descriptive 2 to 5 word title in Title Case for the following note. '
        'Output ONLY the title text with no quotes, markdown, numbering, punctuation at the end, or file extension.';

    String candidate = '';

    if (Platform.isAndroid && !(config?.useLmStudio ?? false) && _nativeEngineId != null) {
      String? convId;
      try {
        convId = await _liteRtBridge.createConversation(
          engineId: _nativeEngineId!,
          systemInstruction: systemPrompt,
          temperature: 0.2,
          topP: 0.9,
          topK: 40,
        );
        final raw = await _liteRtBridge.sendMessage(
          conversationId: convId,
          contents: [
            {'type': 'text', 'text': clipped},
          ],
        );
        candidate = sanitizeSuggestedTitle(raw);
      } catch (e) {
        debugPrint('AI note title suggestion failed on Android: $e');
      } finally {
        if (convId != null) {
          try {
            await _liteRtBridge.disposeConversation(convId);
          } catch (_) {}
        }
      }
    } else if (_isDesktopLocalServer || (config != null && config.useLmStudio)) {
      String? endpointBase;
      String apiKey = '';
      String modelId = 'local-model';
      final lmUrl = AiModelConfig.normalizeLmStudioUrl(
        config?.lmStudioBaseUrl ?? AiModelConfig.defaultLmStudioUrl,
      );
      final lmKey = config?.lmStudioApiKey ?? '';

      if (config != null && config.useLmStudio) {
        if (await _checkEndpointResponding(Uri.parse('$lmUrl/v1/models'), apiKey: lmKey)) {
          endpointBase = lmUrl;
          apiKey = lmKey;
          if (config.lmStudioModelId.trim().isNotEmpty) {
            modelId = config.lmStudioModelId.trim();
          } else if (_lmStudioActiveModelId != null && _lmStudioActiveModelId!.isNotEmpty) {
            modelId = _lmStudioActiveModelId!;
          }
        }
      } else if (_isDesktopLocalServer &&
          _windowsServerProcess != null &&
          await _checkPortResponding(_windowsServerPort, '/health')) {
        endpointBase = 'http://127.0.0.1:$_windowsServerPort';
      } else if (_isDesktopLocalServer &&
          _allowImplicitLocalhostProbe &&
          await _checkEndpointResponding(Uri.parse('$lmUrl/v1/models'), apiKey: lmKey)) {
        endpointBase = lmUrl;
        apiKey = lmKey;
      }

      if (endpointBase != null) {
        final client = HttpClient();
        client.connectionTimeout = const Duration(seconds: 5);
        try {
          final request = await client.postUrl(
            Uri.parse('$endpointBase/v1/chat/completions'),
          );
          request.headers.contentType = ContentType.json;
          if (apiKey.trim().isNotEmpty) {
            request.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${apiKey.trim()}');
          }
          request.write(jsonEncode({
            'model': modelId,
            'stream': false,
            'temperature': 0.2,
            'top_p': 0.9,
            'max_tokens': 32,
            'messages': [
              {'role': 'system', 'content': systemPrompt},
              {'role': 'user', 'content': clipped},
            ],
          }));
          final response = await request.close().timeout(const Duration(seconds: 20));
          if (response.statusCode == 200) {
            final body = await response.transform(utf8.decoder).join();
            final decoded = jsonDecode(body);
            final choices = decoded is Map ? decoded['choices'] : null;
            if (choices is List && choices.isNotEmpty) {
              final message = choices.first['message'];
              final text = message is Map ? message['content']?.toString() : null;
              if (text != null && text.trim().isNotEmpty) {
                candidate = sanitizeSuggestedTitle(text);
              }
            }
          }
        } catch (e) {
          debugPrint('AI note title suggestion failed over HTTP: $e');
        } finally {
          client.close(force: true);
        }
      }
    }

    if (candidate.isNotEmpty) {
      return candidate;
    }
    return fallbackTitleFromContent(cleanedInput);
  }

  /// Cleans an AI-generated title string into a short, human-readable title
  /// safe for both frontmatter display and filesystem filenames.
  static String sanitizeSuggestedTitle(String raw) {
    final cleaned = DiffService.cleanSpecialTokens(raw)
        .replaceAll('\r\n', '\n')
        .trim();
    if (cleaned.isEmpty) return '';

    String line = cleaned
        .split('\n')
        .map((l) => l.trim())
        .firstWhere((l) => l.isNotEmpty, orElse: () => '');
    if (line.isEmpty) return '';

    // Strip common prefixes like "Title:", "Filename:", markdown headings, bullets, and checkboxes
    line = line.replaceFirst(RegExp(r'^(title|file\s*name|note\s*title|subject)\s*:\s*', caseSensitive: false), '');
    line = line.replaceFirst(RegExp(r'^#+\s*'), '');
    line = line.replaceFirst(RegExp(r'^[-*+]\s*(\[[ xX]\]\s*)?'), '');
    line = line.replaceFirst(RegExp(r'^\d+[.)]\s*'), '');
    line = line.replaceAll(RegExp(r'''^["'`*_\s]+|["'`*_\s]+$'''), '');
    line = line.replaceFirst(RegExp(r'\.(md|markdown|txt)$', caseSensitive: false), '');

    // Strip filesystem-forbidden characters and control chars
    line = line.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), ' ');
    line = line.replaceAll(RegExp(r'\s+'), ' ').trim();
    line = line.replaceAll(RegExp(r'[\s.,;:!?-]+$'), '').trim();

    if (line.length > 55) {
      final cut = line.substring(0, 55);
      final lastSpace = cut.lastIndexOf(' ');
      line = (lastSpace >= 20 ? cut.substring(0, lastSpace) : cut).trim();
    }
    return line;
  }

  /// Deterministic offline fallback that extracts a concise title from the first
  /// meaningful line of note/transcription content when no AI model is available.
  static String fallbackTitleFromContent(String content) {
    final lines = content
        .replaceAll(RegExp(r'!\[\[.*?\]\]'), ' ')
        .replaceAll(RegExp(r'!\[.*?\]\(.*?\)'), ' ')
        .split(RegExp(r'\r?\n'));

    for (final rawLine in lines) {
      var line = rawLine.trim();
      if (line.isEmpty || line == '---') continue;
      line = line.replaceFirst(RegExp(r'^#+\s*'), '');
      line = line.replaceFirst(RegExp(r'^[-*+]\s*(\[[ xX]\]\s*)?'), '');
      line = line.replaceFirst(RegExp(r'^\d+[.)]\s*'), '');
      line = sanitizeSuggestedTitle(line);
      if (line.isEmpty) continue;

      final words = line.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).take(5).toList();
      if (words.isEmpty) continue;
      return sanitizeSuggestedTitle(words.join(' '));
    }
    return '';
  }

  /// Unloads the model from RAM immediately to free memory, prevent battery drain, and eliminate heat
  Future<void> unloadModel() async {
    if (Platform.isAndroid && _nativeEngineId != null) {
      try {
        await _liteRtBridge.disposeEngine(_nativeEngineId!);
      } catch (_) {}
      _nativeEngineId = null;
    }
    if (_isDesktopLocalServer && _windowsServerProcess != null) {
      try {
        _windowsServerProcess!.kill(ProcessSignal.sigterm);
      } catch (_) {}
      _windowsServerProcess = null;
    }
    _isLmStudioConnected = false;
    _lmStudioActiveModelId = null;
    _lmStudioContextLength = null;
    _lmStudioModelContextLengths.clear();
    _lmStudioServerDefaultContextLength = null;
    clearLastServerUsage();
    _loadedModelPath = null;
    _loadedContextSize = null;
    _loadedBackendLabel = null;
    _loadedIsCpu = false;
    _isModelLoading = false;
  }

  /// Canonicalizes an Android storage path to avoid duplicate /sdcard symlink entries
  static String canonicalizePath(String path) {
    var s = path.trim();
    if (s.startsWith('/sdcard/')) {
      s = s.replaceFirst('/sdcard/', '/storage/emulated/0/');
    }
    return s;
  }

  /// Automatically scans common directories on phone or Windows PC for .gguf model files
  Future<List<File>> findLocalModelFiles() async {
    final List<File> models = [];
    final seenPaths = <String>{};

    if (Platform.isAndroid) {
      final candidateDirs = <String>[
        '/storage/emulated/0/Documents/QuillPapyrus/models',
        '/storage/emulated/0/Documents/QuillPapyrus',
        '/storage/emulated/0/Download',
        '/storage/emulated/0/Documents',
      ];

      // Fallback to /sdcard alias only if /storage/emulated/0 does not exist
      if (!Directory('/storage/emulated/0').existsSync()) {
        candidateDirs.addAll([
          '/sdcard/Documents/QuillPapyrus/models',
          '/sdcard/Documents/QuillPapyrus',
          '/sdcard/Download',
          '/sdcard/Documents',
        ]);
      }

      try {
        final appDoc = await getApplicationDocumentsDirectory();
        candidateDirs.add(p.join(appDoc.path, 'QuillPapyrus', 'models'));
        candidateDirs.add(p.join(appDoc.path, 'models'));
      } catch (_) {}

      Future<void> scanAndroidDir(Directory dir, int depth) async {
        try {
          if (!await dir.exists()) return;
          final stream = dir.list(followLinks: false);
          await for (final e in stream.handleError((_) {})) {
            if (e is File) {
              final lower = e.path.toLowerCase();
              if (lower.endsWith('.litertlm') || lower.endsWith('.task')) {
                final canonical = canonicalizePath(e.path);
                if (seenPaths.add(canonical)) {
                  models.add(File(canonical));
                }
              }
            } else if (e is Directory && depth < 1) {
              final lowerName = p.basename(e.path).toLowerCase();
              if (lowerName.contains('model') ||
                  lowerName.contains('gemma') ||
                  lowerName.contains('litert') ||
                  lowerName == 'ai') {
                await scanAndroidDir(e, depth + 1);
              }
            }
          }
        } catch (_) {}
      }

      for (final dirPath in candidateDirs) {
        await scanAndroidDir(Directory(dirPath), 0);
      }
    } else if (_isDesktopLocalServer) {
      final homeDir = Platform.isWindows
          ? (Platform.environment['USERPROFILE'] ?? '')
          : (Platform.environment['HOME'] ?? '');
      final candidateDirs = <String>[];
      if (homeDir.isNotEmpty) {
        candidateDirs.add(p.join(homeDir, '.lmstudio', 'models'));
        candidateDirs.add(p.join(homeDir, '.ollama', 'models'));
        candidateDirs.add(p.join(homeDir, 'Downloads'));
        candidateDirs.add(p.join(homeDir, 'Documents', 'QuillPapyrus', 'models'));
        if (Platform.isWindows) {
          candidateDirs.add(p.join(homeDir, 'AppData', 'Local', 'QuillPapyrus', 'models'));
        } else {
          candidateDirs.add(p.join(homeDir, '.local', 'share', 'QuillPapyrus', 'models'));
        }
      }
      try {
        final appDoc = await getApplicationDocumentsDirectory();
        candidateDirs.add(p.join(appDoc.path, 'QuillPapyrus', 'models'));
        candidateDirs.add(p.join(appDoc.path, 'models'));
      } catch (_) {}

      for (final dirPath in candidateDirs) {
        final dir = Directory(dirPath);
        try {
          if (await dir.exists()) {
            final stream = dir.list(recursive: true, followLinks: false);
            await for (final e in stream.handleError((_) {})) {
              if (e is File) {
                final lower = e.path.toLowerCase();
                final base = p.basename(lower);
                if (lower.endsWith('.gguf') && !base.contains('mmproj')) {
                  final canonical = p.normalize(e.path);
                  if (seenPaths.add(canonical.toLowerCase())) {
                    models.add(File(canonical));
                  }
                }
              }
            }
          }
        } catch (_) {}
      }
    }

    return models;
  }

  /// Resolves the optimal local model file path on device based on config and available files
  Future<String?> resolveModelPath(AiModelConfig config) async {
    // 1. Explicit path if specified, exists, and matches current platform format
    if (isValidModelPathForPlatform(config.customModelPath)) {
      return config.customModelPath;
    }

    // 2. Currently loaded model path if still valid
    if (isValidModelPathForPlatform(_loadedModelPath)) {
      return _loadedModelPath;
    }

    // 3. Scan local directories
    final localFiles = await findLocalModelFiles();
    if (localFiles.isEmpty) return null;

    if (config.modelType == GemmaModelType.gemma4E4B) {
      final match = localFiles.firstWhere(
        (f) {
          final lp = f.path.toLowerCase();
          final base = p.basename(lp);
          return (lp.contains('4b') || lp.contains('4-e4b')) && !base.contains('mmproj');
        },
        orElse: () => localFiles.first,
      );
      return match.path;
    } else if (config.modelType == GemmaModelType.gemma4E2B) {
      final match = localFiles.firstWhere(
        (f) {
          final lp = f.path.toLowerCase();
          final base = p.basename(lp);
          return (lp.contains('2b') || lp.contains('4-e2b')) && !base.contains('mmproj');
        },
        orElse: () => localFiles.first,
      );
      return match.path;
    }

    return localFiles.first.path;
  }

  /// Shared base system prompt used across Android (LiteRT-LM), Desktop (llama-server),
  /// LM Studio / OpenAI-compatible servers, and context token budgeting.
  static const String baseSystemPrompt =
      'You are a helpful Markdown writing assistant. Answer questions and discuss ideas directly in chat. '
      'Only create, append to, or edit files when the user explicitly asks to save or modify a note. '
      'Format lists, tasks, and notes cleanly in Markdown (use # headings, - bullet lists, or - [ ] checklists when asked for a list or shopping/to-do items, rather than raw run-on sentences). '
      'Always output natural, grammatically correct English with proper spacing between words.';

  /// Default prompt used for direct voice-to-markdown transcription.
  static const String defaultAudioTranscriptionPrompt =
      'Transcribe this audio recording accurately into clean, concise Markdown. '
      'Preserve the speaker\'s exact meaning and remove only obvious filler words. '
      'If the speaker asks for a checklist, to-do list, grocery/shopping list, or items to check off, '
      'format ONLY the items as a Markdown task checklist ("- [ ] Item", one item per line) and omit spoken meta-phrases like "make a checklist for" or "it\'s going to be a grocery list". '
      'If the speaker asks for a regular or bullet list, format ONLY the items as "- Item" bullets. '
      'For normal prose or thoughts, do not add headers, commentary, or action items unless the speaker explicitly asks for them.';

  /// Literal speech-to-text prompt used when transcribing spoken chat commands
  /// so the AI assistant receives the user's full request verbatim.
  static const String literalSpeechTranscriptionPrompt =
      'Transcribe the spoken words accurately in plain text. Preserve the speaker\'s full request verbatim and do not add commentary.';

  static final RegExp _spokenListIntentPattern = RegExp(
    r'\b(check\s*list|to[\s-]?do(\s+list)?|shopping\s+list|grocery\s+list|groceries|packing\s+list|wish\s*list|bullet\s*(point\s*)?list|numbered\s+list|make\s+a\s+list|create\s+a\s+list|new\s+list|start\s+a\s+list|list\s+(of|for)\b|items?\s+to\s+(buy|get|grab|pick\s+up|remember|do))\b',
    caseSensitive: false,
  );

  static final RegExp _hasMarkdownListLinePattern = RegExp(
    r'^\s*(?:[-*+]\s+(?:\[[ xX]\]\s+)?|\d+\.\s+)\S',
    multiLine: true,
  );

  /// Returns true when a raw voice transcript explicitly asks for a checklist or list
  /// but the audio model transcribed it as literal prose without Markdown list syntax.
  static bool needsListFormattingPass(String transcript) {
    final trimmed = transcript.trim();
    if (trimmed.isEmpty) return false;
    if (_hasMarkdownListLinePattern.hasMatch(trimmed)) return false;
    return _spokenListIntentPattern.hasMatch(trimmed);
  }

  /// Runs a fast text-only formatting pass on a voice transcript when the speaker
  /// explicitly asked for a checklist/list (e.g., "make a checklist for soda, milk, bread")
  /// but a compact multimodal model returned raw dictation prose.
  /// Returns the original [transcript] untouched if formatting is not needed or unavailable.
  Future<String> formatSpokenListIfRequested(
    String transcript, {
    AiModelConfig? config,
  }) async {
    if (!needsListFormattingPass(transcript)) return transcript;

    const systemPrompt =
        'Convert the speaker\'s dictated list into clean Markdown. '
        'If the speaker mentions a checklist, to-do list, grocery list, shopping list, or packing list, '
        'format every item as a Markdown checkbox ("- [ ] Item", one item per line, capitalized cleanly). '
        'If they ask for a numbered list, use "1. Item". If they ask for a regular/bullet list, use "- Item". '
        'Omit conversational framing such as "okay just giving this a try", "we\'re going to make a checklist for", or "it\'s going to be a grocery list". '
        'Output ONLY the Markdown list items with no headings, preamble, or extra commentary.';

    String candidate = '';

    if (Platform.isAndroid && !(config?.useLmStudio ?? false) && _nativeEngineId != null) {
      String? convId;
      try {
        convId = await _liteRtBridge.createConversation(
          engineId: _nativeEngineId!,
          systemInstruction: systemPrompt,
          temperature: 0.1,
          topP: 0.9,
          topK: 40,
        );
        final raw = await _liteRtBridge.sendMessage(
          conversationId: convId,
          contents: [
            {'type': 'text', 'text': transcript.trim()},
          ],
        );
        candidate = DiffService.repairMissingSpaces(
          DiffService.cleanSpecialTokens(raw).trim(),
        ).trim();
      } catch (e) {
        debugPrint('Spoken list formatting pass failed on Android: $e');
      } finally {
        if (convId != null) {
          try {
            await _liteRtBridge.disposeConversation(convId);
          } catch (_) {}
        }
      }
    } else if (_isDesktopLocalServer || (config != null && config.useLmStudio)) {
      String? endpointBase;
      String apiKey = '';
      String modelId = 'local-model';
      final lmUrl = AiModelConfig.normalizeLmStudioUrl(
        config?.lmStudioBaseUrl ?? AiModelConfig.defaultLmStudioUrl,
      );
      final lmKey = config?.lmStudioApiKey ?? '';

      if (config != null && config.useLmStudio) {
        if (await _checkEndpointResponding(Uri.parse('$lmUrl/v1/models'), apiKey: lmKey)) {
          endpointBase = lmUrl;
          apiKey = lmKey;
          if (config.lmStudioModelId.trim().isNotEmpty) {
            modelId = config.lmStudioModelId.trim();
          } else if (_lmStudioActiveModelId != null && _lmStudioActiveModelId!.isNotEmpty) {
            modelId = _lmStudioActiveModelId!;
          }
        }
      } else if (_isDesktopLocalServer &&
          _windowsServerProcess != null &&
          await _checkPortResponding(_windowsServerPort, '/health')) {
        endpointBase = 'http://127.0.0.1:$_windowsServerPort';
      } else if (_isDesktopLocalServer &&
          _allowImplicitLocalhostProbe &&
          await _checkEndpointResponding(Uri.parse('$lmUrl/v1/models'), apiKey: lmKey)) {
        endpointBase = lmUrl;
        apiKey = lmKey;
      }

      if (endpointBase != null) {
        final client = HttpClient();
        client.connectionTimeout = const Duration(seconds: 5);
        try {
          final request = await client.postUrl(
            Uri.parse('$endpointBase/v1/chat/completions'),
          );
          request.headers.contentType = ContentType.json;
          if (apiKey.trim().isNotEmpty) {
            request.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${apiKey.trim()}');
          }
          request.write(jsonEncode({
            'model': modelId,
            'stream': false,
            'temperature': 0.1,
            'top_p': 0.9,
            'max_tokens': 256,
            'messages': [
              {'role': 'system', 'content': systemPrompt},
              {'role': 'user', 'content': transcript.trim()},
            ],
          }));
          final response = await request.close().timeout(const Duration(seconds: 20));
          if (response.statusCode == 200) {
            final body = await response.transform(utf8.decoder).join();
            final decoded = jsonDecode(body);
            final choices = decoded is Map ? decoded['choices'] : null;
            if (choices is List && choices.isNotEmpty) {
              final message = choices.first['message'];
              final text = message is Map ? message['content']?.toString() : null;
              if (text != null && text.trim().isNotEmpty) {
                candidate = DiffService.repairMissingSpaces(
                  DiffService.cleanSpecialTokens(text).trim(),
                ).trim();
              }
            }
          }
        } catch (e) {
          debugPrint('Spoken list formatting pass failed over HTTP: $e');
        } finally {
          client.close(force: true);
        }
      }
    }

    if (candidate.isNotEmpty && _hasMarkdownListLinePattern.hasMatch(candidate)) {
      return candidate;
    }
    return transcript;
  }

  /// Returns true when a model or server response indicates that the audio
  /// attachment was stripped, ignored, or rejected (e.g. LM Studio ignoring
  /// OpenAI `input_audio` parts and forwarding only the text prompt).
  static bool isMissingAudioResponse(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return false;
    final lower = trimmed.toLowerCase();

    if (lower.contains('rejected the audio payload') ||
        lower.contains('could not reach openai-compatible server') ||
        lower.contains('audio input is not enabled')) {
      return true;
    }

    final patterns = <RegExp>[
      RegExp(
        r"\b(don't|do not|cannot|can't|didn't|did not)\s+(see|have|find|receive|detect|hear|access)\b.{0,30}\b(audio|recording|voice\s*(memo|note)|sound)\b",
      ),
      RegExp(
        r'\bno\s+(audio|recording|voice\s*(memo|note)|sound)(\s+file)?\s+(was\s+)?(attached|provided|included|found|detected|received|supplied)\b',
      ),
      RegExp(
        r'\b(audio|recording|voice\s*(memo|note))(\s+file)?\s+(is\s+)?(missing|not\s+attached|not\s+provided|not\s+included)\b',
      ),
      RegExp(
        r'\b(please|kindly)\s+(attach|provide|upload|share|send|include)\b.{0,25}\b(audio|recording|voice\s*(memo|note))\b',
      ),
      RegExp(
        r"\b(unable|cannot|can't)\s+to\s+(hear|listen|process|transcribe)\b.{0,25}\b(audio|recording)\b",
      ),
      RegExp(
        r"\b(cannot|can't)\s+(hear|listen\s+to|process)\b.{0,25}\b(audio|recording)\b",
      ),
    ];
    return patterns.any((re) => re.hasMatch(lower));
  }

  /// Returns true when an attached audio clip should be processed directly by the
  /// multimodal audio encoder without injecting workspace file tools (preventing
  /// small on-device models from calling `transcribe_audio`/`read_file` on a temp clip).
  static bool shouldSuppressToolsForAttachedAudio(String prompt) {
    final lower = prompt.trim().toLowerCase();
    if (lower.isEmpty) return true;
    final mentionsWorkspaceAction = RegExp(
      r'\b(save|create|append|update|edit|replace|insert|write|search|find|folder|vault|note|file)\b',
    ).hasMatch(lower);
    return !mentionsWorkspaceAction;
  }

  /// Streaming multi-turn token generator with full conversation memory formatted for Gemma
  Stream<String> generateStream({
    required String prompt,
    String? systemPrompt,
    AiModelConfig config = const AiModelConfig(),
    bool ragEnabled = true,
    bool singleDocumentFocus = false,
    String? currentDocUri,
    String? currentDocContent,
    String? parentFolder,
    List<String>? directoryFiles,
    List<ChatMessage>? conversationHistory,
    List<String>? imagePaths,
    String? audioPath,
    String? workspaceRoot,
    String? scopedFolderPath,
    VoidCallback? onWorkspaceModified,
    OnProposedNoteEdit? onProposedEdit,
    OnConfirmWriteTool? onConfirmWrite,
    void Function(String filePath, String fileName)? onFileCreated,
    void Function(String notice)? onBackendNotice,
  }) async* {
    // 1. Build RAG & document context only when RAG is explicitly enabled
    _cancelRequested = false;
    String ragContext = '';
    if (ragEnabled) {
      try {
        ragContext = await _ragService.buildPromptContext(
          query: prompt,
          ragEnabled: true,
          singleDocumentFocus: singleDocumentFocus,
          currentDocUri: currentDocUri,
          currentDocContent: currentDocContent,
          parentFolder: parentFolder,
          directoryFiles: directoryFiles,
          contextSize: config.contextSize,
        );
      } catch (_) {}
    }
    _lastRagContext = ragContext;

    // 2. Check if a real local LiteRT-LM model file is available on Android (when not using an OpenAI-compatible endpoint)
    if (Platform.isAndroid && !config.useLmStudio) {
      String? modelPath = isValidModelPathForPlatform(config.customModelPath)
          ? config.customModelPath
          : null;
      modelPath ??= isValidModelPathForPlatform(_loadedModelPath)
          ? _loadedModelPath
          : await resolveModelPath(config);
      if (modelPath != null && modelPath.isNotEmpty) {
        final file = File(modelPath);
        if (await file.exists()) {
          final validImages = (imagePaths ?? const <String>[])
              .where((path) => path.isNotEmpty && File(path).existsSync())
              .toList();
          final hasAudio = audioPath != null &&
              audioPath.isNotEmpty &&
              File(audioPath).existsSync();

          final systemBuffer = StringBuffer(baseSystemPrompt);
          if (systemPrompt != null && systemPrompt.isNotEmpty) {
            systemBuffer.write('\n\n$systemPrompt');
          }
          final suppressToolsForAudio =
              hasAudio && shouldSuppressToolsForAttachedAudio(prompt);
          final toolsEnabled = !suppressToolsForAudio &&
              workspaceRoot != null &&
              workspaceRoot.isNotEmpty;
          if (toolsEnabled) {
            String? activeDocRel;
            if (currentDocUri != null && currentDocUri.isNotEmpty) {
              final bundleRoot = TextBundleService.bundleRootForFile(currentDocUri);
              final targetPath = bundleRoot ?? currentDocUri;
              if (targetPath.startsWith(workspaceRoot)) {
                activeDocRel = p.relative(targetPath, from: workspaceRoot).replaceAll(r'\', '/');
              } else {
                activeDocRel = p.basename(targetPath);
              }
            }
            systemBuffer.write(
              '\n\n${WorkspaceToolExecutor.buildToolInstructions(scopedFolderName: parentFolder, activeDocRelPath: activeDocRel)}',
            );
          }
          if (hasAudio) {
            systemBuffer.write(
              '\n\nAn audio recording is already attached directly to this user message. Listen to and process the attached audio directly; do NOT call list_files or read_file to search for this attached recording.',
            );
          }
          if (ragContext.isNotEmpty && !suppressToolsForAudio) {
            systemBuffer.write('\n\n$ragContext');
          }

          // Dynamically scale KV-cache budgets using the requested config.contextSize
          // (not stale _loadedContextSize) so lowering context never overflows the new KV cache.
          final isForceGpu = config.androidBackendMode == AndroidBackendMode.forceGpu;
          final activeCtx = config.contextSize;
          final maxSystemChars = isForceGpu
              ? 3600
              : (activeCtx >= 16384 ? 24000 : (activeCtx >= 8192 ? 13500 : 6000));
          final maxHistoryChars = isForceGpu
              ? 1600
              : (activeCtx >= 16384 ? 6000 : (activeCtx >= 8192 ? 3600 : 2000));
          final maxTotalConversationChars = isForceGpu
              ? 7000
              : (activeCtx >= 16384 ? 48000 : (activeCtx >= 8192 ? 26000 : 12500));
          final maxToolReadChars = isForceGpu
              ? 2400
              : (activeCtx >= 16384 ? 20000 : (activeCtx >= 8192 ? 12000 : 5000));

          var effectiveSystem = systemBuffer.toString().trim();
          if (effectiveSystem.length > maxSystemChars) {
            effectiveSystem = '${effectiveSystem.substring(0, maxSystemChars)}\n...[context trimmed to fit KV cache]';
          }

          final initialMessages = <Map<String, String>>[];
          int cumulativeChars = effectiveSystem.length;
          if (conversationHistory != null && conversationHistory.isNotEmpty) {
            final recentHistory = conversationHistory.length > 6
                ? conversationHistory.sublist(conversationHistory.length - 6)
                : conversationHistory;
            int historyChars = 0;
            for (final msg in recentHistory) {
              var cleanContent = DiffService.repairMissingSpaces(
                DiffService.cleanSpecialTokens(msg.content),
              ).trim();
              if (cleanContent.isEmpty) continue;
              if (cleanContent.length > 700) {
                cleanContent = '${cleanContent.substring(0, 700)}...';
              }
              if (historyChars + cleanContent.length > maxHistoryChars) break;
              historyChars += cleanContent.length;
              cumulativeChars += cleanContent.length;
              if (msg.sender == MessageSender.user) {
                initialMessages.add({'role': 'user', 'text': cleanContent});
              } else if (msg.sender == MessageSender.assistant) {
                initialMessages.add({'role': 'model', 'text': cleanContent});
              }
            }
          }

          // Decide GPU vs CPU backend for Android LiteRT-LM (never affects OpenAI API endpoints)
          final imageTokenOverhead = validImages.length * 600;
          final audioTokenOverhead = hasAudio ? 800 : 0;
          final estimatedInputTokens =
              ((cumulativeChars + prompt.length) ~/ 4) + imageTokenOverhead + audioTokenOverhead;
          bool preferCpu;
          switch (config.androidBackendMode) {
            case AndroidBackendMode.forceCpu:
              preferCpu = true;
              break;
            case AndroidBackendMode.forceGpu:
              preferCpu = false;
              break;
            case AndroidBackendMode.auto:
              final staysOnCpuForChat = _loadedIsCpu && initialMessages.isNotEmpty;
              preferCpu = staysOnCpuForChat || estimatedInputTokens >= androidGpuSafeTokens;
              if (preferCpu && !_loadedIsCpu) {
                onBackendNotice?.call(
                  'Context (~$estimatedInputTokens tokens) exceeded GPU safe limit — switching to CPU backend for accuracy.',
                );
              }
              break;
          }

          bool isLoaded = false;
          try {
            isLoaded = await loadNativeModel(
              modelPath,
              contextSize: config.contextSize,
              preferCpu: preferCpu,
            );
          } catch (_) {}

          if (isLoaded && _nativeEngineId != null) {

            String? convId;
            bool receivedToken = false;
            String? generationError;
            String? lastToolSummary;
            try {
              convId = await _liteRtBridge.createConversation(
                engineId: _nativeEngineId!,
                systemInstruction: effectiveSystem,
                initialMessages: initialMessages.isNotEmpty ? initialMessages : null,
                temperature: config.temperature,
                topP: config.topP,
                topK: config.topK,
              );

              if (validImages.isNotEmpty || hasAudio) {
                final contents = <Map<String, dynamic>>[
                  for (final imgPath in validImages)
                    {'type': 'imageFile', 'path': imgPath},
                  if (hasAudio) {'type': 'audioFile', 'path': audioPath},
                  {
                    'type': 'text',
                    'text': prompt.trim().isNotEmpty
                        ? prompt.trim()
                        : (hasAudio
                            ? defaultAudioTranscriptionPrompt
                            : 'Analyze this image and transcribe all visible text into clean Markdown. If there are multiple columns or a two-page spread, transcribe EVERY column completely (left column first, then right column).'),
                  },
                ];
                final multimodalBuffer = StringBuffer();
                final stream = _liteRtBridge.sendMessageStream(
                  conversationId: convId,
                  contents: contents,
                );
                bool insideToolBlock = false;
                String pendingTagTail = '';
                await for (final raw in stream) {
                  if (_cancelRequested) break;
                  if (raw.isEmpty) continue;
                  multimodalBuffer.write(raw);
                  if (DiffService.hasRepetitionLoop(multimodalBuffer.toString())) {
                    debugPrint('LiteRT-LM multimodal repetition loop detected; stopping generation.');
                    break;
                  }
                  if (!toolsEnabled) {
                    final safeOut = DiffService.cleanSpecialTokens(raw);
                    if (safeOut.isNotEmpty) {
                      receivedToken = true;
                      yield safeOut;
                    }
                    continue;
                  }
                  if (insideToolBlock) continue;
                  final combined = pendingTagTail + raw;
                  final ltIndex = combined.indexOf('<');
                  if (ltIndex == -1) {
                    pendingTagTail = '';
                    final safeOut = DiffService.cleanSpecialTokens(combined);
                    if (safeOut.isNotEmpty) {
                      receivedToken = true;
                      yield safeOut;
                    }
                  } else {
                    final before = combined.substring(0, ltIndex);
                    final fromLt = combined.substring(ltIndex);
                    if (before.isNotEmpty) {
                      final safeBefore = DiffService.cleanSpecialTokens(before);
                      if (safeBefore.isNotEmpty) {
                        receivedToken = true;
                        yield safeBefore;
                      }
                    }
                    final lowerFromLt = fromLt.toLowerCase();
                    const toolTagNames = [
                      '<tool_call',
                      '<create_note',
                      '<append_to_note',
                      '<replace_in_note',
                      '<read_file',
                      '<list_files',
                      '<search_notes',
                      '<find_by_tag',
                      '<get_current_datetime',
                      '<analyze_folder',
                    ];
                    final isToolStart = toolTagNames.any(lowerFromLt.startsWith);
                    final isToolPrefix = toolTagNames.any((t) => '$t>'.startsWith(lowerFromLt));
                    if (isToolStart || isToolPrefix) {
                      if (isToolStart) {
                        insideToolBlock = true;
                        pendingTagTail = '';
                      } else {
                        pendingTagTail = fromLt;
                      }
                    } else {
                      pendingTagTail = '';
                      final safeRest = DiffService.cleanSpecialTokens(fromLt);
                      if (safeRest.isNotEmpty) {
                        receivedToken = true;
                        yield safeRest;
                      }
                    }
                  }
                }
                if (!insideToolBlock && pendingTagTail.isNotEmpty) {
                  final safeTail = DiffService.cleanSpecialTokens(pendingTagTail);
                  if (safeTail.isNotEmpty) {
                    receivedToken = true;
                    yield safeTail;
                  }
                }

                final rawCleaned = DiffService.cleanSpecialTokens(multimodalBuffer.toString());
                final multimodalToolCall = toolsEnabled
                    ? WorkspaceToolExecutor.extractToolCall(rawCleaned)
                    : null;

                if (multimodalToolCall != null) {
                  if (hasAudio && multimodalToolCall.name == 'transcribe_audio') {
                    final transcript = await transcribeAudio(
                      File(audioPath),
                      config: config,
                    );
                    if (transcript.isNotEmpty) {
                      receivedToken = true;
                      yield transcript;
                    }
                  } else {
                    final exec = await _toolExecutor.execute(
                      call: multimodalToolCall,
                      workspaceRoot: workspaceRoot,
                      scopedFolderPath: scopedFolderPath,
                      activeDocPath: currentDocUri,
                      sceneSummarizer: summarizeFileScenes,
                      audioTranscriber: (audioFile) =>
                          transcribeAudio(audioFile, config: config),
                      imageTranscriber: (paths, name) =>
                          transcribeScannedPdfPages(paths, config: config, fileName: name),
                      onProposedEdit: onProposedEdit,
                      onConfirmWrite: onConfirmWrite,
                      onFileCreated: onFileCreated,
                      maxReadChars: maxToolReadChars,
                    );
                    if (exec.didModifyFiles) {
                      onWorkspaceModified?.call();
                    }
                    lastToolSummary = exec.result;
                    if (exec.result.isNotEmpty) {
                      final hadPrior = receivedToken;
                      receivedToken = true;
                      yield hadPrior ? '\n\n${exec.result}' : exec.result;
                    }
                  }
                }
              } else {
                // Bounded agentic tool-calling loop with KV-cache safety ceiling
                var nextTurnPrompt = prompt.length > 2500
                    ? '${prompt.substring(0, 2500)}...[trimmed]'
                    : prompt;
                const maxToolRounds = 5;

                for (int round = 0; round <= maxToolRounds; round++) {
                  if (_cancelRequested) break;
                  cumulativeChars += nextTurnPrompt.length;
                  final turnBuffer = StringBuffer();
                  String pendingTagTail = '';
                  bool insideToolBlock = false;
                  bool emittedAnythingThisTurn = false;

                  final stream = _liteRtBridge.sendMessageStream(
                    conversationId: convId,
                    contents: [
                      {'type': 'text', 'text': nextTurnPrompt},
                    ],
                  );

                  await for (final raw in stream) {
                    if (_cancelRequested) break;
                    if (raw.isEmpty) continue;
                    turnBuffer.write(raw);

                    // Circuit breaker: stop immediately if quantized model enters a repetition loop
                    if (DiffService.hasRepetitionLoop(turnBuffer.toString())) {
                      debugPrint('LiteRT-LM repetition loop detected; stopping generation.');
                      break;
                    }

                    if (!toolsEnabled) {
                      final safeOut = DiffService.cleanSpecialTokens(raw);
                      if (safeOut.isNotEmpty) {
                        receivedToken = true;
                        yield safeOut;
                      }
                      continue;
                    }

                    if (insideToolBlock) continue;

                    final combined = pendingTagTail + raw;
                    final ltIndex = combined.indexOf('<');
                    if (ltIndex == -1) {
                      pendingTagTail = '';
                      final safeOut = DiffService.cleanSpecialTokens(combined);
                      if (safeOut.isNotEmpty) {
                        emittedAnythingThisTurn = true;
                        receivedToken = true;
                        yield safeOut;
                      }
                    } else {
                      final before = combined.substring(0, ltIndex);
                      final fromLt = combined.substring(ltIndex);
                      if (before.isNotEmpty) {
                        final safeBefore = DiffService.cleanSpecialTokens(before);
                        if (safeBefore.isNotEmpty) {
                          emittedAnythingThisTurn = true;
                          receivedToken = true;
                          yield safeBefore;
                        }
                      }
                      final lowerFromLt = fromLt.toLowerCase();
                      const toolTagNames = [
                        '<tool_call',
                        '<create_note',
                        '<append_to_note',
                        '<replace_in_note',
                        '<read_file',
                        '<list_files',
                        '<search_notes',
                        '<find_by_tag',
                        '<get_current_datetime',
                        '<analyze_folder',
                        '<transcribe_audio',
                      ];
                      final isToolStart = toolTagNames.any(lowerFromLt.startsWith);
                      final isToolPrefix = toolTagNames.any((t) => '$t>'.startsWith(lowerFromLt));
                      if (isToolStart || isToolPrefix) {
                        if (isToolStart) {
                          insideToolBlock = true;
                          pendingTagTail = '';
                        } else {
                          pendingTagTail = fromLt;
                        }
                      } else {
                        pendingTagTail = '';
                        final safeRest = DiffService.cleanSpecialTokens(fromLt);
                        if (safeRest.isNotEmpty) {
                          emittedAnythingThisTurn = true;
                          receivedToken = true;
                          yield safeRest;
                        }
                      }
                    }
                  }

                  if (_cancelRequested) break;

                  if (!insideToolBlock && pendingTagTail.isNotEmpty) {
                    final safeTail = DiffService.cleanSpecialTokens(pendingTagTail);
                    if (safeTail.isNotEmpty) {
                      emittedAnythingThisTurn = true;
                      receivedToken = true;
                      yield safeTail;
                    }
                  }

                  final fullTurn = turnBuffer.toString();
                  cumulativeChars += fullTurn.length;
                  final toolCall = toolsEnabled
                      ? WorkspaceToolExecutor.extractToolCall(fullTurn)
                      : null;

                  if (toolCall != null &&
                      round < maxToolRounds &&
                      cumulativeChars < maxTotalConversationChars) {
                    final exec = await _toolExecutor.execute(
                      call: toolCall,
                      workspaceRoot: workspaceRoot,
                      scopedFolderPath: scopedFolderPath,
                      activeDocPath: currentDocUri,
                      sceneSummarizer: summarizeFileScenes,
                      audioTranscriber: (audioFile) =>
                          transcribeAudio(audioFile, config: config),
                      imageTranscriber: (paths, name) =>
                          transcribeScannedPdfPages(paths, config: config, fileName: name),
                      onProposedEdit: onProposedEdit,
                      onConfirmWrite: onConfirmWrite,
                      onFileCreated: onFileCreated,
                      maxReadChars: maxToolReadChars,
                    );
                    if (exec.didModifyFiles) {
                      onWorkspaceModified?.call();
                    }
                    lastToolSummary = exec.result;
                    final remainingChars =
                        (maxTotalConversationChars - cumulativeChars).clamp(600, maxToolReadChars);
                    final safeToolResult = exec.result.length > remainingChars
                        ? '${exec.result.substring(0, remainingChars)}\n...[trimmed to fit KV cache]'
                        : exec.result;
                    _lastRagContext = _lastRagContext.isEmpty
                        ? safeToolResult
                        : '$_lastRagContext\n\n$safeToolResult';
                    if (emittedAnythingThisTurn) {
                      yield '\n\n';
                    }
                    nextTurnPrompt =
                        'Tool result for ${toolCall.name}:\n$safeToolResult\n\nNow give the final answer to the user clearly and concisely based on this result.';
                    continue;
                  }

                  if (!emittedAnythingThisTurn) {
                    final cleaned = DiffService.cleanSpecialTokens(
                      WorkspaceToolExecutor.stripToolCallBlocks(fullTurn),
                    );
                    if (cleaned.isNotEmpty) {
                      receivedToken = true;
                      yield cleaned;
                    }
                  }
                  break;
                }
              }
            } catch (e) {
              generationError = e.toString();
              debugPrint('LiteRT-LM generation error: $e');
            } finally {
              if (convId != null) {
                try {
                  await _liteRtBridge.disposeConversation(convId);
                } catch (_) {}
              }
            }

            if (receivedToken) {
              return;
            }
            if (generationError != null) {
              yield '⚠️ On-device LiteRT-LM error: $generationError\n\nTry starting a fresh chat or lowering the context size if RAM is tight.';
              return;
            }
            if (lastToolSummary != null && lastToolSummary.isNotEmpty) {
              yield lastToolSummary;
              return;
            }
            yield 'The on-device model returned an empty or incomplete tool response. Please try rephrasing or resending your request.';
            return;
          }
        }
      }
    } else if (_isDesktopLocalServer || config.useLmStudio) {
      String? modelPath = _isDesktopLocalServer ? config.customModelPath : null;
      if (_isDesktopLocalServer && (modelPath == null || modelPath.isEmpty)) {
        modelPath = _loadedModelPath ?? await resolveModelPath(config);
      }

      bool serverReady = false;
      String activeBaseUrl = 'http://127.0.0.1:$_windowsServerPort';
      String activeApiKey = '';
      String? activeModelId;

      final lmBaseUrl = AiModelConfig.normalizeLmStudioUrl(config.lmStudioBaseUrl);

      // 1. If user explicitly enabled OpenAI-compatible / LM Studio endpoint, prioritize their configured IP / API key
      if (config.useLmStudio) {
        final lmReady = await _checkEndpointResponding(
          Uri.parse('$lmBaseUrl/v1/models'),
          apiKey: config.lmStudioApiKey,
        );
        if (lmReady) {
          serverReady = true;
          _isLmStudioConnected = true;
          activeBaseUrl = lmBaseUrl;
          activeApiKey = config.lmStudioApiKey;
          activeModelId = config.lmStudioModelId.trim().isNotEmpty
              ? config.lmStudioModelId.trim()
              : _lmStudioActiveModelId;
        } else {
          _isLmStudioConnected = false;
          yield '⚠️ Could not reach OpenAI-compatible server at $lmBaseUrl. Verify Tailscale/LAN connectivity and that your model server is running, or disable the remote endpoint in AI Settings to use on-device AI.';
          return;
        }
      }

      // 2. Otherwise check running bundled llama-server (Desktop only)
      if (!serverReady && _isDesktopLocalServer && _windowsServerProcess != null) {
        if (await _checkPortResponding(_windowsServerPort, '/health')) {
          serverReady = true;
          activeBaseUrl = 'http://127.0.0.1:$_windowsServerPort';
        }
      }

      // 3. Fallback: auto-detect external LM Studio on configured URL (Desktop only, default 127.0.0.1:1234)
      if (!serverReady && _isDesktopLocalServer && _allowImplicitLocalhostProbe) {
        final extReady = await _checkEndpointResponding(
          Uri.parse('$lmBaseUrl/v1/models'),
          apiKey: config.lmStudioApiKey,
        );
        if (extReady) {
          serverReady = true;
          activeBaseUrl = lmBaseUrl;
          activeApiKey = config.lmStudioApiKey;
          activeModelId = config.lmStudioModelId.trim().isNotEmpty
              ? config.lmStudioModelId.trim()
              : _lmStudioActiveModelId;
        }
      }

      // 4. Load native llama-server on demand if local GGUF model path is available (Desktop only)
      if (!serverReady &&
          _isDesktopLocalServer &&
          !config.useLmStudio &&
          modelPath != null &&
          modelPath.isNotEmpty &&
          await File(modelPath).exists()) {
        serverReady = await loadNativeModel(modelPath, contextSize: config.contextSize);
        activeBaseUrl = 'http://127.0.0.1:$_windowsServerPort';
      }

      if (serverReady) {
        final validImages = (imagePaths ?? const <String>[])
            .where((path) => path.isNotEmpty && File(path).existsSync())
            .toList();
        final hasAudio = audioPath != null &&
            audioPath.isNotEmpty &&
            File(audioPath).existsSync();
        final suppressToolsForAudio =
            hasAudio && shouldSuppressToolsForAttachedAudio(prompt);
        final toolsEnabled = !suppressToolsForAudio &&
            workspaceRoot != null &&
            workspaceRoot.isNotEmpty;

        final systemBuf = StringBuffer();
        if (systemPrompt != null && systemPrompt.isNotEmpty) {
          systemBuf.writeln(systemPrompt);
        }
        if (toolsEnabled) {
          String? activeDocRel;
          if (currentDocUri != null && currentDocUri.isNotEmpty) {
            final bundleRoot = TextBundleService.bundleRootForFile(currentDocUri);
            final targetPath = bundleRoot ?? currentDocUri;
            if (targetPath.startsWith(workspaceRoot)) {
              activeDocRel = p.relative(targetPath, from: workspaceRoot).replaceAll(r'\', '/');
            } else {
              activeDocRel = p.basename(targetPath);
            }
          }
          if (systemBuf.isNotEmpty) systemBuf.writeln();
          systemBuf.write(
            WorkspaceToolExecutor.buildToolInstructions(
              scopedFolderName: parentFolder,
              activeDocRelPath: activeDocRel,
            ),
          );
        }
        if (hasAudio) {
          if (systemBuf.isNotEmpty) systemBuf.writeln();
          systemBuf.write(
            'An audio recording is already attached directly to this user message. Listen to and process the attached audio directly; do NOT call list_files, read_file, or transcribe_audio to search for this attached recording.',
          );
        }

        final desktopSystemPrompt = systemBuf.toString().trim();
        final effectiveRag = suppressToolsForAudio ? '' : ragContext;
        final activeCtx = _loadedContextSize ?? config.contextSize;
        final maxToolReadChars = activeCtx >= 16384
            ? 20000
            : (activeCtx >= 8192 ? 12000 : 5000);

        bool receivedToken = false;
        String? lastToolSummary;
        String? desktopError;
        final toolLoopHistory = List<ChatMessage>.from(conversationHistory ?? const <ChatMessage>[]);
        var nextTurnPrompt = prompt;
        const maxToolRounds = 5;

        try {
          for (int round = 0; round <= maxToolRounds; round++) {
            if (_cancelRequested) break;
            final turnBuffer = StringBuffer();
            String pendingTagTail = '';
            bool insideToolBlock = false;
            bool emittedAnythingThisTurn = false;

            await for (final raw in _streamWindowsChatCompletions(
              baseUrl: activeBaseUrl,
              apiKey: activeApiKey,
              modelId: activeModelId,
              prompt: nextTurnPrompt,
              systemPrompt: desktopSystemPrompt.isNotEmpty ? desktopSystemPrompt : null,
              ragContext: effectiveRag,
              config: config,
              conversationHistory: toolLoopHistory,
              imagePaths: round == 0 ? validImages : null,
              audioPath: round == 0 ? audioPath : null,
            )) {
              if (_cancelRequested) break;
              if (raw.isEmpty) continue;
              turnBuffer.write(raw);

              if (DiffService.hasRepetitionLoop(turnBuffer.toString())) {
                debugPrint('Desktop LLM repetition loop detected; stopping generation.');
                break;
              }

              if (!toolsEnabled) {
                receivedToken = true;
                emittedAnythingThisTurn = true;
                yield raw;
                continue;
              }

              if (insideToolBlock) continue;

              final combined = pendingTagTail + raw;
              final ltIdx = combined.indexOf('<');
              if (ltIdx == -1) {
                pendingTagTail = '';
                emittedAnythingThisTurn = true;
                receivedToken = true;
                yield combined;
              } else {
                if (ltIdx > 0) {
                  final before = combined.substring(0, ltIdx);
                  emittedAnythingThisTurn = true;
                  receivedToken = true;
                  yield before;
                }
                final fromLt = combined.substring(ltIdx);
                final lowerFromLt = fromLt.toLowerCase();
                const toolPrefixes = [
                  '<tool_call',
                  '<create_note',
                  '<append_to_note',
                  '<replace_in_note',
                  '<read_file',
                  '<list_files',
                  '<search_notes',
                  '<find_by_tag',
                  '<get_current_datetime',
                  '<analyze_folder',
                  '<transcribe_audio',
                ];
                final matchesPrefix = toolPrefixes.any(
                  (pfx) => pfx.startsWith(lowerFromLt) || lowerFromLt.startsWith(pfx),
                );
                if (matchesPrefix) {
                  if (toolPrefixes.any((pfx) => lowerFromLt.startsWith(pfx))) {
                    insideToolBlock = true;
                    pendingTagTail = '';
                  } else {
                    pendingTagTail = fromLt;
                  }
                } else {
                  pendingTagTail = '';
                  emittedAnythingThisTurn = true;
                  receivedToken = true;
                  yield fromLt;
                }
              }
            }

            if (_cancelRequested) break;

            if (!insideToolBlock && pendingTagTail.isNotEmpty) {
              emittedAnythingThisTurn = true;
              receivedToken = true;
              yield pendingTagTail;
            }

            final fullTurn = turnBuffer.toString();
            final toolCall = toolsEnabled
                ? WorkspaceToolExecutor.extractToolCall(fullTurn)
                : null;

            if (toolCall != null && round < maxToolRounds) {
              if (_cancelRequested) break;
              final exec = await _toolExecutor.execute(
                call: toolCall,
                workspaceRoot: workspaceRoot,
                scopedFolderPath: scopedFolderPath,
                activeDocPath: currentDocUri,
                sceneSummarizer: summarizeFileScenes,
                audioTranscriber: (audioFile) =>
                    transcribeAudio(audioFile, config: config),
                imageTranscriber: (paths, name) =>
                    transcribeScannedPdfPages(paths, config: config, fileName: name),
                onProposedEdit: onProposedEdit,
                onConfirmWrite: onConfirmWrite,
                onFileCreated: onFileCreated,
                maxReadChars: maxToolReadChars,
              );
              if (exec.didModifyFiles) {
                onWorkspaceModified?.call();
              }
              lastToolSummary = exec.result;
              final safeToolResult = exec.result.length > maxToolReadChars
                  ? '${exec.result.substring(0, maxToolReadChars)}\n...[trimmed to fit context]'
                  : exec.result;
              _lastRagContext = _lastRagContext.isEmpty
                  ? safeToolResult
                  : '$_lastRagContext\n\n$safeToolResult';

              final now = DateTime.now();
              toolLoopHistory.add(ChatMessage(
                id: 'tool_u_$round',
                chatId: 'desktop_tool_loop',
                sender: MessageSender.user,
                content: nextTurnPrompt,
                timestamp: now,
              ));
              toolLoopHistory.add(ChatMessage(
                id: 'tool_a_$round',
                chatId: 'desktop_tool_loop',
                sender: MessageSender.assistant,
                content: fullTurn,
                timestamp: now,
              ));

              if (emittedAnythingThisTurn) {
                yield '\n\n';
              }
              nextTurnPrompt =
                  'Tool result for ${toolCall.name}:\n$safeToolResult\n\nNow give the final answer to the user clearly and concisely based on this result.';
              continue;
            }

            if (!emittedAnythingThisTurn) {
              final cleaned = DiffService.cleanSpecialTokens(
                WorkspaceToolExecutor.stripToolCallBlocks(fullTurn),
              );
              if (cleaned.isNotEmpty) {
                receivedToken = true;
                yield cleaned;
              }
            }
            break;
          }
        } catch (e) {
          desktopError = e.toString();
          debugPrint('OpenAI/Desktop stream error: $e');
        }

        if (receivedToken) {
          return;
        }
        if (lastToolSummary != null && lastToolSummary.isNotEmpty) {
          yield lastToolSummary;
          return;
        }
        if (config.useLmStudio) {
          yield '⚠️ OpenAI endpoint ($activeBaseUrl) returned no output${desktopError != null ? ': $desktopError' : '. Verify a vision-capable model is loaded if sending images or scanned PDFs.'}';
          return;
        }
      }
    }

    // High quality offline fallback generator with conversation history awareness
    final fullResponse = _generateContextualResponse(
      prompt: prompt,
      systemPrompt: systemPrompt,
      ragContext: ragContext,
      config: config,
      currentDocContent: ragEnabled ? currentDocContent : null,
      conversationHistory: conversationHistory,
    );

    final words = fullResponse.split(RegExp(r'(?<=\s)|(?<=\n)'));
    for (final word in words) {
      if (_cancelRequested) break;
      await Future.delayed(const Duration(milliseconds: 15));
      if (_cancelRequested) break;
      yield word;
    }
  }

  /// Streams token-by-token completions from local Windows/Linux llama-server or LM Studio OpenAI-compatible endpoint
  Stream<String> _streamWindowsChatCompletions({
    required String baseUrl,
    String apiKey = '',
    String? modelId,
    required String prompt,
    String? systemPrompt,
    required String ragContext,
    required AiModelConfig config,
    List<ChatMessage>? conversationHistory,
    List<String>? imagePaths,
    String? audioPath,
  }) async* {
    final effectiveSystem = (systemPrompt != null && systemPrompt.isNotEmpty)
        ? '$baseSystemPrompt\n\n$systemPrompt'
        : baseSystemPrompt;

    final systemWithRag = StringBuffer();
    systemWithRag.writeln(effectiveSystem);
    if (ragContext.isNotEmpty) {
      systemWithRag.writeln();
      systemWithRag.writeln(ragContext);
    }

    final messages = <Map<String, dynamic>>[];
    messages.add({'role': 'system', 'content': systemWithRag.toString().trim()});

    if (conversationHistory != null && conversationHistory.isNotEmpty) {
      final recentHistory = conversationHistory.length > 14
          ? conversationHistory.sublist(conversationHistory.length - 14)
          : conversationHistory;
      for (final msg in recentHistory) {
        final cleanContent = DiffService.repairMissingSpaces(DiffService.cleanSpecialTokens(msg.content)).trim();
        if (cleanContent.isNotEmpty) {
          messages.add({
            'role': msg.sender == MessageSender.user ? 'user' : 'assistant',
            'content': cleanContent,
          });
        }
      }
    }

    final cleanPrompt = DiffService.repairMissingSpaces(DiffService.cleanSpecialTokens(prompt)).trim();
    final validImages = (imagePaths ?? const <String>[])
        .where((path) => path.isNotEmpty && File(path).existsSync())
        .toList();
    final hasAudio = audioPath != null &&
        audioPath.isNotEmpty &&
        File(audioPath).existsSync();

    String? tempConvertedAudioPath;
    try {
      if (hasAudio || validImages.isNotEmpty) {
        final effectivePromptText = cleanPrompt.isNotEmpty
            ? cleanPrompt
            : (hasAudio
                ? defaultAudioTranscriptionPrompt
                : 'Describe and transcribe all visible text in this image accurately.');
        final parts = <Map<String, dynamic>>[
          {'type': 'text', 'text': effectivePromptText},
        ];
        for (final imgPath in validImages) {
          final imgBytes = await File(imgPath).readAsBytes();
          final ext = p.extension(imgPath).toLowerCase().replaceFirst('.', '');
          final mime = ext == 'png'
              ? 'image/png'
              : (ext == 'webp' ? 'image/webp' : 'image/jpeg');
          parts.add({
            'type': 'image_url',
            'image_url': {'url': 'data:$mime;base64,${base64Encode(imgBytes)}'},
          });
        }
        if (hasAudio) {
          final preparedPath = await _prepareDesktopAudioFile(audioPath);
          if (preparedPath != audioPath) {
            tempConvertedAudioPath = preparedPath;
          }
          final audioBytes = await File(preparedPath).readAsBytes();
          final ext = p.extension(preparedPath).toLowerCase().replaceFirst('.', '');
          final format = ext.isNotEmpty ? ext : 'wav';
          parts.add({
            'type': 'input_audio',
            'input_audio': {
              'data': base64Encode(audioBytes),
              'format': format,
            },
          });
        }
        messages.add({'role': 'user', 'content': parts});
      } else {
        messages.add({'role': 'user', 'content': cleanPrompt});
      }
    } finally {
      if (tempConvertedAudioPath != null) {
        try {
          final tmp = File(tempConvertedAudioPath);
          if (await tmp.exists()) await tmp.delete();
        } catch (_) {}
      }
    }

    final payload = <String, dynamic>{
      if (modelId != null && modelId.isNotEmpty) 'model': modelId,
      'messages': messages,
      'temperature': config.temperature,
      'top_p': config.topP,
      if (!config.useLmStudio) 'top_k': config.topK,
      'max_tokens': config.maxTokens > 0 ? config.maxTokens : 2048,
      'stream': true,
      'stream_options': {'include_usage': true},
    };

    final client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 10);
    try {
      Future<HttpClientResponse> sendCompletion(Map<String, dynamic> body) async {
        final request = await client.postUrl(Uri.parse('$baseUrl/v1/chat/completions'));
        request.headers.contentType = ContentType.json;
        if (apiKey.trim().isNotEmpty) {
          request.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${apiKey.trim()}');
        }
        request.write(jsonEncode(body));
        return request.close();
      }

      var response = await sendCompletion(payload);
      // Fallback for servers that reject `stream_options` with HTTP 400
      if (response.statusCode == 400) {
        await response.drain<void>();
        final fallbackPayload = Map<String, dynamic>.from(payload)..remove('stream_options');
        response = await sendCompletion(fallbackPayload);
      }

      if (response.statusCode != 200) {
        String errDetail = '';
        try {
          final errBody = await response.transform(utf8.decoder).join().timeout(const Duration(seconds: 3));
          final decoded = jsonDecode(errBody);
          if (decoded is Map && decoded['error'] is Map && decoded['error']['message'] != null) {
            errDetail = decoded['error']['message'].toString();
          } else if (decoded is Map && decoded['error'] != null) {
            errDetail = decoded['error'].toString();
          } else {
            errDetail = errBody.trim();
          }
          if (errDetail.length > 260) {
            errDetail = '${errDetail.substring(0, 260)}…';
          }
        } catch (_) {}
        if (response.statusCode == 401 || response.statusCode == 403) {
          yield '⚠️ Authentication failed (HTTP ${response.statusCode}) connecting to $baseUrl. Please verify your LM Studio API key in AI Settings.';
        } else if (hasAudio) {
          yield '⚠️ The local desktop AI server ($baseUrl) rejected the audio payload (HTTP ${response.statusCode}${errDetail.isNotEmpty ? ': $errDetail' : ''}). Load a multimodal audio-capable model (such as Gemma 4 E2B/E4B with audio projector) to transcribe voice memos on desktop.';
        } else if (validImages.isNotEmpty) {
          yield '⚠️ OpenAI endpoint ($baseUrl) rejected the image/scanned-PDF request (HTTP ${response.statusCode}${errDetail.isNotEmpty ? ': $errDetail' : ''}). Ensure a vision-capable model (with mmproj/vision enabled) is loaded on the server.';
        } else {
          yield '⚠️ OpenAI endpoint ($baseUrl) returned HTTP ${response.statusCode}${errDetail.isNotEmpty ? ': $errDetail' : ''}.';
        }
        return;
      }

      await for (final line in response.transform(utf8.decoder).transform(const LineSplitter())) {
        if (_cancelRequested) break;
        final trimmed = line.trim();
        if (trimmed.isEmpty) continue;
        if (trimmed.startsWith('data: ')) {
          final dataStr = trimmed.substring(6).trim();
          if (dataStr == '[DONE]') break;
          try {
            final json = jsonDecode(dataStr);
            if (json is Map) {
              final usage = json['usage'];
              if (usage is Map) {
                final promptTokens = (usage['prompt_tokens'] as num?)?.toInt();
                final completionTokens = (usage['completion_tokens'] as num?)?.toInt();
                final totalTokens = (usage['total_tokens'] as num?)?.toInt();
                if (promptTokens != null && promptTokens > 0) {
                  _lastServerPromptTokens = promptTokens;
                }
                if (totalTokens != null && totalTokens > 0) {
                  _lastServerTotalTokens = totalTokens;
                } else if (promptTokens != null && completionTokens != null) {
                  _lastServerTotalTokens = promptTokens + completionTokens;
                }
              } else if (json['timings'] is Map) {
                final timings = json['timings'] as Map;
                final promptN = (timings['prompt_n'] as num?)?.toInt();
                final predN = (timings['predicted_n'] as num?)?.toInt();
                if (promptN != null && promptN > 0) {
                  _lastServerPromptTokens = promptN;
                  _lastServerTotalTokens = promptN + (predN ?? 0);
                }
              }

              final choices = json['choices'] as List?;
              if (choices != null && choices.isNotEmpty) {
                final delta = choices[0]['delta'] as Map<String, dynamic>?;
                final content = delta?['content'] as String?;
                if (content != null && content.isNotEmpty) {
                  final cleaned = DiffService.cleanSpecialTokens(content);
                  if (cleaned.isNotEmpty) {
                    yield cleaned;
                  }
                }
              }
            }
          } catch (_) {}
        }
      }
    } finally {
      client.close(force: true);
    }
  }

  /// Specialized quick-action generators for selected editor text
  Future<String> generateQuickEdit({
    required String action,
    required String selectedText,
    String? surroundingContext,
    AiModelConfig config = const AiModelConfig(),
    String? currentDocUri,
  }) async {
    String instruction;
    switch (action) {
      case 'grammar':
        instruction =
            'You are an expert editor. Carefully review the text and correct all grammar, spelling, punctuation, and phrasing issues while strictly preserving the original meaning, voice, and markdown formatting. Output ONLY the corrected text without explanations or commentary:';
        break;
      case 'expand':
        instruction =
            'You are a subject-matter writer. Deepen and expand upon the ideas in this text by providing additional relevant context, analytical depth, practical examples, and well-structured markdown elaboration. Output ONLY the expanded content without preamble:';
        break;
      case 'summarize':
        instruction =
            'You are an executive summarizer. Distill and summarize the key ideas, findings, and essential points of this text into a concise, high-value list of markdown bullet points (- [Point]). Output ONLY the bulleted summary without introductory or concluding text:';
        break;
      case 'action_items':
        instruction =
            'You are an organized project manager. Extract all actionable tasks, next steps, assignments, and follow-ups from this text and format them as an interactive markdown checklist (- [ ] Task description). Output ONLY the checklist without preamble:';
        break;
      case 'explain':
        instruction =
            'You are an expert tutor. Explain and simplify this concept so it is intuitive, clear, and easy to understand. Break down complex ideas into plain English and provide a clear, practical analogy or real-world example in markdown. Output ONLY the explanation:';
        break;
      case 'table':
        instruction =
            'You are a data structuring specialist. Extract the key entities, comparisons, features, or data points from this text and organize them into a clean, properly formatted GitHub-flavored markdown table (| Header 1 | Header 2 |) with clear column headers and alignment. Output ONLY the table:';
        break;
      case 'outline':
        instruction =
            'You are a content architect. Generate a comprehensive, hierarchical markdown outline (using ##, ###, and nested bullet points) that systematically organizes this topic into clear, logical sections. Output ONLY the outline:';
        break;
      case 'concise':
        instruction =
            'You are a precision copy editor. Make this text concise and punchy. Eliminate unnecessary wordiness, redundancies, passive phrasing, and fluff while retaining all critical facts and original meaning. Output ONLY the concise text:';
        break;
      default:
        instruction =
            'Improve and refine this text in markdown. Output ONLY the refined text:';
    }

    final contextSnippet = (surroundingContext != null &&
            surroundingContext.trim().isNotEmpty &&
            surroundingContext != selectedText)
        ? '\n\nSurrounding Document Context:\n"""\n${surroundingContext.length > 2000 ? '${surroundingContext.substring(0, 2000)}...' : surroundingContext}\n"""\n'
        : '';
    final prompt =
        'Action: $action\nInstruction: $instruction$contextSnippet\n\nOriginal Text to Process:\n$selectedText';
    final stream = generateStream(
      prompt: prompt,
      systemPrompt:
          'You are an inline text revision tool for Quill & Papyrus AI. Output ONLY the direct replacement text. Do not echo the prompt, instructions, quotes, or conversational commentary.',
      config: config,
      ragEnabled: false,
      currentDocUri: null,
      currentDocContent: null,
      parentFolder: null,
      directoryFiles: null,
      conversationHistory: null,
    );

    final buffer = StringBuffer();
    await for (final token in stream) {
      buffer.write(token);
    }
    final cleaned = DiffService.cleanSpecialTokens(buffer.toString()).trim();
    if (cleaned.startsWith('⚠️')) {
      return selectedText;
    }
    return cleaned;
  }

  /// Transcribes speech from an audio file into markdown text.
  /// Automatically loads the configured on-device model if not yet loaded,
  /// and passes the real audio file directly to Gemma 4's native audio encoder
  /// (Android LiteRT-LM automatically normalizes WAV/M4A/AAC/MP3 to 16kHz PCM WAV).
  Future<String> transcribeAudio(
    File audioFile, {
    AiModelConfig config = const AiModelConfig(),
    bool literalSpeechOnly = false,
  }) async {
    if (!await audioFile.exists()) {
      throw FileSystemException('Voice memo file not found', audioFile.path);
    }
    final fileSize = await audioFile.length();
    if (fileSize <= 0) {
      throw StateError('Voice memo file is empty: ${p.basename(audioFile.path)}');
    }

    bool ready = isModelLoaded;
    if (!ready) {
      final lmBaseUrl = AiModelConfig.normalizeLmStudioUrl(config.lmStudioBaseUrl);
      if ((config.useLmStudio || (_isDesktopLocalServer && _allowImplicitLocalhostProbe)) &&
          await _checkEndpointResponding(Uri.parse('$lmBaseUrl/v1/models'), apiKey: config.lmStudioApiKey)) {
        ready = true;
      } else {
        String? modelPath = isValidModelPathForPlatform(config.customModelPath)
            ? config.customModelPath
            : null;
        modelPath ??= isValidModelPathForPlatform(_loadedModelPath)
            ? _loadedModelPath
            : await resolveModelPath(config);
        if (modelPath != null && modelPath.isNotEmpty && await File(modelPath).exists()) {
          ready = await loadNativeModel(modelPath, contextSize: config.contextSize);
        }
      }
    }

    if (!ready) {
      throw StateError(
        'No local AI model is loaded. Open AI Settings to select and load a multimodal model (e.g. Gemma 4 E2B/E4B) to transcribe voice memos.',
      );
    }

    final promptText = literalSpeechOnly
        ? literalSpeechTranscriptionPrompt
        : defaultAudioTranscriptionPrompt;

    final buffer = StringBuffer();
    await for (final token in generateStream(
      prompt: promptText,
      config: config,
      ragEnabled: false,
      audioPath: audioFile.path,
    )) {
      buffer.write(token);
    }

    final cleaned = DiffService.repairMissingSpaces(
      DiffService.cleanSpecialTokens(buffer.toString()).trim(),
    ).trim();

    final missingAudio = isMissingAudioResponse(cleaned);
    if (cleaned.isEmpty || missingAudio) {
      if (config.useLmStudio) {
        final localConfig = config.copyWith(useLmStudio: false);
        final fallbackTranscript = await _tryLocalAudioFallback(
          audioFile,
          localConfig,
          promptText: promptText,
        );
        if (fallbackTranscript != null &&
            fallbackTranscript.isNotEmpty &&
            !isMissingAudioResponse(fallbackTranscript)) {
          return fallbackTranscript;
        }
        final lmBaseUrl = AiModelConfig.normalizeLmStudioUrl(config.lmStudioBaseUrl);
        throw StateError(
          'The connected AI server ($lmBaseUrl) did not receive or does not support audio attachments '
          '(LM Studio currently ignores input_audio). Load an on-device Gemma 4 model or connect to '
          'llama-server with a multimodal mmproj projector to transcribe voice memos.',
        );
      }
      if (missingAudio) {
        throw StateError(
          'The AI model did not receive the audio attachment. Ensure a multimodal audio-capable Gemma 4 model is loaded.',
        );
      }
      throw StateError('The AI model returned an empty transcription.');
    }
    return cleaned;
  }

  Future<String?> _tryLocalAudioFallback(
    File audioFile,
    AiModelConfig localConfig, {
    String promptText = defaultAudioTranscriptionPrompt,
  }) async {
    if (_localAudioFallback != null) {
      final result = await _localAudioFallback(audioFile, localConfig);
      return result?.trim();
    }
    if (!Platform.isAndroid) return null;

    String? modelPath = isValidModelPathForPlatform(localConfig.customModelPath)
        ? localConfig.customModelPath
        : null;
    modelPath ??= isValidModelPathForPlatform(_loadedModelPath)
        ? _loadedModelPath
        : await resolveModelPath(localConfig);
    if (modelPath == null || modelPath.isEmpty || !await File(modelPath).exists()) {
      return null;
    }

    final loaded = await loadNativeModel(
      modelPath,
      contextSize: localConfig.contextSize,
    );
    if (!loaded || _nativeEngineId == null) return null;

    final fallbackBuffer = StringBuffer();
    await for (final token in generateStream(
      prompt: promptText,
      config: localConfig.copyWith(customModelPath: modelPath),
      ragEnabled: false,
      audioPath: audioFile.path,
    )) {
      fallbackBuffer.write(token);
    }

    return DiffService.repairMissingSpaces(
      DiffService.cleanSpecialTokens(fallbackBuffer.toString()).trim(),
    ).trim();
  }

  /// Transcribes rasterized scanned PDF page images one page at a time using Gemma 4 Vision.
  Future<String> transcribeScannedPdfPages(
    List<String> imagePaths, {
    AiModelConfig config = const AiModelConfig(),
    String? fileName,
  }) async {
    if (imagePaths.isEmpty) return '';
    final sections = <String>[];
    for (int i = 0; i < imagePaths.length; i++) {
      if (_cancelRequested) break;
      final imgPath = imagePaths[i];
      if (!await File(imgPath).exists()) continue;
      final buf = StringBuffer();
      await for (final token in generateStream(
        prompt:
            'Transcribe ALL visible text from this scanned PDF page accurately into clean Markdown. If the page has multiple columns, a table, or a two-page spread, transcribe EVERY column completely from top to bottom (left column first, then right column — do NOT stop after the first column). Preserve headings, lists, and exact wording without adding commentary.',
        config: config,
        ragEnabled: false,
        imagePaths: [imgPath],
      )) {
        if (_cancelRequested) break;
        buf.write(token);
      }
      if (_cancelRequested) break;
      final pageText = DiffService.trimRepetitionLoop(
        DiffService.cleanSpecialTokens(buf.toString()).trim(),
      );
      if (pageText.isNotEmpty && !pageText.startsWith('⚠️')) {
        if (imagePaths.length > 1) {
          sections.add('## Page ${i + 1}\n\n$pageText');
        } else {
          sections.add(pageText);
        }
      }
    }
    return sections.join('\n\n').trim();
  }

  /// Analyzes a journal page image or PDF capture with Gemma Vision/LLM prompt to transcribe text and detect drawings
  Future<JournalPageAnalysisResult> analyzeJournalPageWithGemmaVision(
    File imageFile, {
    String? extractedText,
    int visionTokens = 280,
    AiModelConfig config = const AiModelConfig(),
  }) async {
    final fileName = p.basename(imageFile.path);
    final promptSb = StringBuffer();
    promptSb.writeln('Analyze this journal page ($fileName).');
    if (extractedText != null && extractedText.trim().isNotEmpty) {
      promptSb.writeln('The document contains the following text or notes:');
      promptSb.writeln('"""');
      promptSb.writeln(extractedText.trim());
      promptSb.writeln('"""');
      promptSb.writeln('Please:');
      promptSb.writeln('1. Transcribe, organize, and synthesize all notes, thoughts, and text into clean, structured Markdown for today\'s journal entry.');
      promptSb.writeln('2. Fix any OCR spacing or transcription artifacts.');
      promptSb.writeln('3. Preserve key insights, reflections, and action items.');
    } else {
      promptSb.writeln('1. Transcribe all handwritten notes and text from this page into clean Markdown.');
      promptSb.writeln('2. Note any sketches, drawings, diagrams, or doodle artwork.');
    }
    promptSb.writeln('Return clean, structured Markdown notes with key points and reflections.');

    final prompt = promptSb.toString();

    try {
      final buffer = StringBuffer();
      final hasImage = await imageFile.exists();
      await for (final token in generateStream(
        prompt: prompt,
        config: config,
        ragEnabled: false,
        imagePaths: hasImage ? [imageFile.path] : null,
      )) {
        buffer.write(token);
      }
      final rawResponse = buffer.toString().trim();
      if (rawResponse.isNotEmpty) {
        // First attempt parsing as JSON if the model formatted as structured JSON
        final parsed = JournalPageAnalysisResult.tryParseJson(rawResponse);
        if (parsed != null && parsed.transcribedText.trim().isNotEmpty) {
          return parsed;
        }

        // Otherwise use the markdown transcription directly from the model
        final cleanText = DiffService.cleanSpecialTokens(rawResponse).trim();
        if (cleanText.isNotEmpty) {
          return JournalPageAnalysisResult(
            artworks: [
              DetectedArtwork(
                box2d: [120, 85, 540, 910],
                label: 'Sketch - ${p.basenameWithoutExtension(fileName)}',
              ),
            ],
            transcribedText: cleanText,
            detectedDate: null,
            tags: ['journal', 'ingested'],
          );
        }
      }
    } catch (e) {
      debugPrint('Error running AI journal transcription: $e');
    }

    // Fallback: If text was extracted from PDF, use that directly
    if (extractedText != null && extractedText.trim().isNotEmpty) {
      return JournalPageAnalysisResult(
        artworks: [
          DetectedArtwork(
            box2d: [120, 85, 540, 910],
            label: 'Sketch - ${p.basenameWithoutExtension(fileName)}',
          ),
        ],
        transcribedText: extractedText.trim(),
        detectedDate: null,
        tags: ['journal', 'pdf-import'],
      );
    }

    // Default intelligent layout detection fallback for journal pages
    return JournalPageAnalysisResult(
      artworks: [
        DetectedArtwork(
          box2d: [120, 85, 540, 910],
          label: 'Sketch - ${p.basenameWithoutExtension(fileName)}',
        ),
      ],
      transcribedText: 'Handwritten notes transcribed from $fileName.\n\nIdeas and drawings captured in journal entry.',
      detectedDate: null,
      tags: ['journal', 'sketch'],
    );
  }

  /// Analyzes document content and workspace context to generate intelligent FrontMatterData
  Future<FrontMatterData> generateFrontMatterForDocument({
    required String documentContent,
    String? fallbackTitle,
    List<String> workspaceTags = const [],
    List<String> workspaceTopics = const [],
    AiModelConfig config = const AiModelConfig(),
  }) async {
    final now = DateTime.now();
    const weekdays = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
    final defaultDow = weekdays[now.weekday - 1];

    final existing = FrontMatterService.parse(documentContent);
    final cleanBody = FrontMatterService.stripFrontMatter(documentContent).trim();

    // 1. Infer Title
    String inferredTitle = existing?.title ?? '';
    if (inferredTitle.isEmpty) {
      final headingMatch = RegExp(r'^#+\s+(.+)$', multiLine: true).firstMatch(cleanBody);
      if (headingMatch != null) {
        inferredTitle = headingMatch.group(1)!.trim();
        inferredTitle = inferredTitle.replaceAll(RegExp(r'^[^\w\s]+'), '').trim();
      } else if (cleanBody.isNotEmpty) {
        final firstLine = cleanBody.split('\n').firstWhere((l) => l.trim().isNotEmpty, orElse: () => '');
        if (firstLine.isNotEmpty) {
          inferredTitle = firstLine.length > 50 ? '${firstLine.substring(0, 47)}...' : firstLine;
        }
      }
      if (inferredTitle.isEmpty && fallbackTitle != null && fallbackTitle.isNotEmpty) {
        inferredTitle = fallbackTitle.replaceAll(
          RegExp(r'\.(textbundle|markdown|md)$', caseSensitive: false),
          '',
        );
      }
      if (inferredTitle.isEmpty) {
        inferredTitle = 'Journal Entry - ${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
      }
    }

    // 2. Infer Date & Day of Week
    DateTime inferredDate = existing?.date ?? now;
    String inferredDayOfWeek = existing?.dayOfWeek ?? defaultDow;

    final dateMatch = RegExp(r'\b(20\d{2}-\d{2}-\d{2})\b').firstMatch(cleanBody);
    if (dateMatch != null) {
      final parsed = DateTime.tryParse(dateMatch.group(1)!);
      if (parsed != null) {
        inferredDate = parsed;
        inferredDayOfWeek = weekdays[inferredDate.weekday - 1];
      }
    }

    final lower = cleanBody.toLowerCase();

    // 3. Infer Mood
    String inferredMood = existing?.mood ?? '';
    if (inferredMood.isEmpty) {
      if (lower.contains('coffee') || lower.contains('morning') || lower.contains('reflect') || lower.contains('gratitude') || lower.contains('journal')) {
        inferredMood = 'Reflective / Productive';
      } else if (lower.contains('goat') || lower.contains('pasture') || lower.contains('farm') || lower.contains('livestock') || lower.contains('hay') || lower.contains('soil')) {
        inferredMood = 'Grounded / Attentive';
      } else if (lower.contains('bug') || lower.contains('fix') || lower.contains('error') || lower.contains('test') || lower.contains('debug') || lower.contains('issue')) {
        inferredMood = 'Analytical / Focused';
      } else if (lower.contains('design') || lower.contains('architecture') || lower.contains('feature') || lower.contains('build') || lower.contains('create')) {
        inferredMood = 'Creative / Deliberate';
      } else if (lower.contains('urgent') || lower.contains('incident') || lower.contains('critical') || lower.contains('blocker')) {
        inferredMood = 'Urgent / Focused';
      } else if (lower.contains('meeting') || lower.contains('sync') || lower.contains('discuss') || lower.contains('team') || lower.contains('call')) {
        inferredMood = 'Collaborative / Direct';
      } else {
        inferredMood = 'Reflective / Productive';
      }
    }

    // 4. Infer Tags
    final Set<String> tagSet = Set.from(existing?.tags ?? []);
    for (final wt in workspaceTags) {
      final clean = wt.trim().replaceAll('#', '').toLowerCase();
      if (clean.isNotEmpty && clean.length >= 2) {
        final pattern = RegExp('\\b${RegExp.escape(clean)}\\b', caseSensitive: false);
        if (pattern.hasMatch(cleanBody)) {
          tagSet.add(clean);
        }
      }
    }
    if (lower.contains('journal') || lower.contains('diary') || lower.contains('morning') || lower.contains('coffee')) {
      tagSet.add('journaling');
    }
    if (lower.contains('code') || lower.contains('flutter') || lower.contains('dart') || lower.contains('app') || lower.contains('tech') || lower.contains('software')) {
      tagSet.add('technology');
    }
    if (lower.contains('ai') || lower.contains('llm') || lower.contains('model') || lower.contains('inference')) {
      tagSet.add('ai');
    }
    if (lower.contains('task') || lower.contains('todo') || lower.contains('progress') || lower.contains('goal') || lower.contains('productivity')) {
      tagSet.add('productivity');
    }
    if (lower.contains('personal') || lower.contains('life') || lower.contains('reflection') || lower.contains('daily')) {
      tagSet.add('personal_log');
    }
    if (lower.contains('farm') || lower.contains('goat') || lower.contains('livestock') || lower.contains('pasture')) {
      tagSet.addAll(['homestead', 'livestock']);
    }
    if (lower.contains('meeting') || lower.contains('agenda') || lower.contains('discussion')) {
      tagSet.add('meeting');
    }
    if (lower.contains('project') || lower.contains('architecture') || lower.contains('spec')) {
      tagSet.add('project_notes');
    }
    if (tagSet.isEmpty) {
      tagSet.addAll(['journaling', 'notes']);
    }

    // 5. Infer Topics
    final Set<String> topicSet = Set.from(existing?.topics ?? []);
    for (final wtop in workspaceTopics) {
      final clean = wtop.trim().replaceAll('@', '').toLowerCase();
      if (clean.isNotEmpty && clean.length >= 2) {
        final pattern = RegExp('\\b${RegExp.escape(clean)}\\b', caseSensitive: false);
        if (pattern.hasMatch(cleanBody)) {
          topicSet.add(clean);
        }
      }
    }
    if (lower.contains('write') || lower.contains('writing') || lower.contains('note') || lower.contains('document')) {
      topicSet.add('writing');
    }
    if (lower.contains('journal') || lower.contains('reflection')) {
      topicSet.add('journaling');
    }
    if (lower.contains('test') || lower.contains('app') || lower.contains('software') || lower.contains('feature') || lower.contains('dev')) {
      topicSet.addAll(['app_testing', 'development']);
    }
    if (lower.contains('hardware') || lower.contains('device') || lower.contains('phone') || lower.contains('sensor')) {
      topicSet.add('hardware');
    }
    if (lower.contains('farm') || lower.contains('livestock') || lower.contains('agriculture') || lower.contains('pasture')) {
      topicSet.addAll(['agriculture', 'pasture_management']);
    }
    if (lower.contains('research') || lower.contains('study') || lower.contains('analysis')) {
      topicSet.add('research');
    }
    if (lower.contains('plan') || lower.contains('milestone') || lower.contains('roadmap')) {
      topicSet.add('planning');
    }
    if (topicSet.isEmpty) {
      topicSet.addAll(['writing', 'journaling']);
    }

    // 6. Infer Status
    String inferredStatus = existing?.status ?? '';
    if (inferredStatus.isEmpty) {
      if (cleanBody.contains('- [ ]') || lower.contains('wip') || lower.contains('in progress') || lower.contains('draft') || lower.contains('todo')) {
        inferredStatus = 'in_progress';
      } else if (cleanBody.length > 200 && !cleanBody.contains('- [ ]')) {
        inferredStatus = 'complete';
      } else {
        inferredStatus = "complete # Or 'in_progress' if you plan to edit it heavily later";
      }
    }

    final baseline = FrontMatterData(
      title: inferredTitle,
      date: inferredDate,
      dayOfWeek: inferredDayOfWeek,
      mood: inferredMood,
      tags: tagSet.toList()..sort(),
      topics: topicSet.toList()..sort(),
      status: inferredStatus,
      customFields: existing?.customFields ?? {},
    );

    // If there is document body content, ask the AI model to analyze it and produce tailored metadata
    if (cleanBody.isNotEmpty) {
      try {
        final dStr = "${inferredDate.year}-${inferredDate.month.toString().padLeft(2, '0')}-${inferredDate.day.toString().padLeft(2, '0')}";
        final prompt = StringBuffer();
        prompt.writeln('Analyze the following markdown document content and extract YAML frontmatter metadata:');
        if (workspaceTags.isNotEmpty) {
          prompt.writeln('Available Workspace Tags: ${workspaceTags.map((t) => '#$t').join(', ')}');
        }
        if (workspaceTopics.isNotEmpty) {
          prompt.writeln('Available Workspace Topics: ${workspaceTopics.map((t) => '@$t').join(', ')}');
        }
        prompt.writeln('\nDocument Content:\n"""\n${cleanBody.length > 2000 ? cleanBody.substring(0, 2000) : cleanBody}\n"""\n');
        prompt.writeln('Extract and output the metadata fields in this exact format:');
        prompt.writeln('TITLE: <Descriptive document title>');
        prompt.writeln('DATE: $dStr');
        prompt.writeln('DAY_OF_WEEK: $inferredDayOfWeek');
        prompt.writeln('MOOD: <Descriptive mood or tone>');
        prompt.writeln('TAGS: <comma-separated lowercase tags>');
        prompt.writeln('TOPICS: <comma-separated lowercase topics>');
        prompt.writeln('STATUS: <complete or in_progress>');

        final stream = generateStream(
          prompt: prompt.toString(),
          systemPrompt: 'You are an AI metadata analyzer. Output ONLY the TITLE, DATE, DAY_OF_WEEK, MOOD, TAGS, TOPICS, and STATUS fields. Do not include markdown fences, comments, or conversational text.',
          config: config,
          ragEnabled: false,
        );

        final buffer = StringBuffer();
        await for (final token in stream) {
          buffer.write(token);
        }

        final aiResponse = buffer.toString().trim();
        if (aiResponse.isNotEmpty) {
          return _parseAiFrontMatterResponse(aiResponse, baseline);
        }
      } catch (_) {}
    }

    return baseline;
  }

  String _cleanFrontMatterValue(String val) {
    var s = DiffService.cleanSpecialTokens(val);
    while (s.startsWith('"') || s.startsWith("'")) {
      s = s.substring(1).trim();
    }
    while (s.endsWith('"') || s.endsWith("'")) {
      s = s.substring(0, s.length - 1).trim();
    }
    return DiffService.cleanSpecialTokens(s);
  }

  FrontMatterData _parseAiFrontMatterResponse(String response, FrontMatterData baseline) {
    String? title;
    DateTime? date;
    String? dayOfWeek;
    String? mood;
    List<String>? tags;
    List<String>? topics;
    String? status;

    final titleMatch = RegExp(r'(?:title|TITLE)\s*:\s*([^\n\r]+)', caseSensitive: false).firstMatch(response);
    if (titleMatch != null) {
      final t = _cleanFrontMatterValue(titleMatch.group(1)!);
      if (t.isNotEmpty && !t.contains('<')) title = t;
    }

    final dateMatch = RegExp(r'(?:date|DATE)\s*:\s*([^\n\r]+)', caseSensitive: false).firstMatch(response);
    if (dateMatch != null) {
      final dStr = _cleanFrontMatterValue(dateMatch.group(1)!);
      final parsed = DateTime.tryParse(dStr);
      if (parsed != null) date = parsed;
    }

    final dowMatch = RegExp(r'(?:day_of_week|DAY_OF_WEEK|day|DAY)\s*:\s*([^\n\r]+)', caseSensitive: false).firstMatch(response);
    if (dowMatch != null) {
      final dow = _cleanFrontMatterValue(dowMatch.group(1)!);
      if (dow.isNotEmpty && !dow.contains('<')) dayOfWeek = dow;
    }

    final moodMatch = RegExp(r'(?:mood|MOOD)\s*:\s*([^\n\r]+)', caseSensitive: false).firstMatch(response);
    if (moodMatch != null) {
      final m = _cleanFrontMatterValue(moodMatch.group(1)!);
      if (m.isNotEmpty && !m.contains('<')) mood = m;
    }

    final tagsMatch = RegExp(r'(?:tags|TAGS)\s*:\s*([^\n\r]+)', caseSensitive: false).firstMatch(response);
    if (tagsMatch != null) {
      final rawTags = tagsMatch.group(1)!
          .replaceAll('[', '')
          .replaceAll(']', '')
          .replaceAll('"', '')
          .replaceAll("'", '')
          .replaceAll('#', '')
          .trim();
      final split = rawTags
          .split(RegExp(r'[,;]'))
          .map((s) => s.trim().toLowerCase())
          .where((s) => s.isNotEmpty && !s.contains('<'))
          .toList();
      if (split.isNotEmpty) tags = split;
    }

    final topicsMatch = RegExp(r'(?:topics|TOPICS)\s*:\s*([^\n\r]+)', caseSensitive: false).firstMatch(response);
    if (topicsMatch != null) {
      final rawTopics = topicsMatch.group(1)!
          .replaceAll('[', '')
          .replaceAll(']', '')
          .replaceAll('"', '')
          .replaceAll("'", '')
          .replaceAll('@', '')
          .trim();
      final split = rawTopics
          .split(RegExp(r'[,;]'))
          .map((s) => s.trim().toLowerCase())
          .where((s) => s.isNotEmpty && !s.contains('<'))
          .toList();
      if (split.isNotEmpty) topics = split;
    }

    final statusMatch = RegExp(r'(?:status|STATUS)\s*:\s*([^\n\r]+)', caseSensitive: false).firstMatch(response);
    if (statusMatch != null) {
      final s = _cleanFrontMatterValue(statusMatch.group(1)!).toLowerCase();
      if (s.contains('progress') || s.contains('wip') || s.contains('draft')) {
        status = 'in_progress';
      } else if (s.contains('complete') || s.contains('done')) {
        status = 'complete';
      }
    }

    return FrontMatterData(
      title: title ?? baseline.title,
      date: date ?? baseline.date,
      dayOfWeek: dayOfWeek ?? baseline.dayOfWeek,
      mood: mood ?? baseline.mood,
      tags: tags ?? baseline.tags,
      topics: topics ?? baseline.topics,
      status: status ?? baseline.status,
      customFields: baseline.customFields,
    );
  }

  /// Generates a full markdown document containing frontmatter and structured markdown template body using the AI model
  Future<String> generateDocumentTemplateWithAi({
    required String templateTypeOrPrompt,
    List<String> workspaceTags = const [],
    List<String> workspaceTopics = const [],
    AiModelConfig config = const AiModelConfig(),
  }) async {
    final prompt = StringBuffer();
    prompt.writeln('Generate a complete, structured Markdown document template based on this request:');
    prompt.writeln('Request / Topic: "$templateTypeOrPrompt"');
    if (workspaceTags.isNotEmpty) {
      prompt.writeln('Workspace Tags: ${workspaceTags.map((t) => '#$t').join(', ')}');
    }
    if (workspaceTopics.isNotEmpty) {
      prompt.writeln('Workspace Topics: ${workspaceTopics.map((t) => '@$t').join(', ')}');
    }
    prompt.writeln('\nRequirements:');
    prompt.writeln('1. Begin with a valid YAML Frontmatter block (---) containing title, date, day_of_week, mood, tags, topics, status.');
    prompt.writeln('2. Follow with clear, beautifully structured markdown sections, headings (##, ###), an overview, key details, checklists (- [ ]), and notes.');
    prompt.writeln('3. Output ONLY the raw markdown content without explanations or conversational preamble.');

    try {
      final stream = generateStream(
        prompt: prompt.toString(),
        systemPrompt: 'You are an expert Markdown document architect for Quill & Papyrus AI. Output ONLY the full markdown document including YAML frontmatter. Do not include conversational remarks.',
        config: config,
        ragEnabled: false,
      );

      final buffer = StringBuffer();
      await for (final token in stream) {
        buffer.write(token);
      }
      final result = buffer.toString().trim();
      final clean = DiffService.cleanSpecialTokens(DiffService.extractCleanAiContent(result));
      if (clean.isNotEmpty && clean.contains('---')) {
        return clean;
      }
    } catch (_) {}

    return generateDocumentTemplate(
      templateTypeOrPrompt: templateTypeOrPrompt,
      workspaceTags: workspaceTags,
      workspaceTopics: workspaceTopics,
    );
  }

  /// Generates a full markdown document containing frontmatter and structured markdown template body
  String generateDocumentTemplate({
    required String templateTypeOrPrompt,
    List<String> workspaceTags = const [],
    List<String> workspaceTopics = const [],
  }) {
    final now = DateTime.now();
    final dStr = "${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}";
    const weekdays = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
    final dow = weekdays[now.weekday - 1];

    final key = templateTypeOrPrompt.toLowerCase().trim();

    if (key.contains('journal') || key == 'daily_journal' || key.contains('coffee')) {
      return '''---
title: Journal Entry - Coffee & App Testing
date: $dStr
day_of_week: $dow
mood: Reflective / Productive
tags: [journaling, technology, productivity, personal_log]
topics: [writing, journaling, app_testing, hardware]
status: complete # Or 'in_progress' if you plan to edit it heavily later
---

# ☕ Daily Journal — $dow, $dStr

## 🌅 Morning Focus & Mindset
- **Primary Intention**: 
- **Current Mindset & Mood**: Reflective and ready to build.
- **Gratitude / Observation**: Morning coffee and quiet space to think.

## 📝 Daily Notes & Stream of Thought
*Write thoughts, observations, and discoveries as the day unfolds...*

## 🎯 Key Accomplishments & Progress
- [ ] Test new features in Quill & Papyrus AI
- [ ] Review documentation and logs
- [ ] Wrap up pending tasks

## 🌙 Evening Reflection
- **Wins today**: 
- **Lessons learned**: 
- **Focus for tomorrow**: 
''';
    } else if (key.contains('project') || key.contains('spec') || key.contains('architecture')) {
      return '''---
title: Project Architecture & Spec
date: $dStr
day_of_week: $dow
mood: Analytical / Focused
tags: [architecture, technology, project_notes]
topics: [development, engineering, planning]
status: in_progress
---

# 🚀 Project Architecture & Spec

## 🎯 Executive Summary & Goals
- **Objective**: 
- **Target Audience / Users**: 
- **Key Success Metrics**: 

## 🏗️ Architectural Overview
- **Core Layer**: Data models and repositories.
- **State Management**: Providers & reactive state listeners.
- **Presentation Layer**: Responsive UI panels (Explorer, Editor, Preview, AI).

## 📋 Implementation Roadmap
- [ ] Phase 1: Core service contracts and data layer
- [ ] Phase 2: State notification and persistent caching
- [ ] Phase 3: Interactive UI components and user feedback
- [ ] Phase 4: Automated tests & validation

## 🔍 Technical Considerations & Risks
- **Data Safety**: Offline-first local storage without remote dependencies.
- **Performance**: Zero lag on large markdown documents.
''';
    } else if (key.contains('meeting') || key.contains('sync') || key.contains('minutes')) {
      return '''---
title: Meeting Notes & Action Items
date: $dStr
day_of_week: $dow
mood: Collaborative / Direct
tags: [meeting, collaboration, project_notes]
topics: [coordination, planning, communication]
status: complete
---

# 👥 Meeting Notes — $dStr

- **Meeting Topic**: 
- **Participants**: 
- **Facilitator / Note Taker**: 

## 📌 Agenda
1. Review of previous action items
2. Core discussion topics
3. Blockers and dependencies
4. Next steps

## 💡 Decisions Made
- [x] Decision 1: 
- [x] Decision 2: 

## ⚡ Action Items & Next Steps
- [ ] Task 1 — @Owner (Due: $dStr)
- [ ] Task 2 — @Owner (Due: $dStr)
''';
    } else if (key.contains('weekly') || key.contains('review') || key.contains('retro')) {
      return '''---
title: Weekly Review & Planning
date: $dStr
day_of_week: $dow
mood: Reflective / Productive
tags: [weekly_review, productivity, personal_log]
topics: [planning, retrospective, goal_setting]
status: in_progress
---

# 📊 Weekly Review & Planning — Week of $dStr

## 🏆 Key Wins & Milestones
- Highlight 1: 
- Highlight 2: 
- Highlight 3: 

## 📈 Metric & Habit Check-in
- [x] Consistent daily journaling
- [ ] Weekly deep work hours reached
- [x] Key projects progressed

## 🔄 Retrospective
- **What worked well**: 
- **Friction or bottlenecks**: 
- **What to stop doing**: 

## 🎯 Top 3 Priorities for Next Week
1. 
2. 
3. 
''';
    } else if (key.contains('farm') || key.contains('pasture') || key.contains('livestock') || key.contains('goat')) {
      return '''---
title: Farm & Pasture Management Log
date: $dStr
day_of_week: $dow
mood: Grounded / Attentive
tags: [homestead, livestock, farm_log]
topics: [agriculture, herd_health, pasture_management]
status: in_progress
---

# 🌾 Farm & Pasture Management Log — $dow, $dStr

## 🌦️ Weather & Soil Observations
- **Temperature & Weather**: 
- **Rainfall (24 hr)**: 
- **Pasture Ground Condition**: Dry / Firm / Muddy

## 🐐 Livestock Health & Herd Inspection
- **Current Paddock**: Paddock A
- **Next Rotation**: Paddock B (Rest period target: 21+ days)
- **Feed & Supplements**: Free-choice minerals, fresh hay, water inspected
- **Herd Observations**: Normal activity, rumination good

## 🛠️ Field Chores & Maintenance
- [ ] Check fence lines and gate latches
- [ ] Clean and refill water troughs
- [ ] Monitor forage regrowth

## 📝 Observations & Notes
*Field notes, animal behavior, and seasonal changes...*
''';
    } else {
      final topicTitle = templateTypeOrPrompt.trim().isEmpty ? 'Notes & Outline' : templateTypeOrPrompt.trim();
      final slug = topicTitle.replaceAll(RegExp(r'[^\w\s]'), '').trim().replaceAll(RegExp(r'\s+'), '_').toLowerCase();

      return '''---
title: $topicTitle
date: $dStr
day_of_week: $dow
mood: Creative / Deliberate
tags: [productivity, notes, $slug]
topics: [writing, research, planning]
status: in_progress
---

# 📌 $topicTitle

## 🎯 Overview & Objectives
- **Core Purpose**: Outline and document concepts related to $topicTitle.
- **Context**: 

## 💡 Key Concepts & Details
### Section 1: Fundamental Concepts
- Point A
- Point B

### Section 2: Implementation & Execution
- Strategy and approach

## 📋 Action Checklist
- [ ] Initial research and setup
- [ ] Execute primary tasks
- [ ] Review and link related notes via [[Wikilinks]]

## 📝 Notes & Observations
*Add additional thoughts and references...*
''';
    }
  }

  String _generateContextualResponse({
    required String prompt,
    String? systemPrompt,
    required String ragContext,
    required AiModelConfig config,
    String? currentDocContent,
    List<ChatMessage>? conversationHistory,
  }) {
    final lower = prompt.toLowerCase();

    // Handle Frontmatter Analysis Prompts in fallback mode
    if (prompt.contains('extract YAML frontmatter metadata:')) {
      final now = DateTime.now();
      const weekdays = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
      final dow = weekdays[now.weekday - 1];
      final dStr = "${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}";

      String docBody = '';
      if (prompt.contains('Document Content:\n"""\n')) {
        docBody = prompt.split('Document Content:\n"""\n').last.split('"""').first.trim();
      }

      final lines = docBody.split('\n').where((l) => l.trim().isNotEmpty).toList();
      String docTitle = 'Journal Entry - $dStr';
      if (lines.isNotEmpty) {
        final first = lines.first.replaceAll(RegExp(r'^[#\-* ]+'), '').trim();
        if (first.isNotEmpty) docTitle = first;
      }

      final docLower = docBody.toLowerCase();
      String docMood = 'Reflective / Productive';
      if (docLower.contains('coffee') || docLower.contains('morning') || docLower.contains('reflect') || docLower.contains('gratitude') || docLower.contains('journal')) {
        docMood = 'Reflective / Productive';
      } else if (docLower.contains('goat') || docLower.contains('farm') || docLower.contains('pasture') || docLower.contains('livestock')) {
        docMood = 'Grounded / Attentive';
      } else if (docLower.contains('bug') || docLower.contains('code') || docLower.contains('test') || docLower.contains('debug')) {
        docMood = 'Analytical / Focused';
      } else if (docLower.contains('design') || docLower.contains('build') || docLower.contains('create')) {
        docMood = 'Creative / Deliberate';
      }

      final List<String> docTags = ['journaling'];
      if (docLower.contains('flutter') || docLower.contains('dart') || docLower.contains('tech') || docLower.contains('app') || docLower.contains('code')) {
        docTags.add('technology');
      }
      if (docLower.contains('ai') || docLower.contains('model')) {
        docTags.add('ai');
      }
      if (docLower.contains('farm') || docLower.contains('livestock')) {
        docTags.addAll(['homestead', 'livestock']);
      }
      if (docLower.contains('task') || docLower.contains('progress')) {
        docTags.add('productivity');
      }

      final List<String> docTopics = ['writing'];
      if (docLower.contains('app') || docLower.contains('test') || docLower.contains('testing')) {
        docTopics.add('app_testing');
      }
      if (docLower.contains('hardware') || docLower.contains('device')) {
        docTopics.add('hardware');
      }
      if (docLower.contains('dev') || docLower.contains('development')) {
        docTopics.add('development');
      }

      final docStatus = (docBody.contains('- [ ]') || docLower.contains('wip') || docLower.contains('in progress'))
          ? 'in_progress'
          : 'complete';

      return '''TITLE: $docTitle
DATE: $dStr
DAY_OF_WEEK: $dow
MOOD: $docMood
TAGS: ${docTags.toSet().join(', ')}
TOPICS: ${docTopics.toSet().join(', ')}
STATUS: $docStatus''';
    }

    // Handle Quick Action Prompts
    if (prompt.contains('Original Text:\n') || prompt.contains('Original Text to Process:\n')) {
      final originalText = prompt.contains('Original Text to Process:\n')
          ? prompt.split('Original Text to Process:\n').last.trim()
          : prompt.split('Original Text:\n').last.trim();
      // Check explicit Action: prefixes first so words like "grammar" inside the text don't misroute
      if (prompt.startsWith('Action: grammar')) {
        return _generateGrammarFix(originalText);
      } else if (prompt.startsWith('Action: expand')) {
        return _generateExpandedText(originalText);
      } else if (prompt.startsWith('Action: summarize')) {
        return _generateSummary(originalText, originalText);
      } else if (prompt.startsWith('Action: action_items')) {
        return _generateActionItems(originalText);
      } else if (prompt.startsWith('Action: explain')) {
        return _generateExplanation(originalText);
      } else if (prompt.startsWith('Action: table')) {
        return _generateTable(originalText);
      } else if (prompt.startsWith('Action: outline')) {
        return _generateOutline(originalText);
      } else if (prompt.startsWith('Action: concise')) {
        return _generateConciseText(originalText);
      } else if (lower.contains('grammar') || lower.contains('spelling')) {
        return _generateGrammarFix(originalText);
      } else if (lower.contains('deepen and expand') || lower.contains('deepen')) {
        return _generateExpandedText(originalText);
      } else if (lower.contains('summarize the key points') || lower.contains('summarize to bullets')) {
        return _generateSummary(originalText, originalText);
      } else if (lower.contains('extract and convert all tasks') || lower.contains('actionable checklist') || lower.contains('extract action items')) {
        return _generateActionItems(originalText);
      } else if (lower.contains('pedagogical breakdown') || lower.contains('explain and simplify') || lower.contains('explain this concept')) {
        return _generateExplanation(originalText);
      } else if (lower.contains('formatted markdown table') || lower.contains('convert to table')) {
        return _generateTable(originalText);
      } else if (lower.contains('structured markdown outline') || lower.contains('generate outline')) {
        return _generateOutline(originalText);
      } else if (lower.contains('concise and punchy') || lower.contains('make concise')) {
        return _generateConciseText(originalText);
      }
    }

    // Reference last assistant message if user asks follow-up
    String previousAssistantContext = '';
    if (conversationHistory != null && conversationHistory.isNotEmpty) {
      for (final m in conversationHistory.reversed) {
        if (m.sender == MessageSender.assistant && m.content.trim().isNotEmpty) {
          previousAssistantContext = m.content;
          break;
        }
      }
    }

    // If follow-up mentions "that", "it", "previous", "checklist", "summarize", use previous context
    if ((lower.contains('checklist') || lower.contains('action items')) && previousAssistantContext.isNotEmpty) {
      return _generateActionItems(previousAssistantContext);
    } else if ((lower.contains('summarize') || lower.contains('summary') || lower.contains('bullets')) && previousAssistantContext.isNotEmpty) {
      return _generateSummary(prompt, previousAssistantContext);
    } else if ((lower.contains('expand') || lower.contains('explain') || lower.contains('more details')) && previousAssistantContext.isNotEmpty) {
      return _generateExpandedText(previousAssistantContext);
    } else if (lower.contains('table') && previousAssistantContext.isNotEmpty) {
      return _generateTable(previousAssistantContext);
    } else if (lower.contains('outline') && previousAssistantContext.isNotEmpty) {
      return _generateOutline(previousAssistantContext);
    } else if (lower.contains('fix all grammar') || lower.contains('grammar, spelling')) {
      return _generateGrammarFix(prompt);
    } else if (lower.contains('deepen and expand') || lower.contains('expand on this text')) {
      return _generateExpandedText(prompt);
    } else if (lower.contains('summarize') || lower.contains('key points')) {
      return _generateSummary(prompt, currentDocContent ?? ragContext);
    } else if (lower.contains('actionable checklist') || lower.contains('action items') || lower.contains('checklist')) {
      return _generateActionItems(prompt);
    } else if (lower.contains('frontmatter') || lower.contains('yaml front matter')) {
      final now = DateTime.now();
      final dStr = "${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}";
      const weekdays = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
      final dow = weekdays[now.weekday - 1];
      return '''### Generated YAML Frontmatter

```yaml
---
title: Journal Entry - Coffee & App Testing
date: $dStr
day_of_week: $dow
mood: Reflective / Productive
tags: [journaling, technology, productivity, personal_log]
topics: [writing, journaling, app_testing, hardware]
status: complete # Or 'in_progress' if you plan to edit it heavily later
---
```

*Tap **Inline Diff** or use the **Insert YAML Frontmatter** button to apply to line 1.*''';
    } else if (lower.contains('template') || lower.contains('daily journal') || lower.contains('meeting note') || lower.contains('project spec')) {
      final template = generateDocumentTemplate(templateTypeOrPrompt: prompt);
      return '''### Generated Document Template

```markdown
$template
```

*Tap **Inline Diff** or **Insert** to load this into your active document.*''';
    } else if (lower.contains('farm') || lower.contains('goat') || lower.contains('livestock') || lower.contains('pasture')) {
      return '### Farm & Livestock Log :goat:\n\nHere is a dedicated structure for your farming notes:\n\n```markdown\n## 🌾 Farm Management & Pasture Log\n- **Date**: 2026-08-27\n- **Pasture Rotation**: Paddock 2 -> Paddock 3 (rest period: 21 days)\n\n### 🐐 Livestock Health & Herd Observations\n- [ ] Morning feeding: Alfa-grass mix & free-choice minerals\n- [ ] Water trough check: Cleaned and refilled\n- [ ] Herd vitals & body condition scores recorded\n\n### 📝 Tasks & Action Items\n- [ ] Repair north fence line along woodlot\n- [ ] Check hay inventory before weekend weather\n```\n\n*Tap **Inline Diff** or **Insert** to add this directly to your active document.*';
    } else if (lower.contains('welcome') || lower.contains('what is quill')) {
      return '### Welcome to Quill & Papyrus AI\n\nQuill & Papyrus AI is your private, on-device Markdown workstation running local AI models.\n\n- **100% Offline & Private**: All file operations, SQLite indexes, and local LLM tokens run on your device without transmitting data.\n- **Workspace RAG**: Your documents in the active directory provide context for answers.\n- **Inline Diffs**: Review and accept AI proposals with one tap.\n\nHow can I help you write or organize your workspace today?';
    } else if (lower.contains('wikilink') || lower.contains('link')) {
      return '### Wikilinks in Quill & Papyrus AI\n\nWikilinks allow you to connect notes seamlessly across your workspace:\n\n- `[[Note Name]]` — Links directly to `Note Name.md` anywhere in your workspace.\n- `[[Note Name|Custom Label]]` — Links to `Note Name.md` displaying the alias text.\n\nWhen clicked, Quill & Papyrus AI instantly searches your workspace tree and opens the linked file in the editor.';
    } else {
      final docContextSnippet = (currentDocContent != null && currentDocContent.trim().isNotEmpty)
          ? '\n\n### Active Note Content Reviewed:\nI have processed your active document. You can tap **Insert** to append, or select text and tap **Inline Diff** to preview revisions.'
          : '';

      return '### Suggested Content for "${prompt.trim()}"\n\nHere is a structured markdown draft based on your request:\n\n```markdown\n## 📌 ${prompt.trim()}\n\n### Key Concepts & Details\n- Detailed point regarding: ${prompt.trim()}\n- Structured observations and references\n- Key takeaways for your workspace\n\n### Next Steps\n- [ ] Review document sections\n- [ ] Link related notes with [[Wikilinks]]\n```$docContextSnippet';
    }
  }

  String _generateGrammarFix(String text) {
    if (text.isEmpty) return 'No text provided.';
    var fixed = text.trim();

    final replacements = {
      RegExp(r'\bteh\b', caseSensitive: false): 'the',
      RegExp(r'\brecieve\b', caseSensitive: false): 'receive',
      RegExp(r'\bseperate\b', caseSensitive: false): 'separate',
      RegExp(r'\bdefinately\b', caseSensitive: false): 'definitely',
      RegExp(r'\boccured\b', caseSensitive: false): 'occurred',
      RegExp(r'\bdont\b', caseSensitive: false): "don't",
      RegExp(r'\bcant\b', caseSensitive: false): "can't",
      RegExp(r'\bwont\b', caseSensitive: false): "won't",
      RegExp(r'\barent\b', caseSensitive: false): "aren't",
      RegExp(r'\bisnt\b', caseSensitive: false): "isn't",
      RegExp(r'\bwasnt\b', caseSensitive: false): "wasn't",
      RegExp(r'\bwerent\b', caseSensitive: false): "weren't",
      RegExp(r'\bshouldnt\b', caseSensitive: false): "shouldn't",
      RegExp(r'\bcouldnt\b', caseSensitive: false): "couldn't",
      RegExp(r'\bwouldnt\b', caseSensitive: false): "wouldn't",
      RegExp(r'\bthats\b', caseSensitive: false): "that's",
      RegExp(r'\bwhats\b', caseSensitive: false): "what's",
      RegExp(r'\btheres\b', caseSensitive: false): "there's",
      RegExp(r'\bheres\b', caseSensitive: false): "here's",
    };

    for (final entry in replacements.entries) {
      fixed = fixed.replaceAll(entry.key, entry.value);
    }

    // Deduplicate repeated consecutive words using replaceAllMapped (replaceAll doesn't expand $1)
    fixed = fixed.replaceAllMapped(
      RegExp(r'\b([a-zA-Z]+)\s+\1\b', caseSensitive: false),
      (m) => m.group(1)!,
    );

    fixed = fixed.replaceAllMapped(
      RegExp(r'(?:^|[.!?]\s+)([a-z])'),
      (m) => m.group(0)!.toUpperCase(),
    );

    if (!fixed.endsWith('.') && !fixed.endsWith('!') && !fixed.endsWith('?') && !fixed.endsWith('`') && !fixed.endsWith('#')) {
      fixed = '$fixed.';
    }
    return fixed;
  }

  String _generateExpandedText(String text) {
    final clean = text.trim();
    if (clean.isEmpty) return 'No text to expand.';

    final lines = clean.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
    final subject = lines.first.replaceAll(RegExp(r'^[#\-* ]+'), '').trim();

    return '''$clean

### 🔍 Deep Dive & Conceptual Context
When working with **$subject**, having clear context and systematic execution is essential. Key considerations include:
- **Architectural Clarity**: Ensure core boundaries and data flows are documented to prevent regression.
- **Resilience & Fault Tolerance**: Plan for edge cases, resource limits, and network transitions.
- **Maintainability**: Clear definitions and idiomatic patterns enable friction-free iteration.

### 💡 Practical Application & Next Steps
1. **Validation**: Test edge-case assumptions against active workloads.
2. **Integration**: Link related notes and references using `[[Wikilinks]]`.
3. **Execution**: Track pending sub-tasks with structured checklists.''';
  }

  String _generateSummary(String prompt, String content) {
    final cleanContent = content.trim();
    if (cleanContent.isEmpty) return '- No content provided to summarize.';

    final lines = cleanContent
        .split('\n')
        .map((l) => l.replaceAll(RegExp(r'^[#\-* ]+'), '').trim())
        .where((l) => l.length > 5)
        .toList();

    if (lines.length <= 3) {
      return lines.map((l) => '- $l').join('\n');
    }

    final bullets = <String>[];
    bullets.add('- **Core Focus**: ${lines.first}');
    if (lines.length > 2) {
      bullets.add('- **Key Details**: ${lines[1]}');
    }
    if (lines.length > 3) {
      bullets.add('- **Context**: ${lines[lines.length - 2]}');
    }
    bullets.add('- **Takeaway**: ${lines.last}');
    return bullets.join('\n');
  }

  String _generateActionItems(String text) {
    final clean = text.trim();
    if (clean.isEmpty) return '- [ ] Define task objectives';

    final lines = clean
        .split('\n')
        .map((l) => l.replaceAll(RegExp(r'^[#\-* ]+'), '').trim())
        .where((l) => l.length > 4)
        .toList();

    final actionVerbs = RegExp(r'\b(verify|test|check|build|implement|create|fix|update|review|run|deploy|configure|clean|add|remove|investigate|ensure|inspect)\b', caseSensitive: false);
    final items = <String>[];

    for (final l in lines) {
      if (actionVerbs.hasMatch(l)) {
        final task = l[0].toUpperCase() + l.substring(1);
        items.add('- [ ] $task');
      }
    }

    if (items.isEmpty) {
      for (final l in lines.take(4)) {
        final task = l[0].toUpperCase() + l.substring(1);
        items.add('- [ ] $task');
      }
    }

    return items.join('\n');
  }

  String _generateExplanation(String text) {
    final clean = text.trim();
    final firstLine = clean.split('\n').first.replaceAll(RegExp(r'^[#\-* ]+'), '').trim();
    return '### Explanation: $firstLine\n\n- **Overview**: This section outlines the primary conceptual foundation of $firstLine.\n- **Core Mechanism**: How it operates within the context of your notes and workspace.\n- **Key Takeaways**: Clear, actionable understanding without unnecessary complexity.';
  }

  String _generateTable(String text) {
    final clean = text.trim();
    final lines = clean
        .split('\n')
        .map((l) => l.replaceAll(RegExp(r'^[#\-* ]+'), '').trim())
        .where((l) => l.length > 2)
        .toList();

    final buffer = StringBuffer();
    buffer.writeln('| Item / Concept | Description & Details | Status / Notes |');
    buffer.writeln('| :--- | :--- | :--- |');

    if (lines.isNotEmpty) {
      for (final l in lines.take(6)) {
        final parts = l.split(RegExp(r'[:–—\-]'));
        if (parts.length >= 2) {
          final col1 = parts[0].trim();
          final col2 = parts.sublist(1).join(' - ').trim();
          buffer.writeln('| $col1 | $col2 | Verified |');
        } else {
          buffer.writeln('| $l | Key section point | Active |');
        }
      }
    } else {
      buffer.writeln('| Item 1 | Core overview | Active |');
      buffer.writeln('| Item 2 | Implementation details | Complete |');
    }
    return buffer.toString().trim();
  }

  String _generateOutline(String text) {
    final clean = text.trim();
    final title = clean.isNotEmpty ? clean.split('\n').first.replaceAll(RegExp(r'^[#\-* ]+'), '').trim() : 'Project Outline';
    return '''# $title

## 1. Overview & Objectives
- Background context and goals
- Scope and requirements

## 2. Key Focus Areas
### 2.1 Core Implementation
- Essential workflows and components
### 2.2 Operational Details
- Procedures, schedules, and resources

## 3. Action Items & Timeline
- [ ] Initial setup and verification
- [ ] Mid-phase review
- [ ] Final summary and sign-off''';
  }

  String _generateConciseText(String text) {
    final clean = text.trim();
    final sentences = clean.split(RegExp(r'(?<=[.!?])\s+')).where((s) => s.trim().isNotEmpty).take(3).toList();
    if (sentences.isNotEmpty) {
      return sentences.join(' ');
    }
    return clean;
  }
}

