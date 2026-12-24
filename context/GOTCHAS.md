# Pegadinhas

- O host Windows não tem Ruby: `scripts/ci/ci-local.ps1 backend` falha de imediato. Use os gates `api-*` e `worker-*` (Docker).
- O serviço `api` do compose roda com `RAILS_ENV=development`. Para testes, passe `-e RAILS_ENV=test`, senão o banco de desenvolvimento é usado.
- A imagem `minio/mc` fixada no `compose.yaml` não baixa mais do Docker Hub, então subir a stack completa falha. Os testes da API rodam só com Postgres, Redis e RabbitMQ (`--no-deps`).
- `docs/index.html` ainda cita o checklist do AG Kit (`.agents/scripts/checklist.py`), que não existe mais.
