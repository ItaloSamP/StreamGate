# API

Rotas que **existem hoje** (`apps/api/config/routes.rb`), prefixo `/api/v1`. Contrato: `packages/contracts/openapi/openapi.yaml`, servido em `/api-docs` no ambiente de desenvolvimento. As rotas da v2 não existem.

## Convenções

- **Autenticação:** `Authorization: Bearer <token>`, obtido em `auth/login`.
- **Sucesso:** `{ "data": ..., "meta": ... }` (`meta` é opcional).
- **Erro:** `{ "error": { "code", "message", "request_id", "trace_id", "correlation_id", "details"? } }`.
- **Cabeçalhos opcionais:** `X-Trace-Id`, `X-Correlation-Id` (devolvido na resposta).
- **Idempotência:** onde marcado, `Idempotency-Key` é obrigatório; repetir a chave com o mesmo corpo devolve a resposta original (24 h por padrão).

## Rotas

Permissão: `-` não exige login; `login` qualquer usuário autenticado; nomes com ponto vêm da matriz de permissões; a matriz por papel está em [segurança](../docs/security.md). Idem = exige `Idempotency-Key`.

Papéis (do vínculo com a organização): `owner`, `admin`, `reviewer`, `operator`. Nas linhas abaixo, `admin` quer dizer `owner` ou `admin`; `owner` quer dizer só `owner`. Conceder ou retirar os papéis `owner` e `admin`, em membro ou convite, é só do `owner`.

| Método | Rota | Permissão | Idem |
|---|---|---|---|
| POST | `auth/register`, `auth/login` | - | |
| POST | `auth/password/reset/{request,confirm}` | - | |
| POST | `auth/logout`, `auth/session/refresh` | login | |
| GET | `auth/me` | login | |
| POST | `auth/mfa/{setup,recovery-codes/regenerate}` | login | |
| POST | `auth/mfa/verify` | login, ou `challenge_token` no login com MFA | |
| GET | `auth/oidc/google/{start,callback}` | - | |
| PATCH | `auth/oidc/config` | owner | |
| GET | `organization`, `organization/members` | login | |
| PATCH | `organization` | admin | |
| PATCH, DELETE | `organization/members/:id` | admin | |
| POST | `organization/invites` | admin | |
| POST | `organization/invites/:token/accept` | token do convite | |
| GET, POST | `uploads` | login | |
| POST | `uploads/signed-url` | login | |
| POST | `uploads/public-link` (importa por URL) | login | sim |
| GET | `jobs`, `jobs/:job_id/artifacts` | login | |
| POST | `jobs/:job_id/artifacts/:artifact_id/download-url` | login, mesma organização | |
| POST | `jobs/:job_id/retry` | login, mesma organização (todos os papéis) | sim |
| GET | `analytics`, `analytics/{dashboard,warehouse,lineage}` | login | |
| POST | `analytics/dashboard/exports` | `dashboard.export` | sim |
| POST | `realtime/tickets` | `realtime.read` | |
| GET | `realtime/events` | `realtime.read` | |
| POST | `alerts/:id/review` | `alerts.review` | sim |
| POST | `alerts/:id/dismiss` | `alerts.dismiss` | sim |
| GET | `saas/readiness` | admin | |
| GET | `connectors/google-drive/{authorize,callback,items}` | admin | |
| DELETE | `connectors/google-drive/revoke` | admin | |
| GET | `connectors/profiles`, `connectors/profiles/:id` | `connectors.manage` | |
| POST | `connectors/profiles` | `connectors.manage` | sim |
| PATCH, PUT | `connectors/profiles/:id` | `connectors.manage` | sim |
| POST | `connectors/profiles/:id/test` | `connectors.manage` | |
| POST | `connectors/profiles/:profile_id/ingestions` | `connectors.manage` | sim |
| POST | `internal/connectors/leases/:id/claim` | `X-Worker-Token` | |
| POST | `internal/connectors/google-drive/oauth-connections/:id/access-token` | `X-Worker-Token` | |
| GET | `quarantine` | login | |
| POST | `quarantine/:id/resolve` | admin | sim |
| GET | `quarantine/dlq`, `audit` | admin | |
| POST | `quarantine/dlq/:message_id/replay-requests` | admin | sim |
| POST | `dlq-replay-requests/:id/approve` | admin que não pediu | sim |
| POST | `dlq-replay-requests/:id/execute` | admin | sim |
| GET | `notifications`, `notification-settings` | login (próprias) | |
| PATCH | `notifications/{mark-all-read,bulk-archive}`, `notifications/:id/{read,archive,unarchive}` | login (próprias) | |
| DELETE | `notifications/:id` | login (próprias) | |
| PATCH | `notification-settings` | login (próprias) | |
| POST | `notification-settings/webhook/test` | login (próprias) | sim |

Fora do prefixo: `/up`, `/health`, `/api-docs`.

## Códigos de erro

| `code` | HTTP | Quando |
|---|---|---|
| `validation_failed` | 422 | corpo ou filtro inválido (`details` diz o campo) |
| `idempotency_key_required` | 422 | faltou o cabeçalho |
| `idempotency_key_conflict` | 409 | mesma chave com outro corpo |
| `resource_conflict` | 409 | envio já registrado com dados diferentes |
| `not_found` | 404 | recurso inexistente |
| `access_denied` | 403 | sem token, token inválido ou sem permissão |
| `session_expired` | 401 | sessão vencida |
| `invalid_credentials` | 401 | login ou token de redefinição inválido |
| `invalid_mfa_code` | 401 | código MFA inválido ou vencido |
| `invite_expired` | 422 | convite indisponível |
| `quota_exceeded` | 429 | cota da organização |
| `rate_limited` | 429 | limite por IP ou identificador |
| `rate_limit_exceeded` | 429 | limite global por IP (envelope só com `code` e `message`) |
| `dependency_unavailable` | 503 | armazenamento ou broker fora |
| `invalid_state` | 422 | operação não permitida no estado atual |
| `malware_detected` | 422 | retry, replay ou download de artefato de arquivo infectado |
| `cooldown_active`, `daily_limit_exceeded` | 429 | retry repetido cedo demais ou acima do limite diário |

O replay de DLQ também responde 422 com `invalid_state`, `self_approval` ou `invalid_payload`. O `payload` do pedido só indica `upload_id` e `job_id`; os dados do arquivo vêm do banco.
