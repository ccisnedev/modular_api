# Changelog

## [0.7.7](https://github.com/ccisnedev/modular_api/compare/modular_api_sqlserver-v0.7.6...modular_api_sqlserver-v0.7.7) (2026-12-08)


### Bug Fixes

* **deps:** modular_api_sqlserver accepts modular_api 0.10 ([#127](https://github.com/ccisnedev/modular_api/issues/127)) ([d194a96](https://github.com/ccisnedev/modular_api/commit/d194a96ecccbc91fb334bb26419ef43637b9f976))

## [0.7.6](https://github.com/ccisnedev/modular_api/compare/modular_api_sqlserver-v0.7.5...modular_api_sqlserver-v0.7.6) (2026-12-03)


### Bug Fixes

* **deps:** modular_api_sqlserver accepts modular_api 0.9 ([#90](https://github.com/ccisnedev/modular_api/issues/90)) ([#104](https://github.com/ccisnedev/modular_api/issues/104)) ([278ca42](https://github.com/ccisnedev/modular_api/commit/278ca42716a3061db08ae01e79763f0212dc141e))

## [0.7.5](https://github.com/ccisnedev/modular_api/compare/modular_api_sqlserver-v0.7.4...modular_api_sqlserver-v0.7.5) (2026-11-28)


### Bug Fixes

* translate remaining Spanish comments, identifiers and test data to English ([#87](https://github.com/ccisnedev/modular_api/issues/87)) ([acf33e0](https://github.com/ccisnedev/modular_api/commit/acf33e094296faea70ac829a7be04b76bc093401))

## [0.7.4](https://github.com/ccisnedev/modular_api/compare/modular_api_sqlserver-v0.7.3...modular_api_sqlserver-v0.7.4) (2026-11-27)


### Bug Fixes

* **deps:** accept modular_api 0.8 in the Dart SQL Server plugin ([#71](https://github.com/ccisnedev/modular_api/issues/71)) ([cced509](https://github.com/ccisnedev/modular_api/commit/cced509c4769a3c65a66db4d7d485ec97bf5ce95))

## [0.7.3](https://github.com/ccisnedev/modular_api/compare/modular_api_sqlserver-v0.7.2...modular_api_sqlserver-v0.7.3) (2026-11-26)


### Bug Fixes

* **ts:** ship CHANGELOG.md in the npm package ([#59](https://github.com/ccisnedev/modular_api/issues/59)) ([64687f1](https://github.com/ccisnedev/modular_api/commit/64687f191e8ca0e57b1e39c5f38100759a1ef601))

## [0.7.2](https://github.com/ccisnedev/modular_api/compare/modular_api_sqlserver-v0.7.1...modular_api_sqlserver-v0.7.2) (2026-11-26)


### Miscellaneous Chores

* **release:** release the leaf projects as 0.7.2 ([#51](https://github.com/ccisnedev/modular_api/issues/51)) ([eb3b293](https://github.com/ccisnedev/modular_api/commit/eb3b293f2c5989fc83caae796e39eb0ed624f693))

## [0.7.1 and earlier] Before release-please

Until 0.7.1 each language kept its own changelog. They are reproduced below unchanged, one
subsection per language, with their headings moved down two levels. From 0.7.2 on,
this file is written by release-please and covers the three languages at once
([ADR-0006](https://github.com/ccisnedev/modular_api/blob/main/docs/adr/0006-per-project-versioning-across-the-three-sdks.md)).

### Dart (pub.dev)

#### 0.7.1

- Version bump for cross-SDK parity (ADR-0002); no functional changes.

#### 0.7.0

- raise the `modular_api` constraint to `^0.7.0`: `^0.6.0` resolves to `>=0.6.0 <0.7.0`, so this package would have shipped at 0.7.0 requiring a 0.6.x modular_api — a version conflict for anyone using both

#### 0.6.0

- add typed command parameters via `DbParameter` (name, value, direction input/output/inputOutput, free-form `typeHint`) with `input`/`output`/`inputOutput` helpers
- add `DbCommandKind.procedure` for stored-procedure execution (the adapter maps it to EXEC/CALL; rows via `query`, no-rows via `execute`)
- add optional `DbProcedureOutcome` (returnValue, outputParameters) on `DbRowSet` and `DbExecutionSummary`
- extend shared-fixture conformance coverage for the new contracts across the three SDKs
- additive and non-breaking: `DbCommand` keeps its signature (parameters already accept any value)
- update `modular_api` dependency to `^0.6.0`

#### 0.5.0

- version bump for cross-SDK parity (ADR-0002); no functional changes
- update `modular_api` dependency to `^0.5.0`

#### 0.4.8

- switch `modular_api` dependency from local path to published `^0.4.8`
- keep SQL Server metadata reader and connection settings in this package as the clean-room owner

#### 0.4.7

- bootstrap `modular_api_sqlserver` for Dart
- add the first SQL Server database client slice with shared contracts, repository helpers, and health support
- add tests for defaults, result helpers, lease ownership, transactions, close flows, and GraphQL support bundling

### TypeScript (npm)

#### 0.7.1

- Version bump for cross-SDK parity (ADR-0002); no functional changes.

#### 0.7.0

- version bump for cross-SDK parity (ADR-0002); no functional changes

#### 0.6.0

- add typed command parameters via `DbParameter` (name, value, direction input/output/inputOutput, free-form `typeHint`) with `input`/`output`/`inputOutput` helpers
- add `DbCommandKind.procedure` for stored-procedure execution (the adapter maps it to EXEC/CALL; rows via `query`, no-rows via `execute`)
- add optional `DbProcedureOutcome` (returnValue, outputParameters) on `DbRowSet` and `DbExecutionSummary`
- extend shared-fixture conformance coverage for the new contracts across the three SDKs
- additive and non-breaking: `DbCommand` keeps its signature (parameters already accept any value)

#### 0.5.0

- version bump for cross-SDK parity (ADR-0002); no functional changes

#### 0.4.7

- bootstrap `@macss/modular-api-sqlserver`
- add the first SQL Server database client slice with shared contracts, repository helpers, and health support
- add tests for defaults, result helpers, lease ownership, transactions, close flows, and GraphQL support bundling

### Python (PyPI)

#### 0.7.1

- Version bump for cross-SDK parity (ADR-0002); no functional changes.

#### 0.7.0

- version bump for cross-SDK parity (ADR-0002); no functional changes

#### 0.6.0

- add typed command parameters via `DbParameter` (name, value, direction input/output/inputOutput, free-form `typeHint`) with `input`/`output`/`inputOutput` helpers
- add `DbCommandKind.procedure` for stored-procedure execution (the adapter maps it to EXEC/CALL; rows via `query`, no-rows via `execute`)
- add optional `DbProcedureOutcome` (returnValue, outputParameters) on `DbRowSet` and `DbExecutionSummary`
- extend shared-fixture conformance coverage for the new contracts across the three SDKs
- additive and non-breaking: `DbCommand` keeps its signature (parameters already accept any value)

#### 0.5.0

- version bump for cross-SDK parity (ADR-0002); no functional changes

#### 0.4.7

- bootstrap `macss-modular-api-sqlserver`
- add the first SQL Server database client slice with shared contracts, repository helpers, and health support
- add tests for defaults, result helpers, lease ownership, transactions, close flows, and GraphQL support bundling
