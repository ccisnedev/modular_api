// ============================================================
// core/error_type.ts
// The `error_type` log field: the class of an exception, never
// anything the exception says. Mirror of `_errorType` in Dart
// and `_error_type` in Python.
// ============================================================

import { UseCaseException } from './use_case_exception';

/**
 * Classes the framework recognizes, most specific first, each with a constant name. They are
 * the classes the use case handler treats specifically: the same set as in Dart and Python.
 *
 * The constant is what makes the field safe: `error.name` is an ordinary writable property, and
 * a class or constructor name is chosen by whoever wrote the class, so neither is read.
 */
const RECOGNIZED: ReadonlyArray<readonly [abstract new (...args: never[]) => unknown, string]> = [
  [UseCaseException, 'UseCaseException'],
  [SyntaxError, 'SyntaxError'],
  [TypeError, 'TypeError'],
  [RangeError, 'RangeError'],
];

/** `error_type` for any other class, the same value in the three SDKs. */
export const UNRECOGNIZED_ERROR_TYPE = 'unrecognized';

/**
 * The class of `error`, for the `error_type` log field: the constant of the first recognized
 * class it is an instance of, otherwise {@link UNRECOGNIZED_ERROR_TYPE}.
 */
export function errorTypeOf(error: unknown): string {
  for (const [cls, name] of RECOGNIZED) {
    if (error instanceof cls) return name;
  }
  return UNRECOGNIZED_ERROR_TYPE;
}
