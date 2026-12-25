# StreamGate

Plataforma de ingestão segura de arquivos em larga escala: o portão de entrada do que vem de fora de uma organização. Todo arquivo entra em quarentena, é varrido contra malware, passa por regras de conformidade e só então é liberado. A quarentena não tem atalho. A segurança e a operação decidem no Command Center, com análise em tempo real e trilha de auditoria; quem consome o dado recebe um arquivo verificado, sabendo o que há nele e de onde veio.

- **Canais:** envio web, link público anônimo, Amazon S3 e Google Drive.
- **Plataforma:** analytics em ClickHouse, RBAC, auditoria, idempotência, DLQ, webhooks, SSO e MFA.
- **Para quem:** cientistas e engenheiros de dados, que consomem os arquivos, e as equipes de segurança e operação, que controlam o que passa.

Os parágrafos acima descrevem o produto. O que o código já faz está abaixo.

## Estado do repositório

Branch `v2/rebuild`: a v2 está sendo reconstruída. **O código em `apps/` ainda é o da v1**, reorganizado nas pastas da v2. Nenhum recurso novo da v2 foi implementado.

| Existe no código hoje (v1) | Planejado para a v2 (não existe) |
|---|---|
| Login, cadastro, redefinição de senha, TOTP, OIDC Google | Sessão em cookie `HttpOnly`, contas de serviço com escopos |
| Envio web com URL assinada (ZIP, CSV, JSON, NDJSON, XLSX, Parquet conforme configuração) | Qualquer tipo conforme política; limite de inspeção |
| Importação por URL ("link público" da v1; será **removida**) | Link público anônimo para terceiros **enviarem** |
| Conectores S3, Google Drive e HTTP (o HTTP será **removido**) | Destino S3 por conjunto, webhooks de "disponível" |
| Varredura com ClamAV, quarentena de registros, DLQ, auditoria | Máquina de estados única do arquivo, com falha fechada imposta no banco |
| Telas do Command Center e analytics em ClickHouse | Prévia, perfil, esquema, contrato, `dados_reais`, pseudonimização, SDK Python e CLI `sg` |

**Não exponha este código à internet** (ver [docs/security.md](docs/security.md)).

### Marcos da v2

| Marco | Entrega |
|---|---|
| M0 | Esqueleto ponta a ponta |
| M1 | Ingestão segura: identidade e papéis, regras de entrada, upload e link público, varredura, revisão, auditoria, Command Center |
| M2a | O que o engenheiro e o cientista de dados usam: inspeção, prévia, perfil, esquema, contrato, SDK e CLI, webhooks, entrega a S3 |
| M2b | Conectores S3 e Google Drive, analytics, avisos, cadência e volume |
| M3 | SSO, demo, implantação na AWS, exportação de lineage, carga e documentação final |

## Rodar localmente

Requer Docker. O passo a passo, os testes e a solução de problemas estão em [docs/development.md](docs/development.md).

```bash
cp .env.example .env
docker compose --profile full up -d --build
# espere http://localhost:23000/up responder
docker compose exec v2-api bundle exec rails db:seed
```

| Serviço | Endereço |
|---|---|
| Web | `http://localhost:25173` |
| API | `http://localhost:23000` (`/up`, `/health`, `/api-docs`) |

Login criado pelo seed: `admin@streamgate.local` ou `operator@streamgate.local`, senha de desenvolvimento em [Usuários semeados](docs/development.md#usuários-semeados).

Limitação conhecida: as imagens do MinIO fixadas não baixam mais do Docker Hub, então a stack pode não subir em máquina limpa. A troca por SeaweedFS está planejada.

## Estrutura

| Pasta | Conteúdo |
|---|---|
| `apps/api` | Rails 8.1 API-only, organizado por módulo |
| `apps/worker` | Ruby puro, organizado por etapa (scan, inspect, connectors, projector) |
| `apps/web` | React 19, Vite, Tailwind (`src/app`, `src/shared`, `src/features`) |
| `packages/contracts` | OpenAPI e JSON Schema |
| `compose.yaml` | Stack local |

## Documentação

| Para | Leia |
|---|---|
| Rodar, testar, operar e mudar o código | [docs/development.md](docs/development.md) |
| Entender o fluxo e os componentes | [context/ARCH.md](context/ARCH.md) |
| Chamar a API | [context/API.md](context/API.md) |
| Tabelas e relações | [context/DATA_MODEL.md](context/DATA_MODEL.md) |
| Variáveis de ambiente | [context/ENVIRONMENT.md](context/ENVIRONMENT.md) |
| Armadilhas | [context/GOTCHAS.md](context/GOTCHAS.md) |
| Papéis e segurança | [docs/security.md](docs/security.md) |
| Decisões de arquitetura | [context/DECISIONS.md](context/DECISIONS.md) |
| O que mudou da v1 para a v2 | [docs/migration-v2.md](docs/migration-v2.md) |
