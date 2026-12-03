// Liveness and readiness probes: /health/live and /health/ready (issue #92).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:modular_api/modular_api.dart';
import 'package:test/test.dart';

class _Capture implements Stdout {
  final buffer = StringBuffer();

  @override
  void writeln([Object? object = '']) => buffer.writeln(object);

  @override
  void write(Object? object) => buffer.write(object);

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Fixed extends HealthCheck {
  @override
  final String name;
  final HealthStatus status;
  int calls = 0;

  _Fixed(this.name, this.status);

  @override
  Future<HealthCheckResult> check() async {
    calls++;
    return HealthCheckResult(status: status, output: '$name output');
  }
}

/// A dependency that never answers: only its timeout ends the evaluation.
class _Hanging extends HealthCheck {
  int calls = 0;

  @override
  String get name => 'hanging';

  @override
  Duration get timeout => const Duration(seconds: 10);

  @override
  Future<HealthCheckResult> check() {
    calls++;
    return Completer<HealthCheckResult>().future;
  }
}

typedef Res = ({int status, Map<String, String> headers, String body});

class Served {
  final HttpServer server;
  final String out;
  Served(this.server, this.out);

  Future<Res> get(String path,
      {Map<String, String> headers = const {}}) async {
    final client = HttpClient();
    try {
      final req = await client
          .getUrl(Uri.parse('http://127.0.0.1:${server.port}$path'));
      headers.forEach(req.headers.set);
      final res = await req.close();
      final body = await utf8.decodeStream(res);
      final h = <String, String>{};
      res.headers.forEach((k, v) => h[k] = v.join(', '));
      return (status: res.statusCode, headers: h, body: body);
    } finally {
      client.close(force: true);
    }
  }
}

Future<Served> serveApi({
  HealthOptions? health,
  List<HealthCheck> checks = const [],
  MetricsExposure? metrics,
}) async {
  final out = _Capture();
  final err = _Capture();
  final server = await IOOverrides.runZoned(
    () {
      final api = ModularApi(
        basePath: '/api',
        title: 'Probes',
        version: '3.0.0',
        health: health,
        metrics: metrics,
      );
      checks.forEach(api.addHealthCheck);
      return api.serve(port: 0, ip: InternetAddress.loopbackIPv4);
    },
    stdout: () => out,
    stderr: () => err,
  );
  addTearDown(() => server.close(force: true));
  return Served(server, out.buffer.toString());
}

Map<String, dynamic> json(String body) =>
    jsonDecode(body) as Map<String, dynamic>;

void main() {
  group('health.probes', () {
    test('registers neither route by default', () async {
      final s = await serveApi();
      expect((await s.get('/api/health/live')).status, 404);
      expect((await s.get('/api/health/ready')).status, 404);
      expect((await s.get('/api/health')).status, 200);
    });

    test('/health/live never runs the checks: 200 while a check fails or hangs',
        () async {
      final failing = _Fixed('database', HealthStatus.fail);
      final hanging = _Hanging();
      final s = await serveApi(
        health: const HealthOptions(probes: true),
        checks: [failing, hanging],
      );
      final watch = Stopwatch()..start();
      final live = await s.get('/api/health/live');
      expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
      expect(live.status, 200);
      expect(live.headers['content-type'], contains('application/health+json'));
      expect(json(live.body), {'status': 'pass'});
      expect(failing.calls, 0);
      expect(hanging.calls, 0);
    });

    test(
        '/health/ready answers 503 when a check fails and 200 otherwise, like /health',
        () async {
      final failed = await serveApi(
        health: const HealthOptions(probes: true),
        checks: [_Fixed('database', HealthStatus.fail)],
      );
      final ready = await failed.get('/api/health/ready');
      expect(ready.status, 503);
      expect(json(ready.body), {'status': 'fail'});
      expect((await failed.get('/api/health')).status, 503);

      final warned = await serveApi(
        health: const HealthOptions(probes: true),
        checks: [_Fixed('cache', HealthStatus.warn)],
      );
      final ok = await warned.get('/api/health/ready');
      expect(ok.status, 200);
      expect(json(ok.body), {'status': 'warn'});
    });

    test(
        'follows details: always (live without checks, ready with the full document)',
        () async {
      final s = await serveApi(
        health:
            const HealthOptions(probes: true, details: HealthDetails.always),
        checks: [_Fixed('database', HealthStatus.fail)],
      );
      final live = json((await s.get('/api/health/live')).body);
      expect(live['status'], 'pass');
      expect(live['version'], '3.0.0');
      expect(live['releaseId'], isA<String>());
      expect(live.containsKey('checks'), isFalse);
      final ready = json((await s.get('/api/health/ready')).body);
      expect(ready['version'], '3.0.0');
      expect((ready['checks'] as Map)['database']['output'], 'database output');
    });

    test('follows details: never (status only, no check name or output)',
        () async {
      final s = await serveApi(
        health: const HealthOptions(probes: true, details: HealthDetails.never),
        checks: [_Fixed('database', HealthStatus.fail)],
      );
      final ready = await s.get('/api/health/ready');
      expect(ready.body, isNot(contains('database')));
      expect(ready.body, isNot(contains('3.0.0')));
      expect((await s.get('/api/health/live')).body, isNot(contains('3.0.0')));
    });

    test(
        'with protected details, probes stay public and the guard only decides the detail',
        () async {
      final s = await serveApi(
        health: HealthOptions.protected(
          probes: true,
          authorize: (req) => req.headers.get('x-ops-key') == 'k'
              ? const GuardResult.allow()
              : const GuardResult.forbidden(),
        ),
        checks: [_Fixed('database', HealthStatus.pass)],
      );
      for (final path in ['/api/health/live', '/api/health/ready']) {
        final anonymous = await s.get(path);
        expect(anonymous.status, 200, reason: path);
        expect(json(anonymous.body), {'status': 'pass'}, reason: path);
        expect(anonymous.headers['cache-control'], 'no-store', reason: path);

        final allowed = await s.get(path, headers: {'x-ops-key': 'k'});
        expect(allowed.status, 200, reason: path);
        expect(json(allowed.body)['version'], '3.0.0', reason: path);
        expect(allowed.headers['cache-control'], 'no-store', reason: path);
      }
    });

    test(
        'prints the probe URLs at startup and keeps them out of the HTTP metrics',
        () async {
      final s = await serveApi(
        health: const HealthOptions(probes: true),
        metrics: const MetricsExposure.public(),
      );
      await s.get('/api/health/live');
      await s.get('/api/health/ready');
      final metrics = await s.get('/api/metrics');
      expect(metrics.body, isNot(contains('/health/live')));
      expect(metrics.body, isNot(contains('/health/ready')));
      expect(
          s.out,
          contains(
              'Liveness → http://localhost:${s.server.port}/api/health/live'));
      expect(
          s.out,
          contains(
              'Readiness → http://localhost:${s.server.port}/api/health/ready'));
    });

    test('prints no probe URL when probes are off', () async {
      final s = await serveApi();
      expect(s.out, isNot(contains('Liveness')));
      expect(s.out, isNot(contains('Readiness')));
    });
  });
}
