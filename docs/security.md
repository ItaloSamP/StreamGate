# Segurança

## Código atual

O código em `apps/` é o da v1 e **não deve ser exposto à internet**. Use apenas localmente, com dados fictícios.

## Reportar uma vulnerabilidade

Não descreva a falha em issue ou PR público. Use o relatório privado de vulnerabilidade do GitHub (aba **Security** do repositório). Se a opção não estiver disponível, abra uma issue pedindo um canal privado, sem detalhes.

## Papéis hoje

O papel é do vínculo com a organização e só vale nela: `owner`, `admin`, `reviewer`, `operator`. O seed cria o `owner` da organização de desenvolvimento; quem entra por convite recebe o papel do convite, e o cadastro público sempre dá `operator`. Convite só cria conta nova: e-mail que já tem conta é recusado. Recurso de outra organização responde como inexistente. As permissões marcadas com * vêm da matriz em `services/organizations/permissions/matrix.rb` e podem ser alteradas por registros em `permission_rules`.

| Ação | owner | admin | reviewer | operator |
|---|---|---|---|---|
| Enviar, listar envios e jobs, reprocessar job, ver análises e registros em quarentena | sim | sim | sim | sim |
| Ler eventos em tempo real *, exportar painel *, revisar alerta * | sim | sim | sim | sim |
| Fechar alerta *, gerir perfis de conector * | sim | sim | não | não |
| Resolver quarentena, DLQ, ler auditoria, prontidão SaaS | sim | sim | não | não |
| Alterar organização, Google Drive; gerir membros e convites de `reviewer` e `operator` | sim | sim | não | não |
| Configurar OIDC; conceder ou retirar `owner` e `admin`, em membro ou convite | sim | não | não | não |
| Baixar artefato com dado real | sim | não | não | não |

O último `owner` ativo não pode ser rebaixado, suspenso nem removido.

Notificações são sempre do próprio usuário. Rota a rota: [API](../context/API.md).

## Matriz da v2 (planejada)

Os quatro papéis já existem; esta é a matriz completa, ainda não aplicada por inteiro. A permissão `dados_reais` como concessão separada, as contas de serviço com escopos e a exigência de MFA abaixo ainda não existem.

| Ação | owner | admin | reviewer | operator |
|---|---|---|---|---|
| Enviar, importar, acompanhar, tratar falhas, ver análises, metadados, regras de entrada e contratos | sim | sim | sim | sim |
| Criar link e revogar o próprio | sim | sim | sim | sim |
| Revogar qualquer link, ler auditoria, tratar alertas | sim | sim | sim | não |
| Liberar, recusar, ver prévia de retido | sim | sim | sim | não |
| Expurgar, DLQ, regras e limites, contratos, conectores, destinos, webhooks, membros, contas de serviço, conceder `dados_reais` | sim | sim | não | não |
| SSO, papel de administrador, excluir organização | sim | não | não | não |

**`dados_reais`** é uma permissão do vínculo, separada do papel e desligada por padrão (`owner` sempre a tem). Sem ela, só sai a variante pseudonimizada de arquivos inspecionados. O original, a variante real, arquivos sem inspeção e a revelação de um registro exigem a permissão.

**Contas de serviço** não têm papel, só escopos, nenhum marcado por padrão: `arquivos:enviar`, `arquivos:ler`, `dados:baixar`, `dados:baixar_reais`, `links:criar`, `contratos:propor` (só rascunho). Nunca liberam, recusam, revelam, expurgam, administram nem ativam contrato. O token tem validade obrigatória e é mostrado uma vez.

**MFA** será exigido para liberar, expurgar, reprocessar, conceder `dados_reais` e gerir contas de serviço.

## Regras de liberação da v2 (planejadas)

- Sem veredito de antivírus limpo ligado ao mesmo conteúdo, nada é liberado. O que não pode ser varrido por inteiro falha.
- Malware nunca é liberado, só expurgado.
- Liberação manual só para retido com varredura limpa, por `reviewer` ou acima, com justificativa e MFA.
- Exceção: retido como **grande demais para conferir** (havia conferência exigida e o arquivo passa do limite de inspeção) não tem liberação manual. Recusa-se o arquivo, ou um `admin` muda o limite ou a exigência e ele é verificado de novo.
- Organizações isoladas; toda mutação com permissão, `Idempotency-Key` e trilha.
- Sessão em cookie `HttpOnly` com CSRF; saída HTTP por um único cliente seguro; sem segredo padrão.

## Regras para quem escreve código

Ver `.claude/rules/60-security.md`. Nunca registre segredo, URL assinada ou conteúdo de arquivo em log, trilha ou mensagem.
