# Contratos

| Pasta | Conteúdo |
|---|---|
| `openapi/openapi.yaml` | Raiz da API HTTP (servida em `/api-docs`): rotas da v1 por extenso, rotas da v2 por referência |
| `openapi/paths/<módulo>.yaml` | Rotas, schemas e exemplos da v2 por módulo |
| `openapi/components/{common,errors}.yaml` | Partes comuns da v2 e lista fechada de `error.code` |
| `audit/actions.yaml` | Lista fechada das ações da trilha, com rótulo e módulo dono |
| `lib/streamgate_contract.rb` | Confere uma resposta real contra o contrato da v2 |
| `fixtures/invalid/` | Casos inválidos de propósito, que o validador tem de recusar |
| `schemas/` | JSON Schema de respostas e eventos |
| `examples/` | Exemplos por schema |
| `scripts/validate.rb` | Gate: presença e forma da v1; referências, exemplos, erros, acesso e trilha da v2 |

Compatibilidade:

- Evolução aditiva dentro da mesma versão; a API muda no mesmo ciclo do contrato.
- Remover, renomear, mudar tipo ou tornar obrigatório um campo exige nova versão.
- `error.code` é contrato, não texto livre.
- Eventos são identificados por `event_name` e `payload_version`; quebra publica nova versão; campos de rastreabilidade são obrigatórios quando houver contexto.
- Exemplos refletem os schemas.

## Rotas da v2

- A chave da rota não leva prefixo (`/files`); `servers` de cada rota traz `/api/v1`. Assim `/audit` e `/uploads` convivem com as da v1 até a troca.
- `x-access`: `who` (`public`, `session` ou `principal`, que inclui conta de serviço), papel mínimo, escopos (basta um) e segundo fator (`none`, `active`, `recent`). `x-audit`: ação gravada, ou `null`.
- `x-error-codes`: códigos que aquela resposta pode trazer. Rota pública não tem 401 nem 403; rota sem recurso nem limite não tem 404 nem 422.
- Todo objeto é fechado: campo a mais é divergência. Campo novo entra primeiro no contrato.
- Repetição com a mesma `Idempotency-Key` devolve o primeiro resultado; segredo mostrado uma vez volta `null`.

Conferir uma resposta real em teste da API (o contêiner monta esta pasta em `/packages/contracts`):

```ruby
require "/packages/contracts/lib/streamgate_contract"
assert_empty StreamgateContract.new.response_errors("GET", "/files/#{id}", response.status, response.parsed_body)
```

A validação de mensagens entre serviços é planejada.

## Validar

Na raiz do repositório, em PowerShell ou Linux:

```bash
docker compose --profile worker run --rm --no-deps -v ./:/repo v2-worker ruby /repo/packages/contracts/scripts/validate.rb
```

No Git Bash, prefixe `MSYS_NO_PATHCONV=1`. Precisa do `.env` com o nome de projeto correto ([GOTCHAS](../../context/GOTCHAS.md)). A CI roda o mesmo script com Ruby direto.
