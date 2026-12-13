# Naming Conventions

> Fill in based on the existing files and code detected by `/regent:init`.

## Files and directories

| Element | Convention | Example |
|---------|------------|---------|
| Files | [e.g. kebab-case] | `user-registration.service.ts` |
| Directories | [e.g. kebab-case] | `template-management/` |
| File suffixes | [by role] | `*.service.ts`, `*.repository.ts`, `*.entity.ts`, `*.controller.ts` |
| Test files | [e.g. `*.spec.ts` / `*.test.ts`] | `user.service.spec.ts` |

## Code

| Element | Convention | Example |
|---------|------------|---------|
| Classes / types | [e.g. PascalCase] | [e.g. `UserRepository`] |
| Variables / functions | [e.g. camelCase] | [e.g. `findByEmail`] |
| Constants | [e.g. UPPER_SNAKE_CASE] | [e.g. `MAX_RETRY_COUNT`] |
| Interfaces | [e.g. PascalCase without `I`] | `UserRepository` |
| Enums | [PascalCase + values] | `OrderStatus.Pending` |

## Domain naming

- Names describe **intent**, not implementation (`findActiveUsers`, not `queryUsers2`).
- Methods: verb + noun (`createOrder`, `sendNotification`).
- Booleans: `is`/`has`/`can` (`isActive`, `hasAccess`).

## Class name schemes (by role)

| Role | Scheme | Example |
|------|--------|---------|
| [e.g. Entity] | [e.g. `{Name}` (singular)] | [e.g. `Order`] |
| [e.g. Domain event] | [e.g. `{Noun}{VerbPastTense}Event`] | [e.g. `OrderCreatedEvent`] |
| [e.g. Exception] | [e.g. `{Description}Exception`] | [e.g. `OrderNotFoundException`] |
| [e.g. Repository] | [e.g. `{Name}Repository`] | [e.g. `OrderRepository`] |
| [e.g. Service / Controller / Adapter] | [scheme] | [example] |

## Database

| Type | Convention | Example |
|------|------------|---------|
| Tables | [e.g. snake_case, plural] | [e.g. `order_items`] |
| Columns | [e.g. snake_case] | [e.g. `created_at`] |
| Indexes | [e.g. `idx_{table}_{columns}`] | [e.g. `idx_orders_user_id`] |

## API

| Type | Convention | Example |
|------|------------|---------|
| Endpoints | [e.g. kebab-case, REST] | [e.g. `/order-items/:id`] |
| Path params | [e.g. camelCase / UPPER_SNAKE] | `:orderId` |
| Query params | [e.g. camelCase] | [e.g. `?pageSize=20`] |
| Body fields | [e.g. camelCase] | [e.g. `{ "templateName": "..." }`] |

## Log `action`

[e.g. `NOUN_VERB`, UPPERCASE (`MESSAGE_SENT`)] — only if the project's logger uses an event name; see `logging-patterns.md`.
