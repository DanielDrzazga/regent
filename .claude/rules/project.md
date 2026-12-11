# Regent — project context

- Regent is a developer tool: an SDD (Spec-Driven Development) framework shipped as a Claude Code
  plugin. No components that need a build — the plugin works right after installation.
- This repo does not run the SDD cycle (no `ai/`). A change goes on its own branch and reaches
  `main` through a PR after the gate: `make check` (framework lint + `claude plugin validate .`)
  (lint `RESULT: OK` — on a branch before `make bump`, `RESULT: WARN` with only the "already released"
  warning; validate `Validation passed`; the plugin directory checks validate prints — `LICENSE_MISSING`,
  `ICON_MISSING` — do not change that result) and a smoke run in a test project.
- This repo is the source of truth for the framework. Deliberate decisions and postponed ideas:
  `docs/roadmap.md`.
- Language: the "Language" rule in `context/role.md`.
