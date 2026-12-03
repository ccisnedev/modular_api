import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:modular_api/modular_api.dart';
import 'package:test/test.dart';

// ADR-0003: plugin routes are first-class in OpenAPI and metrics.

class BinaryPlugin implements Plugin {
  @override
  PluginManifest get manifest => const PluginManifest(
        id: 'test.binary',
        displayName: 'Test Binary Plugin',
        version: '1.0.0',
        hostApiVersion: hostApiVersion,
      );

  @override
  void setup(PluginHost host) {
    host.registerRoute(
      PluginRoute(
        id: 'binary.photo.get',
        method: 'GET',
        path: '/binaries/photo',
        visibility: 'custom',
        openapi: {
          'summary': 'Returns the binary of a photo',
          'parameters': [
            {
              'name': 'name',
              'in': 'query',
              'required': true,
              'schema': {'type': 'string'},
            },
          ],
          'responses': {
            '200': {
              'description': 'Photo found',
              'content': {
                'image/jpeg': {
                  'schema': {'type': 'string', 'format': 'binary'},
                },
              },
            },
            '404': {'description': 'Photo not found'},
          },
        },
        handler: (context) => Response.ok(
          [0xff, 0xd8, 0xff, 0xe0],
          headers: {'content-type': 'image/jpeg'},
        ),
      ),
    );

    host.registerRoute(
      PluginRoute(
        id: 'binary.undocumented.get',
        method: 'GET',
        path: '/binaries/undocumented',
        visibility: 'custom',
        handler: (context) => Response.ok('ok'),
      ),
    );
  }
}

class ObserverPlugin implements Plugin, ValidatingPlugin {
  List<RegisteredPluginRouteView> captured = [];

  @override
  PluginManifest get manifest => const PluginManifest(
        id: 'test.observer',
        displayName: 'Test Observer Plugin',
        version: '1.0.0',
        hostApiVersion: hostApiVersion,
      );

  @override
  void setup(PluginHost host) {
    // no routes
  }

  @override
  List<PluginValidationResult> validate(PluginHost host) {
    captured = host.routes();
    return [];
  }
}

void main() {
  group('Plugin OpenAPI contributions (ADR-0003)', () {
    test('documents plugin routes that declare an openapi operation', () async {
      final api = ModularApi(
        basePath: '/api',
        title: 'ADR3',
        version: '1.0.0',
        docs: const DocsExposure.public(),
      )..plugin(BinaryPlugin());

      final server = await api.serve(port: 0);
      addTearDown(() => server.close(force: true));

      final spec = await http.get(
        Uri.parse('http://localhost:${server.port}/api/openapi.json'),
      );
      expect(spec.statusCode, 200);

      final body = jsonDecode(spec.body) as Map<String, dynamic>;
      final paths = (body['paths'] ?? {}) as Map<String, dynamic>;
      final pathItem = paths['/api/binaries/photo'] as Map<String, dynamic>?;
      expect(pathItem, isNotNull);

      final operation = pathItem!['get'] as Map<String, dynamic>?;
      expect(operation, isNotNull);
      expect(operation!['summary'], 'Returns the binary of a photo');
      final responses = operation['responses'] as Map<String, dynamic>;
      final ok = responses['200'] as Map<String, dynamic>;
      final content = ok['content'] as Map<String, dynamic>;
      final jpeg = content['image/jpeg'] as Map<String, dynamic>;
      final schema = jpeg['schema'] as Map<String, dynamic>;
      expect(schema['format'], 'binary');
    });

    test(
        'does not document plugin routes without an openapi operation, '
        'nor operational routes', () async {
      final api = ModularApi(
        basePath: '/api',
        title: 'ADR3',
        version: '1.0.0',
        docs: const DocsExposure.public(),
      )..plugin(BinaryPlugin());

      final server = await api.serve(port: 0);
      addTearDown(() => server.close(force: true));

      final spec = await http.get(
        Uri.parse('http://localhost:${server.port}/api/openapi.json'),
      );
      expect(spec.statusCode, 200);

      final body = jsonDecode(spec.body) as Map<String, dynamic>;
      final paths = (body['paths'] ?? {}) as Map<String, dynamic>;
      expect(paths['/api/binaries/undocumented'], isNull);
      expect(paths['/api/health'], isNull);
      expect(paths['/api/openapi.json'], isNull);
    });

    test('exposes registered plugin routes through the host routes() view',
        () async {
      final observer = ObserverPlugin();
      final api = ModularApi(basePath: '/api', title: 'ADR3', version: '1.0.0')
        ..plugin(BinaryPlugin())
        ..plugin(observer);

      final server = await api.serve(port: 0);
      addTearDown(() => server.close(force: true));

      final photoRoute = observer.captured
          .where((route) => route.path == '/api/binaries/photo')
          .toList();
      expect(photoRoute, hasLength(1));
      expect(photoRoute.single.pluginId, 'test.binary');
      expect(photoRoute.single.method, 'GET');
      expect(photoRoute.single.visibility, 'custom');
      expect(photoRoute.single.openapi?['summary'],
          'Returns the binary of a photo');
    });

    test(
        'labels plugin routes with their real path in http_requests_total '
        '(not UNMATCHED)', () async {
      final api = ModularApi(
        basePath: '/api',
        title: 'ADR3',
        version: '1.0.0',
        metrics: const MetricsExposure.public(),
      )..plugin(BinaryPlugin());

      final server = await api.serve(port: 0);
      addTearDown(() => server.close(force: true));

      final baseUrl = 'http://localhost:${server.port}';
      final first = await http.get(Uri.parse('$baseUrl/api/binaries/photo'));
      expect(first.statusCode, 200);
      final second = await http.get(Uri.parse('$baseUrl/api/binaries/photo'));
      expect(second.statusCode, 200);

      final metrics = await http.get(Uri.parse('$baseUrl/api/metrics'));
      expect(metrics.statusCode, 200);
      expect(metrics.body, contains('route="/api/binaries/photo"'));
      expect(
        metrics.body,
        isNot(matches(RegExp(r'route="UNMATCHED"[^\n]*status_code="200"'))),
      );
    });
  });
}
