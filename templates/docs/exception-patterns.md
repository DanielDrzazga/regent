# Exception Patterns

> Optional. Fill in if `/regent:init` detects custom exception classes / a global error handler.

## Exception hierarchy

| Exception | When | HTTP status |
|-----------|------|-------------|
| [e.g. `DomainError`] | [e.g. business rule violation] | [e.g. 422] |
| [e.g. `NotFoundError`] | [e.g. resource does not exist] | [e.g. 404] |
| [e.g. `ValidationError`] | [e.g. invalid input data] | [e.g. 400] |

## Rules

- Throw **typed** domain exceptions, not a generic `Error`.
- [e.g. Domain exceptions in `domain/`/`application/`; mapping to HTTP in `interface/`]
- A global handler maps exceptions → response (code + safe message).
- **Do not expose** internal details/stack trace in the response to the client.
- Log errors with the error object, per `logging-patterns.md`.

## Global handler

- [Mechanism — e.g. NestJS `ExceptionFilter` / Express error middleware]
- [Path — e.g. `src/core/exceptions/`]

## Error response format

```
[e.g. { "error": { "code": "VALIDATION_ERROR", "message": "Safe message for the client" } }]
```
