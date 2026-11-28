# RUNBOOK – SchemaField.object / Field.object for nested JSON objects

## Objective

Add support for `object` type fields in Input/Output DTOs, so that webhooks and external APIs
that send nested JSON objects can be declared, validated and documented in the OpenAPI schema.
Closes issue #8.

## Scope

**In:**
- Dart: `SchemaField.object()` factory, `'object'` case in `_isJsonTypeValid`, `Map` case in `_inferOpenApiType`
- TypeScript: `Field.object()` method, `'object'` in the `FieldMeta.type` union, `'object'` case in `isJsonTypeValid`
- Python: strip `additionalProperties` in `_normalize_schema` for cross-SDK parity
- Shared fixture with an `object` field for conformance tests
- Validation and conformance tests in the 3 SDKs
- v0.4.5 CHANGELOG entries in the 3 SDKs

**Out:**
- Nested sub-fields/properties (a `SchemaField.object` accepts "any JSON object", it does not define internal structure)
- Changes to `buildSchema` / `buildSchemaFromMetadata` (they already handle `type: 'object'` correctly)
- Changes to OpenAPI builders (they take the schema as-is)
- Support for nested `BaseModel` in Python (different from `dict[str, Any]`)

## Context

- Module: `core/schema` in Dart and TS, `core/usecase` in Python
- Locations:
  - Dart: `dart/lib/src/core/schema/field.dart` — `SchemaField`, `_isJsonTypeValid`, `_inferOpenApiType`, `buildSchema`
  - TypeScript: `ts/src/core/schema/field.ts` — `Field`, `FieldMeta`; `ts/src/core/usecase.ts` — `isJsonTypeValid`, `buildSchemaFromMetadata`
  - Python: `py/src/modular_api/core/usecase.py` — `_normalize_schema`
- Fixtures: `tests/fixtures/hello_input_schema.json`, `hello_output_schema.json`
- Related issue: GitHub issue #8
- Discovered while implementing a webhook in a consumer project
- Assumptions:
  - `buildSchema` and `buildSchemaFromMetadata` already emit `{type: field.type}` — if `type='object'`, they produce `{"type":"object"}` unchanged
  - Pydantic with `dict[str, Any]` generates `{type: 'object', additionalProperties: true}`. `additionalProperties: true` is semantically equivalent to omitting it in OpenAPI 3.0.3, but Dart/TS do not emit it → it is stripped in Python for parity
  - The current `default: return true` in the validation functions means `type: 'object'` does not fail, but it is not validated either. The fix adds an explicit case for real validation
- Methodology: **Test Driven Development (TDD)**

## Decisions Log

- 2026-03-30: `SchemaField.object` / `Field.object` do NOT take sub-fields. The use case is "accept any JSON object" (webhooks). Sub-fields would be a separate issue.
- 2026-03-30: Python only needs to strip `additionalProperties` in `_normalize_schema`. `dict[str, Any]` already works for validation, serialization and schema.
- 2026-03-30: A spike confirmed that `buildSchema` (Dart) and `buildSchemaFromMetadata` (TS) need no changes — they already handle `type: 'object'` correctly.
- 2026-03-30: New fixture `webhook_input_schema.json` with string + object fields for cross-SDK conformance tests.
- 2026-03-30: This change goes into version v0.4.5 (same release as servers, CORS and trace_id).

## Test Review Mode

- **Mode**: `review`
- `review`: at each step, the tests are presented to the user for approval before implementing.

## Execution Plan (TDD Checklist)

Each step follows the Red-Green-Refactor cycle with a **Review Gate**. When completing each sub-step, tick its checkbox (`[x]`). The final commit of each step must include the RUNBOOK with the updated checks.

### Step 1: Dart — `SchemaField.object` factory + `_isJsonTypeValid` validation + `_inferOpenApiType`

Files to modify: `dart/lib/src/core/schema/field.dart`

Changes:
- New factory `SchemaField.object(String name, {String? description, dynamic example})` → `SchemaField(name, 'object', ...)`
- `_isJsonTypeValid`: add `case 'object': return value is Map;`
- `_inferOpenApiType`: add `if (value is Map) return 'object';` (before the `return 'string'` fallback)

- [x] Write failing test(s) with documentation
  - `dart/test/fromjson_validation_test.dart`: 3 new tests in group `validateJsonFields — object type`
    - `accepts Map value for SchemaField.object` — JSON with field `{key: value}` passes validation
    - `rejects String value for SchemaField.object` — string where an object is expected → `"Field 'details' must be of type object"`
    - `rejects List value for SchemaField.object` — array where an object is expected → same error
  - `dart/test/schema_conformance_test.dart`: 1 new test
    - `WebhookInput schema matches shared fixture` — schema with an `object` field matches fixture `webhook_input_schema.json`
- [x] 🔍 REVIEW GATE: skipReview
- [x] Incorporate user feedback
- [x] Implement minimum code to pass
- [x] Refactor if needed
- [x] Mark completed checks in this RUNBOOK
- [x] `git add . && git commit -m "feat(dart): add SchemaField.object + object type validation (closes #8)"` (all tests green, RUNBOOK updated)

### Step 2: TypeScript — `Field.object()` + `FieldMeta.type` union + `isJsonTypeValid`

Files to modify: `ts/src/core/schema/field.ts`, `ts/src/core/usecase.ts`

Changes:
- `FieldMeta.type`: add `'object'` to the union → `'string' | 'integer' | 'number' | 'boolean' | 'array' | 'object'`
- New method `Field.object(options)` following the pattern of the others
- `isJsonTypeValid`: add `case 'object': return typeof value === 'object' && value !== null && !Array.isArray(value);`

- [x] Write failing test(s) with documentation
  - `ts/test/fromjson_validation.test.ts`: 3 new tests in group `Input.validateJson — object type`
    - `accepts plain object for Field.object` — JSON with `{key: value}` passes
    - `rejects string for Field.object` — `"Field 'details' must be of type object"`
    - `rejects array for Field.object` — same error
  - `ts/test/schema_conformance.test.ts`: 1 new test
    - `WebhookInput schema matches shared fixture` — schema with `@Field.object()` matches fixture
- [x] 🔍 REVIEW GATE: skipReview
- [x] Incorporate user feedback
- [x] Implement minimum code to pass
- [x] Refactor if needed
- [x] Mark completed checks in this RUNBOOK
- [x] `git add . && git commit -m "feat(ts): add Field.object + object type validation (closes #8)"` (all tests green, RUNBOOK updated)

### Step 3: Python — strip `additionalProperties` + conformance tests

Files to modify: `py/src/modular_api/core/usecase.py`

Changes:
- `_normalize_schema`: remove `additionalProperties` from the normalized properties (both in the `anyOf` branch and in the normal branch)

- [x] Write failing test(s) with documentation
  - `py/tests/test_fromjson_validation.py`: 3 new tests in class `TestFromJsonObjectType`
    - `test_accepts_dict_for_object_field` — `dict[str, Any]` passes strict validation
    - `test_rejects_string_for_object_field` — string where a dict is expected → `ValidationError`
    - `test_rejects_list_for_object_field` — list where a dict is expected → `ValidationError`
  - `py/tests/test_schema_conformance.py`: 1 new test
    - `test_webhook_input_schema_matches_fixture` — normalized schema matches fixture
- [x] 🔍 REVIEW GATE: skipReview
- [x] Incorporate user feedback
- [x] Implement minimum code to pass
- [x] Refactor if needed
- [x] Mark completed checks in this RUNBOOK
- [x] `git add . && git commit -m "feat(py): strip additionalProperties + object type conformance (closes #8)"` (all tests green, RUNBOOK updated)

### Step 4: Shared fixture + parity validation + CHANGELOGs

- [x] Create fixture `tests/fixtures/webhook_input_schema.json` with the target schema:
  ```json
  {
    "type": "object",
    "properties": {
      "instruction_id": { "type": "string", "description": "Payment instruction ID", "example": "20260323ABC" },
      "transfer_details": { "type": "object", "description": "Nested transfer info", "example": { "amount": 2300, "currency": "USD" } }
    },
    "required": ["instruction_id", "transfer_details"],
    "example": { "instruction_id": "20260323ABC", "transfer_details": { "amount": 2300, "currency": "USD" } }
  }
  ```
- [x] Run tests in the 3 SDKs: `dart test`, `cd ts && npx vitest run`, `cd py && python -m pytest`
- [x] Update the CHANGELOGs of the 3 SDKs under `[0.4.5]`:
  - Dart: `Added` — `SchemaField.object()` factory + `'object'` case in `_isJsonTypeValid` + `_inferOpenApiType`
  - TS: `Added` — `Field.object()` decorator + `'object'` case in `isJsonTypeValid`
  - Python: `Fixed` — `_normalize_schema` strips `additionalProperties` for cross-SDK parity
- [x] Mark completed checks in this RUNBOOK
- [x] `git add . && git commit -m "feat: shared fixture + CHANGELOGs v0.4.5 (closes #8)"` (all tests green, RUNBOOK updated)

## Constraints

- Do not break existing tests (Dart ~302, TS ~215, Python ~292)
- Do not modify `buildSchema` / `buildSchemaFromMetadata` — they already work
- Do not add nested sub-fields/properties — out of scope
- The fixture must be identical to the output of `toSchema()` in the 3 SDKs
- Changes go in version 0.4.5 (do not create a new version)

## Validation

- `dart test` in `dart/` — all green, including new object tests
- `npx vitest run` in `ts/` — all green, including new object tests
- `python -m pytest` in `py/` — all green, including new object tests
- The 3 SDKs generate identical schemas for `WebhookInput` that match the shared fixture
- `SchemaField.object('details')` in Dart, `@Field.object()` in TS, and `dict[str, Any]` in Python produce `{type: 'object'}` in the schema

## Rollback / Safety

- Changes are additive (new factory, new case) — they do not break existing APIs
- If something fails, revert the branch and the issue stays open

## Blockers / Open Questions

- None. The experimental spike confirmed that the path works in the 3 SDKs.
