// Exporting the OpenAPI document without starting the server (issue #91).
import 'dart:convert';
import 'dart:io';

import 'package:modular_api/modular_api.dart';
import 'package:modular_api/src/core/modular_api.dart' show apiRegistry;
import 'package:test/test.dart';

class _PingInput extends Input {
  @override
  Map<String, dynamic> toJson() => {};

  @override
  List<SchemaField> get schemaFields => [];
}

class _PingOutput extends Output {
  @override
  int get statusCode => 200;

  @override
  Map<String, dynamic> toJson() => {'pong': true};

  @override
  List<SchemaField> get schemaFields => [SchemaField.boolean('pong')];
}

class _PingUseCase implements UseCase<_PingInput, _PingOutput> {
  @override
  final _PingInput input;
  @override
  ModularLogger? logger;

  _PingUseCase(this.input);

  static _PingUseCase fromJson(Map<String, dynamic> json) =>
      _PingUseCase(_PingInput());

  @override
  String? validate() => null;

  @override
  Future<_PingOutput> execute() async => _PingOutput();
}

/// A plugin with a documented route, an operational route, and a validate()
/// that would need a database.
class _ContractPlugin implements Plugin, ValidatingPlugin, ShutdownAwarePlugin {
  int setups = 0;
  int validations = 0;
  int shutdowns = 0;

  @override
  PluginManifest get manifest => const PluginManifest(
        id: 'test.contract',
        displayName: 'Contract',
        version: '1.0.0',
        hostApiVersion: hostApiVersion,
      );

  @override
  void setup(PluginHost host) {
    setups++;
    host.registerRoute(
      PluginRoute(
        id: 'reports.get',
        method: 'GET',
        path: '/reports/monthly',
        visibility: 'custom',
        openapi: {
          'summary': 'Monthly report',
          'responses': {
            '200': {'description': 'The report'},
          },
        },
        handler: (context) => Response.ok('ok'),
      ),
    );
    host.registerRoute(
      PluginRoute(
        id: 'ops.status',
        method: 'GET',
        path: '/ops/status',
        visibility: 'operational',
        openapi: {
          'summary': 'Must not be documented',
          'responses': {
            '200': {'description': 'ok'},
          },
        },
        handler: (context) => Response.ok('ok'),
      ),
    );
  }

  @override
  List<PluginValidationResult> validate(PluginHost host) {
    validations++;
    return [];
  }

  @override
  void shutdown() {
    shutdowns++;
  }
}

({ModularApi api, _ContractPlugin probe}) _build({
  List<Map<String, String>>? servers,
  DocsExposure? docs,
  HealthOptions? health,
  MetricsExposure? metrics,
}) {
  apiRegistry.routes.clear();
  final api = ModularApi(
    basePath: '/api',
    title: 'Export',
    version: '2.1.0',
    servers: servers,
    docs: docs,
    health: health,
    metrics: metrics,
  );
  api.module('billing', (m) {
    m.usecase('ping', _PingUseCase.fromJson, inputExample: _PingInput(), outputExample: _PingOutput());
  });
  final probe = _ContractPlugin();
  api.plugin(probe);
  return (api: api, probe: probe);
}

Future<String> _get(HttpClient client, int port, String path) async {
  final request = await client.getUrl(Uri.parse('http://127.0.0.1:$port$path'));
  final response = await request.close();
  expect(response.statusCode, 200, reason: path);
  return utf8.decodeStream(response);
}

void main() {
  setUp(() => apiRegistry.routes.clear());
  tearDown(() => apiRegistry.routes.clear());

  test(
      'returns the same document /openapi.json and /openapi.yaml serve, '
      'plugin routes included', () async {
    final servers = [
      {'url': 'https://api.example.com', 'description': 'Production'},
    ];
    final exported = _build(servers: servers);
    final json = await exported.api.exportOpenApi();
    final yaml = await exported.api.exportOpenApi(format: OpenApiFormat.yaml);

    final served = _build(servers: servers, docs: const DocsExposure.public());
    final server =
        await served.api.serve(port: 0, ip: InternetAddress.loopbackIPv4);
    addTearDown(() => server.close(force: true));
    final client = HttpClient();
    addTearDown(client.close);

    final servedJson = await _get(client, server.port, '/api/openapi.json');
    final servedYaml = await _get(client, server.port, '/api/openapi.yaml');
    expect(jsonDecode(json), jsonDecode(servedJson));
    expect(json, '$servedJson\n');
    expect(yaml, servedYaml);

    final spec = jsonDecode(json) as Map<String, dynamic>;
    final paths = spec['paths'] as Map<String, dynamic>;
    expect(paths['/api/billing/ping'], isNotNull);
    expect(
      ((paths['/api/reports/monthly'] as Map)['get'] as Map)['summary'],
      'Monthly report',
    );
    expect(spec['servers'], servers);
  });

  test('excludes operational routes', () async {
    final built = _build(
      docs: const DocsExposure.public(),
      health: const HealthOptions(details: HealthDetails.always),
      metrics: const MetricsExposure.public(),
    );
    final spec = jsonDecode(await built.api.exportOpenApi()) as Map;
    expect((spec['paths'] as Map).keys.toList(),
        ['/api/billing/ping', '/api/reports/monthly']);
  });

  test('opens no port and does not require docs to be enabled', () async {
    final built = _build(docs: const DocsExposure.off());
    var binds = 0;
    Future<ServerSocket> bind(dynamic address, int port,
        {int backlog = 0, bool v6Only = false, bool shared = false}) {
      binds++;
      throw StateError('no listener expected');
    }

    final json = await IOOverrides.runZoned(
      () => built.api.exportOpenApi(),
      serverSocketBind: bind,
    );
    final spec = jsonDecode(json) as Map<String, dynamic>;
    expect(spec['openapi'], '3.0.0');
    expect(spec['info'], {
      'title': 'Export',
      'version': '2.1.0',
      'description': 'Auto-generated by modular_api',
    });
    expect(binds, 0);

    // Control: the same hook does observe serve() binding a socket.
    await expectLater(
      IOOverrides.runZoned(
        () => built.api.serve(port: 0),
        serverSocketBind: bind,
      ),
      throwsA(isA<StateError>()),
    );
    expect(binds, 1);
  });

  test(
      'has no servers entry unless one is configured, and the export option '
      'overrides the constructor', () async {
    final plain = _build();
    expect(jsonDecode(await plain.api.exportOpenApi()),
        isNot(contains('servers')));

    final configured = _build(servers: [
      {'url': 'https://a.example'},
    ]);
    final override = [
      {'url': 'https://b.example'},
    ];
    final spec = jsonDecode(
        await configured.api.exportOpenApi(servers: override)) as Map;
    expect(spec['servers'], override);
    expect(
      await configured.api
          .exportOpenApi(format: OpenApiFormat.yaml, servers: override),
      contains('https://b.example'),
    );
  });

  test('runs plugin setup and shutdown but not validate', () async {
    final built = _build();
    await built.api.exportOpenApi();
    expect(built.probe.setups, 1);
    expect(built.probe.validations, 0);
    expect(built.probe.shutdowns, 1);
  });

  test('does not change what the served /health evaluates', () async {
    final built =
        _build(health: const HealthOptions(details: HealthDetails.always));
    await built.api.exportOpenApi();
    await built.api.exportOpenApi();
    final server =
        await built.api.serve(port: 0, ip: InternetAddress.loopbackIPv4);
    addTearDown(() => server.close(force: true));
    final client = HttpClient();
    addTearDown(client.close);

    final health =
        jsonDecode(await _get(client, server.port, '/api/health')) as Map;
    // Only the GraphQL runtime check from the constructor, not one per export.
    expect((health['checks'] as Map).keys, hasLength(1));
  });
}
