# Política de testes

Regra geral: `.claude/rules/70-testing.md`. Comandos: [desenvolvimento](../docs/development.md#testes).

| Suíte | Base medida em 2026-12-25 |
|---|---|
| API (`rails test`) | 135 testes, 0 falhas (medido em 2026-12-26) |
| Worker (`rspec`) | 117 exemplos, 0 falhas |
| Worker em Postgres real (`rspec --tag postgres`, pulado por padrão) | 77 exemplos, 0 falhas |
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
| SQL do worker | `apps/worker/spec/integration/postgres/<mesmo caminho de lib/sg_worker>_spec.rb` |
| Lógica em `src/shared` ou `src/features` | `apps/web/tests/unit/` (espelha `src`) |
| Fluxo que cruza web e API | `apps/web/e2e/` |
| Contrato | exemplo em `packages/contracts/examples` e o validador |

## SQL do worker em Postgres real

- Todo arquivo de `apps/worker/lib/sg_worker` que executa SQL no Postgres tem uma spec `:postgres` no mesmo caminho dentro de `apps/worker/spec/integration/postgres/`. `postgres_coverage_spec.rb` falha se faltar uma e roda sem banco, na suíte comum.
- A spec lê de volta o que foi gravado. Conforme o que o arquivo faz, cobre restrição violada, `ROLLBACK` no meio, mensagem repetida e duas conexões disputando a mesma linha (`run_against_open_transaction`).
- Localmente, use o gate `worker-db` do `CLAUDE.md`. As specs apagam as tabelas; por isso o gate usa o banco `streamgate_worker_test`, e elas recusam banco cujo nome não termine em `_test`.
- Quando um SQL sair do worker para a API, seu cenário vai para `apps/api/test/consumers/` na mesma mudança. Os cenários mudam de lugar, não somem: a spec do worker só é apagada quando o teste equivalente da API passa.

Correção de defeito começa por um teste que falha. Não se enfraquece teste para passar.
