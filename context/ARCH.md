# Arquitetura

Visão completa em `docs/guides/architecture.md`.

| Parte | Papel |
|-------|-------|
| `apps/web` | Command Center (React, Vite, Tailwind), organizado por feature |
| `apps/api` | Rails API-only: auth, RBAC, URLs assinadas, registro de uploads e auditoria; DDD em `app/domains/` |
| `apps/worker` | Ruby puro: consome RabbitMQ, escaneia com ClamAV, envia telemetria ao ClickHouse |
| `packages/contracts` | Fonte da verdade de HTTP e eventos |

Infra local (`compose.yaml`): Postgres (transacional), Redis, RabbitMQ, MinIO, ClickHouse (analítico), ClamAV.

Fluxo de upload: API registra e publica evento, responde 202; o worker busca o arquivo, escaneia e grava o resultado.
