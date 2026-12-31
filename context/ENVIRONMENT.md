# Ambiente

Modelo em `.env.example` (copie para `.env`; nunca versione o `.env`). Ele traz só as variáveis que o `compose.yaml` interpola, `COMPOSE_PROJECT_NAME` e as senhas `SEED_*` lidas pelos testes E2E e de integração do web. Aqui só nomes e padrões não sigilosos. O padrão é o do `compose.yaml` ou, se ele não define, o do código.

**Armadilha:** o Compose só entrega ao contêiner o que aparece em `environment:`. Variável marcada com **não** na coluna *Chega* não muda nada se for posta no `.env`; para usá-la, passe `-e` no `docker compose exec/run` ou declare no compose (mudança de código).

*Obrigatória* = sem ela a stack não funciona. Segredos com padrão de desenvolvimento no código nunca servem fora da máquina local.

## Compose e portas

| Variável | Para que | Padrão | Obrigatória |
|---|---|---|---|
| `COMPOSE_PROJECT_NAME` | nome do projeto Compose; sobrepõe o `name:` do arquivo. O `.env.example` já traz `streamgate-v2`; não use o nome da v1 ([GOTCHAS](GOTCHAS.md)) | `streamgate-v2` se ausente | não |
| `SG2_{WEB,API,POSTGRES,REDIS,RABBITMQ,RABBITMQ_MANAGEMENT,MINIO_API,MINIO_CONSOLE,CLICKHOUSE_HTTP,CLICKHOUSE_NATIVE}_PORT` | portas no host | ver [desenvolvimento](../docs/development.md#serviços-portas-e-volumes) | não |

## Serviços de dados

| Variável | Para que | Padrão | Obrigatória | Chega |
|---|---|---|---|---|
| `POSTGRES_DB`, `POSTGRES_USER`, `POSTGRES_PASSWORD` | banco e credencial | - | sim | sim |
| `RABBITMQ_DEFAULT_USER`, `RABBITMQ_DEFAULT_PASS` | broker; repassadas como `BROKER_USERNAME`/`PASSWORD` | - | sim | sim |
| `BROKER_EXCHANGE` | exchange | `streamgate.events` | não | sim |
| `BROKER_MANAGEMENT_URL` | API de gestão, usada pela DLQ | `http://rabbitmq:15672/api` | não | api |
| `BROKER_UPLOAD_RECEIVED_{ROUTING_KEY,QUEUE,DLQ,DLQ_ROUTING_KEY}` | nomes de fila | ver [ARCH](ARCH.md#filas) | não | sim (`DLQ_ROUTING_KEY`: só worker) |
| `BROKER_UPLOAD_SCAN_REQUESTED_{ROUTING_KEY,QUEUE,DLQ,DLQ_ROUTING_KEY}` | idem | ver ARCH | não | worker (`QUEUE`: também API, `core-relay` e `core-consumer`) |
| `BROKER_PUBLIC_LINK_REQUESTED_*`, `BROKER_CONNECTOR_REQUESTED_*` | idem | ver ARCH | não | não |
| `UPLOAD_STORAGE_ACCESS_KEY`, `UPLOAD_STORAGE_SECRET_KEY` | credencial de API e worker no armazenamento | - | sim | sim |
| `UPLOAD_STORAGE_ENDPOINT` | endereço, também o host do URL assinado | `http://minio:9000` | não | sim |
| `UPLOAD_STORAGE_BUCKET`, `UPLOAD_STORAGE_REGION` | bucket e região | `streamgate-uploads`, `us-east-1` | não | sim |
| `CLICKHOUSE_DB`, `CLICKHOUSE_USER`, `CLICKHOUSE_PASSWORD` | ClickHouse | - | sim | sim |
| `CLICKHOUSE_HTTP_URL` | endereço | `http://clickhouse:8123` | não | sim |
| `CLICKHOUSE_TTL_DAYS`, `CLICKHOUSE_HMAC_SECRET` | retenção; segredo de mascaramento na carga | 30; desenvolvimento | não | worker |
| `REDIS_URL` | ActionCable em produção | `redis://localhost:6379/1` | não | não |

## Autenticação e API

| Variável | Para que | Padrão | Obrigatória | Chega |
|---|---|---|---|---|
| `AUTH_TOKEN_PEPPER` | tempero dos digests de token | - | sim | sim |
| `AUTH_SESSION_TTL_HOURS` | validade da sessão | 24 | não | sim |
| `AUTH_PASSWORD_RESET_TTL_MINUTES` | validade da redefinição | 30 | não | sim |
| `AUTH_SESSION_TRANSPORT`, `AUTH_COOKIE_ENABLED`, `AUTH_CSRF_MODE` | lidas na inicialização; a v1 usa Bearer | `bearer`, `false`, `token` | não | sim |
| `AUTH_{LOGIN,REGISTER,PASSWORD_RESET_REQUEST,PASSWORD_RESET_CONFIRM}_LIMIT_PER_IP`, `AUTH_{LOGIN,PASSWORD_RESET_REQUEST}_LIMIT_PER_IDENTIFIER`, `AUTH_THROTTLE_WINDOW_SECONDS` | limites de tentativas | 30/10/10/10, 10/5, 60 s | não | não |
| `API_CORS_ALLOWED_ORIGINS` | origens aceitas | `http://localhost:25173`; o compose monta a partir de `SG2_WEB_PORT` | não | fixada pelo compose |
| `API_CORS_ALLOW_CREDENTIALS` | CORS com credenciais | `false` | não | sim |
| `ACTIVE_RECORD_ENCRYPTION_{PRIMARY_KEY,DETERMINISTIC_KEY,KEY_DERIVATION_SALT}` | cifragem de segredos no banco | só para uso local | fora do uso local | não |
| `WORKER_INTERNAL_TOKEN` | autentica o worker nas rotas `internal/` | só para uso local | fora do uso local | não |
| `DEFAULT_ORGANIZATION_ID` | organização de quem se cadastra | `org_default` | não | sim |
| `GOOGLE_DRIVE_CLIENT_ID` | OAuth do Drive | valor fictício | para Drive real | não |
| `PERMISSION_MATRIX_ENABLED` | aplica `permission_rules` | `true` | não | não |

## Envio

| Variável | Para que | Padrão | Obrigatória | Chega |
|---|---|---|---|---|
| `UPLOAD_ALLOWED_CONTENT_TYPES` | tipos aceitos | valor do `.env`; sem a linha no compose, a lista do código | defina | sim |
| `UPLOAD_SIGNED_URL_TTL_SECONDS`, `UPLOAD_SIGNED_URL_MODE` | URL assinada | 900, `presigned_put` | não | sim |
| `UPLOAD_SIGNED_URL_LIMIT_PER_IP`, `UPLOAD_REGISTER_LIMIT_PER_IP`, `UPLOAD_THROTTLE_WINDOW_SECONDS` | limites | código | não | sim |
| `UPLOAD_VERIFY_OBJECT_BEFORE_REGISTER` | confere o objeto antes de registrar | `true` | não | sim |
| `UPLOAD_MAX_BYTE_SIZE` | tamanho máximo | código | não | não |
| `PUBLIC_LINK_MAX_BYTES` | teto da importação por URL; o worker não aceita valor acima do padrão | 100 MB | não | não |

## Worker e antivírus

| Variável | Para que | Padrão | Chega |
|---|---|---|---|
| `WORKER_MAX_RETRIES` | tentativas antes da DLQ | 3 | sim |
| `WORKER_INTERNAL_API_URL` | API vista pelo worker | `http://api:3000` | não |
| `CLAMAV_ENABLED` | `1` ou `0`; outro valor impede o worker de iniciar. `0` desliga o antivírus e só é aceito com `WORKER_ENV` igual a `development` ou `test` | 1 | sim |
| `WORKER_ENV` | ambiente do worker; ausente vale como produção | - | fixada pelo compose em `development` |
| `CLAMAV_HOST`, `CLAMAV_PORT` | clamd. Qualquer clamd usado precisa de `AlertExceedsMax yes`; no compose, `CLAMD_CONF_AlertExceedsMax` | `clamav`, 3310 | sim |

Os tetos de leitura do worker (linhas, células, bytes) são constantes no código, sem variável: ver [ADR 0018](DECISIONS.md#adr-0018-limites-de-leitura-do-worker).

## Operação, retenção e painel

| Variável | Para que | Padrão | Chega |
|---|---|---|---|
| `AUDIT_RETENTION_DAYS` | idade para expurgo da trilha | 180 | sim |
| `OPERATIONAL_READS_SLO_P95_MS`, `OPERATIONAL_READS_ERROR_BUDGET_PERCENT` | metas do painel | 500, 1 | sim |
| `IDEMPOTENCY_KEY_TTL_SECONDS` | validade da chave | 86400 | não |
| `OPERATIONAL_ACTION_COOLDOWN_SECONDS`, `OPERATIONAL_ACTION_DAILY_LIMIT` | freio do retry | 60, 25 | não |
| `OUTBOX_DISPATCH_LIMIT` | eventos por execução do dispatch | 200 | não |
| `JOB_ARTIFACT_RETENTION_DAYS`, `NOTIFICATION_RETENTION_DAYS`, `NOTIFICATION_DELIVERY_RETENTION_DAYS`, `DLQ_REPLAY_REQUEST_RETENTION_DAYS`, `OPERATIONAL_WARNING_RETENTION_DAYS`, `DASHBOARD_EXPORT_RETENTION_DAYS` | retenções | 30 (exportação: 7) | não |
| `REALTIME_EVENT_RETENTION_DAYS`, `REALTIME_TICKET_TTL_SECONDS` | tempo real | 7 dias, 60 s | não |
| `ARTIFACT_DOWNLOAD_URL_TTL_SECONDS`, `CONNECTOR_LEASE_TTL_SECONDS`, `ANALYTICS_SLO_TARGET_SECONDS` | validades e meta | 300 | não |

## Web, seeds e testes

| Variável | Para que | Padrão |
|---|---|---|
| `VITE_API_BASE_URL` | API chamada pelo web. No compose é fixada por `SG2_API_PORT` | `http://localhost:23000` |
| `SEED_OPERATOR_PASSWORD`, `SEED_ADMIN_PASSWORD` | senha do seed (não chega ao contêiner pelo `.env`; os testes E2E e de integração a leem do `.env` da raiz ou do shell; ver [desenvolvimento](../docs/development.md#usuários-semeados)) | ver ali |
| `POSTGRES_TEST_DB` | banco de teste | `streamgate_test` |
| `E2E_BASE_URL`, `E2E_STABLE_MODE`, `AUTH_INTEGRATION_BASE_URL` | Playwright e integração, no shell do host | web local |

A v2 não terá segredo com valor padrão: o boot falhará se faltar (planejado).
