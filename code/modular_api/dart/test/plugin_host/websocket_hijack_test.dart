// A WebSocket upgrade through the full ModularApi pipeline.
//
// shelf's `webSocketHandler` hijacks the connection and throws `HijackException` as control flow.
// The pipeline must let it pass: no 500 response for an already-hijacked request, no error log, and
// no request URL (query-string token included) leaked to stdout/stderr.
import 'dart:async';
import 'dart:io';

import 'package:modular_api/modular_api.dart';
import 'package:modular_api/src/core/error_response_middleware.dart';
import 'package:modular_api/src/core/logger/logging_middleware.dart';
import 'package:modular_api/src/core/metrics/metric_registry.dart';
import 'package:modular_api/src/core/metrics/metrics_middleware.dart';
import 'package:shelf/shelf.dart' show HijackException;
import 'package:shelf_web_socket/shelf_web_socket.dart';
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

Middleware _wsRoute() {
  final upgrade = webSocketHandler((channel, _) {
    channel.stream.listen((message) => channel.sink.add('echo:$message'));
  });
  return (inner) =>
      (request) => request.url.path == 'ws' ? upgrade(request) : inner(request);
}

void main() {
  test('a WebSocket upgrade is not turned into a 500 nor logged as an error',
      () async {
    final out = _Capture();
    final err = _Capture();
    final uncaught = <Object>[];
    late HttpServer server;

    await runZonedGuarded(() async {
      server = await IOOverrides.runZoned(
        () {
          final api = ModularApi(
              basePath: '/api', title: 'Ws', version: '1.0.0', metrics: null);
          api.use(_wsRoute());
          return api.serve(port: 0, ip: InternetAddress.loopbackIPv4);
        },
        stdout: () => out,
        stderr: () => err,
      );
      addTearDown(() => server.close(force: true));

      final socket = await WebSocket.connect(
          'ws://127.0.0.1:${server.port}/ws?token=secret-token');
      socket.add('hi');
      expect(await socket.first, 'echo:hi');
      await socket.close();
      // Let the server finish handling the request before inspecting the logs.
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }, (error, _) => uncaught.add(error));

    final logs = '${out.buffer}${err.buffer}';
    expect(logs, isNot(contains('Unhandled error')));
    expect(logs, isNot(contains('hijacked')));
    expect(logs, isNot(contains('unhandled exception')));
    expect(logs, isNot(contains('secret-token')));
    expect(uncaught, isEmpty);
  });

  group('HijackException passes through every middleware that catches', () {
    Response hijack(Request _) => throw const HijackException();
    final request =
        Request('GET', Uri.parse('http://localhost/ws?token=secret-token'));

    test('errorResponseMiddleware rethrows without answering', () {
      final handler = errorResponseMiddleware()(hijack);
      expect(
          Future.sync(() => handler(request)), throwsA(isA<HijackException>()));
    });

    test('loggingMiddleware rethrows and logs no error', () async {
      final sink = StringBuffer();
      final handler = loggingMiddleware(
        logLevel: LogLevel.debug,
        serviceName: 'svc',
        sink: sink,
      )(hijack);
      await expectLater(
          Future.sync(() => handler(request)), throwsA(isA<HijackException>()));
      expect(sink.toString(), isNot(contains('"level":"error"')));
      expect(sink.toString(), isNot(contains('unhandled exception')));
      expect(sink.toString(), isNot(contains('secret-token')));
    });

    test('metricsMiddleware rethrows and counts 101, not 500', () async {
      final registry = MetricRegistry();
      final handler = metricsMiddleware(
        requestsTotal: registry.createCounter(name: 'reqs_total', help: 'h'),
        requestsInFlight: registry.createGauge(name: 'in_flight', help: 'h'),
        requestDuration: registry.createHistogram(name: 'dur', help: 'h'),
      )(hijack);
      await expectLater(
          Future.sync(() => handler(request)), throwsA(isA<HijackException>()));
      final text = registry.serialize();
      expect(text, contains('status_code="101"'));
      expect(text, isNot(contains('status_code="500"')));
    });
  });
}
