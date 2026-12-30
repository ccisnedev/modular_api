// ============================================================
// core/error_type.ts
// The `error_type` log field: the class of an exception, never
// anything the exception says. Mirror of `_errorType` in Dart
// and `_error_type` in Python.
// ============================================================

import { UseCaseException } from './use_case_exception';

/**
 * Classes the framework recognizes, most specific first, each with a constant name.
 *
 * The constant is what makes the field safe: `error.name` is an ordinary writable property, so
 * code that rejects a value can put that value in it, and it would reach the log.
 */
const RECOGNIZED: ReadonlyArray<readonly [abstract new (...args: never[]) => unknown, string]> = [
  [UseCaseException, 'UseCaseException'],
  [SyntaxError, 'SyntaxError'],
  [TypeError, 'TypeError'],
  [RangeError, 'RangeError'],
  [ReferenceError, 'ReferenceError'],
  [URIError, 'URIError'],
  [EvalError, 'EvalError'],
];

const IDENTIFIER = /^[A-Za-z_$][\w$]{0,99}$/;

/**
 * The class of `error`, for the `error_type` log field.
 *
 * A recognized class gives its constant name. Any other class gives the name its constructor
 * declares, read through the prototype and not from the instance, and only when it is a plain
 * identifier; otherwise `'Error'` or `'unknown'`.
 */
export function errorTypeOf(error: unknown): string {
  for (const [cls, name] of RECOGNIZED) {
    if (error instanceof cls) return name;
  }
  try {
    const proto: unknown =
      error === null || error === undefined ? null : Object.getPrototypeOf(error);
    const ctor: unknown =
      proto === null ? undefined : (proto as { constructor?: unknown }).constructor;
    const declared = typeof ctor === 'function' ? ctor.name : undefined;
    if (typeof declared === 'string' && IDENTIFIER.test(declared)) return declared;
  } catch {
    // A proxy or an exotic object: fall through to the generic names.
  }
  return error instanceof Error ? 'Error' : 'unknown';
}
