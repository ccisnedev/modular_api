import 'dart:convert';
import 'dart:typed_data';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import '../logger/logger.dart';
import '../logger/logging_middleware.dart';
import '../schema/field.dart';
import 'usecase.dart';
import 'use_case_exception.dart';

/// Generic handler for any UseCase
Handler useCaseHttpHandler(
  UseCase Function(Map<String, dynamic>) fromJson, {
  Input? inputExample,
  int? jsonBodyLimit,
}) {
  const jsonHeaders = {'content-type': 'application/json; charset=utf-8'};

  // Capture schema at creation time — enables pre-validation
  // before fromJson, so strict factories never crash.
  final preValidationFields = inputExample?.schemaFields;

  return (Request req) async {
    // True while fromJson runs. An exception thrown there describes the input, so the
    // handlers below log it by class only. The catch boundaries and the responses stay as
    // they are.
    var mappingInput = false;
    try {
      // 1. Extract JSON (either from body or params)
      final data = req.method.toUpperCase() == 'GET'
          ? await _jsonFromUrl(req)
          : await _jsonFromBody(req, jsonBodyLimit);

      // 2. Pre-validate BEFORE fromJson (when example provides schema)
      if (preValidationFields != null) {
        validateJsonFields(data, preValidationFields);
      }

      // 3. Build and validate the UseCase. fromJson only maps untrusted input into the
      //    use case input, so a TypeError, FormatException or ArgumentError thrown there
      //    means the body has the wrong shape: a client error.
      final UseCase useCase;
      mappingInput = true;
      try {
        useCase = fromJson(data);
      } on UseCaseException {
        rethrow;
      } on InputValidationException {
        rethrow;
      } on TypeError {
        throw const _BadRequest('Invalid request body', 'TypeError');
      } on FormatException {
        throw const _BadRequest('Invalid request body', 'FormatException');
      } on RangeError {
        throw const _BadRequest('Invalid request body', 'RangeError');
      } on ArgumentError {
        throw const _BadRequest('Invalid request body', 'ArgumentError');
      }
      mappingInput = false;

      // 3a. Post-validate for legacy path (no inputExample)
      if (preValidationFields == null) {
        final inputFields = useCase.input.schemaFields;
        if (inputFields != null) {
          validateJsonFields(data, inputFields);
        }
      }

      final validationError = useCase.validate();
      if (validationError != null) {
        return Response(
          400,
          headers: jsonHeaders,
          body: jsonEncode({'error': validationError}),
        );
      }

      // 3. Inject logger from middleware context
      useCase.logger = req.context[loggerContextKey] as ModularLogger?;

      // 4. Execute the use case
      final output = await useCase.execute();

      // 5. Serialize the response and return with the appropriate status code
      return Response(
        output.statusCode,
        headers: jsonHeaders,
        body: jsonEncode(output.toJson()),
      );
    } on UseCaseException catch (e) {
      final logger = req.context[loggerContextKey] as ModularLogger?;
      if (mappingInput) {
        _logByClass(
            logger, 'UseCaseException', e.statusCode, 'UseCaseException');
      } else {
        logger?.error('UseCaseException',
            fields: {'error': e.toString(), 'status': e.statusCode});
      }
      return Response(
        e.statusCode,
        headers: jsonHeaders,
        body: jsonEncode(e.toJson()),
      );
    } on InputValidationException catch (e) {
      return Response(
        400,
        headers: jsonHeaders,
        body: jsonEncode({'error': e.message}),
      );
    } on _BodyTooLarge catch (e) {
      final logger = req.context[loggerContextKey] as ModularLogger?;
      logger?.warning('Request body too large', fields: {
        'status': 413,
        'limit': e.limit,
        if (e.length != null) 'length': e.length,
      });
      return Response(
        413,
        headers: jsonHeaders,
        body: jsonEncode({'error': 'Request body too large'}),
      );
    } on _BadRequest catch (e) {
      // A client error, logged at warning level with the class of the cause and never its
      // message: the message describes the input and often quotes it (FormatException prints
      // the source), and a body can carry a credential. The response carries neither.
      final logger = req.context[loggerContextKey] as ModularLogger?;
      logger?.warning(e.message, fields: {
        'status': 400,
        if (e.errorType != null) 'error_type': e.errorType,
      });
      return Response(
        400,
        headers: jsonHeaders,
        body: jsonEncode({'error': e.message}),
      );
    } catch (e) {
      final logger = req.context[loggerContextKey] as ModularLogger?;
      if (mappingInput) {
        _logByClass(logger, 'Unexpected error in use case handler', 500,
            _unrecognizedErrorType);
      } else {
        logger?.error('Unexpected error in use case handler',
            fields: {'error': e.toString()});
      }
      return Response(
        500,
        headers: jsonHeaders,
        body: jsonEncode({'error': 'Internal server error'}),
      );
    }
  };
}

/// Extracts JSON directly from the body (POST/PATCH)
///
/// With a [limit] (bytes), a declared Content-Length over it is refused unread, and the
/// byte stream is counted so a chunked or understated body stops at limit + 1 bytes.
Future<Map<String, dynamic>> _jsonFromBody(Request req, int? limit) async {
  final String payload;
  if (limit == null) {
    payload = await req.readAsString();
  } else {
    final declared = req.contentLength;
    if (declared != null && declared > limit) {
      throw _BodyTooLarge(limit, declared);
    }
    final bytes = BytesBuilder(copy: false);
    var count = 0;
    await for (final chunk in req.read()) {
      count += chunk.length;
      if (count > limit) throw _BodyTooLarge(limit, declared);
      bytes.add(chunk);
    }
    payload = (req.encoding ?? utf8).decode(bytes.takeBytes());
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(payload); // an empty body is a FormatException too
  } on FormatException {
    throw const _BadRequest('Invalid JSON in request body', 'FormatException');
  }
  if (decoded is! Map<String, dynamic>) {
    throw const _BadRequest('Request body must be a JSON object');
  }
  return decoded;
}

/// A body over the configured limit; answered with 413.
class _BodyTooLarge implements Exception {
  final int limit;
  final int? length;
  const _BodyTooLarge(this.limit, this.length);
}

/// A body that cannot become the use case input; answered with 400.
///
/// [errorType] is the public class of the exception behind it, named explicitly: the
/// runtime type of a cast failure is the VM's private `_TypeError`. The exception itself
/// is not kept, so nothing it says about the input can reach the log.
class _BadRequest implements Exception {
  final String message;
  final String? errorType;
  const _BadRequest(this.message, [this.errorType]);
}

/// `error_type` for an exception of a class the handler does not recognize; the same value
/// in the three SDKs. A runtime type is not used: its name is chosen by whoever wrote the
/// class, and the VM's own are private (`_TypeError`).
const _unrecognizedErrorType = 'unrecognized';

/// Logs an exception thrown by fromJson with its status and class only, never its message:
/// the message was written while rejecting the input. Warning below 500, error from 500.
void _logByClass(
    ModularLogger? logger, String msg, int status, String errorType) {
  final fields = {'status': status, 'error_type': errorType};
  if (status >= 500) {
    logger?.error(msg, fields: fields);
  } else {
    logger?.warning(msg, fields: fields);
  }
}

/// Extracts JSON from path-params and query-params (GET)
Future<Map<String, dynamic>> _jsonFromUrl(Request req) async {
  final qp = req.url.queryParameters;
  final pp = req.params;
  return {...qp, ...pp};
}
