# DI Patterns

> Optional. Fill in if `/regent:init` detects a DI container. Describes how to inject dependencies.

## Container

| Field | Value |
|-------|-------|
| Mechanism | [e.g. NestJS built-in / InversifyJS / manual] |
| Registration | [e.g. module `@Module({ providers: [...] })`] |

## Injection rules

- [e.g. Injection through the **constructor** (not property/setter)]
- Dependency on an **abstraction** (interface/port), not a concrete implementation.
- [e.g. Stateless services; state → dedicated objects]

```
[e.g. constructor(private readonly userRepository: UserRepository) {}]
```

## Tokens / ports

- [How to define ports and bind them to implementations — e.g. `provide: USER_REPOSITORY, useClass: PrismaUserRepository`]

## Scopes

| Scope | When |
|-------|------|
| [e.g. Singleton] | [e.g. default] |
| [e.g. Request-scoped] | [e.g. when request context is needed] |

## Tests

- In tests, inject port mocks (shared mocks from [e.g. `tests/helpers/mocks/`]).
