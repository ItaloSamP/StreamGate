# Mapa de migração v1 para v2

Reorganização de 2026-12-24 na branch `v2/rebuild`. A única mudança de comportamento é a da UPL-09: reprocessar e repetir passam pela varredura antivírus, só um resultado completo e limpo libera o arquivo, e arquivos acima de 100 MB são recusados. O histórico foi preservado com `git mv` (`git log --follow`).

## Movidos

| Antes | Depois |
|---|---|
| `apps/api/app/domains/<domínio>/<camada>/...` | `apps/api/app/<camada>/<módulo>/...` (controllers em `controllers/api/v1/<módulo>/`); classes base na raiz da camada |
| domínio `auth` | `identity`, `sso` (OIDC), `connectors` (OAuth do Drive), `intake` (registro de envio) |
| domínio `uploads` | `intake`, `assets`, `connectors` |
| domínio `operations` | `organizations`, `assets`, `review`, `artifacts`, `notifications`, `webhooks`, `audit`, `ops` |
| domínio `core` | base, `ops` (outbox, idempotência, mensageria), `alerts`, `artifacts`, `organizations` |
| `apps/api/test/{models,services}/*` | `test/{models,services}/<módulo>/` |
| `apps/api/openapi/v1/openapi.yaml` | `packages/contracts/openapi/openapi.yaml` |
| `apps/worker/lib/worker.rb` e `lib/worker/**` (módulo `Worker`) | `lib/sg_worker.rb` e `lib/sg_worker/{runtime,scan,inspect,storage,connectors,projector}/` (módulo `SgWorker`) |
| `apps/worker/spec/{runtime,processing}` | `spec/` espelhando as pastas novas |
| `apps/web/src/{App,main}.tsx`, `index.css` | `src/app/` |
| `apps/web/src/{lib,components,hooks,assets}` | `src/shared/` |
| `apps/web/tests/{unit,integration}/lib` | `tests/{unit,integration}/shared/lib` |
| `compose.yaml` | permanece na raiz; projeto `streamgate-v2`, serviços `v2-*`, volumes, rede e portas próprios |
| `scripts/ci/validate-operational-contracts.rb` | `packages/contracts/scripts/validate.rb` (mantido: era a única checagem de contrato) |

## Removidos

| Caminho | Motivo |
|---|---|
| `infra/` (Helm, ArgoCD, k8s, observability) | Kubernetes fora do escopo; o chart não funcionava |
| `scripts/{ci,dev,smokes,reports,compose,bootstrap}` | descartados pela especificação; ver *Cobertura perdida* |
| Boilerplate da API (`jobs`, `mailers`, `views`, `storage.yml`, `credentials.yml.enc`, binstubs, `ci.rb`, entrypoint, `local_env.rb`, placeholders) | sem uso |
| Gems `kamal`, `thruster`, `image_processing`, `solid_*`, `tzinfo-data`, `simplecov`, `irb`; `@vitest/coverage-v8` | sem uso |
| Web: imagem nginx, `components.json`, assets soltos | sem deploy ou sem referência |
| Worker: gemspec, `version.rb`, `bin/`, `sig/` | o worker não é uma gem |
| Cinco workflows, viraram `ci.yml` e `e2e.yml` | sobrepostos |
| Guias, ADRs e READMEs antigos | reescritos em `docs/` e `context/` |

## Cobertura perdida

Os smokes removidos eram a única checagem destes fluxos contra serviços reais. Os identificadores são fatias de construção da v2.

| Fluxo sem teste de ponta a ponta | Repõe |
|---|---|
| Envio com URL assinada, do navegador ao armazenamento | F1 (esqueleto, M0) |
| Worker e ClamAV contra serviços reais | F1; suíte completa em S21 |
| Operações seguras (retry, quarentena, replay de DLQ) | S21 (`e2e/`, M3) |

## Legado que ainda está no código e será trocado

| Item | Destino | Quando |
|---|---|---|
| Importação por URL (`public_link_*`) | removida; a validação de IP vira `apps/api/lib/safe_http` | F0b, S5 |
| Telas ETL Explorer e SaaS Readiness | lineage por arquivo; "Consumo e limites" | S8, S16 |
| MinIO no compose | SeaweedFS | F0a, após o spike |
| Worker com Postgres (`db_client`, `realtime_event_writer`, processadores) | eventos para o core | F0b, S3, S9 |
| Conector HTTP (`connector_profile`) | removido | S11 |
