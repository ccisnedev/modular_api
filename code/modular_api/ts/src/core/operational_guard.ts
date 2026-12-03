// ============================================================
// core/operational_guard.ts
// The guard of a protected operational endpoint and the request it receives (issue #90, ADR-0007).
// Mirror of operational_guard in Dart and Python.
// ============================================================

import type { IncomingHttpHeaders } from 'node:http';

/** Request headers, case-insensitive, with every value of a repeated header. */
export interface OperationalHeaders {
  /** The first value of the header, or `null`. A value is never split on commas. */
  get(name: string): string | null;
  /** Every value of the header in the order received; empty when absent. */
  getAll(name: string): string[];
}

/**
 * What a guard sees of the request. Identical in the three SDKs and independent of the HTTP library.
 * There is no query string and no body: credentials travel in headers.
 */
export interface OperationalRequest {
  /** Uppercase, e.g. `GET` (`HEAD` requests reach GET endpoints). */
  readonly method: string;
  /** Path only, without the query string, as received. */
  readonly path: string;
  readonly headers: OperationalHeaders;
  /**
   * The address of the direct TCP peer, or `null` when the server does not know it. Never taken from
   * `X-Forwarded-For` or `Forwarded`: behind a proxy it is the proxy's address.
   */
  readonly remoteAddress: string | null;
}

/**
 * The guard's decision.
 * - `allow`: serve the endpoint.
 * - `unauthenticated`: 401 with `WWW-Authenticate: <challenge>`. Without `challenge` the
 *   `operationalChallenge` option is used; with neither the answer is 500, never a bare 401.
 * - `forbidden`: 403, for callers that are identified but not allowed, or for protections that are
 *   not based on credentials (an IP allowlist).
 * - `notfound`: the same 404 as a path that does not exist, hiding the endpoint.
 */
export type GuardResult =
  | { result: 'allow' }
  | { result: 'unauthenticated'; challenge?: string }
  | { result: 'forbidden' }
  | { result: 'notfound' };

/**
 * Decides who reaches a protected operational endpoint. A guard that throws, or returns anything
 * that is not a {@link GuardResult}, makes the request fail with 500 and serves no content.
 */
export type OperationalGuard = (request: OperationalRequest) => GuardResult | Promise<GuardResult>;

export function isOperationalGuard(value: unknown): value is OperationalGuard {
  return typeof value === 'function';
}

/**
 * Builds the guard's view of a Node request. `rawHeaders` keeps every line of a repeated header,
 * which `IncomingMessage.headers` merges or drops.
 */
export function operationalRequestFrom(req: {
  method?: string;
  originalUrl?: string;
  url?: string;
  rawHeaders: string[];
  headers?: IncomingHttpHeaders;
  socket: { remoteAddress?: string };
}): OperationalRequest {
  const url = req.originalUrl ?? req.url ?? '/';
  const queryAt = url.indexOf('?');
  return {
    method: (req.method ?? 'GET').toUpperCase(),
    path: queryAt === -1 ? url : url.slice(0, queryAt),
    headers: headersFromRaw(req.rawHeaders),
    // Never `req.ip`: Express derives it from X-Forwarded-For when `trust proxy` is set.
    remoteAddress: req.socket.remoteAddress ?? null,
  };
}

export function headersFromRaw(rawHeaders: readonly string[]): OperationalHeaders {
  const values = new Map<string, string[]>();
  for (let i = 0; i + 1 < rawHeaders.length; i += 2) {
    const name = rawHeaders[i]!.toLowerCase();
    const list = values.get(name);
    if (list) {
      list.push(rawHeaders[i + 1]!);
    } else {
      values.set(name, [rawHeaders[i + 1]!]);
    }
  }
  return Object.freeze({
    get: (name: string) => values.get(name.toLowerCase())?.[0] ?? null,
    getAll: (name: string) => [...(values.get(name.toLowerCase()) ?? [])],
  });
}

/** Runs the guard and checks what it returned; anything unexpected throws, so the request fails closed. */
export async function evaluateGuard(guard: OperationalGuard, request: OperationalRequest): Promise<GuardResult> {
  const result: unknown = await guard(request);
  if (typeof result === 'object' && result !== null) {
    const decision = (result as { result?: unknown }).result;
    if (decision === 'allow' || decision === 'forbidden' || decision === 'notfound') {
      return { result: decision };
    }
    if (decision === 'unauthenticated') {
      const challenge = (result as { challenge?: unknown }).challenge;
      if (challenge === undefined || typeof challenge === 'string') {
        return challenge === undefined ? { result: decision } : { result: decision, challenge };
      }
    }
  }
  throw new Error(`[modular_api] An operational guard returned an invalid GuardResult: ${safeDescribe(result)}`);
}

function safeDescribe(value: unknown): string {
  try {
    return JSON.stringify(value) ?? String(value);
  } catch {
    return String(value);
  }
}
