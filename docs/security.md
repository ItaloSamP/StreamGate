# Segurança

## Código atual

O código em `apps/` é o da v1 e **não deve ser exposto à internet**. Use apenas localmente, com dados fictícios.

## Reportar uma vulnerabilidade

Não descreva a falha em issue ou PR público. Use o relatório privado de vulnerabilidade do GitHub (aba **Security** do repositório). Se a opção não estiver disponível, abra uma issue pedindo um canal privado, sem detalhes.

## Papéis hoje (v1)

Papéis do usuário: `admin`, `operator`, `service_account`. As permissões marcadas com * vêm da matriz em `services/organizations/permissions/matrix.rb` e podem ser alteradas por registros em `permission_rules`.

| Ação | admin | operator | service_account |
|---|---|---|---|
| Enviar, listar envios e jobs, ver análises e registros em quarentena | sim | sim | sim |
| Ler eventos em tempo real * | sim | sim | sim |
| Exportar painel *, revisar alerta * | sim | sim | não |
| Fechar alerta *, gerir perfis de conector * | sim | não | não |
| Retry de job, resolver quarentena, DLQ, ler auditoria, prontidão SaaS | sim | não | não |
| Alterar organização, membros, convites, OIDC, Google Drive | sim | não | não |

Notificações são sempre do próprio usuário. Rota a rota: [API](../context/API.md).

## Papéis na v2 (planejado, não existe)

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
