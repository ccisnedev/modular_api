// Optional management listener for the operational endpoints (issue #93).
import 'dart:convert';
import 'dart:io';

import 'package:modular_api/modular_api.dart';
import 'package:modular_api/src/core/modular_api.dart' show apiRegistry;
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

class _PingInput extends Input {
  _PingInput();
  factory _PingInput.fromJson(Map<String, dynamic> json) => _PingInput();
  @override
  Map<String, dynamic> toJson() => {};
  @override
  Map<String, dynamic> toSchema() => {'type': 'object', 'properties': <String, dynamic>{}};
}

class _PingOutput extends Output {
  _PingOutput();
  @override
  Map<String, dynamic> toJson() => {'ok': true};
  @override
  Map<String, dynamic> toSchema() => {
        'type': 'object',
        'properties': {
          'ok': {'type': 'boolean'},
        },
      };
  @override
  int get statusCode => 200;
}

class _PingUseCase implements UseCase<_PingInput, _PingOutput> {
  @override
  final _PingInput input;
  @override
  ModularLogger? logger;

  _PingUseCase(this.input);
  static _PingUseCase fromJson(Map<String, dynamic> json) =>
      _PingUseCase(_PingInput.fromJson(json));

  @override
  String? validate() => null;

  @override
  Future<_PingOutput> execute() async => _PingOutput();
}

class _Fixed extends HealthCheck {
  final HealthStatus status;
  _Fixed([this.status = HealthStatus.pass]);

  @override
  String get name => 'database';

  @override
  Future<HealthCheckResult> check() async =>
      HealthCheckResult(status: status, output: 'db output');
}

/// Counts its own shutdowns and serves one business route.
class CountingPlugin implements Plugin, ShutdownAwarePlugin {
  int shutdowns = 0;

  @override
  PluginManifest get manifest => const PluginManifest(
        id: 'acme.counting',
        displayName: 'Counting',
        version: '1.0.0',
        hostApiVersion: '>=0.1.0 <0.2.0',
      );

  @override
  void setup(PluginHost host) {
    host.registerRoute(PluginRoute(
      id: 'acme.hello',
      method: 'GET',
      path: '/hello',
      visibility: 'custom',
      handler: (_) => Response.ok('{"hello":"world"}'),
    ));
  }

  @override
  void shutdown() => shutdowns++;
}

typedef Res = ({int status, Map<String, String> headers, String body});

Future<Res> get(HttpServer server, String path,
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

Map<String, dynamic> json(String body) =>
    jsonDecode(body) as Map<String, dynamic>;

/// Resolves with a port nobody listens on.
Future<int> freePort() async {
  final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = probe.port;
  await probe.close();
  return port;
}

Future<bool> canBind(int port) async {
  try {
    final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
    await probe.close();
    return true;
  } on SocketException {
    return false;
  }
}

Future<bool> accepts(int port) async {
  try {
    final socket = await Socket.connect(InternetAddress.loopbackIPv4, port);
    socket.destroy();
    return true;
  } on SocketException {
    return false;
  }
}

class Started {
  final ModularApi api;
  final HttpServer main;
  final String out;
  Started(this.api, this.main, this.out);

  HttpServer get mgmt => api.managementServer!;
}

ModularApi build({
  ManagementListener? management = const ManagementListener(port: 0),
  DocsExposure? docs,
  MetricsExposure? metrics,
  HealthOptions? health,
  CountingPlugin? plugin,
  List<Middleware> middlewares = const [],
  HealthStatus check = HealthStatus.pass,
}) {
  final api = ModularApi(
    basePath: '/api',
    title: 'Management',
    version: '4.0.0',
    docs: docs,
    metrics: metrics,
    health: health,
    management: management,
  );
  api.addHealthCheck(_Fixed(check));
  api.module('demo', (m) {
    m.usecase('ping', _PingUseCase.fromJson,
        method: 'GET',
        inputExample: _PingInput(),
        outputExample: _PingOutput());
  });
  if (plugin != null) api.plugin(plugin);
  middlewares.forEach(api.use);
  return api;
}

Future<Started> start({
  ManagementListener? management = const ManagementListener(port: 0),
  DocsExposure? docs,
  MetricsExposure? metrics,
  HealthOptions? health,
  CountingPlugin? plugin,
  List<Middleware> middlewares = const [],
  HealthStatus check = HealthStatus.pass,
}) async {
  final out = _Capture();
  final api = build(
    management: management,
    docs: docs,
    metrics: metrics,
    health: health,
    plugin: plugin,
    middlewares: middlewares,
    check: check,
  );
  final main = await IOOverrides.runZoned(
    () => api.serve(port: 0, ip: InternetAddress.loopbackIPv4),
    stdout: () => out,
  );
  addTearDown(() async {
    await main.close(force: true);
    await api.managementServer?.close(force: true);
  });
  return Started(api, main, out.buffer.toString());
}

void main() {
  tearDown(apiRegistry.routes.clear);

  group('management listener', () {
    test('is off by default: nothing moves and there is no management server',
        () async {
      final s = await start(
        management: null,
        docs: const DocsExposure.public(),
        metrics: const MetricsExposure.public(),
        health: const HealthOptions(details: HealthDetails.always),
      );
      expect(s.api.managementServer, isNull);
      expect((await get(s.main, '/api/metrics')).status, 200);
      expect((await get(s.main, '/api/docs')).status, 200);
      expect(json((await get(s.main, '/api/health')).body)['version'], '4.0.0');
      expect(s.out, isNot(contains('management')));
      expect(s.out, isNot(contains('status only')));
    });

    test('moves /metrics and the health details to the management listener',
        () async {
      final s = await start(
        metrics: const MetricsExposure.public(),
        health: const HealthOptions(details: HealthDetails.always),
      );
      expect((await get(s.main, '/api/metrics')).status, 404);
      final mainHealth = await get(s.main, '/api/health');
      expect(mainHealth.status, 200);
      expect(json(mainHealth.body), {'status': 'pass'});
      final mgmtHealth = json((await get(s.mgmt, '/api/health')).body);
      expect(mgmtHealth['version'], '4.0.0');
      expect(mgmtHealth['checks'], isNotNull);
      final metrics = await get(s.mgmt, '/api/metrics');
      expect(metrics.status, 200);
      expect(metrics.body, contains('http_requests_total'));
    });

    test('keeps the 503 on the main /health when a check fails', () async {
      final s = await start(
        health: const HealthOptions(details: HealthDetails.always),
        check: HealthStatus.fail,
      );
      final res = await get(s.main, '/api/health');
      expect(res.status, 503);
      expect(json(res.body), {'status': 'fail'});
      expect((await get(s.mgmt, '/api/health')).status, 503);
    });

    test('moves the docs to the management listener by default', () async {
      final s = await start(docs: const DocsExposure.public());
      for (final path in ['/api/docs', '/api/openapi.json', '/api/openapi.yaml']) {
        expect((await get(s.main, path)).status, 404, reason: path);
        expect((await get(s.mgmt, path)).status, 200, reason: path);
      }
    });

    test('keeps the docs on the main listener with docs: false', () async {
      final s = await start(
        management: const ManagementListener(port: 0, docs: false),
        docs: const DocsExposure.public(),
        metrics: const MetricsExposure.public(),
      );
      for (final path in ['/api/docs', '/api/openapi.json', '/api/openapi.yaml']) {
        expect((await get(s.main, path)).status, 200, reason: path);
        expect((await get(s.mgmt, path)).status, 404, reason: path);
      }
      expect((await get(s.mgmt, '/api/metrics')).status, 200);
    });

    test('serves business routes only on the main listener', () async {
      final s = await start(plugin: CountingPlugin());
      expect((await get(s.main, '/api/demo/ping')).status, 200);
      expect((await get(s.main, '/api/hello')).status, 200);
      expect((await get(s.mgmt, '/api/demo/ping')).status, 404);
      expect((await get(s.mgmt, '/api/hello')).status, 404);
      expect((await get(s.mgmt, '/')).status, 404);
    });

    test('serves the probes on both listeners, status-only on main', () async {
      final s = await start(
        health: const HealthOptions(details: HealthDetails.always, probes: true),
      );
      for (final path in ['/api/health/live', '/api/health/ready']) {
        final onMain = await get(s.main, path);
        expect(onMain.status, 200);
        expect(json(onMain.body), {'status': 'pass'});
        final onManagement = json((await get(s.mgmt, path)).body);
        expect(onManagement['status'], 'pass');
        expect(onManagement.length, greaterThan(1));
      }
    });

    test('main liveness stays 200 and readiness 503 when a check fails',
        () async {
      final s = await start(
        health: const HealthOptions(probes: true),
        check: HealthStatus.fail,
      );
      expect((await get(s.main, '/api/health/live')).status, 200);
      final ready = await get(s.main, '/api/health/ready');
      expect(ready.status, 503);
      expect(json(ready.body), {'status': 'fail'});
    });

    test('does not register the probes on either listener when they are off',
        () async {
      final s = await start();
      expect((await get(s.main, '/api/health/live')).status, 404);
      expect((await get(s.mgmt, '/api/health/live')).status, 404);
    });

    test('enforces protected guards on the management listener', () async {
      GuardResult authorize(OperationalRequest req) {
        final key = req.headers.get('x-api-key');
        if (key == null) {
          return const GuardResult.unauthenticated(
              challenge: 'ApiKey realm="ops"');
        }
        return key == 'secret'
            ? const GuardResult.allow()
            : const GuardResult.forbidden();
      }

      final s = await start(
        metrics: MetricsExposure.protected(authorize: authorize),
        health: HealthOptions.protected(authorize: authorize),
      );
      final anonymous = await get(s.mgmt, '/api/metrics');
      expect(anonymous.status, 401);
      expect(anonymous.headers['www-authenticate'], 'ApiKey realm="ops"');
      expect(
          (await get(s.mgmt, '/api/metrics', headers: {'x-api-key': 'nope'}))
              .status,
          403);
      expect(
          (await get(s.mgmt, '/api/metrics', headers: {'x-api-key': 'secret'}))
              .status,
          200);

      final details =
          await get(s.mgmt, '/api/health', headers: {'x-api-key': 'secret'});
      expect(json(details.body)['version'], '4.0.0');
      expect(details.headers['cache-control'], 'no-store');
      expect(json((await get(s.mgmt, '/api/health')).body), {'status': 'pass'});
      // Main stays status-only, even for an allowed caller.
      expect(
          json((await get(s.main, '/api/health', headers: {'x-api-key': 'secret'}))
              .body),
          {'status': 'pass'});
    });

    test('runs use() middlewares on main and not on management', () async {
      final seen = <String>[];
      final s = await start(
        metrics: const MetricsExposure.public(),
        middlewares: [
          (inner) => (request) {
                seen.add(request.requestedUri.path);
                return inner(request);
              },
        ],
      );
      await get(s.main, '/api/demo/ping');
      await get(s.mgmt, '/api/metrics');
      await get(s.mgmt, '/api/health');
      expect(seen, ['/api/demo/ping']);
    });

    test('still counts business traffic on main and never counts management traffic',
        () async {
      final s = await start(metrics: const MetricsExposure.public());
      await get(s.main, '/api/demo/ping');
      await get(s.main, '/api/demo/ping');
      await get(s.mgmt, '/api/demo/ping'); // 404 on management: not counted
      final body = (await get(s.mgmt, '/api/metrics')).body;
      final lines = body
          .split('\n')
          .where((line) => line.startsWith('http_requests_total{'))
          .toList();
      expect(lines, hasLength(1));
      expect(lines.single, contains('route="/api/demo/ping"'));
      expect(lines.single, endsWith(' 2'));
      expect(body, isNot(contains('route="/api/metrics"')));
    });

    test('rejects before binding when the management port equals the main port',
        () async {
      final port = await freePort();
      final api = build(management: ManagementListener(port: port));
      await expectLater(
        api.serve(port: port, ip: InternetAddress.loopbackIPv4),
        throwsA(isA<ArgumentError>().having(
            (e) => e.toString(), 'message', contains('management.port'))),
      );
      expect(await canBind(port), isTrue);
    });

    test('allows port 0 on both listeners', () async {
      final s = await start();
      expect(s.mgmt.port, isNot(s.main.port));
    });

    test(
        'rejects, frees the main port and shuts the plugins down when the '
        'management port is in use', () async {
      final blocker = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(blocker.close);
      final mainPort = await freePort();
      final plugin = CountingPlugin();
      final api = build(
        management: ManagementListener(port: blocker.port),
        plugin: plugin,
      );
      await expectLater(
        api.serve(port: mainPort, ip: InternetAddress.loopbackIPv4),
        throwsA(isA<SocketException>()),
      );
      expect(api.managementServer, isNull);
      expect(await canBind(mainPort), isTrue);
      expect(plugin.shutdowns, 1);
    });

    test('closing the main server closes the management server, and shuts down once',
        () async {
      final plugin = CountingPlugin();
      final s = await start(plugin: plugin);
      final mgmtPort = s.mgmt.port;
      await s.main.close();
      expect(await accepts(mgmtPort), isFalse);
      expect(plugin.shutdowns, 1);
      await s.mgmt.close();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(plugin.shutdowns, 1);
    });

    test('closing the management server closes the main server, and shuts down once',
        () async {
      final plugin = CountingPlugin();
      final s = await start(plugin: plugin);
      final mainPort = s.main.port;
      await s.mgmt.close();
      expect(await accepts(mainPort), isFalse);
      expect(plugin.shutdowns, 1);
      await s.main.close();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(plugin.shutdowns, 1);
    });

    test('throws at construction for an invalid management option', () {
      for (final (listener, option) in <(ManagementListener, String)>[
        (const ManagementListener(port: -1), 'management.port'),
        (const ManagementListener(port: 65536), 'management.port'),
        (const ManagementListener(port: 9464, host: ''), 'management.host'),
        (const ManagementListener(port: 9464, host: '  '), 'management.host'),
      ]) {
        expect(
          () => ModularApi(management: listener),
          throwsA(isA<ArgumentError>()
              .having((e) => e.name, 'name', option)),
          reason: '$option ${listener.port} "${listener.host}"',
        );
      }
    });

    test('prints the management address and where each endpoint is served',
        () async {
      final s = await start(
        docs: const DocsExposure.public(),
        metrics: const MetricsExposure.public(),
        health: const HealthOptions(probes: true),
      );
      final mainBase = 'http://localhost:${s.main.port}';
      final mgmtBase = 'http://127.0.0.1:${s.mgmt.port}';
      final lines = s.out.split('\n');
      expect(lines, contains('Management listener → $mgmtBase'));
      expect(
          lines.any((l) =>
              l.startsWith('Operational endpoints:') &&
              l.endsWith('management=127.0.0.1:0')),
          isTrue);
      expect(lines, contains('Health on $mainBase/api/health (status only)'));
      expect(lines,
          contains('Readiness → $mainBase/api/health/ready (status only)'));
      expect(lines, contains('Health on $mgmtBase/api/health'));
      expect(lines, contains('Metrics on $mgmtBase/api/metrics'));
      expect(lines, contains('Docs on $mgmtBase/api/docs'));
      expect(lines, contains('OpenAPI JSON on $mgmtBase/api/openapi.json'));
      expect(
          lines.where((l) =>
              l.contains(mainBase) && RegExp('Metrics|Docs|OpenAPI').hasMatch(l)),
          isEmpty);
    });

    test('prints the docs under the main address when docs: false', () async {
      final s = await start(
        management: const ManagementListener(port: 0, docs: false),
        docs: const DocsExposure.public(),
      );
      final mainBase = 'http://localhost:${s.main.port}';
      expect(s.out.split('\n'), contains('Docs on $mainBase/api/docs'));
    });

    test('leaves the exported OpenAPI document unchanged', () async {
      final plain = await build(
        management: null,
        docs: const DocsExposure.public(),
        metrics: const MetricsExposure.public(),
        plugin: CountingPlugin(),
      ).exportOpenApi();
      final managed = await build(
        management: const ManagementListener(port: 9464),
        docs: const DocsExposure.public(),
        metrics: const MetricsExposure.public(),
        plugin: CountingPlugin(),
      ).exportOpenApi();
      expect(managed, plain);
    });
  });
}
