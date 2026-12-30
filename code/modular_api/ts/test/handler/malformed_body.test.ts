// ============================================================
// handler/malformed_body.test.ts
// A body that cannot become the use case input is a client
// error: 400, not 500 (issue #44).
// ============================================================

import { describe, it, expect } from 'vitest';
import express from 'express';
import request from 'supertest';
import { Input, Output, UseCase, type UseCaseFactory } from '../../src/core/usecase';
import { Field } from '../../src/core/schema/field';
import { useCaseHandler } from '../../src/core/usecase_handler';
import { bodyParserErrorHandler } from '../../src/core/body_parser_error_handler';
import { loggingMiddleware, LOGGER_LOCALS_KEY } from '../../src/core/logger/logging_middleware';
import { LogLevel, type ModularLogger } from '../../src/core/logger/logger';
import { UseCaseException } from '../../src/core/use_case_exception';

class CountInput extends Input {
  @Field.string({ description: 'count' })
  count!: string;
}

class CountOutput extends Output {
  @Field.string({ description: 'count' })
  count!: string;
  get statusCode() {
    return 200;
  }
}

/**
 * Commands a test puts in `count` to make fromJson throw, each quoting the value it got the way
 * real mapping code does. The Dart and Python suites have the same commands.
 */
/** Classes whose names carry the marker: a class name is not a safe source for `error_type`. */
class LEAKMARK123Error extends Error {}
class LEAKMARK123TypeError extends TypeError {}

function rejectByCommand(raw: string): void {
  const [command, value] = [raw.slice(0, raw.indexOf(':')), raw.slice(raw.indexOf(':') + 1)];
  switch (command) {
    case 'reject':
      throw new UseCaseException({
        statusCode: 400,
        message: `Rejected count ${value}`,
        errorCode: 'REJECTED',
        details: { count: value },
      });
    case 'unavailable':
      throw new UseCaseException({
        statusCode: 503,
        message: `No counter for ${value}`,
        errorCode: 'UNAVAILABLE',
      });
    case 'crash':
      throw new Error(`Cannot count ${value}`);
    case 'range':
      throw new RangeError(`Count out of range: ${value}`);
    case 'hostile':
      throw new LEAKMARK123Error(`Cannot count ${value}`);
    case 'hostile-shape':
      throw new LEAKMARK123TypeError(`Cannot count ${value}`);
    case 'unserializable':
      // JSON.stringify cannot serialize a BigInt, so the error response itself fails.
      throw new UseCaseException({
        statusCode: 400,
        message: `Rejected count ${value}`,
        errorCode: 'REJECTED',
        details: { count: BigInt(1) },
      });
    case 'name': {
      // `name` is an ordinary writable property: it is not a safe source for the class.
      const error = new TypeError('Bad count');
      error.name = value;
      throw error;
    }
  }
}

/** A hand-written fromJson that trusts the shape of the body, as fromJson code often does. */
class CountUseCase extends UseCase<CountInput, CountOutput> {
  readonly input: CountInput;
  constructor(input: CountInput) {
    super();
    this.input = input;
  }

  static fromJson(json: Record<string, unknown>): CountUseCase {
    const raw = (json['count'] as string).trim(); // TypeError when missing or not a string
    if (raw === 'boom') {
      throw new UseCaseException({ statusCode: 422, message: 'No boom', errorCode: 'BOOM' });
    }
    rejectByCommand(raw);
    const input = new CountInput();
    input.count = BigInt(raw).toString(); // SyntaxError when not an integer
    return new CountUseCase(input);
  }

  validate() {
    return null;
  }

  async execute(): Promise<CountOutput> {
    const output = new CountOutput();
    output.count = this.input.count;
    return output;
  }
}

/** The same order as ModularApi: logging, then the JSON parser and its error handler. */
function buildApp(logLines: string[] = []) {
  const app = express();
  app.use(
    loggingMiddleware({
      logLevel: LogLevel.debug,
      serviceName: 'test-svc',
      writeFn: (line: string) => logLines.push(line),
    }),
  );
  app.use(express.json());
  app.use(bodyParserErrorHandler);
  app.post('/count', useCaseHandler(CountUseCase.fromJson as UseCaseFactory));
  return app;
}

function post(app: express.Express, body: string) {
  return request(app).post('/count').set('Content-Type', 'application/json').send(body);
}

describe('malformed request bodies (issue #44)', () => {
  it.each(['{not json', '{', 'nul', '"text"', '42', 'null', 'true'])(
    'unparseable or non-container JSON %j returns 400',
    async (body) => {
      const res = await post(buildApp(), body);
      expect(res.status).toBe(400);
      expect(res.body).toEqual({ error: 'Invalid JSON in request body' });
    },
  );

  it.each(['[1, 2]', '[]'])('a JSON array %j returns 400', async (body) => {
    const res = await post(buildApp(), body);
    expect(res.status).toBe(400);
    expect(res.body).toEqual({ error: 'Request body must be a JSON object' });
  });

  it.each([
    ['missing field', {}],
    ['wrong type', { count: 5 }],
    ['unparseable value', { count: 'abc' }],
  ])('an error inside fromJson (%s) returns 400 without details', async (_, payload) => {
    const logLines: string[] = [];
    const res = await post(buildApp(logLines), JSON.stringify(payload));

    expect(res.status).toBe(400);
    expect(res.body).toEqual({ error: 'Invalid request body' });
    const levels = logLines.map((l) => JSON.parse(l)['level']);
    expect(levels).toContain('warning');
    expect(levels).not.toContain('error');
  });

  it('a UseCaseException inside fromJson keeps its status', async () => {
    const res = await post(buildApp(), JSON.stringify({ count: 'boom' }));
    expect(res.status).toBe(422);
    expect(res.body.error).toBe('BOOM');
  });

  it('a well-formed body still succeeds', async () => {
    const res = await post(buildApp(), JSON.stringify({ count: '7' }));
    expect(res.status).toBe(200);
    expect(res.body).toEqual({ count: '7' });
  });
});

// ── What a rejected body leaves in the log ──────────────────────────
//
// The exception behind a rejected body describes the input, and some quote it: V8's JSON.parse
// prints a fragment of the source, `BigInt('x')` prints the value. A body can carry a credential,
// so the log keeps only the status and the exception class. The same cases, with the same
// expectations, are in the Dart and Python suites.

const MARK = 'LEAKMARK123';
/** A truncated quote still leaks, so the check looks for a prefix of the marker. */
const MARK_PREFIX = 'LEAKMARK';

type LogCall = { level: string; msg: string; fields?: Record<string, unknown> };

function spyLogger(calls: LogCall[]): ModularLogger {
  const at =
    (level: string) =>
    (msg: string, fields?: Record<string, unknown>): void => {
      calls.push({ level, msg, fields });
    };
  return {
    traceId: 'test-trace',
    emergency: at('emergency'),
    alert: at('alert'),
    critical: at('critical'),
    error: at('error'),
    warning: at('warning'),
    notice: at('notice'),
    info: at('info'),
    debug: at('debug'),
  };
}

function buildSpiedApp(calls: LogCall[], options: { limit?: string } = {}) {
  const app = express();
  app.use((_req, res, next) => {
    res.locals[LOGGER_LOCALS_KEY] = spyLogger(calls);
    next();
  });
  app.use(express.json(options.limit ? { limit: options.limit } : {}));
  app.use(bodyParserErrorHandler);
  app.post('/count', useCaseHandler(CountUseCase.fromJson as UseCaseFactory));
  return app;
}

type LeakCase = {
  name: string;
  body: string;
  limit?: string;
  status: number;
  response: Record<string, unknown>;
  record: LogCall;
};

/** The response is unchanged; the one log record is exactly `record`; no part of the marker is logged. */
async function expectNoLeak(c: LeakCase): Promise<void> {
  const calls: LogCall[] = [];
  const res = await post(buildSpiedApp(calls, { limit: c.limit }), c.body);

  expect(res.status).toBe(c.status);
  expect(res.body).toEqual(c.response);
  expect(calls).toEqual([c.record]);
  expect(JSON.stringify(calls)).not.toContain(MARK_PREFIX);
}

const warning = (msg: string, fields: Record<string, unknown>): LogCall => ({
  level: 'warning',
  msg,
  fields,
});
const error = (msg: string, fields: Record<string, unknown>): LogCall => ({
  level: 'error',
  msg,
  fields,
});

describe('a rejected body leaves no request content in the log', () => {
  const cases: LeakCase[] = [
    {
      name: 'invalid JSON',
      body: `{"refreshToken": ${MARK}}`,
      status: 400,
      response: { error: 'Invalid JSON in request body' },
      record: warning('Invalid JSON in request body', { status: 400, error_type: 'SyntaxError' }),
    },
    {
      name: 'invalid JSON under a body limit',
      body: `{"refreshToken": ${MARK}}`,
      limit: '1kb',
      status: 400,
      response: { error: 'Invalid JSON in request body' },
      record: warning('Invalid JSON in request body', { status: 400, error_type: 'SyntaxError' }),
    },
    {
      name: 'not an object',
      body: `["${MARK}"]`,
      status: 400,
      response: { error: 'Request body must be a JSON object' },
      record: warning('Request body must be a JSON object', { status: 400 }),
    },
    {
      name: 'wrong shape for fromJson',
      body: `{"count": "${MARK}"}`,
      status: 400,
      response: { error: 'Invalid request body' },
      record: warning('Invalid request body', { status: 400, error_type: 'SyntaxError' }),
    },
    {
      name: 'UseCaseException 4xx from fromJson',
      body: `{"count": "reject:${MARK}"}`,
      status: 400,
      response: { error: 'REJECTED', message: `Rejected count ${MARK}`, details: { count: MARK } },
      record: warning('UseCaseException', { status: 400, error_type: 'UseCaseException' }),
    },
    {
      name: 'UseCaseException 5xx from fromJson',
      body: `{"count": "unavailable:${MARK}"}`,
      status: 503,
      response: { error: 'UNAVAILABLE', message: `No counter for ${MARK}` },
      record: error('UseCaseException', { status: 503, error_type: 'UseCaseException' }),
    },
    {
      name: 'unexpected exception from fromJson',
      body: `{"count": "crash:${MARK}"}`,
      status: 500,
      response: { error: 'Internal server error' },
      record: error('Unexpected error in use case handler', {
        status: 500,
        error_type: 'unrecognized',
      }),
    },
    {
      name: 'unrecognized class whose name carries the marker',
      body: `{"count": "hostile:${MARK}"}`,
      status: 500,
      response: { error: 'Internal server error' },
      record: error('Unexpected error in use case handler', {
        status: 500,
        error_type: 'unrecognized',
      }),
    },
    {
      name: 'subclass of a recognized class whose name carries the marker',
      body: `{"count": "hostile-shape:${MARK}"}`,
      status: 400,
      response: { error: 'Invalid request body' },
      record: warning('Invalid request body', { status: 400, error_type: 'TypeError' }),
    },
  ];
  it.each(cases)('$name', expectNoLeak);

  // error_type is a constant for each class the handler recognizes, never read from the error.
  const classes: LeakCase[] = [
    {
      name: 'TypeError',
      body: `{"token": "${MARK}"}`,
      status: 400,
      response: { error: 'Invalid request body' },
      record: warning('Invalid request body', { status: 400, error_type: 'TypeError' }),
    },
    {
      name: 'RangeError',
      body: `{"count": "range:${MARK}"}`,
      status: 400,
      response: { error: 'Invalid request body' },
      record: warning('Invalid request body', { status: 400, error_type: 'RangeError' }),
    },
    {
      name: 'TypeError whose name was overwritten',
      body: `{"count": "name:${MARK}"}`,
      status: 400,
      response: { error: 'Invalid request body' },
      record: warning('Invalid request body', { status: 400, error_type: 'TypeError' }),
    },
  ];
  it.each(classes)('error_type names the recognized class: $name', expectNoLeak);

  // The sanitized log must not move the catch boundaries: when the error response itself cannot
  // be serialized, the request fails exactly as it did before, outside the handler's catch.
  it('a UseCaseException whose response cannot be serialized fails as before', async () => {
    const calls: LogCall[] = [];
    const res = await post(buildSpiedApp(calls), `{"count": "unserializable:${MARK}"}`);

    // Express's own final handler answers, with the status the handler had already set.
    expect(res.status).toBe(400);
    expect(res.headers['content-type']).toMatch(/^text\/html/);
    expect(calls).toEqual([
      warning('UseCaseException', { status: 400, error_type: 'UseCaseException' }),
    ]);
    expect(JSON.stringify(calls)).not.toContain(MARK_PREFIX);
  });
});
