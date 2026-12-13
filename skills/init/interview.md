# /regent:init — Step 1-alt interview rounds (--manual)

Read once, at Step 1-alt. The gate (wait after each round, then delegate) stays in `SKILL.md`.

### Round 1: Stack
```
1. Which runtime and language? (Node.js + TypeScript, Python, Go, ...)
2. Which backend framework? (NestJS, Express, FastAPI, ...)
3. Which database? (PostgreSQL, MySQL, MongoDB, ...)
4. Package manager? (npm, pnpm, yarn)
5. Does the project have a frontend? Which framework and bundler? (React+Vite, Next, Vue, ... / none)
```

If frontend = yes — a short follow-up round:
```
1. State management? (server-state + global client)
2. Styling and component library?
3. Component tests / browser E2E? (tools)
```

### Round 2: Architecture
```
1. Architecture type? (Modular Monolith, Microservices, Monolith)
2. Layer structure? (Domain/Application/Infrastructure/Interface)
3. DI container? (NestJS built-in, InversifyJS, manual)
4. Error handling pattern? (custom exceptions, HTTP errors)
```

### Round 3: Conventions
```
1. File naming? (kebab-case, camelCase, PascalCase)
2. Naming in code? (camelCase vars, PascalCase classes)
3. Formatter/Linter? (Prettier, ESLint, ...)
4. Git branching? (trunk-based, gitflow, ...)
5. Commit format? (conventional commits, custom)
```
