# Desenvolvimento e operação

Os comandos rodam na raiz do repositório. Os blocos `bash` usam sintaxe de shell POSIX (Git Bash no Windows).

## Pré-requisitos

Docker com Compose, Node 22 e pnpm 10 (a CI usa pnpm 10.33.0). Ruby 3.4.4 roda só em contêiner.

## Primeira subida

1. Crie o `.env`:

   ```bash
   cp .env.example .env
   ```

2. Se já tinha um `.env`, confira se ele traz `COMPOSE_PROJECT_NAME=streamgate-v2`; o motivo está em [GOTCHAS](../context/GOTCHAS.md).
3. Instale as dependências do web no host, para lint e testes:

   ```bash
   pnpm --dir apps/web install --frozen-lockfile
   ```

4. Suba a stack e crie os usuários:

   ```bash
   docker compose --profile full up -d --build
   docker compose exec v2-api bundle exec rails db:seed
   ```

A API instala as gems e roda `db:prepare` ao subir: rode o seed depois que `http://localhost:23000/up` responder. O ClamAV leva alguns minutos na primeira vez, e o worker só inicia quando ele está saudável. O significado de cada variável está em [ENVIRONMENT](../context/ENVIRONMENT.md).

| Perfil | Sobe |
|---|---|
| (nenhum) | Postgres, Redis, RabbitMQ, SeaweedFS, ClickHouse |
| `app` | o anterior, mais API, web, `core-relay` e `core-consumer` |
| `full` | o anterior, mais worker e ClamAV (necessário para um envio ser processado) |
| `worker` | o padrão, mais worker e ClamAV |

Para parar sem apagar dados: `docker compose --profile full down`.

## Serviços, portas e volumes

| Serviço | Porta no host (variável) | Volume (`streamgate-v2-*`) | Como saber se está bem |
|---|---|---|---|
| `v2-web` | 25173 (`SG2_WEB_PORT`) | `web-node-modules` | abrir a página |
| `v2-api` | 23000 (`SG2_API_PORT`) | `api-bundle` | `GET /up`, `GET /health` |
| `core-relay` | nenhuma | `api-bundle` (o da API) | healthcheck `core-health relay`: falha com mensagem pendente há mais de 60 s |
| `core-consumer` | nenhuma | `api-bundle` (o da API) | healthcheck `core-health consumer`: falha com tarefa agendada atrasada ou fila parada |
| `v2-worker` | nenhuma | `worker-bundle` | `docker compose logs v2-worker` |
| `v2-postgres` | 25432 (`SG2_POSTGRES_PORT`) | `postgres-data` | healthcheck `pg_isready` |
| `v2-redis` | 26379 (`SG2_REDIS_PORT`) | `redis-data` | healthcheck `redis-cli ping` |
| `v2-rabbitmq` | 25672 (`SG2_RABBITMQ_PORT`), console 25673 (`SG2_RABBITMQ_MANAGEMENT_PORT`) | `rabbitmq-data` | console, com o usuário do `.env` |
| `v2-s3` | 29000 (`SG2_MINIO_API_PORT`) | `s3-data` | `GET /healthz` na 29000 |
| `v2-s3-init` | nenhuma | nenhum | termina com sucesso após criar o bucket e o CORS |
| `v2-clickhouse` | 28123 (`SG2_CLICKHOUSE_HTTP_PORT`), 29440 (`SG2_CLICKHOUSE_NATIVE_PORT`) | `clickhouse-data` | `GET /ping` na 28123 |
| `v2-clamav` | nenhuma | `clamav-data` | healthcheck `clamdscan` |

Estado de todos: `docker compose --profile full ps`. O healthcheck do worker só prova que o código carrega, não que ele está consumindo filas; confira os consumidores no console do RabbitMQ.

## Usuários semeados

`apps/api/db/seeds.rb` cria, na organização `org_streamgate`:

| E-mail | Papel |
|---|---|
| `admin@streamgate.local` | `admin` |
| `operator@streamgate.local` | `operator` |

A senha de desenvolvimento é `ChangeMe123!`. O seed lê `SEED_OPERATOR_PASSWORD` e `SEED_ADMIN_PASSWORD`, mas o Compose não repassa essas variáveis do `.env` ao contêiner. Para outra senha, passe na linha:

```bash
docker compose exec -e SEED_OPERATOR_PASSWORD -e SEED_ADMIN_PASSWORD v2-api bundle exec rails db:seed
```

com as duas variáveis já exportadas no shell. Rodar o seed de novo redefine a senha dos dois usuários.

## Web fora do Docker

```bash
docker compose stop v2-web      # libera a porta 25173
pnpm --dir apps/web dev
```

Sem `VITE_API_BASE_URL`, o web chama `http://localhost:23000`.

## Testes

| Alvo | Comando |
|---|---|
| Web | `pnpm --dir apps/web test:run` (um arquivo: acrescente o caminho relativo a `apps/web`) |
| Web lint e tipos | `pnpm --dir apps/web lint` e `pnpm --dir apps/web exec tsc -b` |
| API | ver abaixo |
| Worker | `docker compose --profile worker run --rm --no-deps v2-worker bundle exec rspec <arquivo>` |
| Contratos | ver [packages/contracts](../packages/contracts/README.md) |
| Integração do web | `pnpm --dir apps/web test:integration`, com a API no ar |
| E2E | `pnpm --dir apps/web test:e2e`, com a stack no ar (Chromium e Firefox) |

API (precisa só do Postgres):

```bash
docker compose up -d --wait v2-postgres
docker compose --profile app run --rm --no-deps -e RAILS_ENV=test -e PARALLEL_WORKERS=1 v2-api bash -lc "bundle exec rails db:prepare && bundle exec rails test <arquivo>"
```

`test/services/ops/broker_test.rb` é pulado sem `BROKER_TESTS=required`. Para rodá-lo, suba também o `v2-rabbitmq` e acrescente `-e BROKER_TESTS=required` ao comando acima.

A lista completa de gates está na seção *Verification* do [CLAUDE.md](../CLAUDE.md). O que testar e quais suítes estão puladas: [TESTING-POLICY](../context/TESTING-POLICY.md).

## Depuração

| Para | Comando |
|---|---|
| Logs | `docker compose logs -f v2-api v2-worker` |
| Console Rails | `docker compose exec v2-api bundle exec rails console` |
| Rotas | `docker compose exec v2-api bundle exec rails routes` |
| SQL | `docker compose exec v2-postgres sh -c 'psql -U "$POSTGRES_USER" "$POSTGRES_DB"'` |
| Filas | console do RabbitMQ em `http://localhost:25673` |

Toda resposta de erro traz `request_id`, `trace_id` e `correlation_id`; procure por eles nos logs e na trilha de auditoria.

## Mudar o código

**Rota ou mudança de API**

1. Descreva no contrato (`packages/contracts`) no mesmo ciclo.
2. Declare em `apps/api/config/routes.rb`.
3. Controller em `apps/api/app/controllers/api/v1/<módulo>/`; regra em `services/<módulo>/`; permissão em `policies/<módulo>/`.
4. Mutação operacional usa `with_idempotency!`, confere permissão e grava `AuditEvent`.
5. Teste e atualize [API.md](../context/API.md).

**Módulo novo:** crie `app/<camada>/<módulo>/`, inclua o nome na lista `modules` de `config/application.rb` e rode `bundle exec rails zeitwerk:check`. Onde cada coisa mora: [FOLDER_ARCH](../context/FOLDER_ARCH.md).

**Migração**

```bash
docker compose exec v2-api bundle exec rails generate migration NomeDaMudanca
docker compose exec v2-api bundle exec rails db:migrate
```

Versione a migração e o `db/schema.rb` juntos e atualize [DATA_MODEL](../context/DATA_MODEL.md).

**Web:** telas em `src/features/<área>`, HTTP só pelos adaptadores de `src/shared/lib`, componentes puros em `src/shared/components`.

**Idioma:** documentação em português; código, API, CLI e SDK em inglês.

## Branches, commits e CI

Branch de tarefa `<tipo>/<slug>`, Conventional Commits, gates verdes antes do commit. O PR usa o modelo em `.github/pull_request_template.md`.

Os dois workflows rodam em push para `dev`, em PR para `dev` e `main`, e manualmente.

| Workflow | Faz |
|---|---|
| `ci.yml`, job `api` | `db:prepare`, `zeitwerk:check`, seeds duas vezes, testes (com Postgres e RabbitMQ reais), RuboCop, Brakeman, bundler-audit |
| `ci.yml`, job `worker` | RSpec e RuboCop |
| `ci.yml`, job `worker-db` | esquema carregado pelo Rails e specs do worker em Postgres real (`rspec --tag postgres`) |
| `ci.yml`, job `web` | lint, tipos, testes, build, `pnpm audit`, teste de navegação Playwright em Chromium |
| `ci.yml`, job `contracts-and-secrets` | validação de contratos e gitleaks |
| `e2e.yml` | valida o compose, constrói imagens, sobe o perfil `app`, semeia, roda integração e E2E |

As specs em Postgres real são puladas por padrão: um worker verde não diz nada sobre elas. Para rodá-las, aponte `POSTGRES_DB` e `POSTGRES_TEST_DB` para um banco terminado em `_test` (as specs apagam tabelas), carregue o esquema em `apps/api` com `RAILS_ENV=test bundle exec rails db:schema:load` e rode em `apps/worker` `WORKER_DB_SPECS=required bundle exec rspec --tag postgres`.

## Operação local

### Envio parado em "pendente"

A API grava o evento numa outbox e tenta publicá-lo logo após o envio. Retry de job e execução de replay só gravam na outbox. O `core-relay` publica sozinho tudo o que está pendente, olhando a outbox a cada segundo; o que falha espera de 5 s, dobrando, até 5 min.

Se um envio continua em "pendente":

1. Confira se o worker está no ar. É ele que cria as filas de envio: sem fila, a mensagem fica na outbox com `unroutable` em `last_error`.
2. Veja `docker compose logs core-relay` e `docker compose --profile full ps`.

Só para diagnóstico, com o relay parado, um lote pode ser publicado à mão (até `OUTBOX_DISPATCH_LIMIT` eventos, 200, cujo horário de nova tentativa já chegou):

```bash
docker compose exec v2-api bundle exec rails streamgate:outbox:dispatch
```

### Mensagens na DLQ

O worker tenta de novo até `WORKER_MAX_RETRIES` vezes (3), com espera crescente, e então publica na DLQ da fila (nomes em [ARCH](../context/ARCH.md)). A tela e a API de DLQ mostram **apenas** a DLQ de `upload.received.v1`; as outras se inspecionam no console do RabbitMQ.

Replay, só para `upload.received.v1` e com dois administradores:

1. `GET /api/v1/quarantine/dlq` lista as mensagens.
2. Um `admin` pede: `POST /api/v1/quarantine/dlq/:message_id/replay-requests` com `{"operation": {"reason": "...", "payload": {...}}}`.
3. **Outro** `admin` aprova: `POST /api/v1/dlq-replay-requests/:id/approve`.
4. Um `admin` executa: `POST /api/v1/dlq-replay-requests/:id/execute`. O `core-relay` publica em seguida.

Os três `POST` exigem `Idempotency-Key` e `reason` de até 500 caracteres. O seed cria um só `admin`; para aprovar, promova outro membro.

### Retenção

`bundle exec rails streamgate:audit:prune` apaga auditoria mais antiga que `AUDIT_RETENTION_DAYS`. Nada a agenda.

### Backup e restauração

Não há rotina de backup. Para uma cópia manual do Postgres local (**não executado nesta revisão**; em Git Bash ou Linux, porque o PowerShell corrompe saída binária):

```bash
docker compose exec -T v2-postgres sh -c 'pg_dump -U "$POSTGRES_USER" -Fc "$POSTGRES_DB"' > backup.dump
docker compose exec -T v2-postgres sh -c 'pg_restore -U "$POSTGRES_USER" -d "$POSTGRES_DB" --clean --if-exists' < backup.dump
```

Os arquivos (armazenamento S3) e o ClickHouse não entram nessa cópia.

### Zerar o banco de desenvolvimento

Apaga todos os dados das tabelas e semeia de novo (**não executado nesta revisão**):

```bash
docker compose exec v2-api bundle exec rails db:seed:replant
```

## Problemas comuns

| Sintoma | Causa e saída |
|---|---|
| `up` mexe na stack da v1, ou erro ao remover a rede `streamgate_streamgate` | `COMPOSE_PROJECT_NAME` no `.env`; ver [GOTCHAS](../context/GOTCHAS.md) |
| Login semeado não funciona | Rode o `db:seed` |
| Envio não sai de "pendente" | Worker fora do ar (perfil `app` não o inclui) ou `core-relay` parado; ver [acima](#envio-parado-em-pendente) |
| O `PUT` do arquivo falha no navegador | O URL assinado usa o host de `UPLOAD_STORAGE_ENDPOINT`; o navegador precisa resolvê-lo |
| Contratos: `No such file ... Program Files/Git` | Conversão de caminho do Git Bash; ver [GOTCHAS](../context/GOTCHAS.md) |
| Notificação por webhook ou e-mail nunca chega | As entregas são gravadas, mas nada as envia na v1 |

## Implantação (planejada, não existe)

Não há infraestrutura de implantação neste repositório. O alvo é a [ADR 0008](../context/DECISIONS.md#adr-0008-compose-em-uma-ec2-sem-kubernetes): Docker Compose em uma EC2 no plano gratuito da AWS, ligada sob demanda, com S3, SSM, Caddy com TLS e Terraform. O orçamento de memória (cerca de 7,5 GiB de 8) **não foi medido**. Criar recursos e publicar é decisão do dono do projeto.
