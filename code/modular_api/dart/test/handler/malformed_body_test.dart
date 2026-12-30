// A body that cannot become the use case input is a client error: 400, not 500 (#44).

import 'dart:convert';

import 'package:modular_api/src/core/logger/logging_middleware.dart';
import 'package:modular_api/src/core/logger/modular_logger.dart';
import 'package:modular_api/src/core/schema/field.dart';
import 'package:modular_api/src/core/usecase/use_case_exception.dart';
import 'package:modular_api/src/core/usecase/usecase.dart';
import 'package:modular_api/src/core/usecase/usecase_http_handler.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

class CountInput extends Input {
  final int count;
  CountInput(this.count);

  /// A hand-written fromJson that trusts the shape of the body, as fromJson code often does.
  factory CountInput.fromJson(Map<String, dynamic> json) {
    final raw =
        json['count'] as String; // TypeError when missing or not a String
    if (raw == 'boom') {
      throw UseCaseException(
          statusCode: 422, message: 'No boom', errorCode: 'BOOM');
    }
    if (raw.isEmpty) throw ArgumentError.value(raw, 'count', 'empty');
    return CountInput(int.parse(raw)); // FormatException when not an integer
  }

  @override
  Map<String, dynamic> toJson() => {'count': count};

  @override
  List<SchemaField>? get schemaFields => null;
}

class CountOutput extends Output {
  final int count;
  CountOutput(this.count);

  @override
  int get statusCode => 200;

  @override
  Map<String, dynamic> toJson() => {'count': count};

  @override
  List<SchemaField>? get schemaFields => null;
}

class CountUseCase implements UseCase<CountInput, CountOutput> {
  @override
  final CountInput input;

  @override
  ModularLogger? logger;

  CountUseCase(this.input);

  factory CountUseCase.fromJson(Map<String, dynamic> json) =>
      CountUseCase(CountInput.fromJson(json));

  @override
  String? validate() => null;

  @override
  Future<CountOutput> execute() async => CountOutput(input.count);
}

class _SpyLogger implements ModularLogger {
  final calls = <({String level, String msg, Map<String, dynamic>? fields})>[];

  List<String> get levels => [for (final c in calls) c.level];

  void _log(String level, String msg, Map<String, dynamic>? fields) =>
      calls.add((level: level, msg: msg, fields: fields));

  @override
  void emergency(String msg, {Map<String, dynamic>? fields}) =>
      _log('emergency', msg, fields);
  @override
  void alert(String msg, {Map<String, dynamic>? fields}) =>
      _log('alert', msg, fields);
  @override
  void critical(String msg, {Map<String, dynamic>? fields}) =>
      _log('critical', msg, fields);
  @override
  void error(String msg, {Map<String, dynamic>? fields}) =>
      _log('error', msg, fields);
  @override
  void warning(String msg, {Map<String, dynamic>? fields}) =>
      _log('warning', msg, fields);
  @override
  void notice(String msg, {Map<String, dynamic>? fields}) =>
      _log('notice', msg, fields);
  @override
  void info(String msg, {Map<String, dynamic>? fields}) =>
      _log('info', msg, fields);
  @override
  void debug(String msg, {Map<String, dynamic>? fields}) =>
      _log('debug', msg, fields);
}

Request _post(String body, [ModularLogger? logger]) => Request(
      'POST',
      Uri.parse('http://localhost/count'),
      body: body,
      headers: {'content-type': 'application/json'},
      context: {if (logger != null) loggerContextKey: logger},
    );

Future<(int, Object?)> _send(String body, [ModularLogger? logger]) async {
  final handler = useCaseHttpHandler(CountUseCase.fromJson);
  final res = await handler(_post(body, logger));
  return (res.statusCode, jsonDecode(await res.readAsString()));
}

void main() {
  for (final body in ['{not json', '', '{', 'nul']) {
    test('unparseable body ${jsonEncode(body)} returns 400', () async {
      final (status, json) = await _send(body);
      expect(status, 400);
      expect(json, {'error': 'Invalid JSON in request body'});
    });
  }

  for (final body in ['[1, 2]', '"text"', '42', 'null', 'true']) {
    test('JSON that is not an object ($body) returns 400', () async {
      final (status, json) = await _send(body);
      expect(status, 400);
      expect(json, {'error': 'Request body must be a JSON object'});
    });
  }

  final shapes = {
    'missing field (TypeError)': <String, dynamic>{},
    'wrong type (TypeError)': {'count': 5},
    'unparseable value (FormatException)': {'count': 'abc'},
    'rejected value (ArgumentError)': {'count': ''},
  };
  shapes.forEach((name, payload) {
    test('an error inside fromJson, $name, returns 400 without details',
        () async {
      final logger = _SpyLogger();
      final (status, json) = await _send(jsonEncode(payload), logger);

      expect(status, 400);
      expect(json, {'error': 'Invalid request body'});
      expect(logger.levels, contains('warning'));
      expect(logger.levels, isNot(contains('error')));
    });
  });

  test('a UseCaseException inside fromJson keeps its status', () async {
    final (status, json) = await _send(jsonEncode({'count': 'boom'}));
    expect(status, 422);
    expect((json as Map)['error'], 'BOOM');
  });

  test('a well-formed body still succeeds', () async {
    final (status, json) = await _send(jsonEncode({'count': '7'}));
    expect(status, 200);
    expect(json, {'count': 7});
  });

  // The exception behind a rejected body describes the input, and some quote it: a
  // FormatException from jsonDecode prints the source, int.parse prints the value. A body can
  // carry a credential, so the log keeps only the status and the exception class. The same
  // cases, with the same expectations, are in the TypeScript and Python suites.
  group('a rejected body leaves no request content in the log', () {
    const mark = 'LEAKMARK123';
    // A truncated quote still leaks, so the check looks for a prefix of the marker.
    const markPrefix = 'LEAKMARK';

    final cases = [
      (
        name: 'invalid JSON',
        body: '{"refreshToken": $mark}',
        message: 'Invalid JSON in request body',
        fields: {'status': 400, 'error_type': 'FormatException'},
      ),
      (
        name: 'not an object',
        body: '["$mark"]',
        message: 'Request body must be a JSON object',
        fields: {'status': 400},
      ),
      (
        name: 'wrong shape for fromJson',
        body: '{"count": "$mark"}',
        message: 'Invalid request body',
        fields: {'status': 400, 'error_type': 'FormatException'},
      ),
    ];

    for (final c in cases) {
      test(c.name, () async {
        final logger = _SpyLogger();
        final (status, json) = await _send(c.body, logger);

        expect(status, 400);
        expect(json, {'error': c.message});
        expect(logger.calls, hasLength(1));
        expect(logger.calls.single.level, 'warning');
        expect(logger.calls.single.msg, c.message);
        expect(logger.calls.single.fields, c.fields);
        final logged = [
          for (final call in logger.calls) '${call.msg} ${call.fields}'
        ].join('\n');
        expect(logged, isNot(contains(markPrefix)));
      });
    }

    // The public class, not the VM's private implementation class (`_TypeError`).
    final types = {
      'TypeError': <String, dynamic>{'count': 5},
      'ArgumentError': {'count': ''},
    };
    types.forEach((type, payload) {
      test('error_type names the class: $type', () async {
        final logger = _SpyLogger();
        await _send(jsonEncode(payload), logger);
        expect(logger.calls.single.fields, {'status': 400, 'error_type': type});
      });
    });
  });
}
