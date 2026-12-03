// Exposure of /docs, /openapi.json, /openapi.yaml and the detail of /health (issue #90, ADR-0007).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:modular_api/modular_api.dart';
import 'package:test/test.dart';

/// Sends the request line byte for byte over a raw socket: no client-side normalization of `//`,
/// case or percent-encoding.
Future<({int status, String body})> rawRequest(
  HttpServer server,
  String method,
  String path,
) async {
  final socket = await Socket.connect('127.0.0.1', server.port);
  socket.write('$method $path HTTP/1.1\r\n'
      'Host: 127.0.0.1\r\n'
      'Connection: close\r\n\r\n');
  await socket.flush();
  final bytes = <int>[];
  await for (final chunk in socket) {
    bytes.addAll(chunk);
  }
  socket.destroy();
  final text = utf8.decode(bytes, allowMalformed: true);
  final split = text.indexOf('\r\n\r\n');
  final head = split < 0 ? text : text.substring(0, split);
  final body = split < 0 ? '' : text.substring(split + 4);
  final status = int.parse(head.split(' ')[1]);
  return (status: status, body: body);
}

/// True when the body carries documentation content: the docs page or an OpenAPI document.
/// A 404 body may echo the requested path, so the path itself is not a marker.
bool isDocumentation(String body) =>
    body.contains('DocsUI.init') ||
    body.contains('"openapi":"3') ||
    body.contains('openapi: 3');

class _FailingCheck extends HealthCheck {
  @override
  String get name => 'database';

  @override
  Future<HealthCheckResult> check() async => const HealthCheckResult(
        status: HealthStatus.fail,
        output: 'connect ECONNREFUSED db-internal.example:5432',
      );
}

/// Collects what is written to stdout or stderr.
class _Capture implements Stdout {
  final buffer = StringBuffer();

  @override
  void writeln([Object? object = '']) => buffer.writeln(object);

  @override
  void write(Object? object) => buffer.write(object);

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class ServedApi {
  final HttpServer server;
  final String out;
  final String err;
  ServedApi(this.server, this.out, this.err);
}

/// Builds and serves an API while capturing what serve() prints.
Future<ServedApi> serveApi(
  ModularApi Function() build,
) async {
  final out = _Capture();
  final err = _Capture();
  final server = await IOOverrides.runZoned(
    () => build().serve(port: 0, ip: InternetAddress.loopbackIPv4),
    stdout: () => out,
    stderr: () => err,
  );
  addTearDown(() => server.close(force: true));
  return ServedApi(server, out.buffer.toString(), err.buffer.toString());
}

ModularApi api({
  DocsExposure? docs,
  HealthOptions? health,
  bool metricsEnabled = false,
  bool failing = false,
}) {
  final a = ModularApi(
    basePath: '/api',
    title: 'Exposure',
    version: '1.2.3',
    docs: docs,
    health: health,
    metricsEnabled: metricsEnabled,
  );
  if (failing) a.addHealthCheck(_FailingCheck());
  return a;
}

const docPathVariants = [
  '/api/docs',
  '/api/docs/',
  '/api/DOCS',
  '/api/Docs',
  '/api//docs',
  '//api/docs',
  '/api/docs/index.html',
  '/api/docs/swagger-ui.css',
  '/api/docs?x=1',
  '/api/openapi.json',
  '/api/openapi.json/',
  '/api/OPENAPI.JSON',
  '/api//openapi.json',
  '/api/openapi.yaml',
  '/api/openapi.yaml/',
  '/api/OpenAPI.yaml',
  '/api%2Fdocs',
  '/api/%2Fdocs',
  '/api%2Fopenapi.json',
  '/api%252Fdocs',
  '/api/%252Fopenapi.json',
  '/docs',
  '/openapi.json',
];

void main() {
  group('docs: DocsExposure.off()', () {
    test('never serves documentation on any path variant', () async {
      final s = await serveApi(() => api(
            docs: const DocsExposure.off(),
            health: const HealthOptions(details: HealthDetails.never),
          ));
      for (final method in ['GET', 'HEAD']) {
        for (final path in docPathVariants) {
          final res = await rawRequest(s.server, method, path);
          expect(res.status, 404, reason: '$method $path');
          expect(isDocumentation(res.body), isFalse, reason: '$method $path');
        }
      }
    });

    test('still serves /health', () async {
      final s = await serveApi(() => api(
            docs: const DocsExposure.off(),
            health: const HealthOptions(details: HealthDetails.never),
          ));
      expect((await rawRequest(s.server, 'GET', '/api/health')).status, 200);
    });
  });

  group('docs: DocsExposure.public()', () {
    test('serves the UI, the JSON and the YAML', () async {
      final s = await serveApi(() => api(
            docs: const DocsExposure.public(),
            health: const HealthOptions(details: HealthDetails.never),
          ));
      final docs = await rawRequest(s.server, 'GET', '/api/docs');
      expect(docs.status, 200);
      expect(docs.body, contains('/api/openapi.json'));
      expect((await rawRequest(s.server, 'GET', '/api/openapi.json')).status, 200);
      expect((await rawRequest(s.server, 'GET', '/api/openapi.yaml')).status, 200);
    });

    test('with ui: false serves the JSON and the YAML but not the UI', () async {
      final s = await serveApi(() => api(
            docs: const DocsExposure.public(ui: false),
            health: const HealthOptions(details: HealthDetails.never),
          ));
      final docs = await rawRequest(s.server, 'GET', '/api/docs');
      expect(docs.status, 404);
      expect(isDocumentation(docs.body), isFalse);
      final json = await rawRequest(s.server, 'GET', '/api/openapi.json');
      expect(json.status, 200);
      expect((jsonDecode(json.body) as Map)['openapi'], '3.0.0');
      expect((await rawRequest(s.server, 'GET', '/api/openapi.yaml')).body,
          contains('openapi: 3.0.0'));
    });
  });

  group('health.details', () {
    test('never returns only status, with 200 when healthy', () async {
      final s = await serveApi(() => api(
            docs: const DocsExposure.off(),
            health: const HealthOptions(details: HealthDetails.never),
          ));
      final res = await rawRequest(s.server, 'GET', '/api/health');
      expect(res.status, 200);
      expect(res.body.trim(), '{"status":"pass"}');
    });

    test('never returns exactly {"status":"fail"} with 503 when a check fails', () async {
      final s = await serveApi(() => api(
            docs: const DocsExposure.off(),
            health: const HealthOptions(details: HealthDetails.never),
            failing: true,
          ));
      final res = await rawRequest(s.server, 'GET', '/api/health');
      expect(res.status, 503);
      expect(res.body.trim(), '{"status":"fail"}');
      expect(res.body, isNot(contains('ECONNREFUSED')));
      expect(res.body, isNot(contains('database')));
      expect(res.body, isNot(contains('1.2.3')));
    });

    test('never with ui: false public docs still returns only status', () async {
      final s = await serveApi(() => api(
            docs: const DocsExposure.public(ui: false),
            health: const HealthOptions(details: HealthDetails.never),
            failing: true,
          ));
      final res = await rawRequest(s.server, 'GET', '/api/health');
      expect(res.status, 503);
      expect(res.body.trim(), '{"status":"fail"}');
    });

    test('always returns the full document', () async {
      final s = await serveApi(() => api(
            docs: const DocsExposure.off(),
            health: const HealthOptions(details: HealthDetails.always),
            failing: true,
          ));
      final res = await rawRequest(s.server, 'GET', '/api/health');
      expect(res.status, 503);
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      expect(body['version'], '1.2.3');
      expect(body['releaseId'], isNotNull);
      expect((body['checks'] as Map)['database']['output'],
          contains('ECONNREFUSED'));
    });
  });

  group('defaults since 0.9.0', () {
    test('expose no documentation, no metrics and a bare health status', () async {
      final s = await serveApi(() => api());
      for (final path in [
        '/api/docs',
        '/api/openapi.json',
        '/api/openapi.yaml',
        '/api/metrics',
      ]) {
        final res = await rawRequest(s.server, 'GET', path);
        expect(res.status, 404, reason: path);
        expect(res.body, isNot(contains('openapi')), reason: path);
        expect(res.body, isNot(contains('swagger')), reason: path);
      }
      final health = await rawRequest(s.server, 'GET', '/api/health');
      expect(health.status, 200);
      expect(health.body.trim(), '{"status":"pass"}');
      expect(s.err, isNot(contains('#90')));
      expect(s.out,
          contains('docs=off health.details=never metrics=off'));
    });

    test('docs public and health.details always restore the 0.8.x behavior', () async {
      final s = await serveApi(() => api(
            docs: const DocsExposure.public(),
            health: const HealthOptions(details: HealthDetails.always),
          ));
      expect((await rawRequest(s.server, 'GET', '/api/docs')).status, 200);
      expect((await rawRequest(s.server, 'GET', '/api/openapi.json')).status, 200);
      expect((await rawRequest(s.server, 'GET', '/api/openapi.yaml')).status, 200);
      final health = jsonDecode(
          (await rawRequest(s.server, 'GET', '/api/health')).body) as Map;
      expect(health['version'], '1.2.3');
      expect(s.err, isNot(contains('#90')));
    });
  });

  group('startup log', () {
    test('reports the effective exposure and prints no URL for unregistered endpoints', () async {
      final s = await serveApi(() => api(
            docs: const DocsExposure.off(),
            health: const HealthOptions(details: HealthDetails.never),
          ));
      expect(s.out,
          contains('Operational endpoints: docs=off health.details=never metrics=off'));
      expect(s.out, contains('/api/health'));
      expect(s.out, isNot(contains('/api/docs')));
      expect(s.out, isNot(contains('/api/openapi.json')));
      expect(s.out, isNot(contains('/api/openapi.yaml')));
    });

    test('reports spec-only docs and enabled metrics', () async {
      final s = await serveApi(() => api(
            docs: const DocsExposure.public(ui: false),
            health: const HealthOptions(details: HealthDetails.always),
            metricsEnabled: true,
          ));
      expect(
          s.out,
          contains(
              'Operational endpoints: docs=public(spec only) health.details=always metrics=public'));
      expect(s.out, isNot(contains('/api/docs')));
      expect(s.out, contains('/api/openapi.json'));
      expect(s.out, contains('/api/metrics'));
    });

    test('reports public docs with UI', () async {
      final s = await serveApi(() => api(
            docs: const DocsExposure.public(),
            health: const HealthOptions(details: HealthDetails.always),
          ));
      expect(
          s.out,
          contains(
              'Operational endpoints: docs=public health.details=always metrics=off'));
      expect(s.out, contains('/api/docs'));
    });
  });
}
