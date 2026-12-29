# Arquitetura

A primeira parte descreve o que o código faz hoje. A segunda é o alvo da v2 e **não está implementada**.

## Hoje (código da v1)

```mermaid
flowchart LR
  B[navegador] --> W[web: Vite]
  B --> A[api: Rails]
  B -- PUT assinado --> S[(S3: SeaweedFS)]
  A --> P[(Postgres)]
  A --> S
  A -- publica após o envio --> Q[(RabbitMQ)]
  R[core-relay] -- lê a outbox --> P
  R -- publica --> Q
  Q --> N[core-consumer]
  N -- agendador e avisos de etapa --> P
  Q --> K[worker]
  K --> S
  K --> C[ClamAV]
  K --> P
  K --> H[(ClickHouse)]
  A -- leitura --> H
```

O worker grava **direto no Postgres**. O Redis está no compose, mas em desenvolvimento a API usa cache em memória e ActionCable `async`.

### Envio web

```mermaid
sequenceDiagram
  participant B as navegador
  participant A as api
  participant S as SeaweedFS
  participant Q as RabbitMQ
  participant K as worker
  participant P as Postgres
  B->>A: POST uploads/signed-url
  A-->>B: URL assinada
  B->>S: PUT do arquivo
  B->>A: POST uploads
  A->>P: upload, job, scan pendente, evento na outbox
  A->>Q: upload.scan.requested.v1
  Q->>K: varredura
  K->>S: lê o objeto
  alt infectado
    K->>P: upload quarantined, job failed, alerta, auditoria
  else limpo
    K->>Q: upload.received.v1
    Q->>K: parse
    K->>P: lote, registros em quarentena, job concluído
    K->>K: artefatos no SeaweedFS e carga no ClickHouse
  end
```

Outras entradas chegam ao mesmo `upload.received.v1`:

- **Importação por URL:** `upload.public_link.requested.v1`; o worker baixa, varre e publica.
- **Conector:** `connector.ingestion.requested.v1`; o worker pede um lease à API (`X-Worker-Token`), baixa, varre, grava no MinIO e publica.

### Filas

Exchange `topic` durável `streamgate.events`. O nome da fila é `streamgate.worker.` mais o evento, e a DLQ acrescenta `.dlq`.

| Evento | Quem publica | Fila | DLQ |
|---|---|---|---|
| `upload.scan.requested.v1` | api, inclusive em retry e replay | `streamgate.worker.upload.scan.requested.v1` | idem `.dlq` |
| `upload.received.v1` | worker, depois do veredito `clean` | `streamgate.worker.upload.received.v1` | idem `.dlq` |
| `upload.public_link.requested.v1` | api | `streamgate.worker.upload.public_link.requested.v1` | idem `.dlq` |
| `connector.ingestion.requested.v1` | api | `streamgate.worker.connector.ingestion.requested.v1` | idem `.dlq` |

Falha transitória ou inesperada: nova publicação com `x-retry-count`, espera exponencial (teto de 30 s), até `WORKER_MAX_RETRIES`; depois DLQ. JSON inválido vai direto para a DLQ. Falha terminal é confirmada (ack) sem DLQ.

Deduplicação por `event_id`: o worker ignora qualquer evento já registrado em `worker_consumed_events`, ou cujo evento seguinte já esteja lá. Gravam ali o `upload.received.v1` e a varredura que encerra o arquivo (infectado ou recusado); o evento seguinte tem `event_id` derivado do anterior, então uma entrega repetida é consumida uma vez. No core, `asset.stage_started.v1` usa `inbox_messages`.

O `core-relay` esvazia a outbox, e o `core-consumer` roda as tarefas agendadas ([ADR 0012](DECISIONS.md#adr-0012-relay-contínuo-e-agendador-nos-processos-existentes)). Operação em [desenvolvimento](../docs/development.md#operação-local).

### Estados

| Objeto | Estados |
|---|---|
| `uploads` | `registered`, `stored`, `processing`, `completed`, `failed`, `quarantined` |
| `jobs` | `pending`, `processing`, `completed`, `quarantined_with_warnings`, `failed` |
| `malware_scans` | `pending`, `scanning`, `clean`, `infected`, `error` |

Os três são independentes; a v1 não tem uma máquina de estados única. Retry é aceito para job `failed` ou `quarantined_with_warnings`, nunca para arquivo infectado, e passa de novo pelo antivírus. Cada processamento cria um lote novo e expira os artefatos anteriores; um veredito `infected` também expira os artefatos do job.

O antivírus aceita só `stream: OK` como limpo e só ` FOUND` como infectado, menos o aviso de limite do clamd, que recusa o arquivo (`scan_limit_exceeded`); qualquer outra resposta é falha transitória. Arquivo ausente do storage, com checksum divergente, compactado cifrado, ilegível ou acima dos limites falha o job com o motivo em `error_code` (`storage_object_not_found`, `file_too_large_to_scan`, `checksum_mismatch`, `archive_encrypted`, `invalid_archive`, `zip_*`).

### Módulos da API

| Módulo | Responsabilidade |
|---|---|
| `identity` | registro, login, sessão, TOTP, redefinição de senha |
| `sso` | OIDC Google |
| `organizations` | organização, membros, convites, matriz de permissões, cotas, retenção |
| `intake` | URL assinada, registro de envio, importação por URL, eventos de entrada |
| `assets` | uploads, jobs, lotes, tentativas, varreduras, retry |
| `review` | registros em quarentena e resolução |
| `artifacts` | artefatos de job e URL de download |
| `connectors` | perfis, ingestões, leases, OAuth do Google Drive |
| `notifications` | notificações internas, preferências, entregas |
| `webhooks` | registro das entregas de webhook e e-mail |
| `alerts` | avisos operacionais: revisar e fechar |
| `analytics` | painel, warehouse, lineage, exportações |
| `audit` | trilha e expurgo por idade |
| `ops` | outbox, idempotência, DLQ e replay, tempo real |

## Alvo da v2 (planejado, não existe)

Já existem o `core-relay` e a parte do `core-consumer` descrita acima; o resto é plano.

```mermaid
flowchart LR
  U[navegador, SDK, CLI] --> C[Caddy] --> A[api]
  U -- PUT assinado --> S[(S3)]
  A --> P[(Postgres)]
  R[core-relay] --> P
  R --> Q[(RabbitMQ)]
  Q <--> N[core-consumer]
  N --> P
  Q <--> SC[worker-scan e inspect]
  SC --> S
  SC --> V[clamd]
  Q <--> CN[worker-connector]
  CN --> S
  Q --> PJ[worker-projector] --> H[(ClickHouse)]
  A -- leitura --> H
```

| Processo | Acessa | Não acessa |
|---|---|---|
| `api` | Postgres, Redis, S3, ClickHouse (leitura) | RabbitMQ |
| `core-relay` | Postgres, RabbitMQ | |
| `core-consumer` | Postgres, RabbitMQ, Redis, S3, ClickHouse (leitura), internet (webhooks e lineage, pelo cliente seguro) | |
| `worker-scan` (`scan`, `inspect`) | RabbitMQ, S3, clamd | Postgres, internet |
| `worker-connector` | RabbitMQ, S3, API interna, Google e AWS do cliente | Postgres, clamd |
| `worker-projector` | RabbitMQ, ClickHouse | Postgres, S3 |

### Arquivo e máquina de estados

Um agregado, `Asset`, substitui `Upload` + `Job`. Só `Assets::Transition` muda o estado.

```mermaid
stateDiagram-v2
  [*] --> awaiting_upload
  [*] --> fetching
  awaiting_upload --> uploaded
  awaiting_upload --> expired
  fetching --> uploaded
  fetching --> failed
  uploaded --> scanning
  scanning --> inspecting
  scanning --> promoting
  scanning --> held
  scanning --> infected
  scanning --> failed
  inspecting --> promoting
  inspecting --> held
  inspecting --> failed
  held --> promoting: reviewer com MFA
  held --> rejected
  promoting --> available
  failed --> scanning
  available --> scanning: rescan
  held --> scanning: rescan
  infected --> purged
```

`purged` também alcança qualquer estado com conteúdo a partir de `uploaded`. O banco recusará `inspecting`, `promoting` ou `available` sem veredito limpo e SHA-256.

### Limite de inspeção

Antivírus e inspeção são coisas diferentes: todo arquivo é varrido; só CSV, JSON, NDJSON, XLSX, Parquet e ZIP até o limite são inspecionados (50 MB na demo até haver medição, contando o tamanho descompactado).

- Se havia **conferência exigida** (contrato ativo, regra de conteúdo, ou conjunto que retém por esquema ou faixa de linhas): retido como `too_large_to_check`, sem liberação manual.
- Sem exigência: liberado como "Não inspecionado", sem prévia, perfil nem variante pseudonimizada; o download exige `dados_reais`.

### Conjuntos e contratos

Um **conjunto** agrupa entregas recorrentes do mesmo dado. Nele vivem esquema, contrato (YAML, subconjunto do Open Data Contract Standard), cadência e histórico. A versão é numerada só quando a entrega fica `available`.

### Onde `dados_reais` é imposto

Numa porta única de emissão de endereço (módulo `artifacts`), usada por tela, API, CLI e SDK; no destino S3, que só entrega a variante real se quem concedeu tiver a permissão; e na revelação de um registro, auditada. Detalhe dos papéis: [segurança](../docs/security.md).

### Módulos do core

Os atuais, mais `datasets`, `expectations`, `destinations`, `lineage_export` e `demo`. Pastas existem só para módulos com código; ver [FOLDER_ARCH](FOLDER_ARCH.md). Os porquês estão nas [ADRs 0004 a 0010](DECISIONS.md).
