import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:quill_papyrus_ai/models/ai_model_config.dart';
import 'package:quill_papyrus_ai/services/ai_service.dart';

void main() {
  group('LM Studio Desktop Connection', () {
    test('normalizeLmStudioUrl normalizes bare IPs, Tailscale IPs, HTTPS hosts, ports, and /v1 suffixes', () {
      expect(AiModelConfig.normalizeLmStudioUrl(''), 'http://127.0.0.1:1234');
      expect(AiModelConfig.normalizeLmStudioUrl('192.168.1.42'), 'http://192.168.1.42:1234');
      expect(AiModelConfig.normalizeLmStudioUrl('100.64.1.10'), 'http://100.64.1.10:1234');
      expect(AiModelConfig.normalizeLmStudioUrl('100.64.1.10:8080/v1'), 'http://100.64.1.10:8080');
      expect(AiModelConfig.normalizeLmStudioUrl('192.168.1.42:8080'), 'http://192.168.1.42:8080');
      expect(AiModelConfig.normalizeLmStudioUrl('http://localhost:1234/v1/'), 'http://localhost:1234');
      expect(
        AiModelConfig.normalizeLmStudioUrl('https://my-pc.tail1234.ts.net/v1'),
        'https://my-pc.tail1234.ts.net',
      );
      expect(
        AiModelConfig.normalizeLmStudioUrl('https://10.0.0.5:4444/v1/chat/completions'),
        'https://10.0.0.5:4444',
      );
    });

    test('SavedEndpointProfile serializes and deserializes multiple server profiles cleanly', () {
      const profiles = [
        SavedEndpointProfile(
          id: 'pc-1',
          name: 'Desktop PC',
          baseUrl: 'http://100.64.1.10:1234',
          apiKey: 'key-1',
          modelId: 'google/gemma-4-e4b',
        ),
        SavedEndpointProfile(
          id: 'pc-2',
          name: 'Workstation',
          baseUrl: 'http://100.64.1.20:11434',
          apiKey: '',
          modelId: 'qwen3:32b',
        ),
      ];

      final encoded = SavedEndpointProfile.encodeList(profiles);
      final decoded = SavedEndpointProfile.decodeList(encoded);
      expect(decoded, equals(profiles));
      expect(SavedEndpointProfile.decodeList('not valid json'), isEmpty);
      expect(SavedEndpointProfile.decodeList(null), isEmpty);
    });

    test('connectLmStudio authenticates with Bearer API key and streams chat completions', () async {
      String? seenAuthHeader;
      Map<String, dynamic>? seenPayload;

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async => server.close(force: true));

      server.listen((HttpRequest req) async {
        final auth = req.headers.value(HttpHeaders.authorizationHeader);
        if (auth != 'Bearer secret-key-123') {
          req.response.statusCode = HttpStatus.unauthorized;
          await req.response.close();
          return;
        }
        seenAuthHeader = auth;

        if (req.uri.path == '/v1/models') {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({
            'data': [
              {'id': 'google/gemma-4-e4b'},
            ],
          }));
          await req.response.close();
        } else if (req.uri.path == '/v1/chat/completions') {
          final rawBody = await utf8.decoder.bind(req).join();
          seenPayload = jsonDecode(rawBody) as Map<String, dynamic>;
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.set(HttpHeaders.contentTypeHeader, 'text/event-stream');
          req.response.write('data: {"choices":[{"delta":{"content":"Hello from LM Studio"}}]}\n\n');
          req.response.write('data: [DONE]\n\n');
          await req.response.close();
        } else {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        }
      });

      final service = AiService();
      final baseUrl = '127.0.0.1:${server.port}';

      // Rejects wrong key
      final badAuth = await service.testLmStudioConnection(baseUrl: baseUrl, apiKey: 'wrong');
      expect(badAuth.ok, isFalse);
      expect(badAuth.error, contains('Authentication failed'));

      // Connects with valid key and discovers model
      final config = AiModelConfig(
        useLmStudio: true,
        lmStudioBaseUrl: baseUrl,
        lmStudioApiKey: 'secret-key-123',
      );
      final connected = await service.connectLmStudio(config);
      expect(connected.ok, isTrue);
      expect(connected.models, equals(['google/gemma-4-e4b']));
      expect(service.isModelLoaded, isTrue);
      expect(seenAuthHeader, equals('Bearer secret-key-123'));

      // Streams response through configured LM Studio endpoint
      final tokens = await service
          .generateStream(
            prompt: 'Say hi',
            config: config,
            ragEnabled: false,
          )
          .toList();
      expect(tokens.join(), contains('Hello from LM Studio'));
      expect(seenPayload?['model'], equals('google/gemma-4-e4b'));

      await service.unloadModel();
      expect(service.isModelLoaded, isFalse);
    });

    test('generateStream yields clear connectivity warning when useLmStudio is enabled but server is unreachable', () async {
      final service = AiService();
      const config = AiModelConfig(
        useLmStudio: true,
        lmStudioBaseUrl: 'http://127.0.0.1:1',
      );
      final output = (await service
              .generateStream(
                prompt: 'Hello?',
                config: config,
                ragEnabled: false,
              )
              .toList())
          .join();
      expect(output, contains('Could not reach OpenAI-compatible server'));
      expect(service.isModelLoaded, isFalse);
    });

    test('detects desktop model context length from /api/v0/models and captures SSE token usage', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async => server.close(force: true));

      server.listen((HttpRequest req) async {
        if (req.uri.path == '/v1/models') {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({
            'data': [
              {'id': 'google/gemma-4-e4b-litert'},
            ],
          }));
          await req.response.close();
        } else if (req.uri.path == '/api/v0/models') {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({
            'data': [
              {
                'id': 'google/gemma-4-e4b-litert',
                'state': 'loaded',
                'max_context_length': 131072,
                'loaded_context_length': 32768,
              },
            ],
          }));
          await req.response.close();
        } else if (req.uri.path == '/v1/chat/completions') {
          await utf8.decoder.bind(req).join();
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.set(HttpHeaders.contentTypeHeader, 'text/event-stream');
          req.response.write('data: {"choices":[{"delta":{"content":"Desktop reply"}}]}\n\n');
          req.response.write(
            'data: {"choices":[],"usage":{"prompt_tokens":1420,"completion_tokens":80,"total_tokens":1500}}\n\n',
          );
          req.response.write('data: [DONE]\n\n');
          await req.response.close();
        } else {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        }
      });

      final service = AiService();
      final config = AiModelConfig(
        useLmStudio: true,
        lmStudioBaseUrl: '127.0.0.1:${server.port}',
        contextSize: 8192, // Local phone setting should NOT cap desktop context meter
      );

      final connected = await service.connectLmStudio(config);
      expect(connected.ok, isTrue);
      expect(service.lmStudioContextLength, equals(32768));
      expect(service.loadedContextSize, equals(32768));

      final reply = (await service
              .generateStream(
                prompt: 'Summarize my notes',
                config: config,
                ragEnabled: false,
              )
              .toList())
          .join();
      expect(reply, contains('Desktop reply'));
      expect(service.lastServerPromptTokens, equals(1420));
      expect(service.lastServerTotalTokens, equals(1500));

      await service.unloadModel();
      expect(service.lmStudioContextLength, isNull);
      expect(service.lastServerTotalTokens, isNull);
    });

    test('detects context_length directly from /v1/models and falls back cleanly on HTTP 400 for stream_options', () async {
      int completionCalls = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async => server.close(force: true));

      server.listen((HttpRequest req) async {
        if (req.uri.path == '/v1/models') {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({
            'data': [
              {
                'id': 'gemma-4-e2b-litertlm',
                'context_length': 65536,
              },
            ],
          }));
          await req.response.close();
        } else if (req.uri.path == '/v1/chat/completions') {
          completionCalls++;
          final raw = await utf8.decoder.bind(req).join();
          final body = jsonDecode(raw) as Map<String, dynamic>;
          if (body.containsKey('stream_options')) {
            req.response.statusCode = HttpStatus.badRequest;
            req.response.write('{"error":"unknown field stream_options"}');
            await req.response.close();
            return;
          }
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.set(HttpHeaders.contentTypeHeader, 'text/event-stream');
          req.response.write('data: {"choices":[{"delta":{"content":"Fallback OK"}}]}\n\n');
          req.response.write('data: [DONE]\n\n');
          await req.response.close();
        } else {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        }
      });

      final service = AiService();
      final config = AiModelConfig(
        useLmStudio: true,
        lmStudioBaseUrl: '127.0.0.1:${server.port}',
      );

      final connected = await service.connectLmStudio(config);
      expect(connected.ok, isTrue);
      expect(service.lmStudioContextLength, equals(65536));

      final reply = (await service
              .generateStream(
                prompt: 'Hi',
                config: config,
                ragEnabled: false,
              )
              .toList())
          .join();
      expect(reply, contains('Fallback OK'));
      expect(completionCalls, equals(2));
    });
  });
}
