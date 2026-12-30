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

/// An exception class the handler does not recognize.
class CountCrash implements Exception {
  final String value;
  CountCrash(this.value);
  @override
  String toString() => 'CountCrash: cannot count $value';
}

/// Classes whose names carry the marker: a class name is not a safe source for `error_type`.
class LEAKMARK123Exception implements Exception {}

class LEAKMARK123TypeError extends TypeError {}

/// Commands a test puts in `count` to make fromJson throw, each quoting the value it got the
/// way real mapping code does. The TypeScript and Python suites have the same commands.
void _rejectByCommand(String raw) {
  final colon = raw.indexOf(':');
  if (colon < 0) return;
  final value = raw.substring(colon + 1);
  switch (raw.substring(0, colon)) {
    case 'reject':
      throw UseCaseException(
          statusCode: 400,
          message: 'Rejected count $value',
          errorCode: 'REJECTED',
          details: {'count': value});
    case 'unavailable':
      throw UseCaseException(
          statusCode: 503,
          message: 'No counter for $value',
          errorCode: 'UNAVAILABLE');
    case 'crash':
      throw CountCrash(value);
    case 'hostile':
      throw LEAKMARK123Exception();
    case 'hostile-shape':
      throw LEAKMARK123TypeError();
    case 'unserializable':
      // jsonEncode cannot serialize an Object, so the error response itself fails.
      throw UseCaseException(
          statusCode: 400,
          message: 'Rejected count $value',
          errorCode: 'REJECTED',
          details: {'count': Object()});
    case 'range':
      throw RangeError('Count out of range: $value');
    case 'arg':
      throw ArgumentError.value(value, 'count', 'rejected');
  }
}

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
    _rejectByCommand(raw);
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

Future<(int, Object?)> _send(String body,
    [ModularLogger? logger, int? jsonBodyLimit]) async {
  final handler =
      useCaseHttpHandler(CountUseCase.fromJson, jsonBodyLimit: jsonBodyLimit);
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

    // The response is unchanged; the one log record is exactly `record`; no part of the marker
    // is logged.
    Future<void> expectNoLeak(_LeakCase c) async {
      final logger = _SpyLogger();
      final (status, json) = await _send(c.body, logger, c.limit);

      expect(status, c.status);
      expect(json, c.response);
      expect([
        for (final call in logger.calls)
          {'level': call.level, 'msg': call.msg, 'fields': call.fields}
      ], [
        c.record
      ]);
      expect(jsonEncode([for (final call in logger.calls) call.fields]),
          isNot(contains(markPrefix)));
      expect(logger.calls.map((call) => call.msg).join('\n'),
          isNot(contains(markPrefix)));
    }

    Map<String, Object?> warning(String msg, Map<String, Object?> fields) =>
        {'level': 'warning', 'msg': msg, 'fields': fields};
    Map<String, Object?> error(String msg, Map<String, Object?> fields) =>
        {'level': 'error', 'msg': msg, 'fields': fields};

    final cases = [
      _LeakCase(
        name: 'invalid JSON',
        body: '{"refreshToken": $mark}',
        status: 400,
        response: {'error': 'Invalid JSON in request body'},
        record: warning('Invalid JSON in request body',
            {'status': 400, 'error_type': 'FormatException'}),
      ),
      _LeakCase(
        name: 'invalid JSON under a body limit',
        body: '{"refreshToken": $mark}',
        limit: 1024,
        status: 400,
        response: {'error': 'Invalid JSON in request body'},
        record: warning('Invalid JSON in request body',
            {'status': 400, 'error_type': 'FormatException'}),
      ),
      _LeakCase(
        name: 'not an object',
        body: '["$mark"]',
        status: 400,
        response: {'error': 'Request body must be a JSON object'},
        record: warning('Request body must be a JSON object', {'status': 400}),
      ),
      _LeakCase(
        name: 'wrong shape for fromJson',
        body: '{"count": "$mark"}',
        status: 400,
        response: {'error': 'Invalid request body'},
        record: warning('Invalid request body',
            {'status': 400, 'error_type': 'FormatException'}),
      ),
      _LeakCase(
        name: 'UseCaseException 4xx from fromJson',
        body: '{"count": "reject:$mark"}',
        status: 400,
        response: {
          'error': 'REJECTED',
          'message': 'Rejected count $mark',
          'details': {'count': mark},
        },
        record: warning('UseCaseException',
            {'status': 400, 'error_type': 'UseCaseException'}),
      ),
      _LeakCase(
        name: 'UseCaseException 5xx from fromJson',
        body: '{"count": "unavailable:$mark"}',
        status: 503,
        response: {'error': 'UNAVAILABLE', 'message': 'No counter for $mark'},
        record: error('UseCaseException',
            {'status': 503, 'error_type': 'UseCaseException'}),
      ),
      _LeakCase(
        name: 'unexpected exception from fromJson',
        body: '{"count": "crash:$mark"}',
        status: 500,
        response: {'error': 'Internal server error'},
        record: error('Unexpected error in use case handler',
            {'status': 500, 'error_type': 'unrecognized'}),
      ),
      _LeakCase(
        name: 'unrecognized class whose name carries the marker',
        body: '{"count": "hostile:$mark"}',
        status: 500,
        response: {'error': 'Internal server error'},
        record: error('Unexpected error in use case handler',
            {'status': 500, 'error_type': 'unrecognized'}),
      ),
      _LeakCase(
        name: 'subclass of a recognized class whose name carries the marker',
        body: '{"count": "hostile-shape:$mark"}',
        status: 400,
        response: {'error': 'Invalid request body'},
        record: warning(
            'Invalid request body', {'status': 400, 'error_type': 'TypeError'}),
      ),
    ];
    for (final c in cases) {
      test(c.name, () => expectNoLeak(c));
    }

    // error_type is a constant for each class the handler recognizes: the runtime type of a
    // failed cast is the VM's private `_TypeError`.
    final classes = [
      _LeakCase(
        name: 'TypeError',
        body: '{"count": 5, "token": "$mark"}',
        status: 400,
        response: {'error': 'Invalid request body'},
        record: warning(
            'Invalid request body', {'status': 400, 'error_type': 'TypeError'}),
      ),
      _LeakCase(
        name: 'RangeError',
        body: '{"count": "range:$mark"}',
        status: 400,
        response: {'error': 'Invalid request body'},
        record: warning('Invalid request body',
            {'status': 400, 'error_type': 'RangeError'}),
      ),
      _LeakCase(
        name: 'ArgumentError',
        body: '{"count": "arg:$mark"}',
        status: 400,
        response: {'error': 'Invalid request body'},
        record: warning('Invalid request body',
            {'status': 400, 'error_type': 'ArgumentError'}),
      ),
    ];
    for (final c in classes) {
      test('error_type names the recognized class: ${c.name}',
          () => expectNoLeak(c));
    }

    // The sanitized log must not move the catch boundaries: when the error response itself
    // cannot be serialized, the request fails exactly as it did before, outside the handler.
    test(
        'a UseCaseException whose response cannot be serialized fails as before',
        () async {
      final logger = _SpyLogger();
      final handler = useCaseHttpHandler(CountUseCase.fromJson);

      await expectLater(
          handler(_post('{"count": "unserializable:$mark"}', logger)),
          throwsA(isA<JsonUnsupportedObjectError>()));
      expect([
        for (final call in logger.calls)
          {'level': call.level, 'msg': call.msg, 'fields': call.fields}
      ], [
        warning('UseCaseException',
            {'status': 400, 'error_type': 'UseCaseException'})
      ]);
      expect(jsonEncode([for (final call in logger.calls) call.fields]),
          isNot(contains(markPrefix)));
    });
  });
}

class _LeakCase {
  final String name;
  final String body;
  final int? limit;
  final int status;
  final Map<String, Object?> response;
  final Map<String, Object?> record;
  const _LeakCase({
    required this.name,
    required this.body,
    this.limit,
    required this.status,
    required this.response,
    required this.record,
  });
}
