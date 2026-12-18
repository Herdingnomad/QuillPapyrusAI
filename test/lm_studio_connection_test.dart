import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:quill_papyrus_ai/models/ai_model_config.dart';
import 'package:quill_papyrus_ai/services/ai_service.dart';

void main() {
  group('LM Studio Desktop Connection', () {
    test('normalizeLmStudioUrl normalizes bare IPs, ports, and /v1 suffixes', () {
      expect(AiModelConfig.normalizeLmStudioUrl(''), 'http://127.0.0.1:1234');
      expect(AiModelConfig.normalizeLmStudioUrl('192.168.1.42'), 'http://192.168.1.42:1234');
      expect(AiModelConfig.normalizeLmStudioUrl('192.168.1.42:8080'), 'http://192.168.1.42:8080');
      expect(AiModelConfig.normalizeLmStudioUrl('http://localhost:1234/v1/'), 'http://localhost:1234');
      expect(
        AiModelConfig.normalizeLmStudioUrl('https://10.0.0.5:4444/v1/chat/completions'),
        'https://10.0.0.5:4444',
      );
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
  });
}
