# Decisões

Uma seção por decisão (ADR).

## ADR 0001: Fundamentos do repositório

- Status: Aceita
- Data: 2026-04-01, revisada em 2026-12-24

#### Contexto

Três aplicações (API, worker, web) evoluem juntas e compartilham contratos.

#### Decisão

Monorepo com `apps/` e `packages/` (`infra/` nasce com a primeira fatia que precisar); Ruby em contêiner; contratos versionados; desenvolvimento pelo harness em `.claude/`.

#### Alternativas

Um repositório por serviço: separa versões que mudam juntas.

#### Consequências

Uma mudança de contrato e seus consumidores entram no mesmo ciclo.

## ADR 0002: Identificadores e envelope HTTP

- Status: Aceita; o modelo `Upload` + `Job` será superado por `Asset`
- Data original não registrada; revisada em 2026-12-24

#### Contexto

Clientes precisam de respostas uniformes e IDs que não revelem sequência.

#### Decisão

IDs `<prefixo>_<32 hex>`; envelope de sucesso e de erro definidos em `packages/contracts/schemas/http/shared/envelopes`. Na v2 o agregado central passa a ser `Asset`.

#### Alternativas

Não registradas.

#### Consequências

O `Upload` + `Job` atual permanece até a máquina de estados da v2 existir.

## ADR 0003: Sessão por token Bearer

- Status: Superada pela ADR 0007 (ainda é o que o código faz)
- Data original não registrada; revisada em 2026-12-24

#### Contexto

A v1 precisava de sessão revogável para uma SPA.

#### Decisão

Token opaco em `Authorization`, guardado como digest no banco e no navegador em `localStorage` (com "lembrar") ou `sessionStorage`.

#### Alternativas

Não registradas.

#### Consequências

O token fica acessível a scripts da página, motivo da ADR 0007.

Detalhes em vigor no código: expiração e revogação por sessão; `session/refresh` revoga a anterior e emite outra; `auth/me` inicia a sessão no web; redefinição de senha por token com digest e validade configurável; limite por IP e identificador. Códigos de erro em [API](API.md#códigos-de-erro).

## ADR 0004: Só o core acessa o Postgres

- Status: Aceita, não implementada
- Data: 2026-12-24

#### Contexto

Na v1 o worker grava no mesmo banco, duplicando o domínio.

#### Decisão

O worker recebe comandos e devolve eventos; só o processo Rails lê e escreve no Postgres.

#### Alternativas

Manter o worker com SQL próprio, como na v1. Sobre a linguagem do core e do worker: Rails API-only foi preferido a NestJS e Go (reaproveita autenticação, políticas e testes); Ruby puro no worker, a jobs dentro do Rails ou um repositório por serviço (isola trabalho pesado e hostil).

#### Consequências

Exige outbox, inbox e contratos de mensagem. O worker comprometido ainda pode mentir sobre o resultado (risco aceito).

## ADR 0005: RabbitMQ com outbox e inbox

- Status: Aceita, parcialmente implementada (`core-relay` esvazia a outbox e o `core-consumer` tem inbox, `inbox_messages`; faltam as filas de espera: o worker ainda espera e publica de novo)
- Data: 2026-12-24

#### Contexto

Mensagem não pode se perder entre transação e broker.

#### Decisão

Outbox na transação do fato, relay com `SKIP LOCKED`, publisher confirms, inbox na transação do efeito, retentativa por filas de espera e DLQ.

#### Alternativas

Solid Queue, Kafka, SQS. RabbitMQ já estava no projeto e oferece DLQ.

#### Consequências

Entrega pelo menos uma vez; consumidores precisam ser idempotentes.

## ADR 0006: S3 na AWS, SeaweedFS local

- Status: Aceita e implementada
- Data: 2026-12-24

#### Contexto

As imagens do MinIO fixadas não baixam mais.

#### Decisão

Amazon S3 na AWS e SeaweedFS com tag fixa no ambiente local.

#### Alternativas

MinIO (imagens indisponíveis); Garage (licença AGPL).

#### Consequências

Um spike mediu `PUT` assinado pelo navegador, CORS e cópia. Falta provar o assinador de URL em Ruby e o S3 da AWS.

## ADR 0007: Sessão em cookie HttpOnly

- Status: Aceita, não implementada
- Data: 2026-12-24

#### Contexto

Token no armazenamento do navegador fica acessível a scripts da página.

#### Decisão

Cookie `HttpOnly`, mesma origem atrás do Caddy, com CSRF. Contas de serviço usam `Authorization`.

#### Alternativas

Manter Bearer em `localStorage`.

#### Consequências

Supera a ADR 0003.

## ADR 0008: Compose em uma EC2, sem Kubernetes

- Status: Aceita, não implementada
- Data: 2026-12-24

#### Contexto

O chart Helm da v1 não funcionava e o alvo é uma demo no plano gratuito.

#### Decisão

Docker Compose em uma `m7i-flex.large`, provisionada por Terraform. Helm e ArgoCD removidos.

#### Alternativas

EKS com Helm; ECS; `t4g.xlarge`. A escolhida é o maior tipo encontrado no plano gratuito.

#### Consequências

Sem alta disponibilidade. Memória apertada e não medida.

## ADR 0009: DuckDB para perfil e Parquet

- Status: Aceita, não implementada
- Data: 2026-12-24

#### Contexto

Perfil de 200 MB em Ruby puro não é realista.

#### Decisão

DuckDB no processo filho de inspeção, com limite de memória, sem rede e sem extensões baixadas em execução.

#### Alternativas

Agregação à mão em Ruby; Spark ou Polars como serviço. A escolha limita memória transbordando para disco.

#### Consequências

Falta validar limite, Parquet e isolamento em spike.

## ADR 0010: Pseudonimização por HMAC com chave derivada

- Status: Aceita, não implementada
- Data: 2026-12-24

#### Contexto

Junções precisam funcionar sem expor CPF, CNPJ ou e-mail.

#### Decisão

HMAC-SHA256 com chave por organização derivada por HKDF de uma chave mestra que existe só no worker de inspeção.

#### Alternativas

Chaves no banco; hash sem chave. A escolhida não põe segredo no banco nem em mensagem.

#### Consequências

Vazamento da chave mestra permite testar valores contra os pseudônimos. Texto livre pode escapar.

## ADR 0011: Admissão por cópia e resumo até a saída

- Status: Aceita, não implementada
- Data: 2026-12-25

#### Contexto

Quem envia recebe um endereço temporário de escrita. O conteúdo liberado precisa ser, comprovadamente, o que recebeu o veredito, em qualquer canal.

#### Decisão

O endereço de envio alcança só a área de recepção. O worker copia o objeto para uma área que só ele escreve antes de ler qualquer byte; varredura, inspeção e promoção leem a cópia, com ETag e SHA-256 conferidos, e o objeto liberado é relido antes de ficar disponível. O banco recusa `available` com resumo diferente.

#### Alternativas

Versão de objeto do S3: não medida no armazenamento local e complica o expurgo. Só comparar o resumo no fim: etapas intermediárias poderiam ler conteúdos diferentes.

#### Consequências

Uma cópia no servidor e uma leitura a mais por arquivo, com memória constante. Vale igual para web, link, API, S3, Drive e amostras. Detalhe: especificação, 4.3.

## ADR 0012: Relay contínuo e agendador nos processos existentes

- Status: Aceita e implementada (`core-relay` e `core-consumer`). Complementa a ADR 0005
- Data: 2026-12-25

#### Contexto

Outbox, retentativas, reconciliação e tarefas diárias precisam de um dono que as execute sem intervenção.

#### Decisão

`core-relay` publica a outbox em laço (1 s ocioso). `core-consumer` tem um agendador com trava consultiva por tarefa e estado em `scheduled_runs`: retentativas a cada 15 s, reconciliação a cada minuto, tarefas diárias às 03:00 UTC. Atraso falha o healthcheck.

#### Alternativas

Cron no contêiner: processo a mais, sem trava nem estado visível. Solid Queue recorrente: segunda fila ao lado do RabbitMQ. Atraso no RabbitMQ: não cobre tarefa que nasce do relógio.

#### Consequências

Nenhum contêiner nem memória a mais no orçamento; o `core-consumer` concentra mais trabalho e deve ser o primeiro a ser medido. Detalhe: especificação, 8.3.

## ADR 0013: SQL testado contra Postgres real

- Status: Aceita, não implementada
- Data: 2026-12-25

#### Contexto

Conexão simulada não percebe coluna inexistente, restrição violada nem disputa por trava.

#### Decisão

Todo SQL tem teste no Postgres da versão de produção, com o esquema carregado pelo Rails. No worker, em `apps/worker/spec/integration/postgres/`, no job `worker-db` do CI, onde a falta do banco é falha. Quando o SQL migrar para o core (ADR 0004), o cenário migra junto.

#### Alternativas

Esquema exportado para o worker: diverge. Só E2E: não força disputa nem restrição.

#### Consequências

Um job a mais no CI, com os dois bundles. Detalhe: especificação, 10.1.

## ADR 0014: Segundo fator real na demonstração

- Status: Aceita, não implementada; depende de conferência do `@security-auditor`
- Data: 2026-12-25

#### Contexto

O visitante entra em um clique, sem senha, mas liberar e conceder acesso exigem segundo fator.

#### Decisão

Mesmo TOTP e mesmo verificador do produto. Em instalação dedicada à demonstração, o servidor mostra o código atual apenas à sessão temporária dona do fator. Nenhuma política tem condição "se demonstração".

#### Alternativas

Dispensar o fator: cria um desvio no caminho de autorização. Código fixo: é uma senha publicada.

#### Consequências

Uma instalação é de demonstração ou de uso real, nunca as duas. Restrições: especificação, 9.2.

## ADR 0015: Pacote do SDK servido pela instalação

- Status: Aceita, não implementada
- Data: 2026-12-25

#### Contexto

O comando de instalação exibido precisa funcionar em máquina limpa, fora do repositório, sem depender de conta externa.

#### Decisão

O pacote é construído com a imagem do web e servido como arquivo estático pela própria instalação; o comando leva o SHA-256. Nenhum texto cita o nome no PyPI enquanto ele não for do projeto.

#### Alternativas

Esperar a publicação no PyPI: depende do dono e bloqueia o marco. Instalar pelo repositório: exige acesso ao código.

#### Consequências

A versão do SDK acompanha a da instalação. Publicar no PyPI depois não muda o desenho.

## ADR 0016: Papel administrativo vale só na organização do vínculo

- Status: Aceita
- Data: 2026-12-25

#### Contexto

Processamentos, artefatos, reprocessamento e replay são ações administrativas sensíveis. Era preciso definir se `admin` age na própria organização ou na plataforma inteira. O PRD define quatro papéis, todos do vínculo, e exige organizações isoladas (princípio 4).

#### Decisão

`owner` e `admin` agem só na organização em que têm vínculo ativo. A organização avaliada é a do recurso, lida do banco. Não há papel de plataforma na API; recurso de outra organização responde como inexistente. Operar a instalação é feito por comando no servidor, sem leitura de conteúdo de arquivo.

#### Alternativas

Administrador da plataforma na API: uma credencial comprometida alcançaria todas as organizações, e nenhuma história do PRD pede isso. Papel de suporte com acesso temporário e aprovado: mais seguro, mas é função nova, sem usuário hoje.

#### Consequências

Replay exige duas pessoas da mesma organização. Quem opera a instalação e precisa ver dados de uma organização entra nela por convite, como qualquer membro. Um papel de suporte futuro exige nova ADR. Detalhe: especificação, 3.1 e 8.2.

## ADR 0017: Worker avisa o início da etapa

- Status: Aceita, não implementada. Complementa as ADR 0005 e 0012
- Data: 2026-12-25

#### Contexto

A varredura atende um arquivo por vez. Um prazo contado desde a publicação do comando inclui a espera na fila e reprovaria arquivo saudável. O worker não acessa o Postgres (ADR 0004).

#### Decisão

Antes de tocar no objeto, o worker publica `asset.stage_started` com arquivo, etapa e tentativa, e só começa com a confirmação do broker. O core grava a hora do banco se a tentativa é a atual. A reconciliação só vence prazo de etapa iniciada. Comando perdido (fila vazia, nada em curso, arquivo esperando há mais de 15 minutos) é publicado de novo pela outbox, sem gastar tentativa.

#### Alternativas

Prazo maior contado da publicação: qualquer valor falha com fila longa e atrasa a descoberta de travamento real. Perguntar ao broker por arquivo: ele informa quantidade, não qual. Worker gravar no banco: contraria a ADR 0004.

#### Consequências

Uma mensagem pequena e uma coluna a mais por etapa; nenhum processo novo. O aviso não altera estado nem veredito. Detalhe: especificação, 8.3.

## Reorganização v2 (2026-12-24)

Pastas da API colapsadas por módulo sem renomear constantes; a renomeação para namespaces (`Assets::`, `Identity::`) acontece na fatia que reescrever cada módulo.

Stack local no `compose.yaml` da raiz (não em `infra/compose`, como na especificação): um arquivo em vez de dois.
