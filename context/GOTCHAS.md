# Pegadinhas

- **Um `.env` com `COMPOSE_PROJECT_NAME=streamgate` (o nome da v1) vence o `name: streamgate-v2` do compose.** O `.env.example` já traz `streamgate-v2`; confira se o seu `.env` é anterior a isso. Com o nome da v1 as duas stacks sobem, mas `down --remove-orphans` em uma derruba os contêineres da outra. Os serviços `v2-*`, volumes e portas próprios não bastam: não remova o prefixo enquanto a v1 existir.
- O host Windows não tem Ruby. Use os gates `api-*` e `worker-*` (Docker).
- No Git Bash, argumentos como `/repo/...` viram caminhos do Windows. Prefixe `MSYS_NO_PATHCONV=1` ou use PowerShell.
- O serviço `v2-api` roda com `RAILS_ENV=development`. Para testes, passe `-e RAILS_ENV=test`, senão o banco de desenvolvimento é usado.
- O host `minio` continua como apelido do serviço `v2-s3` para os arquivos de ambiente antigos. Um bucket sem regra de CORS responde a qualquer origem: o `v2-s3-init` precisa terminar com sucesso.
- O Compose não repassa todo o `.env` aos contêineres; ver [ENVIRONMENT](ENVIRONMENT.md).
- Retry de job e replay de DLQ só gravam na outbox; quem publica é o `core-relay`. Mensagem sem fila que a receba continua pendente, e quem cria as filas de envio é o worker: no perfil `app`, sem worker, um envio pode deixar o `core-relay` em falha no healthcheck depois de 60 s.
- Entregas de webhook e e-mail são gravadas em `webhook_deliveries`, mas nada as envia na v1.
- `app/<camada>/<módulo>/` é colapsado no Zeitwerk: `app/services/identity/auth/login_service.rb` define `Auth::LoginService`. Módulo novo precisa entrar na lista em `config/application.rb`. Confira com `rails zeitwerk:check`.
- O worker escreve no Postgres com SQL próprio: mudar coluna na API pode quebrá-lo sem nenhum teste da API acusar.
- O cabeçalho interno `X-Worker-Token` é contrato entre worker e API; não o renomeie junto com o módulo `SgWorker`.
- O worker só processa `upload.received.v1` com veredito `clean` em `malware_scans` para aquele envio e job, e com a mesma `storage_key` do envio. Quem publicar esse evento grava o veredito antes. Retry e replay passam por `Messaging::ReprocessPublisher`, que sempre manda o arquivo de volta ao antivírus.
- O worker só varre e só processa bytes cujo SHA-256 é igual a `uploads.checksum_sha256`. Quem gravar o objeto no armazenamento precisa gravar o checksum real no envio.
- O antivírus recebe o arquivo e também o que o parser extrai dele (`CsvZipParser#each_archived_content`). Formato novo que leia conteúdo de dentro de um arquivo precisa passar por ali.
- O worker recusa arquivo, ou conteúdo total de um compactado, acima de 100 MB (`MalwareScanner::MAX_BYTES`), mesmo que a API aceite envio maior. O valor acompanha `StreamMaxLength` e `MaxFileSize` do clamd: mude os três juntos.
