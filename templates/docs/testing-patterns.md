# Testing Patterns

> Optional. Fill in based on the existing tests and the test runner configuration.

## Test pyramid

| Type | Target | Focus |
|------|--------|-------|
| Unit | [e.g. ≥80% coverage] | [e.g. business logic, validation] |
| Component (UI) | [e.g. key components] | [e.g. render + interaction — remove without a frontend] |
| Integration | [e.g. key flows] | [e.g. API endpoints, DB operations] |
| E2E | [e.g. critical paths] | [e.g. full API and/or browser scenarios] |

## Structure

```
[directory tree — e.g.
tests/
├── helpers/   # factories, mocks, builders, setup
├── unit/
├── integration/
└── e2e/
]
```

## Mocks-first

- Mock external dependencies; **NEVER** duplicate production code in tests.
- Share mocks/factories from [e.g. `tests/helpers/`] — no inline mocks (DRY).
- Integration/E2E: [e.g. real DB (testcontainers / test DB)], mock ONLY external APIs.

## Rules

- **Behavior, not implementation** — test WHAT, not HOW.
- **Arrange-Act-Assert**.
- Descriptive names: [e.g. `should_return_error_when_email_is_invalid`].
- One test = one scenario; no flaky tests.
- Durations: [e.g. unit < 100ms, integration < 1s, e2e < 5s].
- Every AC has a test; edge cases and error paths covered.

## UI tests (if the project has a frontend — remove in backend-only)

- **Component tests**: render + user interaction + assertion on visible behavior
  (not internal state); HTTP mock per `frontend-patterns.md` (Component tests section).
- **Browser E2E**: critical paths only (login, core flows); real backend.
- User-facing selectors (role/label), `data-testid` only when there is no role.
- Tools and conventions: `ai/docs/patterns/frontend-patterns.md` — single source.

## Tools

| Element | Value |
|---------|-------|
| Runner | [e.g. Jest / Vitest] |
| Coverage | [e.g. c8] |
| Commands | `make test`, `make test-unit`, `make test-component` (UI), `make test-coverage` |
