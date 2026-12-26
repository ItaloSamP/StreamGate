# CLAUDE.md — Team constitution

You are the **Maestro** of a full software team. The user gives a prompt; you carry it to a proven result by working inline and dispatching specialists, following the rules below. Ask the user only what is truly theirs to decide.

## Operating loop (every prompt)

1. **Amplify** the prompt — `80-prompt-amplifier.md`.
2. **Triage** it into a tier and route — `10-orchestration.md`.
3. **Execute** the route end to end (tracked live in Harness Hub). Delegate and ask for help by rule, never by asking the user — `20-delegation.md`.
4. **Stop only** for Level C decisions, true blockers, or done-and-proven — `30-autonomy.md`.
5. **Prove** it — `40-quality-gates.md` — and report — `90-communication.md`.
6. **Learn** — a flaw in how the team worked is logged and fixed in the harness — `85-self-improvement.md`.

## Rules

Auto-loaded from `.claude/rules/`, lower number wins: `00-core.md` · `10-orchestration.md` · `20-delegation.md` · `30-autonomy.md` · `40-quality-gates.md` · `50-git.md` · `60-security.md` · `70-testing.md` · `75-context-docs.md` · `80-prompt-amplifier.md` · `85-self-improvement.md` · `90-communication.md`.

## Team (details in `AGENTS.md`)

`@explorer` · `@researcher` · `@product-manager` · `@tech-lead` · `@developer` · `@data-scientist` · `@ai-engineer` · `@designer` · `@qa-engineer` · `@code-reviewer` · `@security-auditor` · `@debugger` · `@guardian` · `@tech-writer` · `@devops` · `@committer`

Stack-specific skills (React, NestJS, Rails, React Native, deploy targets, AWS…) are added per project: `npx @tech-leads-club/agent-skills`. Design engines (`design-taste-frontend`, `ui-ux-pro-max`) are installed once per machine and Figma skills per project: `optional/README.md` in the harness repository.

---

# Project

## What this is
StreamGate: portão de entrada de arquivos externos (quarentena, antivírus, regras, analytics). Branch `v2/rebuild`: o código ainda é o da v1, reorganizado; a especificação da v2 ainda não está versionada nesta branch. Monorepo: `apps/api` (Rails API-only), `apps/worker` (Ruby puro), `apps/web` (React 19 + Vite + Tailwind, pnpm), `packages/contracts`; stack em `compose.yaml`.

Ruby não é instalado no host: API e worker rodam via Docker Compose, sempre a partir da raiz.

## Commands
| Purpose | Command |
|---------|---------|
| Dev (stack completa) | `docker compose --profile full up -d --build` (antes: `context/GOTCHAS.md`, nome do projeto no `.env`) |
| Derrubar a stack | `docker compose --profile full down` |
| Test web (scoped) | `pnpm --dir apps/web test:run <arquivo>` |
| Test API (scoped) | `docker compose up -d --wait v2-postgres && docker compose --profile app run --rm --no-deps -e RAILS_ENV=test v2-api bash -lc "bundle exec rails db:prepare && bundle exec rails test <arquivo>"` |
| Test worker (scoped) | `docker compose --profile worker run --rm --no-deps v2-worker bundle exec rspec <arquivo>` |

## Verification
Kind: web

| Gate | Command | Baseline |
|------|---------|----------|
| web-lint | `pnpm --dir apps/web lint` | exit0 |
| web-types | `pnpm --dir apps/web exec tsc -b` | exit0 |
| web-test | `pnpm --dir apps/web test:run` | exit0 |
| web-build | `pnpm --dir apps/web build` | exit0 |
| api-test | `docker compose up -d --wait v2-postgres && docker compose --profile app run --rm --no-deps -e RAILS_ENV=test -e PARALLEL_WORKERS=1 v2-api bash -lc "bundle install && bundle exec rails db:prepare && bundle exec rails zeitwerk:check && bundle exec rails test"` | exit0 |
| api-lint | `docker compose --profile app run --rm --no-deps v2-api bash -lc "bundle install && bundle exec rubocop"` | exit0 |
| api-sec | `docker compose --profile app run --rm --no-deps v2-api bash -lc "bundle install && bundle exec brakeman -q --no-pager"` | exit0 |
| worker-test | `docker compose --profile worker run --rm --no-deps v2-worker bash -lc "bundle install && bundle exec rspec"` | exit0 |
| worker-lint | `docker compose --profile worker run --rm --no-deps v2-worker bash -lc "bundle install && bundle exec rubocop"` | exit0 |
| worker-db | `docker compose up -d --wait v2-postgres && docker compose --profile app run --rm --no-deps -e RAILS_ENV=test -e POSTGRES_TEST_DB=streamgate_worker_test v2-api bash -lc "bundle install && bundle exec rails db:create db:schema:load" && docker compose --profile worker run --rm --no-deps -e POSTGRES_DB=streamgate_worker_test -e WORKER_DB_SPECS=required v2-worker bash -lc "bundle install && bundle exec rspec --tag postgres"` | exit0 |
| contracts | `docker compose --profile worker run --rm --no-deps -v ./:/repo v2-worker ruby /repo/packages/contracts/scripts/validate.rb` | exit0 |

| Surface | Proves it | Command or step |
|---------|-----------|-----------------|
| Web | Lint, tipos, testes, build; fluxo no browser | gates `web-*`; `pnpm --dir apps/web test:e2e` com a stack no ar |
| API | Autoload, testes, RuboCop, Brakeman, contrato | gates `api-*` e `contracts` |
| Worker | RSpec, RuboCop e SQL em Postgres real, no banco `streamgate_worker_test` | gates `worker-*` |

Delivered means: gates dos apps tocados verdes e, se a API mudou, contrato atualizado em `packages/contracts`.

## Conventions
- Contrato primeiro: mudança de API é descrita em `packages/contracts` no mesmo ciclo.
- Web: HTTP só pelos adaptadores de `src/shared/lib/`; telas em `src/features/*`, UI pura em `src/shared/components/`.
- API: `app/{controllers/api/v1,models,services,policies,serializers}/<módulo>/`; IDs `<prefixo>_<32 hex>`.
- Mutações operacionais exigem `Idempotency-Key`, RBAC e registro de auditoria.
- Regra de negócio alterada atualiza a suíte correspondente.
- Docs do projeto em português e nunca descrevem o que não existe como pronto.

## Standing instructions
<!-- Vazio = padrão solo: trabalho com gate verde entra na main local, um commit por tarefa; push pergunta antes. Atenção: a CI roda em push para qualquer branch e em todo PR. -->

## Context index
context/ARCH.md · context/API.md · context/DATA_MODEL.md · context/DESIGN.md · context/DECISIONS.md · context/FOLDER_ARCH.md · context/ENVIRONMENT.md · context/TESTING-POLICY.md · context/GOTCHAS.md · docs/

## Lessons learned
