# AGENTS.md — the team and its protocol

The roster of this repository's agents. How they work is defined once, in the rules Claude Code loads automatically with `CLAUDE.md`:

- Operating model, triage tiers, pipelines and the task-file states: `.claude/rules/10-orchestration.md`.
- Brief and handoff contracts, who helps whom, parallel work: `.claude/rules/20-delegation.md`.

## Roster

| Agent | Role | Writes | Model |
|-------|------|--------|-------|
| `@explorer` | Read-only codebase scout — returns compact `file:line` maps | nothing | haiku |
| `@researcher` | External research from primary sources, version-exact | `.specs/docs/research-*` | sonnet |
| `@product-manager` | WHAT and WHY — PRD / feature requirement with testable ACs | `.specs/docs/` | inherit |
| `@tech-lead` | HOW — architecture, decisions, slicing; specs, ADRs, RFCs | `.specs/docs/`, `context/DECISIONS.md` | inherit |
| `@developer` | Implements one task file or slice, with tests, proven | product code + tests in scope | inherit |
| `@data-scientist` | Data analysis, EDA, statistics, ML models (pandas/scikit-learn), SQL and BI models | analysis code, SQL, models, `.specs/docs/research-*` | inherit |
| `@ai-engineer` | LLM features — prompts, tool design, RAG, evals, agent architecture, model choice | product code, prompts, evals | inherit |
| `@designer` | UI/UX, design system, prototypes, Figma implementation | frontend code, `context/DESIGN.md` | inherit |
| `@qa-engineer` | Verifies ACs for real (API/CLI/browser), writes and repairs tests | test files, `.specs/logs/` | sonnet |
| `@code-reviewer` | Independent adversarial review of a diff | review report only | inherit |
| `@security-auditor` | Exploitability-focused security review and threat models | security reports only | inherit |
| `@debugger` | Root cause by scientific method, minimal fix + regression test | fix + test, `.specs/logs/debug-*` | inherit |
| `@guardian` | In-flight monitor, continuous validator & surgical repair wingman during execution | fixes on exclusive scope, `.specs/logs/guardian-*` | inherit |
| `@tech-writer` | Docs, context files, ADR entries, diagrams — verified against code | markdown | sonnet |
| `@devops` | Build, CI/CD, env, containers, deploy preparation and execution | config, pipelines, scripts | inherit |
| `@committer` | The only one who commits, pushes and opens PRs | git history | sonnet |

## Non-negotiables

1. Evidence or nothing — claims cite commands that were run.
2. The author does not review its own T2+ work.
3. Two writers never edit the same file.
4. Only `@committer` commits; push/PR/deploy need the user's approval unless a standing instruction exists.
5. No secrets in code, logs, commits or handoffs.
6. Never weaken a test or disable a check to get green.
7. Changes to this harness pass `node scripts/validate-harness.mjs`.
8. A flaw in how the team worked is logged (`node scripts/incident.mjs add`) and fixed in the harness, never just worked around (`.claude/rules/85-self-improvement.md`). A fix may tighten the harness on its own authority; loosening it is the user's decision.

## StreamGate

Comandos e gates: seção *Project* do `CLAUDE.md`.

### 🗺️ Mapa Topológico e Domínios

O ecossistema adota Bounded Contexts estritos. Nunca espalhe regras de negócio ou referencie bibliotecas erradas entre as fronteiras:

- `apps/api`: Servidor transacional (Ruby on Rails). Fonte da verdade para Auth, Segurança, Conectores e Mutação de Status. Respeite os namespaces em `app/domains/`.
- `apps/web`: O Command Center (React, Vite, Tailwind). Aplicação focada no usuário final. Mutações e Consultas devem obrigatoriamente usar os adaptadores em `src/lib/api/` e NUNCA realizar chamadas fetch soltas ou `axios` aleatórios.
- `apps/worker`: Escravo de alta performance (Ruby puro). Responsável por engolir as filas do **RabbitMQ**, processar integrações de IO pesado (ClamAV) e enviar telemetria analítica ao **ClickHouse**.
- `packages/contracts`: A lei máxima do repositório. Definições OpenAPI (`yaml`/`json`). Qualquer mudança na API precisa ser versionada e descrita primeiro nos contratos.
- `scripts`: A base da infraestrutura dev. O bootstrap e o ambiente Docker.
- `docs/guides`: Nossos hubs documentais (`user-manual.md`, `architecture.md`, `devops-runbook.md`).

### ⚖️ Leis Fundamentais de Atuação

1. **Test-Driven Operations**: Não proponha PRs se você alterar regras de negócio sem atualizar as respectivas suítes (RSpec/Minitest para backend, Vitest/Playwright para frontend).
2. **Idempotência Operacional**: Mutacoes na infraestrutura, uploads ou liberação de quarentenas requerem chaves de idempotência (`Idempotency-Key`) no cabeçalho.
3. **Privacidade e Auditoria**: O StreamGate lida com Segurança Zero-Trust. Evite usar `console.log` para payload sensível ou senhas; toda alteração de permissionamento deve ocorrer por vias de Eventos (Event Sourcing) ou gerando entradas no DB de Auditoria.
4. **Sem Arquivos Órfãos**: Nunca crie componentes front-end soltos fora dos domínios do *Feature-Sliced Design* (`src/features/*`). Componentes puros de UI devem ir para `src/components/ui/`.

### 📚 Referências Essenciais

- 🏠 **[Hub de Documentação Principal](README.md)**
- 📖 **[Manual do Usuário Final](docs/guides/user-manual.md)**
- 🏗️ **[Arquitetura do Sistema](docs/guides/architecture.md)**
- 🛠️ **[DevOps Runbook](docs/guides/devops-runbook.md)**
