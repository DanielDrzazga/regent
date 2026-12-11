# Code Style

> Fill in based on the eslint/prettier/tsconfig detected by `/regent:init`.

## Tools

| Tool | Configuration | Command |
|------|---------------|---------|
| Linter | [e.g. ESLint — `.eslintrc.js`] | `make lint` |
| Formatter | [e.g. Prettier — `.prettierrc`] | `make format` |
| Type-check | [e.g. tsc — `tsconfig.json`] | `make type-check` |

## Formatting

| Rule | Value |
|------|-------|
| Indentation | [e.g. 2 spaces] |
| Quotes | [e.g. single] |
| Semicolons | [yes / no] |
| Max line length | [e.g. 100] |
| Trailing comma | [e.g. all] |

## Quality rules

- A function does ONE thing (SRP).
- [e.g. Max 3 levels of nesting]
- No dead code / commented-out code.
- No debug output (e.g. `console.log`) in commits.
- Error handling complete and typed (→ `exception-patterns.md`).
- No duplicated logic (DRY).
- Reuse before implementing — check whether a helper/util/pattern already exists.
- Code comments: [language of the existing comments — e.g. English].

## Imports

- [Order — e.g. external → internal → relative]
- [Path aliases — e.g. `@modules/*`, `@core/*`]
