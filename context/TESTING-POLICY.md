# Política de testes

Regra geral: `.claude/rules/70-testing.md`. Comandos: [desenvolvimento](../docs/development.md#testes).

| Suíte | Base medida em 2026-12-25 |
|---|---|
| API (`rails test`) | 96 testes, 0 falhas |
| Worker (`rspec`) | 107 exemplos, 0 falhas |
| Worker em Postgres real (`rspec --tag postgres`, pulado por padrão) | 15 exemplos, 0 falhas |
| Web (`vitest`) | 49 passam, 33 pulados; 5 arquivos pulados |
| Web lint | 0 erros, 2 avisos |

## Suítes puladas do web

Cinco suítes de página inteira estão em `describe.skip`, em `apps/web/tests/unit/pages/`: `entry-surfaces`, `JobsPage`, `operational-pages`, `UploadPage` e `workspace-routes`. **Web verde não significa que essas telas foram exercitadas**: ao mudar uma delas, confira no navegador. Já estavam puladas antes da reorganização. Testes de integração e E2E exigem a stack no ar e não entram nesses números.

## Quando escrever qual teste

| Mudança | Teste |
|---|---|
| Modelo, serviço, política da API | `apps/api/test/{models,services}/<módulo>/` |
| Rota: status, permissão, envelope | `apps/api/test/requests/` |
| Varredura, parse, conector, consumo do worker | `apps/worker/spec/<mesma pasta de lib>/` |
| Lógica em `src/shared` ou `src/features` | `apps/web/tests/unit/` (espelha `src`) |
| Fluxo que cruza web e API | `apps/web/e2e/` |
| Contrato | exemplo em `packages/contracts/examples` e o validador |

Correção de defeito começa por um teste que falha. Não se enfraquece teste para passar.
