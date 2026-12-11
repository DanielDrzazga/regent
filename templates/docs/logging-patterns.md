# Logging Patterns

> Source of truth for `/regent:logging` and the `regent:logging-engineer` agent. Describes the project's **existing** logger
> — import path, API, levels and rules. It is NOT an instruction for building a logger.
> Fill in with specifics detected by `/regent:init` or given in the interview.

## Status

- [ ] Logging standard **deployed** (the logger exists in the code)
- [ ] Logging standard **to be implemented** (no logger — `/regent:logging` will stop and ask)

## Logger

| Field | Value |
|-------|-------|
| Library | [e.g. nestjs-pino / winston / pino / CustomLoggerService] |
| Import path | [e.g. `src/core/logging/custom-logger.service`] |
| Injection method | [e.g. DI through the constructor: `private readonly logger: CustomLoggerService`] |
| Output format | [e.g. structured JSON] |

## Logger API

Describe the exact methods used in the project — one call per method, copied from the code:

```
[e.g. this.logger.info({ action: "ORDER_CREATED", message: "Order created", context: { orderId } })
      this.logger.error({ action: "PAYMENT_API_ERROR", message: "...", error: { message, stack } })]
```

## Levels

| level | When |
|-------|------|
| `debug` | Diagnostics, method inputs/outputs, intermediate states (off in prod) |
| `info`  | Normal flow / business event OK |
| `warn`  | Recoverable — retry, fallback, non-blocking missing data |
| `error` | Operation error (with an `error` object) |
| `fatal` | Critical / unrecoverable |

## Log types (if the project has them — remove otherwise)

- [e.g. `business()` — a domain event understandable to a non-technical audience]
- [e.g. `technical()` — HTTP/DB/retry/errors]

## Decorators / helpers (if any)

- [e.g. `@LogDuration()` — measures method duration]
- [e.g. `@WithEventContext()` — CQRS handler, sets `contextType: event`]

## Rules (hard)

- `context`: entity IDs ONLY — **zero PII/secrets** (phone, e-mail, token, password).
- One log per operation — not in a loop / hot path.
- [e.g. `action`: `NOUN_VERB`, UPPERCASE (`MESSAGE_SENT`, not `sendMessage`)]
- [e.g. Do not log in the `domain/` layer]
- [e.g. Do not duplicate the request log (an HTTP interceptor logs it)]
- [e.g. The `contextId` / `@timestamp` fields are set automatically — not manually]

## Examples per layer

- [e.g. Application (use case): `info` on entry/exit of a domain operation]
- [e.g. Infrastructure (integration): `error` on external calls in `catch`]

## Synchronization with observability (optional — if the project has `ai/docs/observability/`)

If the project maintains dashboards/alerts in `ai/docs/observability/`, and they filter on
specific `action` values (often hardcoded in a Filters aggregation) — **changing an `action`
silently breaks the dashboard/alert** (the panel shows 0, nothing warns). After adding / renaming / removing
a logged `action` (or changing `type`/`module`), check `ai/docs/observability/maintenance.md`.

This link is enforced by: `/regent:logging` (Step 4.5) and `/regent:verify` (Stage 7). If the project has no observability —
skip this section.
