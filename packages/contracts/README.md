# Contratos

| Pasta | Conteúdo |
|---|---|
| `openapi/openapi.yaml` | API HTTP da v1 (servida em `/api-docs`) |
| `schemas/` | JSON Schema de respostas e eventos |
| `examples/` | Exemplos por schema |
| `scripts/validate.rb` | Confere presença e forma dos contratos; não valida respostas reais da API |

Compatibilidade:

- Evolução aditiva dentro da mesma versão; a API muda no mesmo ciclo do contrato.
- Remover, renomear, mudar tipo ou tornar obrigatório um campo exige nova versão.
- `error.code` é contrato, não texto livre.
- Eventos são identificados por `event_name` e `payload_version`; quebra publica nova versão; campos de rastreabilidade são obrigatórios quando houver contexto.
- Exemplos refletem os schemas.

A validação de respostas e mensagens reais em teste é planejada (v2).

## Validar

Na raiz do repositório, em PowerShell ou Linux:

```bash
docker compose --profile worker run --rm --no-deps -v ./:/repo v2-worker ruby /repo/packages/contracts/scripts/validate.rb
```

No Git Bash, prefixe `MSYS_NO_PATHCONV=1`. Precisa do `.env` com o nome de projeto correto ([GOTCHAS](../../context/GOTCHAS.md)). A CI roda o mesmo script com Ruby direto.
