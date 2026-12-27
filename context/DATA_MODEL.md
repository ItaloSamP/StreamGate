# Modelo de dados

Tabelas que **existem hoje** (`apps/api/db/schema.rb`). O modelo da v2 é um banco novo, sem migração de dados, e não existe.

IDs são `<prefixo>_<32 hex>`. Quase todas as tabelas levam `trace_id` e, muitas, `request_id`.

## Organização (tenant)

A coluna é `organization_id`. **Só algumas tabelas a têm**; nas demais a organização vem do usuário (`uploads.user_id`, `jobs.requested_by_id` e o que pende deles). Ao consultar `jobs`, `uploads` ou `quarantine_records`, faça o `join` com `users`.

## Fluxo principal

```mermaid
erDiagram
  users ||--o{ uploads : envia
  uploads ||--o{ jobs : gera
  jobs ||--o{ job_batches : divide
  jobs ||--o{ quarantine_records : retem
  jobs ||--o{ processing_attempts : tenta
  jobs ||--o{ job_artifacts : produz
  uploads ||--o{ malware_scans : varre
```

| Tabela | Prefixo | Finalidade | Tenant | Estados |
|---|---|---|---|---|
| `uploads` | `upload` | arquivo registrado (nome, tipo, tamanho, SHA-256, chave) | via usuário | ver [ARCH](ARCH.md#estados) |
| `upload_acquisitions` | `acq` | download de uma importação por URL | via upload | `pending`, `fetching`, `stored`, `failed` |
| `jobs` | `job` | processamento de um upload | via `requested_by_id` | ver ARCH |
| `job_batches` | `batch` | contagem de linhas válidas e inválidas | via job | `pending`, `processing`, `loaded`, `failed`, `quarantined` |
| `processing_attempts` | `attempt` | cada tentativa; liga a anterior (`source_attempt_id`) | via job | `started`, `succeeded`, `failed`, `cancelled` |
| `malware_scans` | `scan` | veredito do antivírus | via upload | ver ARCH |
| `quarantine_records` | `quarantine` | registro (linha) inválido | via job | `open`, `resolved` |
| `job_artifacts` | `artifact` | arquivo gerado, para download | via job | |

## Identidade e organização

| Tabela | Prefixo | Finalidade | Tenant |
|---|---|---|---|
| `users` | `user` | conta, papel, senha; estados `invited`, `active`, `suspended` | sim |
| `auth_sessions` | `sess` | sessão Bearer (digest do token) | via usuário |
| `mfa_factors`, `mfa_challenges` | `mfa`, `mfach` | TOTP e desafio do login | via usuário |
| `oidc_providers`, `oidc_login_states` | `oidcp`, `oidcs` | configuração OIDC e estado do fluxo | sim |
| `organizations` | `org` | tenant e cotas | (é o tenant) |
| `organization_memberships` | `omem` | usuário na organização, papel `owner`, `admin`, `reviewer` ou `operator` (é o que decide a permissão; `users.role` continua `admin` ou `operator`) | sim |
| `organization_invites` | `oinv` | convites | sim |
| `organization_usage_counters` | `ouc` | consumo mensal para cotas | sim |
| `permission_rules` | `perm` | sobrescreve a matriz de permissões | opcional (nulo = global) |
| `retention_policies` | `retpol` | política de retenção | sim |

## Conectores

| Tabela | Prefixo | Finalidade | Tenant |
|---|---|---|---|
| `connector_profiles` | `conn` | origem configurada (`s3`, `http`, `google_drive`, `oauth_delegated`); segredos cifrados | sim |
| `connector_ingestions` | `cing` | uma importação: `pending`, `leased`, `fetching`, `stored`, `failed` | via perfil |
| `connector_leases` | `lease` | entrega única de credenciais ao worker: `pending`, `claimed`, `expired` | via perfil |
| `oauth_connections`, `oauth_authorization_states` | `oauth`, `oauths` | Google Drive | sim |

## Operação

| Tabela | Prefixo | Finalidade | Tenant |
|---|---|---|---|
| `integration_outbox_events` | `outbox` | eventos a publicar: `pending`, `dispatched` | não |
| `worker_consumed_events` | `consumed` | deduplicação de `upload.received` no worker | não |
| `worker_processing_metrics` | `wmetric` | duração e resultado por mensagem | via job |
| `operational_action_idempotency_keys` | `idem` | resposta guardada por chave | via ator |
| `dlq_replay_requests` | `dlqreplay` | pedido, aprovação e execução de replay | via solicitante |
| `operational_warnings` | `warn` | alertas | opcional |
| `audit_events` | `audit` | trilha (ator, alvo polimórfico, metadados) | via ator |
| `realtime_events` | `rte` | eventos para a tela | sim |
| `analytics_job_snapshots` | `ajs` | cópia de job para consultas de painel | sim |
| `dashboard_exports` | `dash_export` | exportações do painel | sim |
| `notifications`, `notification_settings` | `notification`, `notifset` | avisos e preferências por usuário | via usuário |
| `webhook_deliveries` | `delivery` | entregas de webhook e e-mail a fazer | via notificação |

O worker escreve direto em várias destas tabelas com SQL próprio: ao mudar uma coluna, procure o nome em `apps/worker/lib`.
