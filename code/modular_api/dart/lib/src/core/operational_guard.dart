// The guard of a protected operational endpoint and the request it receives (issue #90, ADR-0007).
// Mirror of operational_guard in TypeScript and Python.

import 'dart:async';
import 'dart:io' show HttpConnectionInfo;

import 'package:shelf/shelf.dart';

/// Request headers, case-insensitive, with every value of a repeated header.
abstract interface class OperationalHeaders {
  /// The first value of the header, or `null`. A value is never split on commas.
  String? get(String name);

  /// Every value of the header in the order received; empty when absent. Returns a copy.
  List<String> getAll(String name);
}

/// What a guard sees of the request. Identical in the three SDKs and independent of the HTTP library.
/// There is no query string and no body: credentials travel in headers.
final class OperationalRequest {
  /// Uppercase, e.g. `GET` (`HEAD` requests reach GET endpoints).
  final String method;

  /// Path only, without the query string, as received.
  final String path;

  final OperationalHeaders headers;

  /// The address of the direct TCP peer, or `null` when the server does not know it. Never taken from
  /// `X-Forwarded-For` or `Forwarded`: behind a proxy it is the proxy's address.
  final String? remoteAddress;

  OperationalRequest({
    required this.method,
    required this.path,
    required this.headers,
    this.remoteAddress,
  });
}

/// Which decision a [GuardResult] carries.
enum GuardResultKind { allow, unauthenticated, forbidden, notFound }

/// The decision a guard returns.
///
/// - [GuardResult.allow]: serve the endpoint.
/// - [GuardResult.unauthenticated]: 401 with `WWW-Authenticate: <challenge>`. Without a challenge the
///   `operationalChallenge` option is used; with neither the answer is 500, never a bare 401.
/// - [GuardResult.forbidden]: 403, for callers that are identified but not allowed, or for protections
///   that are not based on credentials (an IP allowlist).
/// - [GuardResult.notFound]: the same 404 as a path that does not exist, hiding the endpoint.
final class GuardResult {
  /// Which decision this is.
  final GuardResultKind kind;

  /// The `WWW-Authenticate` challenge of an unauthenticated result, if any.
  final String? challenge;

  const GuardResult.allow()
      : kind = GuardResultKind.allow,
        challenge = null;

  const GuardResult.unauthenticated({this.challenge})
      : kind = GuardResultKind.unauthenticated;

  const GuardResult.forbidden()
      : kind = GuardResultKind.forbidden,
        challenge = null;

  const GuardResult.notFound()
      : kind = GuardResultKind.notFound,
        challenge = null;
}

/// Decides who reaches a protected operational endpoint. A guard that throws, or returns anything
/// that is not a [GuardResult], makes the request fail with 500 and serves no content.
typedef OperationalGuard = FutureOr<GuardResult> Function(
  OperationalRequest request,
);

/// The key under which `shelf_io` stores the `HttpConnectionInfo` of a request.
const _connectionInfoKey = 'shelf.io.connection_info';

/// Builds the guard's view of a shelf request. `headersAll` keeps every line of a repeated header.
OperationalRequest operationalRequestFrom(Request request) {
  final info = request.context[_connectionInfoKey];
  return OperationalRequest(
    method: request.method.toUpperCase(),
    path: request.requestedUri.path,
    headers: operationalHeadersFrom(request.headersAll),
    // Never from X-Forwarded-For or Forwarded: only the direct peer.
    remoteAddress:
        info is HttpConnectionInfo ? info.remoteAddress.address : null,
  );
}

/// Builds the case-insensitive header view from name to every value received.
OperationalHeaders operationalHeadersFrom(Map<String, List<String>> all) =>
    _Headers(all);

class _Headers implements OperationalHeaders {
  final Map<String, List<String>> _values;

  _Headers(Map<String, List<String>> all)
      : _values = {
          for (final entry in all.entries)
            entry.key.toLowerCase(): List<String>.unmodifiable(entry.value),
        };

  @override
  String? get(String name) {
    final values = _values[name.toLowerCase()];
    return values == null || values.isEmpty ? null : values.first;
  }

  @override
  List<String> getAll(String name) =>
      List<String>.of(_values[name.toLowerCase()] ?? const <String>[]);
}

/// Runs the guard and checks what it returned; anything unexpected throws, so the request fails closed.
Future<GuardResult> evaluateGuard(
  OperationalGuard guard,
  OperationalRequest request,
) async {
  // `dynamic`: a guard written without types can still return null or a non-GuardResult.
  final dynamic result = await guard(request);
  if (result is GuardResult) {
    return result;
  }
  throw StateError(
    '[modular_api] An operational guard returned an invalid GuardResult: $result',
  );
}
