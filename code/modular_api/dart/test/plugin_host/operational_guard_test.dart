// Protected operational endpoints: the guard, its status codes and the OperationalRequest it receives
// (issue #90 phase B, ADR-0007).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:modular_api/modular_api.dart';
import 'package:modular_api/src/core/operational_guard.dart'
    show operationalHeadersFrom;
import 'package:test/test.dart';

class Raw {
  final int status;

  /// Lowercase name to every value received.
  final Map<String, List<String>> headers;
  final String body;

  Raw(this.status, this.headers, this.body);

  String? header(String name) {
    final values = headers[name.toLowerCase()];
    return values?.join(', ');
  }
}

/// Writes the request line and headers byte for byte, so a header can be repeated and nothing is
/// normalized on the client side.
Future<Raw> rawRequest(
  HttpServer server,
  String method,
  String path, {
  List<String> headers = const [],
}) async {
  final socket = await Socket.connect('127.0.0.1', server.port);
  socket.write([
    '$method $path HTTP/1.1',
    'Host: 127.0.0.1',
    ...headers,
    'Connection: close',
    '',
    '',
  ].join('\r\n'));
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
  final lines = head.split('\r\n');
  final parsed = <String, List<String>>{};
  for (final line in lines.skip(1)) {
    final colon = line.indexOf(':');
    if (colon < 0) continue;
    parsed
        .putIfAbsent(line.substring(0, colon).toLowerCase(), () => [])
        .add(line.substring(colon + 1).trim());
  }
  return Raw(int.parse(lines.first.split(' ')[1]), parsed, body);
}

bool isDocumentation(String body) =>
    body.contains('DocsUI.init') ||
    body.contains(RegExp(r'"openapi":\s*"3')) ||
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

class _Capture implements Stdout {
  final buffer = StringBuffer();

  @override
  void writeln([Object? object = '']) => buffer.writeln(object);

  @override
  void write(Object? object) => buffer.write(object);

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class Served {
  final HttpServer server;
  final String out;
  Served(this.server, this.out);
}

Future<Served> serveApi({
  DocsExposure? docs,
  HealthOptions? health = const HealthOptions(details: HealthDetails.never),
  MetricsExposure? metrics,
  bool? metricsEnabled,
  String? metricsPath,
  String? operationalChallenge,
  bool failing = false,
}) async {
  final out = _Capture();
  final err = _Capture();
  final server = await IOOverrides.runZoned(
    () {
      final api = ModularApi(
        basePath: '/api',
        title: 'Guarded',
        version: '1.2.3',
        docs: docs,
        health: health,
        metrics: metrics,
        // ignore: deprecated_member_use_from_same_package
        metricsEnabled: metricsEnabled,
        // ignore: deprecated_member_use_from_same_package
        metricsPath: metricsPath,
        operationalChallenge: operationalChallenge,
      );
      if (failing) api.addHealthCheck(_FailingCheck());
      return api.serve(port: 0, ip: InternetAddress.loopbackIPv4);
    },
    stdout: () => out,
    stderr: () => err,
  );
  addTearDown(() => server.close(force: true));
  return Served(server, out.buffer.toString());
}

OperationalGuard always(GuardResult result) => (_) => result;

/// Allows only `X-Api-Key: secret`; anything else is unauthenticated with a challenge.
GuardResult apiKeyGuard(OperationalRequest req) => req.headers.get('x-api-key') == 'secret'
    ? const GuardResult.allow()
    : const GuardResult.unauthenticated(challenge: 'ApiKey realm="ops"');

const docPaths = ['/api/docs', '/api/openapi.json', '/api/openapi.yaml'];
const secret = ['X-Api-Key: secret'];

void main() {
  group('docs: protected', () {
    test('serves the UI, the JSON and the YAML when the guard allows, with no-store', () async {
      final s = await serveApi(docs: DocsExposure.protected(authorize: apiKeyGuard));
      for (final path in docPaths) {
        final res = await rawRequest(s.server, 'GET', path, headers: secret);
        expect(res.status, 200, reason: path);
        expect(isDocumentation(res.body), isTrue, reason: path);
        expect(res.header('cache-control'), 'no-store', reason: path);
      }
    });

    test("answers unauthenticated with 401 and the guard's challenge, and no content", () async {
      final s = await serveApi(docs: DocsExposure.protected(authorize: apiKeyGuard));
      for (final method in ['GET', 'HEAD']) {
        for (final path in docPaths) {
          final res = await rawRequest(s.server, method, path,
              headers: ['X-Api-Key: wrong']);
          expect(res.status, 401, reason: '$method $path');
          expect(res.header('www-authenticate'), 'ApiKey realm="ops"');
          expect(res.header('cache-control'), 'no-store');
          expect(isDocumentation(res.body), isFalse);
          if (method == 'GET') {
            expect(res.body, '{"error":"Unauthorized"}');
          }
        }
      }
    });

    test('uses operationalChallenge when the guard gives no challenge', () async {
      final s = await serveApi(
        docs: DocsExposure.protected(
            authorize: always(const GuardResult.unauthenticated())),
        operationalChallenge: 'Bearer realm="ops"',
      );
      final res = await rawRequest(s.server, 'GET', '/api/openapi.json');
      expect(res.status, 401);
      expect(res.header('www-authenticate'), 'Bearer realm="ops"');
    });

    test("prefers the guard's challenge over operationalChallenge", () async {
      final s = await serveApi(
        docs: DocsExposure.protected(
            authorize: always(
                const GuardResult.unauthenticated(challenge: 'Basic realm="docs"'))),
        operationalChallenge: 'Bearer realm="ops"',
      );
      final res = await rawRequest(s.server, 'GET', '/api/docs');
      expect(res.header('www-authenticate'), 'Basic realm="docs"');
    });

    test('never sends a 401 without WWW-Authenticate: no valid challenge gives 500 and no content', () async {
      for (final result in const [
        GuardResult.unauthenticated(),
        GuardResult.unauthenticated(challenge: ''),
        GuardResult.unauthenticated(challenge: '   '),
        GuardResult.unauthenticated(challenge: 'Bearer\r\nX-Injected: 1'),
      ]) {
        final s = await serveApi(docs: DocsExposure.protected(authorize: always(result)));
        for (final path in docPaths) {
          final res = await rawRequest(s.server, 'GET', path);
          expect(res.status, 500, reason: path);
          expect(res.header('www-authenticate'), isNull);
          expect(res.header('x-injected'), isNull);
          expect(isDocumentation(res.body), isFalse);
        }
      }
    });

    test('answers forbidden with 403, no-store and no WWW-Authenticate', () async {
      final s = await serveApi(
          docs: DocsExposure.protected(authorize: always(const GuardResult.forbidden())));
      for (final path in docPaths) {
        final res = await rawRequest(s.server, 'GET', path);
        expect(res.status, 403, reason: path);
        expect(res.body, '{"error":"Forbidden"}');
        expect(res.header('www-authenticate'), isNull);
        expect(res.header('cache-control'), 'no-store');
      }
    });

    test('answers notFound exactly like DocsExposure.off()', () async {
      final off = await serveApi(docs: const DocsExposure.off());
      final hidden = await serveApi(
          docs: DocsExposure.protected(authorize: always(const GuardResult.notFound())));
      for (final method in ['GET', 'HEAD']) {
        for (final path in docPaths) {
          final expected = await rawRequest(off.server, method, path);
          final res = await rawRequest(hidden.server, method, path);
          expect(res.status, 404, reason: '$method $path');
          expect(res.status, expected.status);
          expect(res.body, expected.body);
          expect(res.header('content-type'), expected.header('content-type'));
          expect(res.header('content-length'), expected.header('content-length'));
          expect(res.header('cache-control'), expected.header('cache-control'));
          expect(res.header('www-authenticate'), isNull);
        }
      }
    });

    test('answers 500 with no content when the guard throws or returns something that is not a GuardResult', () async {
      final broken = <OperationalGuard>[
        (_) => throw StateError('token service down'),
        (_) async => throw StateError('token service down'),
        (_) => Future<GuardResult>.error(StateError('token service down')),
        (_) => (null as dynamic) as GuardResult,
        (_) => (true as dynamic) as GuardResult,
      ];
      for (final authorize in broken) {
        final s = await serveApi(docs: DocsExposure.protected(authorize: authorize));
        for (final path in docPaths) {
          final res = await rawRequest(s.server, 'GET', path);
          expect(res.status, 500, reason: path);
          expect(isDocumentation(res.body), isFalse);
          expect(res.body, isNot(contains('token service down')));
        }
      }
    });

    test('guards every path variant that reaches a docs route', () async {
      final s = await serveApi(
          docs: DocsExposure.protected(authorize: always(const GuardResult.forbidden())));
      const variants = [
        '/api/docs', '/api/docs/', '/api/DOCS', '/api//docs', '//api/docs', '/api/docs?x=1',
        '/api/docs/index.html',
        '/api/openapi.json', '/api/OPENAPI.JSON', '/api/openapi.json/', '/api/openapi.yaml',
        '/api/OpenAPI.yaml', '/api%2Fdocs', '/api/%2Fdocs', '/api%252Fdocs', '/docs',
        '/openapi.json',
      ];
      for (final method in ['GET', 'HEAD']) {
        for (final path in variants) {
          final res = await rawRequest(s.server, method, path);
          expect([403, 404], contains(res.status), reason: '$method $path -> ${res.status}');
          expect(isDocumentation(res.body), isFalse, reason: '$method $path');
        }
      }
    });

    test('with ui: false guards the JSON and the YAML and does not register /docs', () async {
      final s = await serveApi(
          docs: DocsExposure.protected(authorize: apiKeyGuard, ui: false));
      expect((await rawRequest(s.server, 'GET', '/api/docs', headers: secret)).status, 404);
      expect((await rawRequest(s.server, 'GET', '/api/openapi.json')).status, 401);
      expect(
          (await rawRequest(s.server, 'GET', '/api/openapi.json', headers: secret)).status,
          200);
    });
  });

  group('health.details: protected', () {
    test('returns the full document to an allowed caller', () async {
      final s = await serveApi(
        docs: const DocsExposure.off(),
        health: HealthOptions.protected(authorize: apiKeyGuard),
        failing: true,
      );
      final res = await rawRequest(s.server, 'GET', '/api/health', headers: secret);
      expect(res.status, 503);
      expect(res.header('cache-control'), 'no-store');
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      expect(body['version'], '1.2.3');
      expect((body['checks'] as Map)['database']['output'], contains('ECONNREFUSED'));
    });

    test('returns only the status, with the normal 200/503 and never 401/403/404, to anyone else', () async {
      for (final decision in const [
        GuardResult.unauthenticated(challenge: 'Bearer'),
        GuardResult.unauthenticated(),
        GuardResult.forbidden(),
        GuardResult.notFound(),
      ]) {
        final failing = await serveApi(
          docs: const DocsExposure.off(),
          health: HealthOptions.protected(authorize: always(decision)),
          failing: true,
        );
        final down = await rawRequest(failing.server, 'GET', '/api/health');
        expect(down.status, 503);
        expect(jsonDecode(down.body), {'status': 'fail'});
        expect(down.header('www-authenticate'), isNull);
        expect(down.header('cache-control'), 'no-store');

        final healthy = await serveApi(
          docs: const DocsExposure.off(),
          health: HealthOptions.protected(authorize: always(decision)),
        );
        final up = await rawRequest(healthy.server, 'GET', '/api/health');
        expect(up.status, 200);
        expect(jsonDecode(up.body), {'status': 'pass'});
      }
    });

    test('returns only the status when the guard throws', () async {
      final s = await serveApi(
        docs: const DocsExposure.off(),
        health: HealthOptions.protected(authorize: (_) => throw StateError('boom')),
        failing: true,
      );
      final res = await rawRequest(s.server, 'GET', '/api/health');
      expect(res.status, 503);
      expect(jsonDecode(res.body), {'status': 'fail'});
      expect(res.body, isNot(contains('boom')));
    });
  });

  group('metrics', () {
    test('protected: 401 without credentials, the exposition with them', () async {
      final s = await serveApi(
        docs: const DocsExposure.off(),
        metrics: MetricsExposure.protected(authorize: apiKeyGuard),
      );
      final denied = await rawRequest(s.server, 'GET', '/api/metrics');
      expect(denied.status, 401);
      expect(denied.body, isNot(contains('http_requests_total')));
      final allowed =
          await rawRequest(s.server, 'GET', '/api/metrics', headers: secret);
      expect(allowed.status, 200);
      expect(allowed.body, contains('http_requests_total'));
      expect(allowed.header('cache-control'), 'no-store');
    });

    test('public with a custom path', () async {
      final s = await serveApi(
        docs: const DocsExposure.off(),
        metrics: const MetricsExposure.public(path: '/prom'),
      );
      expect((await rawRequest(s.server, 'GET', '/api/prom')).body,
          contains('http_requests_total'));
      expect((await rawRequest(s.server, 'GET', '/api/metrics')).status, 404);
    });

    test('off registers nothing', () async {
      final s = await serveApi(
        docs: const DocsExposure.off(),
        metrics: const MetricsExposure.off(),
      );
      expect((await rawRequest(s.server, 'GET', '/api/metrics')).status, 404);
    });

    test('the deprecated metricsEnabled and metricsPath still work as public metrics', () async {
      final s = await serveApi(
        docs: const DocsExposure.off(),
        metricsEnabled: true,
        metricsPath: '/m',
      );
      expect((await rawRequest(s.server, 'GET', '/api/m')).body,
          contains('http_requests_total'));
    });
  });

  group('OperationalRequest', () {
    Future<OperationalRequest> capture(
      String method,
      String path,
      List<String> headers,
    ) async {
      OperationalRequest? seen;
      final s = await serveApi(
        docs: DocsExposure.protected(authorize: (req) {
          seen = req;
          return const GuardResult.allow();
        }),
      );
      final res = await rawRequest(s.server, method, path, headers: headers);
      expect(res.status, 200);
      expect(seen, isNotNull);
      return seen!;
    }

    test('carries the method, the path without the query, and case-insensitive multi-valued headers', () async {
      final req = await capture('GET', '/api/openapi.json?token=leak', [
        'X-Api-Key: first',
        'x-api-key: second',
        'X-Client-Identity: CN=scraper, O=ops',
      ]);
      expect(req.method, 'GET');
      expect(req.path, '/api/openapi.json');
      expect(req.headers.get('X-API-KEY'), 'first');
      expect(req.headers.getAll('x-Api-Key'), ['first', 'second']);
      // A comma inside one header line stays one value.
      expect(req.headers.getAll('x-client-identity'), ['CN=scraper, O=ops']);
      expect(req.headers.get('authorization'), isNull);
      expect(req.headers.getAll('authorization'), isEmpty);
    });

    test('reports HEAD as the method', () async {
      final req = await capture('HEAD', '/api/openapi.json', const []);
      expect(req.method, 'HEAD');
    });

    test('remoteAddress is the direct peer and ignores X-Forwarded-For and Forwarded', () async {
      final req = await capture('GET', '/api/openapi.json', [
        'X-Forwarded-For: 10.9.8.7',
        'Forwarded: for=10.9.8.7',
        'X-Real-IP: 10.9.8.7',
      ]);
      expect(['127.0.0.1', '::ffff:127.0.0.1'], contains(req.remoteAddress));
    });

    test('headers return copies, so a guard cannot change what another guard sees', () {
      final headers = operationalHeadersFrom({
        'a': ['1', '2']
      });
      headers.getAll('A').add('3');
      expect(headers.getAll('a'), ['1', '2']);
    });
  });

  group('startup log', () {
    test('reports protected endpoints', () async {
      final s = await serveApi(
        docs: DocsExposure.protected(authorize: apiKeyGuard, ui: false),
        health: HealthOptions.protected(authorize: apiKeyGuard),
        metrics: MetricsExposure.protected(authorize: apiKeyGuard),
      );
      expect(
          s.out,
          contains(
              'Operational endpoints: docs=protected(spec only) health.details=protected metrics=protected'));
    });

    test('reports public metrics and protected docs with UI', () async {
      final s = await serveApi(
        docs: DocsExposure.protected(authorize: apiKeyGuard),
        metrics: const MetricsExposure.public(),
      );
      expect(
          s.out,
          contains(
              'Operational endpoints: docs=protected health.details=never metrics=public'));
    });
  });

  group('invalid options', () {
    ModularApi build({
      MetricsExposure? metrics,
      bool? metricsEnabled,
      String? metricsPath,
      String? operationalChallenge,
    }) =>
        ModularApi(
          docs: const DocsExposure.off(),
          health: const HealthOptions(details: HealthDetails.never),
          metrics: metrics,
          // ignore: deprecated_member_use_from_same_package
          metricsEnabled: metricsEnabled,
          // ignore: deprecated_member_use_from_same_package
          metricsPath: metricsPath,
          operationalChallenge: operationalChallenge,
        );

    test('metrics cannot be combined with the deprecated metricsEnabled or metricsPath', () {
      expect(() => build(metrics: const MetricsExposure.public(), metricsEnabled: true),
          throwsArgumentError);
      expect(() => build(metrics: const MetricsExposure.off(), metricsEnabled: false),
          throwsArgumentError);
      expect(() => build(metrics: const MetricsExposure.public(), metricsPath: '/m'),
          throwsArgumentError);
    });

    test('an empty metrics path throws', () {
      expect(() => build(metrics: const MetricsExposure.public(path: '')),
          throwsArgumentError);
      expect(() => build(metrics: const MetricsExposure.public(path: '  ')),
          throwsArgumentError);
      expect(() => build(metricsEnabled: true, metricsPath: ''), throwsArgumentError);
    });

    test('operationalChallenge must be a non-empty single line', () {
      for (final bad in ['', '   ', 'Bearer\r\nX: 1', 'Bearer\nrealm', 'Bear\u0000er']) {
        expect(() => build(operationalChallenge: bad), throwsArgumentError,
            reason: bad.codeUnits.toString());
      }
      expect(() => build(operationalChallenge: 'Bearer realm="ops"'), returnsNormally);
    });

    test('a valid metrics option and no challenge construct', () {
      expect(() => build(metrics: const MetricsExposure.public(path: '/prom')),
          returnsNormally);
    });
  });
}
