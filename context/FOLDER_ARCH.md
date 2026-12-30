# Pastas

```
apps/api/app/{controllers/api/v1,models,services,policies,serializers,consumers}/<módulo>/
apps/api/app/{controllers,models,services,policies,serializers}/   # só classes base
apps/api/lib/safe_http/  # única saída HTTP para destino informado por usuário
apps/api/test/{models,services}/<módulo>/  e  test/requests/
apps/worker/lib/sg_worker/{runtime,scan,inspect,storage,connectors,projector}/
apps/worker/spec/<mesma pasta>/
apps/web/src/app/        # entrada, rotas, estilos globais
apps/web/src/shared/     # lib, components, hooks, assets
apps/web/src/features/<área>/
apps/web/tests/{unit,integration}/   # espelha src
packages/contracts/{openapi,schemas,examples,scripts}/
compose.yaml            # stack local; infra/ nasce com a primeira fatia que precisar
```

Ainda não existem e nascem com a fatia dona: `consumers/`, `wk/delivery`, `packages/sdk-python`, `infra/clickhouse`, `infra/aws`, `e2e/`, `load/`.

Constantes: o módulo da pasta não entra no nome (ver GOTCHAS). Controllers com namespace próprio têm uma segunda pasta: `controllers/api/v1/connectors/connectors/` define `Api::V1::Connectors::*`, e `identity/auth/` define `Api::V1::Auth::*`. No worker, `SgWorker::Runtime::*` e `SgWorker::Processing::*` mantêm o nome antigo mesmo em pastas novas.
